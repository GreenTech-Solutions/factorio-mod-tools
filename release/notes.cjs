// Release notes from release-notes.txt or changes/ fragments, and the changes of the mod list.
//
// The first non-empty source wins: hand-written notes, then fragment entries, then the notes built from commits. The
// hand-written file may be empty or contain only comments; a changes/ directory may be empty. Categories for the mod
// list follow: every dependency of info.json whose kind changed since the last release, one mod a line, under its
// title on the mod portal. The release commit removes the fragments and empties release-notes.txt back to its comments.
//
// A release-notes.txt file holds what changelog.txt holds under a Version line: categories (two spaces, a colon at the
// end) and entries (four spaces and "- "). Lines that start with # are comments.
//
//   node release/notes.cjs mods <old info.json> <new info.json>   prints the mod list categories
//   node release/notes.cjs fragments <dir>                       validates fragment files
//   node release/notes.cjs needs-fragment <mod dir> <base> <head> checks whether a fragment is required
//   node release/notes.cjs preview <mod dir> <base>              prints the next release notes

const { readFile, writeFile, readdir, stat } = require("node:fs/promises");
const { existsSync } = require("node:fs");
const { dirname, join } = require("node:path");
const { execFile } = require("node:child_process");
const { promisify } = require("node:util");
const { types } = require("./types.cjs");

const NOTES_FILE = "release-notes.txt";
const FRAGMENTS_DIR = "changes";
const SAVE_CHANGES_FILE = join("docs", "save-changes.md");
const UNRELEASED_SAVE_CHANGES_ERROR =
  "docs/save-changes.md still has an Unreleased section; move its text into changes/*.info";
const FRAGMENT_TYPES = [
  ["info", "Info"],
  ["major", "Major Features"],
  ["feature", "Features"],
  ["balance", "Balancing"],
  ["bugfix", "Bugfixes"],
  ["locale", "Locale"],
];
const FRAGMENT_TYPE_NAMES = new Map(FRAGMENT_TYPES);
const FRAGMENT_NAME = /^[a-z0-9][a-z0-9-]*\.(info|major|feature|balance|bugfix|locale)$/;
const VERSION_NUMBER = /(?<![\d.])(\d+\.\d+\.\d+|\d+\.\d+)(?![\d.])/g;
const SEPARATOR = "-".repeat(99);
const execFileAsync = promisify(execFile);

// Kinds of a dependency in info.json, by prefix. A hidden optional dependency "(?)" is not shown to players, so it
// counts as not listed.
const KINDS = [
  ["required", "Mods required"],
  ["recommended", "Mods recommended"],
  ["optional", "Mods optional"],
  ["incompatible", "Mods incompatible"],
];
const KIND_WORDS = { required: "required", recommended: "recommended", optional: "optional", incompatible: "incompatible" };

// Mods that ship with the game have no portal page.
const GAME_MODS = {
  base: "Base mod",
  "space-age": "Space Age",
  quality: "Quality",
  "elevated-rails": "Elevated Rails",
  recycler: "Recycler",
};

function parseDependency(text) {
  const match = /^\s*(\(\?\)|\?|!|~|\+)?\s*([^<>=]+?)\s*(?:(?:<=|>=|<|>|=).*)?$/.exec(text);
  if (!match) return null;
  const kind = { "(?)": null, "?": "optional", "!": "incompatible", "+": "recommended", "~": "required" }[match[1]];
  return { name: match[2], kind: match[1] === undefined ? "required" : kind };
}

// name -> kind of every listed dependency
function dependencyKinds(info) {
  const kinds = new Map();
  for (const text of (info && info.dependencies) || []) {
    const dependency = parseDependency(text);
    if (dependency && dependency.kind) kinds.set(dependency.name, dependency.kind);
  }
  return kinds;
}

