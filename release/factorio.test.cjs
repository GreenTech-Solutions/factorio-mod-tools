// node --test release/factorio.test.cjs
const test = require("node:test");
const assert = require("node:assert");
const { mkdtemp, writeFile } = require("node:fs/promises");
const { tmpdir } = require("node:os");
const { join } = require("node:path");
const AggregateError = require(require.resolve("aggregate-error", { paths: [require.resolve("semantic-release-factorio")] }));
const { prepare, publish, networkCode } = require("./factorio.cjs");

const networkError = (code) => new AggregateError([Object.assign(new Error(`getaddrinfo ${code}`), { code })]);

async function context() {
  const cwd = await mkdtemp(join(tmpdir(), "factorio-"));
  await writeFile(join(cwd, "info.json"), JSON.stringify({ name: "some-mod", version: "1.0.1" }));
  const lines = [];
  return { cwd, nextRelease: { version: "1.0.1" }, logger: { log: (line) => lines.push(line) }, lines };
}

test("network codes are found inside the AggregateError, API errors are not retried", () => {
  assert.strictEqual(networkCode(networkError("EAI_AGAIN")), "EAI_AGAIN");
  assert.strictEqual(networkCode(Object.assign(new Error("x"), { code: "ECONNRESET" })), "ECONNRESET");
  assert.strictEqual(networkCode(new AggregateError([Object.assign(new Error("exists"), { code: "InvalidModRelease" })])), null);
});

test("a network error is retried until the upload goes through", async () => {
  const ctx = await context();
  let calls = 0;
  const inner = async () => {
    calls += 1;
    if (calls < 3) throw networkError("EAI_AGAIN");
    return "uploaded";
  };
  assert.strictEqual(await publish({ uploadRetryDelays: [0, 0, 0] }, ctx, inner, async () => false), "uploaded");
  assert.strictEqual(calls, 3);
  assert(ctx.lines.some((line) => /EAI_AGAIN, try 2 of 4/.test(line)));
});

test("the last network error fails the release after all tries", async () => {
  const ctx = await context();
  let calls = 0;
  const inner = async () => {
    calls += 1;
    throw networkError("ETIMEDOUT");
  };
  await assert.rejects(publish({ uploadRetryDelays: [0, 0] }, ctx, inner, async () => false), (error) => networkCode(error) === "ETIMEDOUT");
  assert.strictEqual(calls, 3);
});

test("an API error fails at once", async () => {
  const ctx = await context();
  let calls = 0;
  const inner = async () => {
    calls += 1;
    throw new AggregateError([Object.assign(new Error("bad token"), { code: "InvalidApiKey" })]);
  };
  await assert.rejects(publish({ uploadRetryDelays: [0, 0] }, ctx, inner, async () => false));
  assert.strictEqual(calls, 1);
});

test("a version that already reached the portal is not uploaded again", async () => {
  const ctx = await context();
  let calls = 0;
  const asked = [];
  const inner = async () => {
    calls += 1;
    throw networkError("ECONNRESET");
  };
  const hasVersion = async (name, version) => {
    asked.push(`${name} ${version}`);
    return true;
  };
  assert.strictEqual(await publish({ uploadRetryDelays: [0, 0] }, ctx, inner, hasVersion), undefined);
  assert.strictEqual(calls, 1);
  assert.deepStrictEqual(asked, ["some-mod 1.0.1"]);
});

test("prepare checks the changelog after the inner prepare and reports its output", async () => {
  const ctx = await context();
  await writeFile(join(ctx.cwd, "changelog.txt"), "not a valid changelog\n");
  let prepared = 0;
  const inner = async () => {
    prepared += 1;
    return "prepared";
  };
  const check = async () => ({ code: 1, output: "changelog.txt:1: error: invalid" });

  await assert.rejects(
    prepare({}, ctx, inner, check),
    /the changelog\.txt this release wrote does not pass lua\/check-changelog\.py: changelog\.txt:1: error: invalid/,
  );
  assert.strictEqual(prepared, 1);
});

test("prepare succeeds when the changelog check passes", async () => {
  const ctx = await context();
  await writeFile(join(ctx.cwd, "changelog.txt"), "valid changelog\n");
  const inner = async () => "prepared";
  const check = async () => ({ code: 0, output: "changelog: 0 error(s), 0 style problem(s) in changelog.txt" });

  assert.strictEqual(await prepare({}, ctx, inner, check), "prepared");
});

test("prepare skips the changelog check when the file is absent", async () => {
  const ctx = await context();
  let checked = false;
  const inner = async () => "prepared";
  const check = async () => {
    checked = true;
    return { code: 0, output: "" };
  };

  assert.strictEqual(await prepare({}, ctx, inner, check), "prepared");
  assert.strictEqual(checked, false);
  assert(ctx.lines.some((line) => /changelog\.txt does not exist/.test(line)));
});
