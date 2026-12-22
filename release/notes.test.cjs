// node --test release/
const test = require("node:test");
const assert = require("node:assert");
const { mkdtemp, mkdir, writeFile, readFile, rm } = require("node:fs/promises");
const { tmpdir } = require("node:os");
const { existsSync } = require("node:fs");
const { join, dirname } = require("node:path");
const { execFileSync } = require("node:child_process");
const { spawnSync } = require("node:child_process");
const config = require("./config.cjs");
// the options the release passes to release/notes.cjs
const options = config.plugins.find((plugin) => Array.isArray(plugin) && plugin[0].endsWith("notes.cjs"))[1];
const {
  plainTitle,
  parseDependency,
  modChanges,
  modCategories,
  notesBody,
  readFragments,
  validateFragments,
  fragmentsBody,
  saveChangesSection,
  writeSaveChanges,
  generateNotes,
  prepare,
} = require("./notes.cjs");

// Keep the suite deterministic and offline. Tests that exercise portal titles use the existing name fallback.
global.fetch = async () => { throw new Error("network is disabled in tests"); };

test("dependency prefixes", () => {
  assert.deepStrictEqual(parseDependency("base >= 2.1.0"), { name: "base", kind: "required" });
  assert.deepStrictEqual(parseDependency("~ space-age"), { name: "space-age", kind: "required" });
  assert.deepStrictEqual(parseDependency("? bzlead >= 2.0"), { name: "bzlead", kind: "optional" });
  assert.deepStrictEqual(parseDependency("+ Milestones"), { name: "Milestones", kind: "recommended" });
  assert.deepStrictEqual(parseDependency("! logistics-insights"), { name: "logistics-insights", kind: "incompatible" });
  assert.deepStrictEqual(parseDependency("(?) hidden-mod"), { name: "hidden-mod", kind: null });
});

test("portal titles lose their emoji", () => {
  assert.strictEqual(plainTitle("🔴Planet OMNI🔵"), "Planet OMNI");
  assert.strictEqual(plainTitle("🌐 Abacayba: Infested Death Twin of Aquilo"), "Abacayba: Infested Death Twin of Aquilo");
  assert.strictEqual(plainTitle("Terra Palus (2.1)"), "Terra Palus (2.1)");
});

test("mod list categories by new kind, sorted by title", () => {
  const oldInfo = { dependencies: ["base", "+ bztin", "? enemy-alert", "(?) hidden", "? ArcanyxContainment >= 1.0"] };
  const newInfo = {
    dependencies: ["base >= 2.1.1", "? bztin", "+ belt-visualizer", "+ Milestones", "! ArcanyxContainment", "? hidden"],
  };
  const changes = modChanges(oldInfo, newInfo);
  const titles = new Map([["bztin", "BZ Tin"], ["belt-visualizer", "Belt Visualizer"], ["enemy-alert", "Enemy Alert"]]);
  assert.strictEqual(
    modCategories(changes, titles),
    [
      "  Mods recommended:",
      "    - Belt Visualizer (new)",
      "    - Milestones (new)",
      "  Mods optional:",
      "    - BZ Tin (was recommended)",
      "    - hidden (new)",
      "  Mods incompatible:",
      "    - ArcanyxContainment (was optional)",
      "  Mods removed:",
      "    - Enemy Alert (was optional)",
    ].join("\n"),
  );
  assert.strictEqual(modCategories([], new Map()), "");
});

test("comments and empty lines are dropped from the notes file", () => {
  assert.strictEqual(notesBody("# how to write\n\n  Features:\n    - a  \n"), "  Features:\n    - a");
  assert.strictEqual(notesBody("# only comments\n"), "");
});

async function repo(files) {
  const cwd = await mkdtemp(join(tmpdir(), "notes-"));
  const git = (...args) => execFileSync("git", args, { cwd, stdio: "pipe" }).toString().trim();
  git("init", "-q");
  git("config", "user.email", "test@example.invalid");
  git("config", "user.name", "test");
  await writeFile(join(cwd, "info.json"), JSON.stringify({ dependencies: ["base", "? old-mod"] }));
  git("add", ".");
  git("commit", "-qm", "first");
  const gitHead = git("rev-parse", "HEAD");
  for (const [name, text] of Object.entries(files)) {
    await mkdir(dirname(join(cwd, name)), { recursive: true });
    await writeFile(join(cwd, name), text);
  }
  return { cwd, gitHead, git };
}