// [{name, from, to}] for every mod whose kind changed; from or to is null when the mod was or is not listed
function modChanges(oldInfo, newInfo) {
  const before = dependencyKinds(oldInfo);
  const after = dependencyKinds(newInfo);
  const changes = [];
  for (const name of new Set([...before.keys(), ...after.keys()])) {
    const from = before.get(name) || null;
    const to = after.get(name) || null;
    if (from !== to) changes.push({ name, from, to });
  }
  return changes;
}

// The font of the game has no emoji, which some portal titles carry.
function plainTitle(title) {
  return title.replace(/[\p{Extended_Pictographic}\u{FE0F}\u{200D}]/gu, "").replace(/\s+/g, " ").trim();
}

async function portalTitle(name, logger) {
  if (GAME_MODS[name]) return GAME_MODS[name];
  try {
    const response = await fetch(`https://mods.factorio.com/api/mods/${encodeURIComponent(name)}`, {
      signal: AbortSignal.timeout(15000),
    });
    if (response.ok) {
      const data = await response.json();
      const title = typeof data.title === "string" ? plainTitle(data.title) : "";
      if (title) return title;
    }
  } catch (error) {
    if (logger) logger.log(`no portal title for ${name}: ${error.message}`);
  }
  return name;
}

async function portalTitles(names, logger) {
  const titles = new Map();
  for (const name of names) titles.set(name, await portalTitle(name, logger));
  return titles;
}

// Changelog categories for the mod list: one per new kind, then the mods no longer listed.
function modCategories(changes, titles) {
  const title = (name) => titles.get(name) || name;
  const byTitle = (a, b) => title(a.name).localeCompare(title(b.name), "en", { sensitivity: "base" });
  const lines = [];
  const section = (category, list, describe) => {
    if (!list.length) return;
    lines.push(`  ${category}:`);
    for (const change of [...list].sort(byTitle)) lines.push(`    - ${title(change.name)} ${describe(change)}`.trimEnd());
  };
  for (const [kind, category] of KINDS) {
    section(category, changes.filter((change) => change.to === kind),
      (change) => (change.from ? `(was ${KIND_WORDS[change.from]})` : "(new)"));
  }
  section("Mods removed", changes.filter((change) => change.to === null),
    (change) => `(was ${KIND_WORDS[change.from]})`);
  return lines.join("\n");
}

function notesBody(text) {
  return text
    .replace(/\r\n/g, "\n")
    .split("\n")
    .filter((line) => !line.startsWith("#"))
    .map((line) => line.trimEnd())
    .filter((line) => line !== "")
    .join("\n");
}

function commentLines(text) {
  return text
    .replace(/\r\n/g, "\n")
    .split("\n")
    .filter((line) => line.startsWith("#"))
    .join("\n");
}

// The lines of the default notes under the Version and Date lines.
function defaultBody(notes) {
  return notes
    .split("\n")
    .filter((line) => line !== SEPARATOR && !line.startsWith("Version: ") && !line.startsWith("Date: "))
    .filter((line) => line.trim() !== "")
    .join("\n");
}

function fragmentType(file) {
  const dot = file.lastIndexOf(".");
  const type = dot < 0 ? "" : file.slice(dot + 1);
  return FRAGMENT_TYPE_NAMES.has(type) ? type : null;
}

async function fragmentFiles(dir) {
  let files;
  try {
    files = await readdir(dir, { withFileTypes: true });
  } catch (error) {
    if (error.code === "ENOENT" || error.code === "ENOTDIR") return [];
    throw error;
  }
  return files
    .filter((entry) => entry.isFile() && entry.name !== "README.md")
    .map((entry) => entry.name)
    .sort((a, b) => a.localeCompare(b, "en"));
}

function fragmentEntries(text) {
  return text
    .replace(/\r\n/g, "\n")
    .split("\n")
    .filter((line) => !line.startsWith("#"))
    .map((line) => line.trimEnd())
    .filter((line) => line !== "");
}

