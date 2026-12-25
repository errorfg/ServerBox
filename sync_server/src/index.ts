// One D1 database per private workspace. Only the encrypted key envelope,
// opaque record names, ordering stamps and encrypted payloads cross this API.
interface Env {
  DB: D1Database;
  SYNC_TOKEN?: string;
}
const protocol = 1;
const inlineLimit = 24576;
const chunkSize = 512 * 1024;
const maxChunks = 128;
const keyPattern = /^[0-9a-f]{64}$/;
const stampPattern = /^[0-9a-f]{32}$/;
const dataPattern = /^[a-zA-Z0-9+/]+={0,2}$/;
const schema = [
  "CREATE TABLE IF NOT EXISTS workspace (singleton INTEGER PRIMARY KEY CHECK(singleton=1), id TEXT NOT NULL, version INTEGER NOT NULL DEFAULT 0, envelope TEXT)",
  "INSERT OR IGNORE INTO workspace(singleton,id) VALUES(1,lower(hex(randomblob(16))))",
  "CREATE TABLE IF NOT EXISTS entries (seq INTEGER PRIMARY KEY AUTOINCREMENT, k TEXT NOT NULL UNIQUE, h TEXT NOT NULL, body TEXT NOT NULL, parts INTEGER NOT NULL)",
  "CREATE TABLE IF NOT EXISTS chunks (blob TEXT NOT NULL, part INTEGER NOT NULL, data TEXT NOT NULL, created INTEGER NOT NULL DEFAULT (unixepoch()), PRIMARY KEY(blob,part)) WITHOUT ROWID",
  "CREATE INDEX IF NOT EXISTS chunk_age ON chunks(created)",
  "CREATE INDEX IF NOT EXISTS used_blob ON entries(body) WHERE parts>0",
  "CREATE TRIGGER IF NOT EXISTS complete_record BEFORE INSERT ON entries WHEN NEW.parts>0 AND (SELECT count(*) FROM chunks WHERE blob=NEW.body AND part<NEW.parts)<>NEW.parts BEGIN SELECT RAISE(ABORT,'missing chunk'); END",
];

// Replace only an older winner. A replacement gets a fresh, increasing seq.
// Equal stamps (including retries following a lost HTTP response) are no-ops.
const upsert = `
INSERT OR REPLACE INTO entries(k,h,body,parts)
SELECT r.value ->> '$.k',r.value ->> '$.h',r.value ->> '$.body',r.value ->> '$.parts'
FROM json_each(?1) AS r
WHERE EXISTS (SELECT 1 FROM workspace WHERE id=?2 AND version=?3 AND envelope IS NOT NULL)
  AND NOT EXISTS (SELECT 1 FROM entries e WHERE e.k=(r.value ->> '$.k') AND e.h >= (r.value ->> '$.h'))`;

const infoSQL =
  "SELECT id,version,IFNULL((SELECT max(seq) FROM entries),0) AS seq FROM workspace WHERE singleton=1";