function context(cwd, gitHead) {
  return {
    cwd,
    logger: { log() {} },
    commits: [],
    lastRelease: { gitHead, version: "1.0.0", gitTag: "v1.0.0" },
    nextRelease: { version: "1.1.0", gitTag: "v1.1.0", gitHead: "HEAD" },
    options: { repositoryUrl: "https://example.invalid/mod.git" },
  };
}

test("hand-written notes replace the generated ones and the mod list follows", async () => {
  const { cwd, gitHead } = await repo({
    "release-notes.txt": "# comment\n  Features:\n    - A new thing.\n",
    "info.json": JSON.stringify({ dependencies: ["base"] }),
  });
  const notes = await generateNotes(options, context(cwd, gitHead));
  const lines = notes.split("\n");
  assert.strictEqual(lines[0], "-".repeat(99));
  assert.strictEqual(lines[1], "Version: 1.1.0");
  assert.match(lines[2], /^Date: \d{4}-\d{2}-\d{2}$/);
  assert.deepStrictEqual(lines.slice(3), ["  Features:", "    - A new thing.", "  Mods removed:", "    - old-mod (was optional)", ""]);

  await prepare({}, context(cwd, gitHead));
  assert.strictEqual(await readFile(join(cwd, "release-notes.txt"), "utf8"), "# comment\n");
});

test("without release-notes.txt or changes/ the commit notes get the mod list", async () => {
  const { cwd, gitHead } = await repo({ "info.json": JSON.stringify({ dependencies: ["base"] }) });
  const ctx = context(cwd, gitHead);
  ctx.commits = [{ message: "feat: Commit subject entry", hash: "abc123", committerDate: "2026-12-04" }];
  const lines = (await generateNotes(options, ctx)).split("\n");
  assert.strictEqual(lines[1], "Version: 1.1.0");
  assert(lines.some((line) => /Commit subject entry/.test(line)));
  assert.deepStrictEqual(lines.slice(-3), ["  Mods removed:", "    - old-mod (was optional)", ""]);
});

test("notes built again after the release commit stay the notes of the release", async () => {
  const { cwd, gitHead, git } = await repo({ "changes/example.feature": "Fragment entry\n" });
  git("add", ".");
  git("commit", "-qm", "feat: fragment");
  const ctx = context(cwd, gitHead);
  ctx.nextRelease.gitTag = "v9.9.9-prepared";
  ctx.commits = [{ message: "feat: Commit subject entry", hash: "abc123", committerDate: "2026-12-04" }];
  ctx.nextRelease.notes = await generateNotes(options, ctx);
  assert.match(ctx.nextRelease.notes, /Fragment entry/);
  await prepare({}, ctx);
  assert(!existsSync(join(cwd, "changes", "example.feature")));
  assert.strictEqual(await generateNotes(options, ctx), ctx.nextRelease.notes);
});

test("fragments are read by type and filename, README is skipped, and entries merge by type", async () => {
  const cwd = await mkdtemp(join(tmpdir(), "fragments-"));
  const dir = join(cwd, "changes");
  await mkdir(dir);
  const files = {
    "README.md": "not a fragment\n",
    "z.feature": "Last feature  \n# ignored\nFirst feature\n",
    "a.feature": "Earlier feature\n",
    "what.info": "Release info\n",
    "what.major": "Major change\n",
    "what.balance": "Balance change\n",
    "what.bugfix": "Bug fixed\n",
    "what.locale": "Translation\n",
    "bad.unknown": "Ignored by the reader\n",
  };
  for (const [name, text] of Object.entries(files)) await writeFile(join(dir, name), text);

  const fragments = await readFragments(dir);
  assert.deepStrictEqual(fragments.map(({ file, type }) => [file, type]), [
    ["what.info", "info"],
    ["what.major", "major"],
    ["a.feature", "feature"],
    ["z.feature", "feature"],
    ["what.balance", "balance"],
    ["what.bugfix", "bugfix"],
    ["what.locale", "locale"],
  ]);
  assert.deepStrictEqual(fragments.find(({ file }) => file === "z.feature").entries, ["Last feature", "First feature"]);
  assert.strictEqual(fragmentsBody(fragments), [
    "  Info:",
    "    - Release info",
    "  Major Features:",
    "    - Major change",
    "  Features:",
    "    - Earlier feature",
    "    - Last feature",
    "    - First feature",
    "  Balancing:",
    "    - Balance change",
    "  Bugfixes:",
    "    - Bug fixed",
    "  Locale:",
    "    - Translation",
  ].join("\n"));
});

