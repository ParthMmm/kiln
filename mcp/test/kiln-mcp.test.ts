import assert from "node:assert/strict";
import { spawn, spawnSync } from "node:child_process";
import type { ChildProcessWithoutNullStreams } from "node:child_process";
import { createHash } from "node:crypto";
import { once } from "node:events";
import { existsSync } from "node:fs";
import { mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { createServer } from "node:net";
import { tmpdir } from "node:os";
import path from "node:path";
import { createInterface } from "node:readline";
import { after, before, describe, it } from "node:test";
import { fileURLToPath } from "node:url";

import { renderDeclarationsMarkdown } from "../src/catalog.ts";
import { SERVER_VERSION } from "../src/config.ts";
import { createRuntime } from "../src/server.ts";

const MODERN = "2026-07-28";
const LEGACY = ["2025-11-25", "2025-06-18", "2025-03-26"] as const;
const REPO = fileURLToPath(new URL("..", import.meta.url));
const FAKE_KILN = fileURLToPath(new URL("./fake-kiln.mjs", import.meta.url));
const FAKE_REVIEW = fileURLToPath(new URL("./fake-review.mjs", import.meta.url));
const FIXTURE = fileURLToPath(new URL("./fixtures/picture.png", import.meta.url));
const MASK = fileURLToPath(new URL("./fixtures/mask.png", import.meta.url));
const SERVER = fileURLToPath(new URL("../bin/kiln-mcp.ts", import.meta.url));
const SPRITE = fileURLToPath(new URL("../../spritekiln/bin/spritekiln", import.meta.url));
const SKILL = "skill://kiln/kiln-codemode";
const SKILL_FILE = fileURLToPath(new URL("../skills/kiln-codemode/SKILL.md", import.meta.url));
const DECLS_FILE = fileURLToPath(new URL("../skills/kiln-codemode/references/declarations.md", import.meta.url));

type Reply = { result?: any; error?: { code: number; message: string; data?: any } };

class StdioClient {
  readonly child: ChildProcessWithoutNullStreams;
  private readonly pending = new Map<number, (reply: Reply) => void>();
  private seq = 0;
  private readonly modern: boolean;

  constructor(env: NodeJS.ProcessEnv, modern = true) {
    this.modern = modern;
    this.child = spawn(process.execPath, [SERVER], { env, stdio: ["pipe", "pipe", "pipe"] });
    this.child.stderr.resume();
    createInterface({ input: this.child.stdout }).on("line", (line) => {
      try {
        const message = JSON.parse(line) as Reply & { id?: number };
        if (message.id !== undefined) this.pending.get(message.id)?.(message);
      } catch {
        // Ignore non-JSON output.
      }
    });
  }

  private send(message: Record<string, unknown>): void {
    this.child.stdin.write(`${JSON.stringify({ jsonrpc: "2.0", ...message })}\n`);
  }

  request(method: string, params: Record<string, unknown> = {}, version = MODERN): Promise<Reply> {
    const id = ++this.seq;
    const meta = {
      "io.modelcontextprotocol/clientCapabilities": {},
      "io.modelcontextprotocol/clientInfo": { name: "test", version: "1" },
      "io.modelcontextprotocol/protocolVersion": version,
    };
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => reject(new Error(`no reply to ${method}`)), 20_000);
      this.pending.set(id, (reply) => {
        clearTimeout(timer);
        resolve(reply);
      });
      this.send({ id, method, params: this.modern ? { ...params, _meta: meta } : params });
    });
  }

  async initialize(protocolVersion: string): Promise<Reply> {
    const reply = await this.request("initialize", {
      capabilities: {},
      clientInfo: { name: "test", version: "1" },
      protocolVersion,
    });
    this.send({ method: "notifications/initialized" });
    return reply;
  }

  async close(): Promise<void> {
    if (this.child.exitCode !== null || this.child.signalCode !== null) return;
    const exit = once(this.child, "exit");
    const stuck = setTimeout(() => this.child.kill("SIGKILL"), 5000);
    this.child.stdin.end();
    const [code] = await exit;
    clearTimeout(stuck);
    assert.equal(code, 0, "the server did not exit when its input ended");
  }
}