async function readFragments(dir) {
  const fragments = [];
  for (const file of await fragmentFiles(dir)) {
    const type = fragmentType(file);
    if (!type) continue;
    const entries = fragmentEntries(await readFile(join(dir, file), "utf8"));
    fragments.push({ file, type, entries });
  }
  return fragments.sort((a, b) =>
    FRAGMENT_TYPES.findIndex(([type]) => type === a.type) - FRAGMENT_TYPES.findIndex(([type]) => type === b.type) ||
    a.file.localeCompare(b.file, "en"),
  );
}

async function modMajorVersion(dir) {
  let info;
  try {
    info = JSON.parse(await readFile(join(dirname(dir), "info.json"), "utf8"));
  } catch (error) {
    if (error.code === "ENOENT") return null;
    throw error;
  }
  const match = String(info?.version ?? "").match(/^\s*(\d+)/);
  return match ? Number(match[1]) : null;
}

function namedModVersions(line, major) {
  const versions = [];
  for (const match of line.matchAll(VERSION_NUMBER)) {
    const components = match[1].split(".");
    if (Number(components[0]) !== major) continue;

    const before = line.slice(0, match.index);
    if (/\bFactorio\s+$/i.test(before)) continue;
    if (components.length === 3 || /\bversion\s+$/i.test(before) || /\bv$/i.test(before)) versions.push(match[1]);
  }
  return versions;
}

async function validateFragments(dir) {
  const errors = [];
  const major = await modMajorVersion(dir);
  for (const file of await fragmentFiles(dir)) {
    const text = await readFile(join(dir, file), "utf8");
    const sourceLines = text.replace(/\r\n/g, "\n").split("\n");
    const entries = fragmentEntries(text);
    if (!FRAGMENT_NAME.test(file)) errors.push(`${file}: invalid fragment filename`);
    if (!entries.length) errors.push(`${file}: file has no entries`);
    sourceLines.forEach((line, index) => {
      if (line.startsWith("#")) return;
      const trimmedLine = line.trimEnd();
      if (line.includes("\t")) errors.push(`${file}: line ${index + 1} contains a tab`);
      if (trimmedLine === "") return;
      if (major !== null) {
        for (const version of namedModVersions(line, major)) {
          errors.push(`${file}: line ${index + 1} names version ${version} of the mod; a changelog entry must not name a version`);
        }
      }
      if (line.startsWith("-") || line.startsWith(" "))
        errors.push(`${file}: line ${index + 1} must not start with '-' or a space`);
      if (trimmedLine.endsWith(".")) errors.push(`${file}: line ${index + 1} ends with a period`);
      if (line.includes(";")) errors.push(`${file}: line ${index + 1} contains a semicolon`);
    });
  }
  return errors;
}

function fragmentsBody(fragments) {
  const lines = [];
  for (const [type, title] of FRAGMENT_TYPES) {
    const entries = fragments
      .filter((fragment) => fragment.type === type)
      .sort((a, b) => a.file.localeCompare(b.file, "en"))
      .flatMap((fragment) => fragment.entries);
    if (!entries.length) continue;
    lines.push(`  ${title}:`, ...entries.map((entry) => `    - ${entry}`));
  }
  return lines.join("\n");
}

function saveChangesSection(version, _date, fragments) {
  const entries = fragments
    .filter((fragment) => fragment.type === "info")
    .sort((a, b) => a.file.localeCompare(b.file, "en"))
    .flatMap((fragment) => fragment.entries);
  if (!entries.length) return null;
  return [`## ${version}`, "", ...entries.map((entry) => `- ${entry}`), "", ""].join("\n");
}