test("fragment validation reports invalid names, empty files, prefixed entries, and tabs", async () => {
  const cwd = await mkdtemp(join(tmpdir(), "fragment-errors-"));
  const dir = join(cwd, "changes");
  await mkdir(dir);
  for (const [name, text] of Object.entries({
    "README.md": "the readme is ignored\n",
    "Bad.feature": "Valid entry\n",
    "empty.feature": "# only a comment\n\n",
    "dash.feature": "- has its own prefix\n",
    "space.feature": " starts with a space\n",
    "tab.feature": "has\ta tab\n",
    "unknown.unknown": "Unknown type\n",
  })) await writeFile(join(dir, name), text);

  const errors = await validateFragments(dir);
  assert(errors.some((error) => error.includes("Bad.feature") && /name|filename/i.test(error)));
  assert(errors.some((error) => error.includes("empty.feature")));
  assert(errors.some((error) => error.includes("dash.feature")));
  assert(errors.some((error) => error.includes("space.feature")));
  assert(errors.some((error) => error.includes("tab.feature")));
  assert(errors.some((error) => error.includes("unknown.unknown") && /name|filename|type/i.test(error)));
  assert(!errors.some((error) => error.includes("README.md")));
});

test("fragment validation rejects trailing periods and semicolons in entries", async () => {
  const cwd = await mkdtemp(join(tmpdir(), "fragment-punctuation-"));
  const dir = join(cwd, "changes");
  await mkdir(dir);
  await writeFile(join(dir, "punctuation.feature"), [
    "Ends with a period.",
    "Ends with a period and spaces.   ",
    "Ends with an ellipsis...",
    "Contains a semicolon; inside",
    "Version 0.3.13 is mentioned with razi-report.txt and E.A.R.S. mid-sentence",
    "# Comment with a period. semicolon; and ellipsis...",
    "",
  ].join("\n"));
  await writeFile(join(dir, "README.md"), "README ends with a period. and has a semicolon;...\n");

  const errors = await validateFragments(dir);
  assert.deepStrictEqual(errors, [
    "punctuation.feature: line 1 ends with a period",
    "punctuation.feature: line 2 ends with a period",
    "punctuation.feature: line 3 ends with a period",
    "punctuation.feature: line 4 contains a semicolon",
  ]);
});

test("fragment validation rejects the mod's own version but allows other versions and balance numbers", async () => {
  const cwd = await mkdtemp(join(tmpdir(), "fragment-versions-"));
  const dir = join(cwd, "changes");
  await mkdir(dir);
  await writeFile(join(cwd, "info.json"), JSON.stringify({ version: "3.7.1" }));
  const cases = [
    ["Fixed the 3.7.0 loading error on the chitin icon of Tenebris Prime", true],
    ["Fixed a loading error on the chitin icon of Tenebris Prime", false],
    ["Needs Factorio 3.0.1", false],
    ["Needs fAcToRiO 3.0.1", false],
    ["Needs Nexus 1.4.1", false],
    ["Back to the version 3.6 recipes", true],
    ["Changed the speed to 3.5", false],
    ["Fixed a crash from v3.7", true],
  ];

  for (const [entry, expected] of cases) {
    await writeFile(join(dir, "version.bugfix"), `${entry}\n`);
    const errors = await validateFragments(dir);
    assert.strictEqual(errors.some((error) => /names version/.test(error)), expected, entry);
    if (entry.startsWith("Fixed the 3.7.0")) {
      assert(errors.includes("version.bugfix: line 1 names version 3.7.0 of the mod; a changelog entry must not name a version"));
    }
  }
});