describe("kiln-mcp", () => {
  let base: string;
  let env: NodeJS.ProcessEnv;
  let runtime: Awaited<ReturnType<typeof createRuntime>>;
  let kilnLog: string;
  let reviewLog: string;
  let script: string;

  before(async () => {
    base = await mkdtemp(path.join(tmpdir(), "kiln-mcp-test-"));
    kilnLog = path.join(base, "kiln.log");
    reviewLog = path.join(base, "review.log");
    const dirs = ["pieces", "creative", "kiln", "home"];
    for (const dir of dirs) await mkdir(path.join(base, dir), { recursive: true });
    script = path.join(base, "test.dgl");
    await writeFile(script, 'var { prompt = "a tree" }\nfn main() { }\n');
    env = {
      ...process.env,
      FAKE_KILN_DIR: path.join(base, "kiln"),
      FAKE_KILN_FIXTURE: FIXTURE,
      FAKE_KILN_LOG: kilnLog,
      FAKE_REVIEW_LOG: reviewLog,
      KILN_MCP_CREATIVE_DIR: path.join(base, "creative"),
      KILN_MCP_HOME: path.join(base, "home"),
      KILN_MCP_KILN: FAKE_KILN,
      KILN_MCP_KILN_DIR: path.join(base, "kiln"),
      KILN_MCP_PIECES_DIR: path.join(base, "pieces"),
      KILN_MCP_REVIEW: FAKE_REVIEW,
      KILN_MCP_ROOTS: `${base}${path.delimiter}${REPO}`,
      KILN_MCP_SPRITE: SPRITE,
    };
    runtime = await createRuntime({
      creativeDir: path.join(base, "creative"),
      env,
      home: path.join(base, "home"),
      kiln: FAKE_KILN,
      kilnDir: path.join(base, "kiln"),
      piecesDir: path.join(base, "pieces"),
      review: FAKE_REVIEW,
      roots: [base, REPO],
      sprite: SPRITE,
    });
  });

  after(async () => {
    await runtime.dispose();
    await rm(base, { force: true, recursive: true });
  });

  const run = (code: string, timeoutMs?: number) =>
    runtime.runner.execute(code, timeoutMs === undefined ? {} : { timeoutMs });

  const value = async (code: string, timeoutMs?: number): Promise<any> => {
    const envelope = await run(code, timeoutMs);
    assert.equal(envelope.ok, true, JSON.stringify(envelope.error ?? envelope));
    return envelope.value;
  };

  const refused = async (code: string, kind: string): Promise<any> => {
    const envelope = await run(code);
    assert.equal(envelope.ok, false, `expected ${kind}: ${code}`);
    assert.equal(envelope.error?.kind, kind, envelope.error?.message);
    return envelope.error!;
  };

  const logLines = async (file: string): Promise<any[]> => {
    const text = await readFile(file, "utf8").catch(() => "");
    return text
      .split("\n")
      .filter(Boolean)
      .map((line) => JSON.parse(line) as any);
  };

  const toolNames = (reply: Reply): string[] => reply.result.tools.map((tool: { name: string }) => tool.name).sort();

  const everyMethod = async (client: StdioClient, version: string) => {
    const ask = async (method: string, params: Record<string, unknown> = {}) => {
      const reply = await client.request(method, params, version);
      assert.equal(reply.error, undefined, `${version} ${method}: ${reply.error?.message}`);
      return reply.result;
    };
    assert.deepEqual(toolNames({ result: await ask("tools/list") }), ["execute", "feedback"]);
    const executed = await ask("tools/call", { arguments: { code: "return 1 + 1" }, name: "execute" });
    assert.equal(executed.structuredContent.value, 2);
    await ask("resources/list");
    const read = await ask("resources/read", { uri: `${SKILL}/SKILL.md` });
    assert.ok(read.contents[0].text.includes("name: kiln-codemode"));
    const decls = await ask("resources/read", { uri: `${SKILL}/references/declarations.md` });
    assert.equal(decls.contents[0].text, renderDeclarationsMarkdown());
    const skills = await ask("skills/list");
    assert.ok(skills.skills.some((skill: { uri: string }) => skill.uri === `${SKILL}/SKILL.md`));
    await ask("skills/get", { uri: `${SKILL}/SKILL.md` });
    await ask("resources/directory/read", { uri: SKILL });
  };

  it("has a built Blood 0.0.26 spritekiln binary with the expected commands", async () => {
    assert.ok(existsSync(SPRITE), "spritekiln/bin/spritekiln is missing: run sh ../spritekiln/scripts/blood.sh");
    const version = spawnSync(SPRITE, ["--version"], { encoding: "utf8", timeout: 5000 });
    assert.equal(version.status, 0);
    assert.equal(version.stdout.trim(), "spritekiln 0.1.0");
    const help = spawnSync(SPRITE, ["--help"], { encoding: "utf8", timeout: 5000 }).stdout;
    for (const command of ["cutout", "grid", "palette", "seamless", "normal", "atlas", "pbr", "sheet", "thumb"]) {
      assert.ok(help.includes(command), command);
    }
  });

  it("lists exactly execute and feedback, and teaches the API without the skill", async () => {
    const client = new StdioClient(env);
    try {
      const reply = await client.request("tools/list");
      assert.deepEqual(toolNames(reply), ["execute", "feedback"]);
      const { description } = reply.result.tools.find((tool: { name: string }) => tool.name === "execute");
      for (const needed of [
        "kiln.draw",
        "kiln.workflow",
        "sprite.cutout",
        "sprite.pbr",
        "studio.taste",
        "studio.recordVerdict",
        "pixel-prop",
        "review",
      ]) {
        assert.ok(description.includes(needed), needed);
      }
      const discovered = await client.request("server/discover");
      for (const needed of ["kiln.draw", "sprite", "studio", "workflow"]) {
        assert.ok(discovered.result.instructions.includes(needed), needed);
      }
    } finally {
      await client.close();
    }
  });

  it("serves every method on the modern version and refuses an unknown one", async () => {
    const client = new StdioClient(env);
    try {
      const discovered = await client.request("server/discover");
      assert.ok(discovered.result.supportedVersions.includes(MODERN));
      await everyMethod(client, MODERN);
    } finally {
      await client.close();
    }
    const other = new StdioClient(env);
    try {
      const reply = await other.request("tools/list", {}, "2099-01-01");
      assert.equal(reply.error?.code, -32022);
      assert.ok(reply.error?.data.supported.includes(MODERN));
    } finally {
      await other.close();
    }
  });

  for (const version of LEGACY) {
    it(`serves every method on ${version}`, async () => {
      const client = new StdioClient(env, false);
      try {
        const reply = await client.initialize(version);
        assert.equal(reply.result.protocolVersion, version);
        await everyMethod(client, version);
      } finally {
        await client.close();
      }
    });
  }

  it("answers an unknown legacy version with one it supports", async () => {
    const client = new StdioClient(env, false);
    try {
      const reply = await client.initialize("2024-01-01");
      assert.ok((LEGACY as readonly string[]).includes(reply.result.protocolVersion));
    } finally {
      await client.close();
    }
  });

  it("serves the skill bytes from the repo copy", async () => {
    const text = await readFile(SKILL_FILE, "utf8");
    assert.ok(text.includes("name: kiln-codemode"));
    assert.equal(await readFile(DECLS_FILE, "utf8"), renderDeclarationsMarkdown());
    assert.equal(SERVER_VERSION, "0.1.0");
  });

  it("gives a program no way out of the sandbox", async () => {
    for (const name of ["process", "fetch", "setTimeout"]) {
      assert.equal(await value(`return typeof ${name}`), "undefined", name);
    }
    for (const code of [
      'return require("node:fs")',
      'return require("node:child_process")',
      'return require("node:process")',
      'return await import("node:fs")',
      'return eval("1+1")',
      'return new Function("return 1")()',
    ]) {
      assert.equal((await run(code)).ok, false, code);
    }
  });

  it("ends a loop, a backtracking regex and a blocking call, then answers again", async () => {
    await value("return 1");
    const blocked = [
      () => runtime.runner.execute("while (true) {}", { timeoutMs: 300 }),
      () => runtime.runner.execute('return /^(a+)+$/.test("a".repeat(40) + "b")', { timeoutMs: 300 }),
      () => runtime.runner.execute("return await kiln.recipes()", { testSyncBlockMs: 10_000, timeoutMs: 300 }),
    ];
    for (const program of blocked) {
      const from = performance.now();
      const envelope = await program();
      assert.equal(envelope.error?.kind, "TimeoutExceeded");
      assert.ok(performance.now() - from < 3000);
      assert.equal(await value("return 2"), 2);
    }
  });

  it("says when output was cut", async () => {
    const envelope = await run('return "x".repeat(200000)');
    assert.equal(envelope.ok, true);
    assert.equal(envelope.truncated, true);
    assert.ok((envelope.value as { __truncatedPreview?: string }).__truncatedPreview !== undefined);
  });

  it("runs kiln recipes, doctor, status, draw and piece registration", async () => {
    const recipes = await value("return await kiln.recipes()");
    assert.ok(Array.isArray(recipes));
    const moss = await value('return await kiln.recipes("moss")');
    assert.equal(moss.name, "moss");
    const doctor = await value('return await kiln.doctor("moss")');
    assert.equal(doctor.ok, true);
    const status = await value("return await kiln.status()");
    assert.equal(status.state, "warm");

    const done = await value('return await kiln.draw("a brass lantern", { piece: "lantern" })');
    assert.equal(done.event, "done");
    assert.ok(existsSync(done.file));
    assert.equal(done.lineage.piece.name, "lantern");
    const picture = path.join(base, "pieces", "lantern", "picture.png");
    const note = path.join(base, "pieces", "lantern", "picture.json");
    assert.ok(existsSync(picture));
    const noteJson = JSON.parse(await readFile(note, "utf8"));
    assert.equal(noteJson.by, "kiln 0.4.1");
    assert.deepEqual(noteJson.files, ["picture.png"]);
    const sha = createHash("sha256").update(await readFile(picture)).digest("hex");
    assert.equal(noteJson.sha256, sha);
    const lineage = await readFile(path.join(base, "creative", "lineage.jsonl"), "utf8");
    const row = lineage.trim().split("\n").at(-1)!;
    const line = JSON.parse(row);
    assert.equal(line.sha256, sha);
    assert.equal(line.piece, "lantern");
    assert.equal(line.tool, "kiln");
    assert.equal(line.version, "0.4.1");

    const log = await logLines(kilnLog);
    const last = log.at(-1);
    assert.ok(last.args.includes("draw"));
    assert.ok(last.args.includes("--json"));
    assert.ok(last.args.includes("--dir"));
    await refused(
      'return await kiln.draw({ prompt: "x", image: "/etc/passwd" })',
      "PathRefused",
    );
  });

  it("submits, waits, reads results, agains and upscales", async () => {
    const submitted = await value('return await kiln.submit({ prompt: "a fox", recipe: "moss" })');
    assert.equal(submitted.ids.length, 1);
    const waited = await value(`return await kiln.wait(${JSON.stringify(submitted.ids)})`);
    assert.equal(waited.paths.length, 1);
    assert.ok(existsSync(waited.paths[0]));
    const result = await value(`return await kiln.result(${JSON.stringify(submitted.ids[0])})`);
    assert.equal(result.state, "done");
    const running = await value('return await kiln.result("fake-run")');
    assert.equal(running.state, "running");
    await refused('return await kiln.result("../../etc")', "BadInput");

    const drawn = await value('return await kiln.draw({ prompt: "a fox", recipe: "moss", seed: 7 })');
    const again = await value(`return await kiln.again(${JSON.stringify(drawn.id)}, { seed: 8 })`);
    assert.equal(again.event, "done");
    const againDetached = await value(`return await kiln.again(${JSON.stringify(drawn.id)}, { detach: true })`);
    assert.equal(againDetached.ids.length, 1);

    const approved = await value('return await kiln.approved(["moss"])');
    assert.equal(approved.ok, true);
    const accepted = await value('return await kiln.approved([], { accept: "fake-1" })');
    assert.equal(accepted.text, "accepted");

    const upscaled = await value(`return await kiln.upscale(${JSON.stringify(drawn.file)}, { recipe: "moss" })`);
    assert.equal(upscaled.event, "done");
    const upDetached = await value(`return await kiln.upscale([${JSON.stringify(drawn.file)}], { detach: true })`);
    assert.equal(upDetached.ids.length, 1);
    await refused('return await kiln.upscale(["/etc/passwd"])', "PathRefused");
  });

  it("runs scripts, lists inputs, stops jobs, warms and sheets", async () => {
    const listed = await value(`return await kiln.run(${JSON.stringify(script)}, { list: true })`);
    assert.equal(listed[0].name, "prompt");
    const ran = await value(`return await kiln.run(${JSON.stringify(script)}, { set: { seed: 7 } })`);
    assert.equal(ran.event, "done");
    assert.ok(Array.isArray(ran.files));
    const detached = await value(`return await kiln.run(${JSON.stringify(script)}, { set: ["seed=8"], detach: true })`);
    assert.equal(detached.ids.length, 1);
    await refused(`return await kiln.run("/etc/passwd")`, "PathRefused");
    const log = await logLines(kilnLog);
    assert.ok(log.some((entry) => entry.args.includes("--set") && entry.args.includes("seed=7")));

    const stopped = await value('return await kiln.stop(["fake-1"])');
    assert.deepEqual(stopped.stopped, ["fake-1"]);
    const stoppedAll = await value('return await kiln.stop([], { all: true })');
    assert.equal(stoppedAll.stopped, "all");

    const warm = await value('return await kiln.warm({ recipe: "moss", for: "1m" })');
    assert.equal(warm.ok, true);
    const sheet = await value('return await kiln.sheet("a fox", { try: "film=0.2", seed: 7 })');
    assert.ok(sheet.sheet.endsWith("fake.png"));
  });

  it("exercises all nine sprite passes and returns JSON metrics", async () => {
    const out = (name: string) => path.join(base, name);
    const cut = await value(
      `return await sprite.cutout(${JSON.stringify(FIXTURE)}, ${JSON.stringify(out("cut.png"))}, { bg: "auto", trim: true, silhouette: ${JSON.stringify(out("sil.png"))} })`,
    );
    assert.equal(cut.cmd, "cutout");
    assert.ok(cut.ms >= 0 && cut.sha256.length === 64 && existsSync(cut.out));
    assert.ok(existsSync(out("sil.png")));
    assert.ok(cut.width > 0 && cut.height > 0);

    const grid = await value(
      `return await sprite.grid(${JSON.stringify(out("cut.png"))}, ${JSON.stringify(out("grid.png"))}, { size: "16x16", mode: "mode" })`,
    );
    assert.equal(grid.width, 16);
    assert.equal(grid.height, 16);
    const palette = await value(
      `return await sprite.palette(${JSON.stringify(out("grid.png"))}, ${JSON.stringify(out("pal.png"))}, { colors: 8, dither: "bayer4" })`,
    );
    assert.ok(palette.colors >= 1 && palette.colors <= 8);
    assert.equal(palette.palette.length, palette.colors);
    assert.equal(palette.dither, "bayer4");
    const seamless = await value(
      `return await sprite.seamless(${JSON.stringify(FIXTURE)}, ${JSON.stringify(out("seamless.png"))}, { blend: 0.2 })`,
    );
    assert.ok(seamless.seam.x >= 0 && seamless.seam.y >= 0);
    const normal = await value(
      `return await sprite.normal(${JSON.stringify(FIXTURE)}, ${JSON.stringify(out("normal.png"))}, { strength: 2 })`,
    );
    assert.equal(normal.strength, 2);
    const pbr = await value(
      `return await sprite.pbr(${JSON.stringify(out("cut.png"))}, ${JSON.stringify(out("pbr"))}, { strength: 2 })`,
    );
    for (const file of ["basecolor.png", "normal.png", "height.png", "roughness.png", "ao.png"]) {
      assert.ok(existsSync(path.join(base, "pbr", file)), file);
      assert.equal(pbr.hashes[file.replace(".png", "")].length, 64);
    }
    const atlas = await value(
      `return await sprite.atlas(${JSON.stringify(out("atlas.png"))}, ${JSON.stringify(out("atlas.json"))}, [${JSON.stringify(out("grid.png"))}, ${JSON.stringify(out("pal.png"))}], { pad: 2, cols: 2 })`,
    );
    assert.equal(atlas.frames, 2);
    assert.equal(atlas.width, 34);
    const manifest = JSON.parse(await readFile(out("atlas.json"), "utf8"));
    assert.equal(manifest.frames.length, 2);
    assert.deepEqual(manifest.frames[0].frame, { x: 0, y: 0, w: 16, h: 16 });
    assert.deepEqual(manifest.frames[0].pivot, { x: 0.5, y: 0.5 });
    const sheet = await value(
      `return await sprite.sheet(${JSON.stringify(out("sheet.png"))}, [${JSON.stringify(out("grid.png"))}, ${JSON.stringify(out("pal.png"))}], { cols: 2, tile: 32 })`,
    );
    assert.equal(sheet.count, 2);
    assert.equal(sheet.width, 64);
    const thumb = await value(
      `return await sprite.thumb(${JSON.stringify(FIXTURE)}, ${JSON.stringify(out("thumb.png"))}, { max: 32 })`,
    );
    assert.equal(thumb.width, 32);
    assert.equal(thumb.height, 32);
  });

  it("refuses paths outside roots and reports a missing spritekiln binary", async () => {
    await refused(`return await sprite.thumb("/etc/passwd", ${JSON.stringify(path.join(base, "x.png"))})`, "PathRefused");
    await refused(`return await sprite.thumb(${JSON.stringify(FIXTURE)}, "/etc/kiln-x.png")`, "PathRefused");
    await refused(`return await sprite.cutout(${JSON.stringify(`${base}/../escape.png`)}, ${JSON.stringify(path.join(base, "x.png"))})`, "PathRefused");
    const broken = await createRuntime({
      config: undefined as never,
      creativeDir: path.join(base, "creative"),
      env,
      home: path.join(base, "home"),
      kiln: FAKE_KILN,
      kilnDir: path.join(base, "kiln"),
      piecesDir: path.join(base, "pieces"),
      review: FAKE_REVIEW,
      roots: [base, REPO],
      sprite: path.join(base, "missing-spritekiln"),
    } as any);
    try {
      const envelope = await broken.runner.execute(
        `return await sprite.thumb(${JSON.stringify(FIXTURE)}, ${JSON.stringify(path.join(base, "missing.png"))})`,
      );
      assert.equal(envelope.error?.kind, "MissingBinary", JSON.stringify(envelope.error));
    } finally {
      await broken.dispose();
    }
  });

  it("runs all 14 named workflows with real spritekiln passes", async () => {
    const list = await value("return await kiln.workflows()");
    assert.equal(list.length, 14);
    const names = list.map((entry: { name: string }) => entry.name).sort();
    assert.deepEqual(names, [
      "cutout-silhouette",
      "material-texture",
      "pixel-atlas",
      "pixel-board",
      "pixel-board-masked",
      "pixel-cutout",
      "pixel-grid",
      "pixel-normal-map",
      "pixel-palette",
      "pixel-prop",
      "pixel-sprite",
      "pixel-style-match",
      "pixel-texture",
      "z-image-turbo",
    ]);
    const fixture = JSON.stringify(FIXTURE);
    const cases: Record<string, string> = {
      "pixel-prop": `return await kiln.workflow("pixel-prop", { prompt: "a red toadstool", sizes: [16], colors: 8, seed: 1 })`,
      "pixel-sprite": `return await kiln.workflow("pixel-sprite", { prompt: "a fern", art_width: 16, art_height: 16, colors: 8, seed: 2 })`,
      "pixel-style-match": `return await kiln.workflow("pixel-style-match", { content: ${fixture}, style: ${fixture}, pixel_scale: 2, colors: 8, seed: 3 })`,
      "pixel-cutout": `return await kiln.workflow("pixel-cutout", { image: ${fixture}, mode: "white", tolerance: 0.05 })`,
      "pixel-texture": `return await kiln.workflow("pixel-texture", { prompt: "packed dirt", art_width: 16, art_height: 16, colors: 8, seed: 4 })`,
      "pixel-grid": `return await kiln.workflow("pixel-grid", { image: ${fixture}, width: 8, height: 8, method: "dominant" })`,
      "pixel-palette": `return await kiln.workflow("pixel-palette", { image: ${fixture}, palette_image: ${fixture}, colors: 8, dither: "bayer4" })`,
      "pixel-board": `return await kiln.workflow("pixel-board", { render: ${fixture}, swatches: ${fixture}, key: ${fixture}, art_width: 16, art_height: 16, colors: 8, seed: 5 })`,
      "pixel-board-masked": `return await kiln.workflow("pixel-board-masked", { render: ${fixture}, mask: ${JSON.stringify(MASK)}, grid: true, art_width: 16, art_height: 16, seed: 6 })`,
      "pixel-normal-map": `return await kiln.workflow("pixel-normal-map", { image: ${fixture}, strength: 2 })`,
      "pixel-atlas": `return await kiln.workflow("pixel-atlas", { cell_width: 16, cell_height: 16, colors: 8 })`,
      "cutout-silhouette": `return await kiln.workflow("cutout-silhouette", { prompt: "a fir tree", size: 64, seed: 7 })`,
      "material-texture": `return await kiln.workflow("material-texture", { prompt: "cork board", size: 64, normal_map: true, normal_strength: 2, seed: 8 })`,
      "z-image-turbo": `return await kiln.workflow("z-image-turbo", { prompt: "a brass telescope", width: 64, height: 64, steps: 8, seed: 9 })`,
    };
    for (const [name, code] of Object.entries(cases)) {
      const result = await value(code, 60_000);
      assert.equal(result.workflow, name, name);
      assert.ok(existsSync(result.dir), `${name} dir missing`);
      assert.equal(typeof result.file, "string", `${name} file missing`);
      assert.ok(existsSync(result.file), `${name} output missing: ${result.file}`);
    }
    const prop = await value(cases["pixel-prop"]!);
    assert.equal(prop.outputs.length, 1);
    assert.ok(existsSync(prop.outputs[0].file));
    assert.ok(existsSync(prop.raw.file));
    const atlas = await value(cases["pixel-atlas"]!);
    assert.equal(atlas.frames.length, 4);
    const manifest = JSON.parse(await readFile(atlas.manifest, "utf8"));
    assert.equal(manifest.frames.length, 4);
    const material = await value(cases["material-texture"]!);
    assert.ok(material.seam.x >= 0 && material.normal.sha256.length === 64);
    const silhouette = await value(cases["cutout-silhouette"]!);
    assert.ok(existsSync(silhouette.silhouette));
    await refused('return await kiln.workflow("pixel-prop", { prompt: "x", nope: 1 })', "InvalidArguments");
    await refused('return await kiln.workflow("no-such-workflow", {})', "NotFound");
  });

  it("registers pieces and reads the taste report without touching verdicts", async () => {
    const piece = await value(
      `return await studio.piece({ piece: "boulder", path: ${JSON.stringify(FIXTURE)}, tool: "spritekiln", version: "0.1.0" })`,
    );
    assert.ok(existsSync(piece.piece.picture));
    assert.ok(existsSync(piece.piece.note));
    assert.equal(piece.sha256.length, 64);
    const note = JSON.parse(await readFile(piece.piece.note, "utf8"));
    assert.equal(note.by, "spritekiln 0.1.0");
    await refused(`return await studio.piece({ piece: "Bad Name", path: ${JSON.stringify(FIXTURE)} })`, "InvalidArguments");

    const verdicts = path.join(base, "creative", "verdicts.jsonl");
    const now = Date.now();
    const rows = [];
    for (let i = 0; i < 6; i += 1) {
      rows.push({
        v: 1,
        id: `vr_${i}`,
        at: new Date(now - i * 3600_000).toISOString(),
        asset: {
          sha256: `sha${i}`,
          kind: "still",
          tool: "kiln",
          lineage: { recipe: "z-image-turbo" },
        },
        verdict: i % 2 === 0 ? "keep" : "reject",
        why: i % 2 === 0 ? "that one glows" : "too dark",
        reasons: i % 2 === 0 ? ["good light"] : ["bad light"],
        source: "speech",
      });
    }
    rows.push({ v: 1, id: "vr_u", at: new Date(now).toISOString(), verdict: "unjudged", why: "", asset: {} });
    const original = `${rows.map((row) => JSON.stringify(row)).join("\n")}\n`;
    await writeFile(verdicts, original);
    const guess = await value('return await studio.taste({ minTrust: "guess" })');
    assert.equal(guess.cases, 6);
    assert.equal(guess.approves, false);
    assert.equal(guess.sources.creative, 6);
    assert.ok(guess.lines.length > 0);
    assert.equal(guess.lines.every((line: any) => line.trust === "guess" || line.trust === "fact"), true);
    const fact = await value('return await studio.taste({ minTrust: "fact" })');
    assert.equal(fact.approves, false);
    assert.equal(fact.lines.length, 0);
    assert.equal(await readFile(verdicts, "utf8"), original);
    const out = await value('return await studio.taste({ minTrust: "out" })');
    assert.ok(out.lines.length >= guess.lines.length);
  });

  it("records verdicts only from exact speech through review", async () => {
    const ok = await value(
      `return await studio.recordVerdict({ asset: ${JSON.stringify(FIXTURE)}, verdict: "reject", why: "too dark, the lantern is lost", piece: "lantern", reasons: ["lighting"] })`,
    );
    assert.equal(ok.ok, true);
    assert.equal(ok.row.verdict, "reject");
    assert.equal(ok.row.source, "speech");
    assert.equal(ok.row.why, "too dark, the lantern is lost");
    const log = await logLines(reviewLog);
    const last = log.at(-1);
    assert.ok(last.args.includes("record"));
    assert.ok(last.args.includes("--source"));
    assert.equal(last.args[last.args.indexOf("--source") + 1], "speech");
    assert.equal(last.args[last.args.indexOf("--why") + 1], "too dark, the lantern is lost");
    assert.equal(last.args[last.args.indexOf("--verdict") + 1], "reject");
    assert.equal(last.creativeDir, path.join(base, "creative"));
    assert.equal(last.pieces, path.join(base, "pieces"));

    await refused(`return await studio.recordVerdict({ asset: ${JSON.stringify(FIXTURE)}, verdict: "keep", why: "   " })`, "BadInput");
    const judge = await run(
      `return await studio.recordVerdict({ asset: ${JSON.stringify(FIXTURE)}, verdict: "keep", why: "I like it", source: "judge" })`,
    );
    assert.equal(judge.ok, false);
    assert.equal(judge.error?.kind, "InvalidArguments");
    await refused(
      `return await studio.recordVerdict({ asset: ${JSON.stringify(FIXTURE)}, verdict: "keep", why: "good", quoted: "good enough" })`,
      "BadInput",
    );
    await refused('return await studio.recordVerdict({ asset: "/etc/passwd", verdict: "keep", why: "nice" })', "PathRefused");

    const missingReview = await createRuntime({
      creativeDir: path.join(base, "creative"),
      env,
      home: path.join(base, "home"),
      kiln: FAKE_KILN,
      kilnDir: path.join(base, "kiln"),
      piecesDir: path.join(base, "pieces"),
      review: path.join(base, "missing-review"),
      roots: [base, REPO],
      sprite: SPRITE,
    });
    try {
      const envelope = await missingReview.runner.execute(
        `return await studio.recordVerdict({ asset: ${JSON.stringify(FIXTURE)}, verdict: "reject", why: "not this one" })`,
      );
      assert.equal(envelope.error?.kind, "MissingBinary", JSON.stringify(envelope.error));
    } finally {
      await missingReview.dispose();
    }
  });

  it("serves Streamable HTTP on --http with both protocol eras", async () => {
    const port = await new Promise<number>((resolve, reject) => {
      const probe = createServer();
      probe.on("error", reject);
      probe.listen(0, "127.0.0.1", () => {
        const address = probe.address();
        const found = typeof address === "object" && address !== null ? address.port : 0;
        probe.close(() => resolve(found));
      });
    });
    const child = spawn(process.execPath, [SERVER, "--http", String(port)], {
      env,
      stdio: ["ignore", "pipe", "pipe"],
    });
    child.stderr.resume();
    try {
      let health: Response | undefined;
      for (let i = 0; i < 100; i += 1) {
        try {
          health = await fetch(`http://127.0.0.1:${port}/health`);
          if (health.ok) break;
        } catch {
          // Not listening yet.
        }
        await new Promise((resolve) => setTimeout(resolve, 100));
      }
      assert.equal(health?.status, 200);
      const modern = await fetch(`http://127.0.0.1:${port}/mcp`, {
        method: "POST",
        headers: {
          "content-type": "application/json",
          accept: "application/json, text/event-stream",
          "mcp-method": "tools/list",
          "mcp-protocol-version": MODERN,
        },
        body: JSON.stringify({
          jsonrpc: "2.0",
          id: 1,
          method: "tools/list",
          params: {
            _meta: {
              "io.modelcontextprotocol/clientCapabilities": {},
              "io.modelcontextprotocol/clientInfo": { name: "test", version: "1" },
              "io.modelcontextprotocol/protocolVersion": MODERN,
            },
          },
        }),
      });
      assert.equal(modern.status, 200);
      const modernText = await modern.text();
      const modernJson = JSON.parse(modernText.replace(/^data: /gmu, "").trim().split("\n").at(-1)!);
      assert.deepEqual(
        modernJson.result.tools.map((tool: { name: string }) => tool.name).sort(),
        ["execute", "feedback"],
      );

      const legacy = await fetch(`http://127.0.0.1:${port}/mcp`, {
        method: "POST",
        headers: { "content-type": "application/json", accept: "application/json, text/event-stream" },
        body: JSON.stringify({
          jsonrpc: "2.0",
          id: 2,
          method: "initialize",
          params: {
            protocolVersion: "2025-11-25",
            capabilities: {},
            clientInfo: { name: "test", version: "1" },
          },
        }),
      });
      assert.equal(legacy.status, 200);
      const legacyText = await legacy.text();
      const legacyJson = JSON.parse(legacyText.replace(/^data: /gmu, "").trim().split("\n").at(-1)!);
      assert.equal(legacyJson.result.protocolVersion, "2025-11-25");
    } finally {
      child.kill("SIGTERM");
      await once(child, "exit").catch(() => {});
    }
  });

  it("keeps the workflow registry and DGL templates in sync and valid", async () => {
    const registry = JSON.parse(await readFile(path.join(REPO, "workflows", "recipes.json"), "utf8"));
    const list = await value("return await kiln.workflows()");
    assert.deepEqual(
      registry.workflows.map((entry: { name: string }) => entry.name).sort(),
      list.map((entry: { name: string }) => entry.name).sort(),
    );
    assert.equal(registry.workflows.length, 14);
    for (const file of registry.dgl as string[]) {
      const full = path.join(REPO, file);
      const dgl = await readFile(full, "utf8");
      assert.ok(dgl.includes("var {") && dgl.includes("fn main()"), file);
    }
    for (const needed of [
      "workflows/dgl/img2img.dgl",
      "workflows/dgl/inpaint.dgl",
      "workflows/dgl/edit.dgl",
      "workflows/dgl/multi-take.dgl",
      "workflows/dgl/material-pass.dgl",
    ]) {
      assert.ok((registry.dgl as string[]).includes(needed), needed);
    }
    const hasKiln = spawnSync("kiln", ["--version"], { encoding: "utf8" }).status === 0;
    if (hasKiln) {
      for (const file of registry.dgl as string[]) {
        const listed = spawnSync("kiln", ["run", path.join(REPO, file), "--list", "--json"], {
          encoding: "utf8",
          env: { ...process.env, KILN_DIR: path.join(base, "dgl-kiln") },
          timeout: 10_000,
        });
        assert.equal(listed.status, 0, `${file}: ${listed.stderr}`);
        const inputs = JSON.parse(listed.stdout);
        assert.ok(Array.isArray(inputs) && inputs.length > 0 && inputs[0].name, file);
      }
    }
  });

  it("answers the feedback tool and spools when agent-feedback is absent", async () => {
    const spoolHome = path.join(base, "feedback-home");
    const client = new StdioClient({ ...env, HOME: spoolHome, PATH: "" });
    try {
      const reply = await client.request("tools/call", {
        name: "feedback",
        arguments: { input: "return 1", kind: "friction", text: "a test report about kiln-mcp" },
      });
      assert.equal(reply.error, undefined);
      const text = reply.result.content[0].text as string;
      assert.ok(text.startsWith("Feedback spooled"), text);
    } finally {
      await client.close();
    }
    const spool = await readFile(path.join(spoolHome, ".local", "state", "agent-feedback", "spool.jsonl"), "utf8");
    const line = JSON.parse(spool.trim().split("\n").at(-1)!);
    assert.equal(line.tool, "kiln");
    assert.equal(line.kind, "friction");
    assert.equal(line.via, "mcp");
  });
});
