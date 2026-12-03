// node --test release/
const test = require("node:test");
const assert = require("node:assert");
const { mkdtemp, writeFile, readFile } = require("node:fs/promises");
const { tmpdir } = require("node:os");
const { join } = require("node:path");
const { execFileSync } = require("node:child_process");
const config = require("./config.cjs");
// the options the release passes to release/notes.cjs
const options = config.plugins.find((plugin) => Array.isArray(plugin) && plugin[0].endsWith("notes.cjs"))[1];
const { plainTitle, parseDependency, modChanges, modCategories, notesBody, generateNotes, prepare } = require("./notes.cjs");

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
  for (const [name, text] of Object.entries(files)) await writeFile(join(cwd, name), text);
  return { cwd, gitHead };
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

test("without release-notes.txt the generated notes stay as they are", async () => {
  const { cwd, gitHead } = await repo({});
  const generator = require("@semantic-release/release-notes-generator");
  assert.strictEqual(
    await generateNotes(options, context(cwd, gitHead)),
    await generator.generateNotes(options, context(cwd, gitHead)),
  );
});