test("fragment validation skips own-version checks without info.json", async () => {
  const cwd = await mkdtemp(join(tmpdir(), "fragment-no-info-"));
  const dir = join(cwd, "changes");
  await mkdir(dir);
  await writeFile(join(dir, "version.bugfix"), "Fixed a 3.7.0 loading error\n");

  assert.deepStrictEqual(await validateFragments(dir), []);
});

test("fragment validation skips own-version checks when info.json has no version", async () => {
  const cwd = await mkdtemp(join(tmpdir(), "fragment-no-version-"));
  const dir = join(cwd, "changes");
  await mkdir(dir);
  await writeFile(join(cwd, "info.json"), JSON.stringify({ name: "fixture-mod" }));
  await writeFile(join(dir, "version.bugfix"), "Fixed a 3.7.0 loading error\n");

  assert.deepStrictEqual(await validateFragments(dir), []);
});

test("the fragments CLI exits non-zero and prints validation errors", async () => {
  const cwd = await mkdtemp(join(tmpdir(), "fragment-cli-"));
  const dir = join(cwd, "changes");
  await mkdir(dir);
  await writeFile(join(dir, "bad.unknown"), "bad entry\n");
  const result = spawnSync(process.execPath, [join(__dirname, "notes.cjs"), "fragments", dir], {
    cwd,
    encoding: "utf8",
  });
  assert.strictEqual(result.status, 1, result.stderr);
  assert.match(result.stderr, /bad\.unknown/);
});

test("notes priority is hand-written text, fragments, then generated commit notes", async () => {
  const { cwd, gitHead } = await repo({});
  const dir = join(cwd, "changes");
  await mkdir(dir);
  await writeFile(join(dir, "example.feature"), "Fragment entry\n");
  await writeFile(join(cwd, "release-notes.txt"), "  Info:\n    - Hand-written entry\n");
  const ctx = context(cwd, gitHead);
  ctx.commits = [{ message: "feat: Commit subject entry", hash: "abc123", committerDate: "2026-12-04" }];

  const handWritten = await generateNotes(options, ctx);
  assert.match(handWritten, /Hand-written entry/);
  assert.doesNotMatch(handWritten, /Fragment entry/);

  await rm(join(cwd, "release-notes.txt"));
  const fromFragment = await generateNotes(options, ctx);
  assert.match(fromFragment, /Features:\n    - Fragment entry/);
  assert.doesNotMatch(fromFragment, /Commit subject entry/);

  await rm(join(dir, "example.feature"));
  await writeFile(join(cwd, "release-notes.txt"), "# empty by design\n");
  const fromCommits = await generateNotes(options, ctx);
  assert.match(fromCommits, /Commit subject entry/);
});

test("prepare removes fragment files from disk and index while retaining README and note comments", async () => {
  const { cwd, gitHead, git } = await repo({});
  const dir = join(cwd, "changes");
  await mkdir(dir);
  await writeFile(join(dir, "README.md"), "Fragment instructions\n");
  await writeFile(join(dir, "example.feature"), "A feature\n");
  await writeFile(join(cwd, "release-notes.txt"), "# keep this\n  Features:\n    - Released\n");
  git("add", "changes", "release-notes.txt");
  git("commit", "-qm", "feat: add notes");

  await prepare({}, context(cwd, gitHead));
  await assert.rejects(readFile(join(dir, "example.feature")));
  assert.strictEqual(await readFile(join(dir, "README.md"), "utf8"), "Fragment instructions\n");
  assert.strictEqual(await readFile(join(cwd, "release-notes.txt"), "utf8"), "# keep this\n");
  assert.match(git("status", "--short"), /^D  changes\/example\.feature(?:\n|$)/);
});

test("saveChangesSection uses info fragments in filename order", () => {
  const fragments = [
    { file: "b.info", type: "info", entries: ["Second entry"] },
    { file: "c.bugfix", type: "bugfix", entries: ["Not a save change"] },
    { file: "a.info", type: "info", entries: ["First entry", "Another entry"] },
  ];
  assert.strictEqual(
    saveChangesSection("3.7.2", "2026-12-18", fragments),
    "## 3.7.2\n\n- First entry\n- Another entry\n- Second entry\n\n",
  );
  assert.strictEqual(saveChangesSection("3.7.2", "2026-12-18", [fragments[1]]), null);
});

