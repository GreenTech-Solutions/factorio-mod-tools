// semantic-release-factorio retries network errors of the mod portal; prepare checks the generated changelog.
//
// semantic-release pushes the release commit and the tag before `publish`, so a failed upload cannot be repeated by a
// rerun: the next run finds the tag on HEAD and releases nothing. A DNS error of the runner (EAI_AGAIN) once left three
// mods released on GitHub and missing on the portal. `publish` therefore tries the upload again after a network error
// or a 5xx answer of the portal, and before every retry asks the portal whether the version already arrived, so an
// upload whose answer got lost is not sent twice. Errors of the API itself (a bad token, a version that exists) fail
// at once, as before.
//
// Plugin options: `uploadRetryDelays`, the pauses in milliseconds before each retry, 15, 30, 60 and 120 s by default.

const { readFile } = require("node:fs/promises");
const { existsSync } = require("node:fs");
const { join } = require("node:path");
const { execFile } = require("node:child_process");
const { promisify } = require("node:util");
const factorio = require("semantic-release-factorio");

const execFileAsync = promisify(execFile);

const DEFAULT_DELAYS = [15_000, 30_000, 60_000, 120_000];
const NETWORK_CODES = new Set([
  "EAI_AGAIN",
  "ENOTFOUND",
  "ECONNRESET",
  "ECONNREFUSED",
  "ECONNABORTED",
  "ETIMEDOUT",
  "EPIPE",
  "ENETUNREACH",
  "EHOSTUNREACH",
  "ERR_NETWORK",
  "ERR_BAD_RESPONSE",
]);

// The errors inside an AggregateError of semantic-release-factorio (iterable), or the error itself.
function innerErrors(error) {
  if (error && typeof error !== "string" && typeof error[Symbol.iterator] === "function") return [...error];
  if (error && Array.isArray(error.errors)) return error.errors;
  return [error];
}

// The first network error code in the error, or null when the failure is not one a retry can fix.
function networkCode(error) {
  for (const inner of innerErrors(error)) {
    const code = inner && inner.code;
    if (NETWORK_CODES.has(code)) return code;
  }
  return null;
}

async function portalHasVersion(name, version) {
  try {
    const response = await fetch(`https://mods.factorio.com/api/mods/${encodeURIComponent(name)}`, {
      headers: { "Cache-Control": "no-cache" },
    });
    if (!response.ok) return false;
    const mod = await response.json();
    return (mod.releases || []).some((release) => release.version === version);
  } catch {
    return false;
  }
}

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

// Runs `step` and repeats it after a network error. `released` (optional) says whether the work already got through.
async function withRetries(step, { delays, logger, what, released }) {
  for (let attempt = 0; ; attempt++) {
    try {
      return await step();
    } catch (error) {
      const code = networkCode(error);
      if (!code || attempt >= delays.length) throw error;
      if (released && (await released())) {
        logger.log(`${what} failed with ${code}, but the mod portal already has this version`);
        return undefined;
      }
      logger.log(`${what} failed with ${code}, try ${attempt + 2} of ${delays.length + 1} in ${delays[attempt] / 1000} s`);
      await sleep(delays[attempt]);
    }
  }
}

function delaysOf(config) {
  return Array.isArray(config.uploadRetryDelays) ? config.uploadRetryDelays : DEFAULT_DELAYS;
}

async function verifyConditions(config, context) {
  return withRetries(() => factorio.verifyConditions(config, context), {
    delays: delaysOf(config),
    logger: context.logger,
    what: "checking the mod portal token",
  });
}

async function publish(config, context, inner = factorio.publish, hasVersion = portalHasVersion) {
  const { name } = JSON.parse(await readFile(join(context.cwd, "info.json"), "utf8"));
  const version = context.nextRelease.version;
  return withRetries(() => inner(config, context), {
    delays: delaysOf(config),
    logger: context.logger,
    what: "uploading to the mod portal",
    released: () => hasVersion(name, version),
  });
}

async function runChangelogCheck(cwd) {
  try {
    const { stdout, stderr } = await execFileAsync(
      "python3",
      ["-I", join(__dirname, "../lua/check-changelog.py"), "changelog.txt"],
      { cwd },
    );
    return { code: 0, output: [stdout, stderr].filter(Boolean).join("\n").trimEnd() };
  } catch (error) {
    const output = [error.stdout, error.stderr].filter(Boolean).join("\n").trimEnd() || error.message;
    return { code: typeof error.code === "number" ? error.code : 1, output };
  }
}

async function prepare(config, context, inner = factorio.prepare, check = runChangelogCheck) {
  const result = await inner(config, context);
  if (!existsSync(join(context.cwd, "changelog.txt"))) {
    context.logger.log("changelog.txt does not exist, skipping changelog check");
    return result;
  }

  const { code, output } = await check(context.cwd);
  if (code !== 0) {
    throw new Error(`the changelog.txt this release wrote does not pass lua/check-changelog.py: ${output}`);
  }
  return result;
}

module.exports = {
  verifyConditions,
  prepare,
  publish,
  networkCode,
};
