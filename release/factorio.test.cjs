// node --test release/factorio.test.cjs
const test = require("node:test");
const assert = require("node:assert");
const { mkdtemp, writeFile } = require("node:fs/promises");
const { tmpdir } = require("node:os");
const { join } = require("node:path");
const AggregateError = require(require.resolve("aggregate-error", { paths: [require.resolve("semantic-release-factorio")] }));
const { publish, networkCode } = require("./factorio.cjs");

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