test("release config includes save changes in the release commit", () => {
  const gitPlugin = config.plugins.find((plugin) => Array.isArray(plugin) && plugin[0] === "@semantic-release/git");
  assert(gitPlugin[1].assets.includes("docs/save-changes.md"));
});

test("writeSaveChanges appends when the document has no version headings", async () => {
  const { cwd } = await repo({ "docs/save-changes.md": "# Save changes\n\nIntro" });

  await writeSaveChanges(cwd, "3.7.2", "2026-12-18", [
    { file: "example.info", type: "info", entries: ["A save change"] },
  ], { log() {} });

  assert.strictEqual(
    await readFile(join(cwd, "docs/save-changes.md"), "utf8"),
    "# Save changes\n\nIntro\n\n## 3.7.2\n\n- A save change\n\n",
  );
});

test("prepare writes the version section from info fragments before older sections", async () => {
  const { cwd, gitHead, git } = await repo({
    "docs/save-changes.md": "# Save changes\n\nIntro.\n\n## 3.6.0\n\nOlder change\n",
    "changes/b.info": "Second entry\n",
    "changes/c.bugfix": "Not a save change\n",
    "changes/a.info": "First entry\nAnother entry\n",
  });
  git("add", ".");
  git("commit", "-qm", "feat: add release fragments");
  const ctx = context(cwd, gitHead);
  ctx.nextRelease.version = "3.7.2";

  await prepare({}, ctx);

  const text = await readFile(join(cwd, "docs/save-changes.md"), "utf8");
  assert.strictEqual(text, [
    "# Save changes",
    "",
    "Intro.",
    "",
    "## 3.7.2",
    "",
    "- First entry",
    "- Another entry",
    "- Second entry",
    "",
    "## 3.6.0",
    "",
    "Older change",
    "",
  ].join("\n"));
  assert.doesNotMatch(text, /Not a save change/);
  const status = git("status", "--short");
  assert.match(status, /D  changes\/a\.info/);
  assert.match(status, /D  changes\/b\.info/);
  assert.match(status, /D  changes\/c\.bugfix/);
  assert.match(status, / M docs\/save-changes\.md/);
});

test("prepare leaves save changes alone when there are no info fragments", async () => {
  const original = "# Save changes\n\n## 3.6.0\n\nOlder change\n";
  const { cwd, gitHead, git } = await repo({
    "docs/save-changes.md": original,
    "changes/example.bugfix": "A bug fix\n",
  });
  git("add", ".");
  git("commit", "-qm", "fix: add bugfix fragment");

  await prepare({}, context(cwd, gitHead));

  assert.strictEqual(await readFile(join(cwd, "docs/save-changes.md"), "utf8"), original);
});

test("prepare succeeds when save changes is absent", async () => {
  const { cwd, gitHead, git } = await repo({ "changes/example.info": "A save change\n" });
  git("add", ".");
  git("commit", "-qm", "feat: add info fragment");

  await prepare({}, context(cwd, gitHead));

  assert.strictEqual(existsSync(join(cwd, "docs/save-changes.md")), false);
  assert.strictEqual(existsSync(join(cwd, "changes/example.info")), false);
});

test("prepare rejects a save changes section for the same version", async () => {
  const { cwd, gitHead, git } = await repo({
    "docs/save-changes.md": "# Save changes\n\n## 3.7.2\n\nExisting change\n",
    "changes/example.info": "A save change\n",
  });
  git("add", ".");
  git("commit", "-qm", "feat: add info fragment");
  const ctx = context(cwd, gitHead);
  ctx.nextRelease.version = "3.7.2";

  await assert.rejects(prepare({}, ctx), /docs\/save-changes\.md already has a section for 3\.7\.2/);
  assert.strictEqual(existsSync(join(cwd, "changes/example.info")), true);
});

