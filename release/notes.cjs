// Release notes written by hand, and the changes of the mod list, for a mod that keeps a release-notes.txt.
//
// A mod without release-notes.txt gets the notes that @semantic-release/release-notes-generator builds from the
// commits, as before. A mod with the file (even an empty one) opts in:
//   - the categories and entries in the file replace the notes built from the commits; an empty file (or one of only
//     comments) falls back to them, so a release never goes out without notes;
//   - categories for the mod list follow: every dependency of info.json whose kind changed since the last release, one
//     mod a line, under the title it has on the mod portal;
//   - the file is emptied in the release commit, back to its comment lines.
//
// The file holds what changelog.txt holds under a Version line: categories (two spaces, a colon at the end) and
// entries (four spaces and "- "). Lines that start with # are comments.
//
//   node release/notes.cjs mods <old info.json> <new info.json>   prints the mod list categories, for a check by hand
//                                                                  or to fill the changelog of earlier releases

const { readFile, writeFile } = require("node:fs/promises");
const { existsSync } = require("node:fs");
const { join } = require("node:path");
const { execFile } = require("node:child_process");
const { promisify } = require("node:util");

const NOTES_FILE = "release-notes.txt";
const SEPARATOR = "-".repeat(99);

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

async function infoAt(cwd, ref) {
  if (!ref) return null;
  try {
    const { stdout } = await promisify(execFile)("git", ["show", `${ref}:info.json`], { cwd, maxBuffer: 1 << 24 });
    return JSON.parse(stdout);
  } catch {
    return null;
  }
}

async function generateNotes(pluginConfig, context) {
  const generator = require("@semantic-release/release-notes-generator");
  const notes = await generator.generateNotes(pluginConfig, context);
  const { cwd, logger, nextRelease, lastRelease } = context;
  const file = join(cwd, NOTES_FILE);
  if (!existsSync(file)) return notes;

  const handWritten = notesBody(await readFile(file, "utf8"));
  if (!handWritten) logger.log(`${NOTES_FILE} is empty, the notes come from the commits`);
  const body = handWritten || defaultBody(notes);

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
  const file = join(context.cwd, NOTES_FILE);
  if (!existsSync(file)) return;
  const comments = commentLines(await readFile(file, "utf8"));
  await writeFile(file, comments ? `${comments}\n` : "");
  context.logger.log(`emptied ${NOTES_FILE} for the next release`);
}

module.exports = { generateNotes, prepare, parseDependency, plainTitle, modChanges, modCategories, notesBody, portalTitles };

if (require.main === module) {
  const [command, oldPath, newPath] = process.argv.slice(2);
  if (command !== "mods" || !oldPath || !newPath) {
    console.error("usage: node release/notes.cjs mods <old info.json> <new info.json>");
    process.exit(2);
  }
  (async () => {
    const read = async (path) => JSON.parse(await readFile(path, "utf8"));
    const changes = modChanges(await read(oldPath), await read(newPath));
    const output = modCategories(changes, await portalTitles(changes.map((change) => change.name), console));
    if (output) console.log(output);
  })();
}
