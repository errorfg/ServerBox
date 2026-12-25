// Local workerd + ephemeral D1. Pass the random token to the test child only.
import { randomBytes } from "node:crypto";
import { launch } from "./runtime.js";

const token = randomBytes(32).toString("hex");
const mf = launch(token);
const url = await mf.ready;
console.log(JSON.stringify({ url: url.origin, token }));
process.stdin.resume();
process.stdin.once("end", async () => {
  await mf.dispose();
});