test("save-changes and prepare recognize Markdown Unreleased headings without touching failed inputs", async (t) => {
  const headings = ["## Unreleased ", "##  Unreleased", "## Unreleased ##", "   ##\tUnreleased\t##  "];
  for (const heading of headings) {
    await t.test(JSON.stringify(heading), async () => {
      const original = `# Save changes\r\n\r\n${heading}\r\n\r\nExisting change\r\n`;
      const { cwd, gitHead, git } = await repo({
        "docs/save-changes.md": original,
        "changes/example.info": "A save change\n",
      });
      git("add", ".");
      git("commit", "-qm", "feat: test Markdown Unreleased heading");

      const cli = spawnSync(process.execPath, [join(__dirname, "notes.cjs"), "save-changes", cwd], {
        cwd,
        encoding: "utf8",
      });
      assert.strictEqual(cli.status, 1, cli.stderr);
      await assert.rejects(prepare({}, context(cwd, gitHead)), /still has an Unreleased section/);
      assert.strictEqual(await readFile(join(cwd, "docs/save-changes.md"), "utf8"), original);
      assert.strictEqual(await readFile(join(cwd, "changes/example.info"), "utf8"), "A save change\n");
    });
  }
});

test("save-changes ignores nonmatching headings and headings inside fenced code", async (t) => {
  const documents = [
    "### Unreleased\n",
    "## Unreleased notes\n",
    "```md\n## Unreleased\n```\n",
    "~~~~\n## Unreleased\n~~~~\n",
  ];
  for (const document of documents) {
    await t.test(JSON.stringify(document), async () => {
      const { cwd } = await repo({ "docs/save-changes.md": document });
      const cli = spawnSync(process.execPath, [join(__dirname, "notes.cjs"), "save-changes", cwd], {
        cwd,
        encoding: "utf8",
      });
      assert.strictEqual(cli.status, 0, cli.stderr);
    });
  }
});

test("prepare recognizes Markdown version headings and preserves existing CRLF text", async () => {
  const original = "# Save changes\r\n\r\n~~~md\r\n## 3.7.2\r\n~~~\r\n\r\n##  3.7.2 ##\r\n\r\nExisting change\r\n";
  const { cwd, gitHead, git } = await repo({
    "docs/save-changes.md": original,
    "changes/example.info": "A save change\n",
  });
  git("add", ".");
  git("commit", "-qm", "feat: test Markdown version heading");
  const ctx = context(cwd, gitHead);
  ctx.nextRelease.version = "3.7.2";

  await assert.rejects(prepare({}, ctx), /already has a section for 3\.7\.2/);
  assert.strictEqual(await readFile(join(cwd, "docs/save-changes.md"), "utf8"), original);
  assert.strictEqual(await readFile(join(cwd, "changes/example.info"), "utf8"), "A save change\n");
});

test("writeSaveChanges ignores fenced headings and inserts before the first real H2 without normalizing text", async () => {
  const original = "# Save changes\r\n\r\n~~~md\r\n## 9.9.9\r\n~~~\r\n\r\n##  3.6.0 \r\n\r\nOlder change\r\n";
  const { cwd } = await repo({ "docs/save-changes.md": original });

  await writeSaveChanges(cwd, "3.7.2", "2026-12-18", [
    { file: "example.info", type: "info", entries: ["A save change"] },
  ], { log() {} });

  assert.strictEqual(
    await readFile(join(cwd, "docs/save-changes.md"), "utf8"),
    "# Save changes\r\n\r\n~~~md\r\n## 9.9.9\r\n~~~\r\n\r\n## 3.7.2\r\n\r\n- A save change\r\n\r\n##  3.6.0 \r\n\r\nOlder change\r\n",
  );
});

test("prepare rejects Unreleased with or without info fragments or changes directory", async (t) => {
  const cases = [
    { name: "with info fragments", files: { "changes/example.info": "A save change\n" } },
    { name: "without info fragments", files: { "changes/example.bugfix": "A bug fix\n" } },
    { name: "without changes directory", files: {} },
  ];
  for (const { name, files } of cases) {
    await t.test(name, async () => {
      const { cwd, gitHead, git } = await repo({
        "docs/save-changes.md": "# Save changes\n\n## Unreleased\n\nExisting change\n",
        ...files,
      });
      git("add", ".");
      git("commit", "-qm", "feat: test unreleased save changes");

      await assert.rejects(prepare({}, context(cwd, gitHead)), {
        message: "docs/save-changes.md still has an Unreleased section; move its text into changes/*.info",
      });
    });
  }
});

