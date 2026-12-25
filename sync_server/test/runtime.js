import { readFileSync } from "node:fs";
import { stripTypeScriptTypes } from "node:module";
import { Miniflare, convertV4MiniflareOptions } from "miniflare";

export function launch(token) {
  return new Miniflare(
    convertV4MiniflareOptions({
      modules: true,
      script: stripTypeScriptTypes(
        readFileSync(new URL("../src/index.ts", import.meta.url), "utf8"),
        { mode: "transform" },
      ),
      compatibilityDate: "2026-10-01",
      d1Databases: { DB: "records-test" },
      bindings: { SYNC_TOKEN: token },
      host: "127.0.0.1",
      port: 0,
    }),
  );
}