function markdownH2Headings(text) {
  const headings = [];
  let fence = null;
  let offset = 0;
  for (const rawLine of text.split("\n")) {
    const line = rawLine.endsWith("\r") ? rawLine.slice(0, -1) : rawLine;
    const fenceMatch = /^ {0,3}(`{3,}|~{3,})/.exec(line);
    if (fence) {
      const closingFence = new RegExp(`^[ \\t]*${fence.character}{${fence.length},}[ \\t]*$`);
      if (fenceMatch && fenceMatch[1][0] === fence.character && fenceMatch[1].length >= fence.length &&
          closingFence.test(line)) {
        fence = null;
      }
    } else if (fenceMatch && (fenceMatch[1][0] === "~" || !line.slice(fenceMatch[0].length).includes("`"))) {
      fence = { character: fenceMatch[1][0], length: fenceMatch[1].length };
    } else {
      const headingMatch = /^ {0,3}##[ \t]+(.*?)[ \t]*$/.exec(line);
      if (headingMatch) {
        const title = headingMatch[1].replace(/[ \t]+#+[ \t]*$/, "").trimEnd();
        headings.push({ title, start: offset });
      }
    }
    offset += rawLine.length + 1;
  }
  return headings;
}

function hasUnreleasedSaveChanges(text) {
  return markdownH2Headings(text).some(({ title }) => title === "Unreleased");
}

async function checkSaveChanges(cwd) {
  const file = join(cwd, SAVE_CHANGES_FILE);
  if (!existsSync(file)) return;
  const text = await readFile(file, "utf8");
  if (hasUnreleasedSaveChanges(text)) throw new Error(UNRELEASED_SAVE_CHANGES_ERROR);
}

async function writeSaveChanges(cwd, version, date, fragments, logger) {
  const file = join(cwd, SAVE_CHANGES_FILE);
  if (!existsSync(file)) {
    logger.log(`${SAVE_CHANGES_FILE} does not exist; skipping save changes`);
    return;
  }

  const original = await readFile(file, "utf8");
  if (hasUnreleasedSaveChanges(original)) throw new Error(UNRELEASED_SAVE_CHANGES_ERROR);

  const section = saveChangesSection(version, date, fragments);
  if (section === null) {
    logger.log(`no changes/*.info fragments; ${SAVE_CHANGES_FILE} is unchanged`);
    return;
  }

  const headings = markdownH2Headings(original);
  if (headings.some(({ title }) => title === version)) {
    throw new Error(`${SAVE_CHANGES_FILE} already has a section for ${version}`);
  }

  const newline = original.includes("\r\n") ? "\r\n" : "\n";
  const formattedSection = section.replace(/\n/g, newline);
  const firstSection = headings[0]?.start ?? -1;
  let updated;
  if (firstSection >= 0) {
    const prefix = original.slice(0, firstSection);
    const trailingNewlines = (prefix.match(/(?:\r?\n)*$/) || [""])[0];
    const trailingNewlineCount = (trailingNewlines.match(/\r?\n/g) || []).length;
    const separator = trailingNewlineCount >= 2 ? "" : trailingNewlineCount === 1 ? newline : newline + newline;
    updated = prefix + separator + formattedSection + original.slice(firstSection);
  } else {
    const trailingNewlines = (original.match(/(?:\r?\n)*$/) || [""])[0];
    const trailingNewlineCount = (trailingNewlines.match(/\r?\n/g) || []).length;
    const separator = !original || trailingNewlineCount >= 2 ? "" : trailingNewlineCount === 1 ? newline : newline + newline;
    updated = original + separator + formattedSection;
  }

  await writeFile(file, updated);
  logger.log(`wrote ${version} to ${SAVE_CHANGES_FILE}`);
}

async function directoryExists(path) {
  try {
    return (await stat(path)).isDirectory();
  } catch (error) {
    if (error.code === "ENOENT" || error.code === "ENOTDIR") return false;
    throw error;
  }
}

async function infoAt(cwd, ref) {
  if (!ref) return null;
  try {
    const { stdout } = await promisify(execFile)("git", ["show", `${ref}:info.json`], { cwd, maxBuffer: 1 << 24 });
    return JSON.parse(stdout);
  } catch {
    return null;
  }
}

async function fileAt(cwd, ref, path) {
  try {
    const { stdout } = await execFileAsync("git", ["show", `${ref}:${path}`], { cwd, encoding: "utf8" });
    return stdout;
  } catch {
    return "";
  }
}

async function hasReleaseCommit(cwd, base, head) {
  const { stdout } = await execFileAsync(
    "git",
    ["log", "--format=%s%x00%b%x1e", `${base}..${head}`],
    { cwd, encoding: "utf8", maxBuffer: 1 << 24 },
  );
  const releases = new Map(types.map(([type, , release]) => [type, release]));
  return stdout.split("\x1e").some((record) => {
    const fields = record.replace(/^\n+|\n+$/g, "").split("\x00");
    const subject = fields[0] || "";
    const body = fields.slice(1).join("\x00");
    const match = /^([a-z][a-z0-9-]*)(?:\([^()\r\n]*\))?(!)?:/.exec(subject);
    return Boolean(
      (match && (match[2] || (releases.has(match[1]) && releases.get(match[1]) !== false))) ||
      /(?:^|\n)BREAKING CHANGE:/m.test(body),
    );
  });
}

async function needsFragment(cwd, base, head) {
  if (!(await hasReleaseCommit(cwd, base, head))) return false;
  const { stdout } = await execFileAsync(
    "git",
    ["diff", "--name-only", "-z", "--diff-filter=AM", `${base}...${head}`],
    { cwd, encoding: "utf8", maxBuffer: 1 << 24 },
  );
  const hasFragmentChange = stdout.split("\x00").some((path) => {
    if (!path.startsWith(`${FRAGMENTS_DIR}/`)) return false;
    const name = path.slice(FRAGMENTS_DIR.length + 1);
    return name !== "README.md" && !name.includes("/");
  });
  if (hasFragmentChange) return false;
  return !notesBody(await fileAt(cwd, head, NOTES_FILE));
}

async function previewNotes(cwd, base) {
  const notesPath = join(cwd, NOTES_FILE);
  const manual = existsSync(notesPath) ? notesBody(await readFile(notesPath, "utf8")) : "";
  const changesPath = join(cwd, FRAGMENTS_DIR);
  const fragments = (await directoryExists(changesPath)) ? fragmentsBody(await readFragments(changesPath)) : "";
  const body = manual || fragments || "  Info:\n    - (notes from the commit subjects)";

  let mods = "";
  const oldInfo = await infoAt(cwd, base);
  if (oldInfo) {
    const newInfo = JSON.parse(await readFile(join(cwd, "info.json"), "utf8"));
    const changes = modChanges(oldInfo, newInfo);
    mods = modCategories(changes, await portalTitles(changes.map((change) => change.name), {
      log: (...args) => console.error(...args),
    }));
  }

  const date = new Date().toISOString().slice(0, 10);
  return [SEPARATOR, "Version: next", `Date: ${date}`, body, mods].filter(Boolean).join("\n") + "\n";
}

// semantic-release builds the notes again after a prepare plugin commits, and the release commit has already removed
// the fragments and emptied release-notes.txt. prepare keeps the notes of the release here, so the GitHub release gets
// the text that went into changelog.txt.
const preparedNotes = new Map();

async function generateNotes(pluginConfig, context) {
  const { cwd, logger, nextRelease, lastRelease } = context;
  if (nextRelease && preparedNotes.has(nextRelease.gitTag)) return preparedNotes.get(nextRelease.gitTag);
  const generator = require("@semantic-release/release-notes-generator");
  const notes = await generator.generateNotes(pluginConfig, context);
  const file = join(cwd, NOTES_FILE);
  const changesPath = join(cwd, FRAGMENTS_DIR);
  const hasNotesFile = existsSync(file);
  const hasFragmentsDir = await directoryExists(changesPath);

  const handWritten = hasNotesFile ? notesBody(await readFile(file, "utf8")) : "";
  if (hasNotesFile && !handWritten) logger.log(`${NOTES_FILE} is empty, the notes come from the commits`);
  const fragmentNotes = hasFragmentsDir ? fragmentsBody(await readFragments(changesPath)) : "";
  const body = handWritten || fragmentNotes || defaultBody(notes);

  let mods = "";
  const oldInfo = await infoAt(cwd, lastRelease && lastRelease.gitHead);
  if (oldInfo) {
    const newInfo = JSON.parse(await readFile(join(cwd, "info.json"), "utf8"));
    const changes = modChanges(oldInfo, newInfo);
    mods = modCategories(changes, await portalTitles(changes.map((change) => change.name), logger));
  }

  const date = new Date().toISOString().slice(0, 10);
  return [SEPARATOR, `Version: ${nextRelease.version}`, `Date: ${date}`, body, mods].filter(Boolean).join("\n") + "\n";
}

async function prepare(pluginConfig, context) {
  const { nextRelease } = context;
  if (nextRelease && nextRelease.notes) preparedNotes.set(nextRelease.gitTag, nextRelease.notes);
  const changesPath = join(context.cwd, FRAGMENTS_DIR);
  const fragments = await readFragments(changesPath);
  await writeSaveChanges(
    context.cwd,
    nextRelease.version,
    new Date().toISOString().slice(0, 10),
    fragments,
    context.logger,
  );
  for (const fragment of fragments) {
    await execFileAsync("git", ["rm", "-q", "--", join(FRAGMENTS_DIR, fragment.file)], { cwd: context.cwd });
  }

  const file = join(context.cwd, NOTES_FILE);
  if (existsSync(file)) {
    const comments = commentLines(await readFile(file, "utf8"));
    await writeFile(file, comments ? `${comments}\n` : "");
    context.logger.log(`emptied ${NOTES_FILE} for the next release`);
  }
}

module.exports = {
  generateNotes,
  prepare,
  parseDependency,
  plainTitle,
  modChanges,
  modCategories,
  notesBody,
  portalTitles,
  FRAGMENTS_DIR,
  FRAGMENT_TYPES,
  readFragments,
  validateFragments,
  fragmentsBody,
  saveChangesSection,
  writeSaveChanges,
  needsFragment,
  previewNotes,
};

if (require.main === module) {
  const [command, ...args] = process.argv.slice(2);
  const usage = () => {
    console.error("usage:");
    console.error("  node release/notes.cjs mods <old info.json> <new info.json>");
    console.error("  node release/notes.cjs fragments <dir>");
    console.error("  node release/notes.cjs needs-fragment <mod dir> <base> <head>");
    console.error("  node release/notes.cjs preview <mod dir> <base>");
    console.error("  node release/notes.cjs save-changes <mod dir>");
  };
  (async () => {
    if (command === "mods" && args.length === 2) {
      const [oldPath, newPath] = args;
      const read = async (path) => JSON.parse(await readFile(path, "utf8"));
      const changes = modChanges(await read(oldPath), await read(newPath));
      const output = modCategories(changes, await portalTitles(changes.map((change) => change.name), console));
      if (output) console.log(output);
      return;
    }
    if (command === "fragments" && args.length === 1) {
      const errors = await validateFragments(args[0]);
      for (const error of errors) console.error(error);
      if (errors.length) process.exitCode = 1;
      return;
    }
    if (command === "needs-fragment" && args.length === 3) {
      const [cwd, base, head] = args;
      if (await needsFragment(cwd, base, head)) {
        console.error("error: release commits need a changes/<name>.<type> fragment or a non-empty release-notes.txt, see https://github.com/GreenTech-Solutions/factorio-mod-tools#changelog-fragments");
        process.exitCode = 1;
      }
      return;
    }
    if (command === "preview" && args.length === 2) {
      const [cwd, base] = args;
      process.stdout.write(await previewNotes(cwd, base));
      return;
    }
    if (command === "save-changes" && args.length === 1) {
      await checkSaveChanges(args[0]);
      return;
    }
    usage();
    process.exitCode = 2;
  })().catch((error) => {
    console.error(error.message);
    process.exitCode = 1;
  });
}