type Info = { id: string; version: number; seq: number };
class HttpError extends Error {
  constructor(
    readonly status: number,
    message: string,
  ) {
    super(message);
  }
}
function expect(
  condition: unknown,
  message = "bad request",
): asserts condition {
  if (!condition) throw new HttpError(400, message);
}
function json(data: unknown, status = 200) {
  return Response.json(data, {
    status,
    headers: {
      "Cache-Control": "no-store",
      "X-Content-Type-Options": "nosniff",
    },
  });
}
function authorized(request: Request, token: string): boolean {
  const encoder = new TextEncoder();
  const header = request.headers.get("Authorization") ?? "";
  const expected = header.startsWith("Basic ")
    ? encoder.encode("Basic " + btoa(String.fromCharCode(...encoder.encode("serverbox:" + token))))
    : encoder.encode("Bearer " + token);
  const actual = encoder.encode(header);
  return (
    actual.length === expected.length &&
    crypto.subtle.timingSafeEqual(actual, expected)
  );
}
async function textBody(req: Request, max: number) {
  if (Number(req.headers.get("Content-Length")) > max)
    throw new HttpError(413, "too large");
  const stream = req.body?.getReader();
  expect(stream);
  let size = 0;
  const decoder = new TextDecoder();
  const text: string[] = [];
  while (true) {
    const { value, done } = await stream.read();
    if (done) break;
    size += value.byteLength;
    if (size > max) {
      await stream.cancel();
      throw new HttpError(413, "too large");
    }
    text.push(decoder.decode(value, { stream: true }));
  }
  return text.join("") + decoder.decode();
}
async function parse(req: Request, max: number) {
  const text = await textBody(req, max);
  try {
    return JSON.parse(text);
  } catch {
    throw new HttpError(400, "invalid json");
  }
}
type Row = { k: string; h: string; body: string; parts: number };
function validateRows(input: unknown): asserts input is Row[] {
  expect(Array.isArray(input) && input.length > 0 && input.length <= 100);
  const ids = new Set<string>();
  for (const row of input) {
    expect(
      row &&
        typeof row.k === "string" &&
        keyPattern.test(row.k) &&
        !ids.has(row.k),
    );
    ids.add(row.k);
    expect(typeof row.h === "string" && stampPattern.test(row.h));
    expect(
      Number.isInteger(row.parts) && row.parts >= 0 && row.parts <= maxChunks,
    );
    expect(
      typeof row.body === "string" &&
        (row.parts > 0
          ? keyPattern.test(row.body)
          : row.body.length <= inlineLimit &&
            row.body.length % 4 === 0 &&
            dataPattern.test(row.body)),
    );
  }
}
function number(value: string | null, max: number) {
  expect(value !== null && /^(0|[1-9][0-9]*)$/.test(value));
  const n = Number(value);
  expect(Number.isSafeInteger(n) && n <= max);
  return n;
}
async function handle(request: Request, env: Env) {
  if (!env.SYNC_TOKEN)
    return json({ error: "server not configured" }, 503);
  if (!authorized(request, env.SYNC_TOKEN))
    return json({ error: "unauthorized" }, 401);
  const { pathname, searchParams: q } = new URL(request.url);
  const db = env.DB;
  const method = request.method;
  if (method === "GET" && pathname === "/v1/info") {
    let info: Info | null;
    try {
      info = await db.prepare(infoSQL).first<Info>();
    } catch (e) {
      if (!String(e).includes("no such table")) throw e;
      await db.batch(schema.map((s) => db.prepare(s)));
      info = await db.prepare(infoSQL).first<Info>();
    }
    if (!info) throw new HttpError(503, "database unavailable");
    return json({ protocol, ...info });
  }
  const wid = request.headers.get("X-Workspace");
  const current = await db.prepare(infoSQL).first<Info>();
  if (!current || current.id !== wid)
    throw new HttpError(409, "database changed");
  if (pathname === "/v1/key") {
    if (method === "GET") {
      const row = await db
        .prepare("SELECT version,envelope FROM workspace WHERE id=?")
        .bind(wid)
        .first();
      if (!row) throw new HttpError(409, "database changed");
      if (!row.envelope && current.seq !== 0)
        throw new HttpError(409, "missing key");
      return json(row);
    }
    if (method === "PUT") {
      const { expected, envelope } = (await parse(request, 150000)) ?? {};
      expect(
        Number.isSafeInteger(expected) &&
          expected >= 0 &&
          typeof envelope === "string" &&
          dataPattern.test(envelope),
      );
      const row = await db
        .prepare(
          `UPDATE workspace SET envelope=?1,version=version+1
       WHERE id=?2 AND version=?3 AND (version>0 OR NOT EXISTS(SELECT 1 FROM entries)) RETURNING version`,
        )
        .bind(envelope, wid, expected)
        .first();
      return row ? json(row) : json({ error: "key was updated" }, 409);
    }
  }
  const version = number(
    request.headers.get("X-Key-Version"),
    Number.MAX_SAFE_INTEGER,
  );
  if (!version || version !== current.version)
    throw new HttpError(409, "key changed");
  if (method === "POST" && pathname === "/v1/push") {
    const rows: unknown = await parse(request, 1024 * 1024);
    validateRows(rows);
    let results;
    try {
      results = await db.batch([
        db.prepare(upsert).bind(JSON.stringify(rows), wid, version),
        db.prepare(infoSQL),
        db.prepare(`DELETE FROM chunks WHERE (blob,part) IN (
          SELECT blob,part FROM chunks c WHERE created < unixepoch()-86400
          AND NOT EXISTS(SELECT 1 FROM entries WHERE parts>0 AND body=c.blob)
          LIMIT 32)`),
      ]);
    } catch (e) {
      if (String(e).includes("missing chunk"))
        throw new HttpError(409, "incomplete upload");
      throw e;
    }
    const after = results[1].results[0] as Info;
    if (after.version !== version || after.id !== wid)
      throw new HttpError(409, "workspace changed");
    return json({ written: results[0].meta.changes, seq: after.seq });
  }
  if (method === "GET" && pathname === "/v1/pull") {
    const since = number(q.get("since"), Number.MAX_SAFE_INTEGER);
    const limit = number(q.get("limit") ?? "32", 48);
    expect(limit > 0);
    const end = number(
      q.get("through") ?? String(current.seq),
      Number.MAX_SAFE_INTEGER,
    );
    if (end > current.seq || since > end)
      throw new HttpError(409, "invalid database cursor");
    const page = await db
      .prepare(
        "SELECT seq,k,h,body,parts FROM entries WHERE seq>? AND seq<=? ORDER BY seq LIMIT ?",
      )
      .bind(since, end, limit)
      .all<Row & { seq: number }>();
    const rows = page.results;
    const more = rows.length === limit && rows[rows.length - 1].seq < end;
    return json({ rows, next: more ? rows[rows.length - 1].seq : end, more });
  }
  const chunk = /^\/v1\/chunks\/([0-9a-f]{64})\/(\d+)$/.exec(pathname);
  if (chunk) {
    const blob = chunk[1],
      part = number(chunk[2], maxChunks - 1);
    if (method === "PUT") {
      const body = await textBody(request, chunkSize);
      expect(body.length % 4 === 0 && dataPattern.test(body));
      const result = await db
        .prepare(
          `INSERT INTO chunks(blob,part,data) VALUES(?,?,?)
         ON CONFLICT(blob,part) DO UPDATE SET created=unixepoch() WHERE data=excluded.data`,
        )
        .bind(blob, part, body)
        .run();
      if (!result.meta.changes) throw new HttpError(409, "immutable chunk");
      return json({ ok: true });
    }
    if (method === "GET") {
      const data = await db
        .prepare("SELECT data FROM chunks WHERE blob=? AND part=?")
        .bind(blob, part)
        .first<string>("data");
      return data == null
        ? json({ error: "chunk unavailable" }, 404)
        : json({ data });
    }
  }
  return json({ error: "not found" }, 404);
}
export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    try {
      return await handle(request, env);
    } catch (e) {
      return e instanceof HttpError
        ? json({ error: e.message }, e.status)
        : json({ error: "database operation failed" }, 500);
    }
  },
};
