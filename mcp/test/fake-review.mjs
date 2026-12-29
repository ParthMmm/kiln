#!/usr/bin/env node
import { appendFileSync, existsSync, readFileSync } from "node:fs";
import { createHash } from "node:crypto";

const args = process.argv.slice(2);
const logFile = process.env.FAKE_REVIEW_LOG;
if (logFile) {
  appendFileSync(
    logFile,
    `${JSON.stringify({ args, creativeDir: process.env.CREATIVE_DATA ?? "", pieces: process.env.MOTE_PAINT_PIECES ?? "" })}\n`,
  );
}
const valueOf = (flag) => {
  const at = args.indexOf(flag);
  return at >= 0 ? args[at + 1] : undefined;
};
if (process.env.FAKE_REVIEW_FAIL === "1") {
  process.stderr.write("refused: fake failure\n");
  process.exit(1);
}
if (args[0] !== "record") {
  process.stderr.write("fake-review: only record is supported\n");
  process.exit(2);
}
const asset = args[1];
const verdict = valueOf("--verdict");
const why = valueOf("--why");
const source = valueOf("--source");
if (source !== "speech" || why === undefined || why.trim() === "") {
  process.stderr.write("refused: source speech requires why (the person's exact words)\n");
  process.exit(2);
}
if (asset === undefined || !existsSync(asset)) {
  process.stderr.write(`cannot read asset ${asset}\n`);
  process.exit(1);
}
const sha256 = createHash("sha256").update(readFileSync(asset)).digest("hex");
const row = {
  v: 1,
  id: "vr_fake_1",
  at: new Date().toISOString(),
  asset: { sha256, path: asset, piece: valueOf("--piece") ?? null },
  verdict,
  why,
  source,
  reasons: valueOf("--reasons")?.split(",") ?? [],
};
process.stdout.write(`${JSON.stringify({ v: 1, tool: "review record", ok: true, row })}\n`);