test("save-changes command rejects Unreleased and accepts a missing file", async (t) => {
  const { cwd } = await repo({
    "docs/save-changes.md": "# Save changes\n\n## Unreleased\n\nExisting change\n",
  });
  const withUnreleased = spawnSync(process.execPath, [join(__dirname, "notes.cjs"), "save-changes", cwd], {
    cwd,
    encoding: "utf8",
  });
  assert.strictEqual(withUnreleased.status, 1, withUnreleased.stderr);
  assert.match(withUnreleased.stderr, /docs\/save-changes\.md still has an Unreleased section; move its text into changes\/\*\.info/);

  const withoutFile = await repo({});
  const noFile = spawnSync(process.execPath, [join(__dirname, "notes.cjs"), "save-changes", withoutFile.cwd], {
    cwd: withoutFile.cwd,
    encoding: "utf8",
  });
  assert.strictEqual(noFile.status, 0, noFile.stderr);
});

async function releaseCommit(subject, body = "", files = {}) {
  const { cwd, gitHead, git } = await repo({});
  await writeFile(join(cwd, "data.lua"), "-- changed for this commit\n");
  for (const [name, contents] of Object.entries(files)) {
    await mkdir(dirname(join(cwd, name)), { recursive: true });
    await writeFile(join(cwd, name), contents);
  }
  git("add", ".");
  const args = ["commit", "-qm", subject];
  if (body) args.push("-m", body);
  git(...args);
  return { cwd, base: gitHead, head: git("rev-parse", "HEAD") };
}

function needsFragmentResult(cwd, base, head) {
  return spawnSync(process.execPath, [join(__dirname, "notes.cjs"), "needs-fragment", cwd, base, head], {
    cwd,
    encoding: "utf8",
  });
}

test("needs-fragment rejects feat without a fragment", async () => {
  const { cwd, base, head } = await releaseCommit("feat: add feature");
  const result = needsFragmentResult(cwd, base, head);
  assert.strictEqual(result.status, 1, result.stderr);
  assert.match(result.stderr, /fragment/i);
});

test("needs-fragment accepts feat with a fragment", async () => {
  const { cwd, base, head } = await releaseCommit("feat: add feature", "", {
    "changes/example.feature": "A feature\n",
  });
  const result = needsFragmentResult(cwd, base, head);
  assert.strictEqual(result.status, 0, result.stderr);
});

test("needs-fragment ignores docs commits", async () => {
  const { cwd, base, head } = await releaseCommit("docs: update README");
  const result = needsFragmentResult(cwd, base, head);
  assert.strictEqual(result.status, 0, result.stderr);
});

test("needs-fragment rejects a breaking fix without a fragment", async () => {
  const { cwd, base, head } = await releaseCommit("fix!: change public behavior");
  const result = needsFragmentResult(cwd, base, head);
  assert.strictEqual(result.status, 1, result.stderr);
});

test("needs-fragment rejects a BREAKING CHANGE footer without a fragment", async () => {
  const { cwd, base, head } = await releaseCommit("docs: change public behavior", "BREAKING CHANGE: old saves need an update");
  const result = needsFragmentResult(cwd, base, head);
  assert.strictEqual(result.status, 1, result.stderr);
});

test("needs-fragment accepts a non-empty release-notes.txt at head", async () => {
  const { cwd, base, head } = await releaseCommit("feat: add feature", "", {
    "release-notes.txt": "  Features:\n    - Hand-written note\n",
  });
  const result = needsFragmentResult(cwd, base, head);
  assert.strictEqual(result.status, 0, result.stderr);
});

test("preview prints a Features category from fragments", async () => {
  const { cwd, gitHead } = await repo({});
  const dir = join(cwd, "changes");
  await mkdir(dir);
  await writeFile(join(dir, "example.feature"), "Preview entry\n");
  const result = spawnSync(process.execPath, [join(__dirname, "notes.cjs"), "preview", cwd, gitHead], {
    cwd,
    encoding: "utf8",
  });
  assert.strictEqual(result.status, 0, result.stderr);
  assert.match(result.stdout, /^-+\nVersion: next\nDate: \d{4}-\d{2}-\d{2}\n/);
  assert.match(result.stdout, /  Features:\n    - Preview entry/);
});
