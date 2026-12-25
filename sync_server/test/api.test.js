import test from "node:test";
import assert from "node:assert/strict";
import { randomBytes } from "node:crypto";
import { launch } from "./runtime.js";

const token = randomBytes(32).toString("hex");

test("passwords preserve whitespace and Unicode", async () => {
  const password = " 茶 coffee ";
  const worker = launch(password);
  try {
    for (const input of [password, password.trim()]) {
      const response = await worker.dispatchFetch("http://localhost/v1/info", {
        headers: {Authorization: "Basic " + Buffer.from("serverbox:" + input).toString("base64")},
      });
      assert.equal(response.status, input === password ? 200 : 401);
    }
  } finally {
    await worker.dispose();
  }
});

test("accepts a user-selected credential of any length but rejects empty configuration", async () => {
  for (const size of [0, 1, 12, 31]) {
    const secret = randomBytes(20).toString("hex").slice(0, size);
    const worker = launch(secret);
    try {
      const response = await worker.dispatchFetch("http://localhost/v1/info", {
        headers: {Authorization: "Bearer " + secret},
      });
      assert.equal(response.status, size ? 200 : 503);
      const invalid = await worker.dispatchFetch("http://localhost/v1/info", {
        headers: {Authorization: "Bearer other-credential"},
      });
      assert.equal(invalid.status, size ? 401 : 503);
    } finally {
      await worker.dispose();
    }
  }
});
const mf = launch(token);
const origin = "http://localhost/v1/";
let id;
const headers = () => ({
  Authorization: "Bearer " + token,
  "X-Workspace": id,
  "X-Key-Version": "1",
});
async function call(path, body, method = body ? "POST" : "GET", status = 200) {
  const r = await mf.dispatchFetch(origin + path, {
    headers: headers(),
    method,
    body: typeof body === "string" ? body : JSON.stringify(body),
  });
  const v = await r.json();
  assert.equal(r.status, status, JSON.stringify(v).slice(0, 80));
  return v;
}
function row(key, clock, body = "QUJD", parts = 0) {
  return {
    k: key.repeat(64),
    h: clock.toString(16).padStart(32, "0"),
    body,
    parts,
  };
}
test.after(async () => mf.dispose());
test("authorized bootstrap, CAS, paging, retries, deletion, chunk integrity and generation fencing", async () => {
  assert.equal((await mf.dispatchFetch(origin + "info")).status, 401);
  const info = await call("info");
  id = info.id;
  assert.equal(info.seq, 0);
  assert.equal((await call("key")).envelope, null);
  assert.equal(
    (await call("key", { expected: 0, envelope: "QUJD" }, "PUT")).version,
    1,
  );
  await call("key", { expected: 0, envelope: "REVG" }, "PUT", 409);
  assert.equal((await call("key")).envelope, "QUJD");
  assert.equal((await call("push", [row("a", 1), row("b", 2)])).written, 2);
  const page = await call("pull?since=0&limit=1");
  assert.equal(page.more, true);
  assert.equal(page.rows[0].k, "a".repeat(64));
  assert.equal((await call("push", [row("a", 1), row("b", 1)])).written, 0);
  // A new encrypted value (including a tombstone) wins by stamp.
  await call("push", [row("a", 3, "REVG")]);
  const tail = await call("pull?since=" + page.next);
  assert.deepEqual(
    tail.rows.map((r) => r.body),
    ["QUJD", "REVG"],
  );
  assert.equal((await call("pull?since=" + tail.next)).rows.length, 0);
  await call("push", [row("a", 5), row("a", 6)], "POST", 400);
  const digest = "c".repeat(64);
  const big = row("b", 7, digest, 2);
  await call("chunks/" + digest + "/0", "QUJD", "PUT");
  await call("chunks/" + digest + "/0", "REVG", "PUT", 409);
  await call("push", [row("a", 5), big], "POST", 409);
  assert.equal((await call("info")).seq, tail.next);
  await call("chunks/" + digest + "/1", "REVG", "PUT");
  await call("push", [big]);
  assert.equal((await call("chunks/" + digest + "/1")).data, "REVG");
  assert.equal((await call("pull?since=" + tail.next)).rows[0].parts, 2);
  assert.equal(
    (await call("pull?since=0&through=" + tail.next)).rows.length,
    1,
  );
  await call("pull?since=999999", undefined, "GET", 409);
  await call("key", { expected: 1, envelope: "QUJE" }, "PUT");
  await call("push", [row("a", 9)], "POST", 409);
  id = "different-workspace";
  await call("key", undefined, "GET", 409);
});
