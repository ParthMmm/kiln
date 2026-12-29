import { spawn } from "node:child_process";
import { existsSync, readFileSync } from "node:fs";
import path from "node:path";

import type { Config } from "./config.ts";
import { SERVER_VERSION } from "./config.ts";
import { ToolError } from "./errors.ts";
import { confineOptional, confinePath } from "./paths.ts";
import { registerOutput } from "./studio.ts";

const DEFAULT_PATIENCE_MS = 30 * 60 * 1000;
const KILN_ID = /^[A-Za-z0-9_-]{1,64}$/u;

export interface Ran {
  readonly code: number;
  readonly out: string;
  readonly err: string;
  readonly timedOut: boolean;
  readonly ms: number;
}

const clean = (text: string): string => text.replaceAll(/^kiln: /gmu, "").trim();

const runKiln = (
  config: Config,
  argv: readonly string[],
  options: { readonly stdin?: string; readonly timeoutMs?: number } = {},
): Promise<Ran> =>
  new Promise((resolve) => {
    const started = Date.now();
    const limit = options.timeoutMs ?? DEFAULT_PATIENCE_MS;
    let child;
    try {
      child = spawn(config.kiln, [...argv, "--dir", config.kilnDir], {
        env: config.env,
        stdio: ["pipe", "pipe", "pipe"],
      });
    } catch (error) {
      resolve({
        code: 127,
        out: "",
        err: error instanceof Error ? error.message : String(error),
        timedOut: false,
        ms: Date.now() - started,
      });
      return;
    }
    const outChunks: Buffer[] = [];
    const errChunks: Buffer[] = [];
    let timedOut = false;
    let settled = false;
    const timer = setTimeout(() => {
      timedOut = true;
      child.kill("SIGKILL");
    }, Math.max(100, limit));
    const finish = (code: number | null) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      resolve({
        code: code ?? 1,
        out: Buffer.concat(outChunks).toString("utf8"),
        err: Buffer.concat(errChunks).toString("utf8"),
        timedOut,
        ms: Date.now() - started,
      });
    };
    child.stdout?.on("data", (chunk: Buffer) => outChunks.push(chunk));
    child.stderr?.on("data", (chunk: Buffer) => errChunks.push(chunk));
    child.on("error", (error) => {
      errChunks.push(Buffer.from(error.message));
      finish(127);
    });
    child.on("close", (code) => finish(code));
    if (options.stdin !== undefined) {
      child.stdin?.end(options.stdin);
    } else {
      child.stdin?.end();
    }
  });

interface EventLine {
  readonly event: string;
  readonly kind?: string;
  readonly message?: string;
  readonly file?: string;
  readonly files?: readonly string[];
  readonly id?: string;
  readonly recipe?: string;
  readonly facts?: unknown;
  readonly [key: string]: unknown;
}

const eventsIn = (text: string): EventLine[] => {
  const out: EventLine[] = [];
  for (const raw of text.split("\n")) {
    const line = raw.trim();
    if (line === "") continue;
    try {
      const parsed = JSON.parse(line) as EventLine;
      if (typeof parsed.event === "string") out.push(parsed);
    } catch {
      // Not a JSON event line.
    }
  }
  return out;
};

const kindOf = (kind: string): string => {
  if (kind === "Input") return "BadInput";
  if (kind === "Model") return "NotFound";
  if (kind === "Memory") return "GpuBusy";
  if (kind === "Stopped") return "Conflict";
  if (kind === "Engine") return "JobFailed";
  return "JobFailed";
};

const failureOf = (ran: Ran, events: readonly EventLine[] = []): ToolError | undefined => {
  if (ran.timedOut) return new ToolError("TimeoutExceeded", "kiln did not finish in time.");
  const failed = [...events].reverse().find((one) => one.event === "failed");
  if (failed !== undefined) {
    const kind = failed.kind ?? "Engine";
    const message = failed.message ?? clean(ran.err) ?? "kiln failed";
    return new ToolError(ran.code === 2 ? "BadInput" : kindOf(kind), `${kind}: ${message}`);
  }
  if (ran.code === 0) return undefined;
  const detail = clean(ran.err) || clean(ran.out) || `kiln exited with code ${ran.code}`;
  return new ToolError(ran.code === 2 ? "BadInput" : "JobFailed", detail);
};

const ensure = (ran: Ran, events: readonly EventLine[] = []): void => {
  const failure = failureOf(ran, events);
  if (failure !== undefined) throw failure;
};

const parseJsonOut = (ran: Ran, what: string): unknown => {
  ensure(ran);
  try {
    return JSON.parse(ran.out) as unknown;
  } catch {
    throw new ToolError("JobFailed", `${what} did not answer JSON.`);
  }
};

const doneEvent = (ran: Ran): EventLine => {
  const events = eventsIn(ran.out);
  ensure(ran, events);
  const last = events.at(-1);
  if (last === undefined) {
    throw new ToolError("JobFailed", clean(ran.err) || "kiln produced no event.");
  }
  if (last.event === "failed") {
    const failure = failureOf(ran, events);
    throw failure ?? new ToolError("JobFailed", "kiln failed.");
  }
  return last;
};

const scalar = (value: unknown): string => {
  if (typeof value === "string") return value;
  if (typeof value === "number" || typeof value === "boolean") return String(value);
  return JSON.stringify(value);
};

const flag = (name: string, value: unknown): string[] => {
  if (typeof value === "boolean") return value ? [name] : [];
  if (Array.isArray(value)) return value.flatMap((one) => [name, scalar(one)]);
  return [name, scalar(value)];
};

const variationFlags = new Map<string, string>([
  ["negative", "--negative"],
  ["recipe", "--recipe"],
  ["base", "--base"],
  ["textEncoder", "--text-encoder"],
  ["vae", "--vae"],
  ["width", "--width"],
  ["height", "--height"],
  ["steps", "--steps"],
  ["cfg", "--cfg"],
  ["steadyCfg", "--steady-cfg"],
  ["cache", "--cache"],
  ["image", "--image"],
  ["strength", "--strength"],
  ["mask", "--mask"],
  ["edit", "--edit"],
  ["sampler", "--sampler"],
  ["scheduler", "--scheduler"],
  ["seed", "--seed"],
  ["lora", "--lora"],
  ["loras", "--lora"],
  ["upscale", "--upscale"],
  ["noUpscale", "--no-upscale"],
  ["takes", "--takes"],
  ["priority", "--priority"],
  ["warm", "--warm"],
  ["embed", "--embed"],
  ["private", "--private"],
  ["why", "--why"],
  ["preview", "--preview"],
  ["refine", "--refine"],
  ["refineScale", "--refine-scale"],
  ["refineStrength", "--refine-strength"],
  ["refineSteps", "--refine-steps"],
  ["refineCfg", "--refine-cfg"],
  ["refineFace", "--refine-face"],
  ["faceModel", "--face-model"],
  ["faceStrength", "--face-strength"],
  ["faceSteps", "--face-steps"],
]);

const flagsOf = (
  config: Config,
  options: Readonly<Record<string, unknown>> | undefined,
  pathKeys: readonly string[] = [],
): string[] =>
  options === undefined
    ? []
    : Object.entries(options).flatMap(([key, value]) => {
        if (key === "piece" || key === "detach") return [];
        if (pathKeys.includes(key) && typeof value === "string" && value !== "") {
          return [variationFlags.get(key) ?? `--${key}`, confinePath(config, value, key, { mustExist: true })];
        }
        const name = variationFlags.get(key);
        if (name === undefined || value === undefined) return [];
        return flag(name, value);
      });

const jobOf = (config: Config, input: unknown): Record<string, unknown> => {
  if (typeof input === "string") return { prompt: input };
  if (input === null || typeof input !== "object" || Array.isArray(input)) {
    throw new ToolError("BadInput", "kiln.draw takes a prompt string or a job object.");
  }
  const job = { ...(input as Record<string, unknown>) };
  for (const key of ["image", "mask", "edit"]) {
    if (typeof job[key] === "string" && job[key] !== "") {
      job[key] = confinePath(config, String(job[key]), key, { mustExist: true });
    }
  }
  return job;
};

export const kilnRecipes = async (
  config: Config,
  name?: string,
  timeoutMs?: number,
): Promise<unknown> => {
  const ran = await runKiln(config, ["recipes", ...(name === undefined ? [] : [name]), "--json"], {
    timeoutMs: timeoutMs ?? 60_000,
  });
  return parseJsonOut(ran, "kiln recipes");
};

export const kilnDoctor = async (
  config: Config,
  recipe?: string,
  timeoutMs?: number,
): Promise<unknown> => {
  const ran = await runKiln(config, ["doctor", ...(recipe === undefined ? [] : [recipe]), "--json"], {
    timeoutMs: timeoutMs ?? 120_000,
  });
  return parseJsonOut(ran, "kiln doctor");
};

export const kilnStatus = async (config: Config, timeoutMs?: number): Promise<unknown> => {
  const ran = await runKiln(config, ["status", "--json"], { timeoutMs: timeoutMs ?? 30_000 });
  return parseJsonOut(ran, "kiln status");
};

export interface DrawOptions {
  readonly piece?: string | undefined;
}

export const kilnDraw = async (
  config: Config,
  input: unknown,
  options: DrawOptions = {},
  timeoutMs?: number,
): Promise<Record<string, unknown>> => {
  const job = jobOf(config, input);
  const ran = await runKiln(
    config,
    ["draw", "--json", "--label", "kiln-mcp"],
    { stdin: JSON.stringify(job), timeoutMs: timeoutMs ?? DEFAULT_PATIENCE_MS },
  );
  const done = doneEvent(ran) as Record<string, unknown>;
  if (options.piece === undefined || typeof done.file !== "string") return done;
  const outputPath = confinePath(config, done.file, "output");
  const registered = registerOutput(config, {
    path: outputPath,
    piece: options.piece,
    tool: "kiln",
    version: "0.4.1",
    id: typeof done.id === "string" ? done.id : undefined,
    recipe: typeof done.recipe === "string" ? done.recipe : undefined,
    again: typeof done.id === "string" ? `kiln again ${done.id}` : "kiln draw",
    inputs: job,
    facts: done.facts,
  });
  return { ...done, lineage: registered };
};

export const kilnSubmit = async (
  config: Config,
  input: unknown,
  timeoutMs?: number,
): Promise<{ ids: string[]; id: string | undefined }> => {
  const job = jobOf(config, input);
  const ran = await runKiln(
    config,
    ["draw", "--json", "--detach", "--label", "kiln-mcp"],
    { stdin: JSON.stringify(job), timeoutMs: timeoutMs ?? 60_000 },
  );
  ensure(ran, eventsIn(ran.out));
  const ids = ran.out
    .split("\n")
    .map((line) => line.trim())
    .filter((line) => line !== "");
  if (ids.length === 0) throw new ToolError("JobFailed", clean(ran.err) || "kiln queued no job.");
  return { ids, id: ids[0] };
};

export const kilnWait = async (
  config: Config,
  ids: readonly string[],
  timeoutMs?: number,
): Promise<{ ids: readonly string[]; paths: string[] }> => {
  if (ids.length === 0) throw new ToolError("BadInput", "kiln.wait needs at least one id.");
  for (const id of ids) {
    if (!KILN_ID.test(id)) throw new ToolError("BadInput", `not a kiln id: ${id}`);
  }
  const ran = await runKiln(config, ["wait", ...ids], { timeoutMs: timeoutMs ?? DEFAULT_PATIENCE_MS });
  ensure(ran);
  const paths = ran.out
    .split("\n")
    .map((line) => line.trim())
    .filter((line) => line !== "");
  return { ids, paths };
};

export const kilnResult = async (
  config: Config,
  id: string,
  timeoutMs?: number,
): Promise<Record<string, unknown>> => {
  if (!KILN_ID.test(id)) throw new ToolError("BadInput", `not a kiln id: ${id}`);
  const doneFile = path.join(config.kilnDir, "done", `${id}.json`);
  if (existsSync(doneFile)) {
    try {
      const result = JSON.parse(readFileSync(doneFile, "utf8")) as Record<string, unknown>;
      const state = result.event === "failed" ? "failed" : "done";
      return { id, state, result, path: doneFile };
    } catch {
      throw new ToolError("JobFailed", `done/${id}.json is not valid JSON.`);
    }
  }
  let status: Record<string, any> = { running: [], waiting: [] };
  try {
    status = (await kilnStatus(config, timeoutMs)) as Record<string, any>;
  } catch {
    // status is best effort when no worker runs.
  }
  const has = (list: unknown): boolean =>
    Array.isArray(list) && list.some((entry) => (typeof entry === "string" ? entry : entry?.id) === id);
  if (has(status.running)) return { id, state: "running" };
  if (has(status.waiting)) return { id, state: "waiting" };
  return { id, state: "unknown" };
};

export const kilnAgain = async (
  config: Config,
  id: string,
  options: Readonly<Record<string, unknown>> = {},
  timeoutMs?: number,
): Promise<unknown> => {
  if (!KILN_ID.test(id)) throw new ToolError("BadInput", `not a kiln id: ${id}`);
  const detach = options.detach === true;
  const flags = [
    "again",
    id,
    ...flagsOf(config, options, ["image", "mask", "edit"]),
    "--json",
    ...(detach ? ["--detach"] : []),
  ];
  const ran = await runKiln(config, flags, { timeoutMs: timeoutMs ?? DEFAULT_PATIENCE_MS });
  if (detach) {
    ensure(ran, eventsIn(ran.out));
    const ids = ran.out
      .split("\n")
      .map((line) => line.trim())
      .filter((line) => line !== "");
    return { ids };
  }
  return doneEvent(ran);
};

export const kilnApproved = async (
  config: Config,
  recipes: readonly string[] = [],
  options: Readonly<Record<string, unknown>> = {},
  timeoutMs?: number,
): Promise<Record<string, unknown>> => {
  const accept = options.accept;
  const args =
    typeof accept === "string" ? ["approved", "--accept", accept] : ["approved", ...recipes];
  const ran = await runKiln(config, args, { timeoutMs: timeoutMs ?? DEFAULT_PATIENCE_MS });
  if (ran.code === 2) throw new ToolError("BadInput", clean(ran.err) || clean(ran.out));
  return { ok: ran.code === 0, code: ran.code, text: clean(ran.out) };
};

const setFlags = (sets: unknown): string[] => {
  if (sets === undefined) return [];
  if (typeof sets === "string") return ["--set", sets];
  if (Array.isArray(sets)) return sets.flatMap((one) => ["--set", scalar(one)]);
  if (typeof sets === "object" && sets !== null) {
    return Object.entries(sets as Record<string, unknown>).flatMap(([name, value]) => [
      "--set",
      `${name}=${typeof value === "string" ? value : JSON.stringify(value)}`,
    ]);
  }
  return [];
};

export const kilnRun = async (
  config: Config,
  script: string,
  options: Readonly<Record<string, unknown>> = {},
  timeoutMs?: number,
): Promise<unknown> => {
  const resolved = confinePath(config, script, "script", { mustExist: true });
  const flags: string[] = [...setFlags(options.set)];
  const names = new Map<string, string>([
    ["timeout", "--timeout"],
    ["priority", "--priority"],
    ["warm", "--warm"],
    ["embed", "--embed"],
    ["private", "--private"],
    ["why", "--why"],
    ["id", "--id"],
    ["preview", "--preview"],
    ["detach", "--detach"],
  ]);
  for (const [key, name] of names) {
    const value = options[key];
    if (value !== undefined) flags.push(...flag(name, value));
  }
  if (options.list === true) {
    const ran = await runKiln(config, ["run", resolved, "--list", "--json", ...flags], {
      timeoutMs: timeoutMs ?? 120_000,
    });
    return parseJsonOut(ran, "kiln run --list");
  }
  const detach = options.detach === true;
  const ran = await runKiln(config, ["run", resolved, "--json", ...flags], {
    timeoutMs: timeoutMs ?? DEFAULT_PATIENCE_MS,
  });
  if (detach) {
    ensure(ran, eventsIn(ran.out));
    const ids = ran.out
      .split("\n")
      .map((line) => line.trim())
      .filter((line) => line !== "");
    return { ids };
  }
  return doneEvent(ran);
};

export const kilnStop = async (
  config: Config,
  ids: readonly string[] = [],
  options: Readonly<Record<string, unknown>> = {},
  timeoutMs?: number,
): Promise<Record<string, unknown>> => {
  const all = options.all === true;
  if (!all && ids.length === 0) {
    throw new ToolError("BadInput", "kiln.stop needs ids or { all: true }.");
  }
  for (const id of ids) {
    if (!KILN_ID.test(id)) throw new ToolError("BadInput", `not a kiln id: ${id}`);
  }
  const ran = await runKiln(config, all ? ["stop", "--all"] : ["stop", ...ids], {
    timeoutMs: timeoutMs ?? 60_000,
  });
  ensure(ran);
  return { stopped: all ? "all" : ids, text: clean(ran.out) };
};

export const kilnWarm = async (
  config: Config,
  options: Readonly<Record<string, unknown>> = {},
  timeoutMs?: number,
): Promise<Record<string, unknown>> => {
  const args = ["warm"];
  if (typeof options.recipe === "string") args.push("--recipe", options.recipe);
  if (typeof options.for === "string") args.push("--for", options.for);
  const ran = await runKiln(config, args, { timeoutMs: timeoutMs ?? DEFAULT_PATIENCE_MS });
  if (ran.code === 2) throw new ToolError("BadInput", clean(ran.err) || clean(ran.out));
  return { ok: ran.code === 0, code: ran.code, out: clean(ran.out), err: clean(ran.err) };
};

export const kilnSheet = async (
  config: Config,
  prompt: string,
  options: Readonly<Record<string, unknown>> = {},
  timeoutMs?: number,
): Promise<unknown> => {
  const given = options.try;
  let tries: string[] = [];
  if (typeof given === "string") tries = [given];
  else if (Array.isArray(given)) tries = given.map((one) => scalar(one));
  if (tries.length === 0) {
    throw new ToolError("BadInput", "kiln.sheet needs try: one or more LoRA specs.");
  }
  const flags: string[] = tries.flatMap((one) => ["--try", one]);
  const names = new Map<string, string>([
    ["negative", "--negative"],
    ["recipe", "--recipe"],
    ["base", "--base"],
    ["textEncoder", "--text-encoder"],
    ["vae", "--vae"],
    ["width", "--width"],
    ["height", "--height"],
    ["steps", "--steps"],
    ["cfg", "--cfg"],
    ["cache", "--cache"],
    ["sampler", "--sampler"],
    ["scheduler", "--scheduler"],
    ["seed", "--seed"],
    ["upscale", "--upscale"],
    ["priority", "--priority"],
    ["warm", "--warm"],
    ["embed", "--embed"],
    ["why", "--why"],
  ]);
  for (const [key, name] of names) {
    const value = options[key];
    if (value !== undefined) flags.push(...flag(name, value));
  }
  const ran = await runKiln(config, ["sheet", prompt, ...flags], {
    timeoutMs: timeoutMs ?? 2 * 60 * 60 * 1000,
  });
  const last = ran.out.trim().split("\n").at(-1) ?? "";
  try {
    const parsed = JSON.parse(last) as unknown;
    if (ran.code === 0) return parsed;
  } catch {
    // Fall through to the failure.
  }
  const failure = failureOf(ran, eventsIn(ran.out));
  if (failure !== undefined) throw failure;
  return { ok: true, out: clean(ran.out), err: clean(ran.err) };
};

export const kilnUpscale = async (
  config: Config,
  pictures: readonly string[],
  options: Readonly<Record<string, unknown>> = {},
  timeoutMs?: number,
): Promise<unknown> => {
  if (pictures.length === 0) throw new ToolError("BadInput", "kiln.upscale needs at least one picture.");
  const inputs = pictures.map((one, index) =>
    confinePath(config, one, `pictures[${index}]`, { mustExist: true }),
  );
  const names = new Map<string, string>([
    ["recipe", "--recipe"],
    ["priority", "--priority"],
    ["private", "--private"],
    ["detach", "--detach"],
  ]);
  const flags = Object.entries(options).flatMap(([key, value]) => {
    const name = names.get(key);
    return name === undefined || value === undefined ? [] : flag(name, value);
  });
  const detach = options.detach === true;
  const ran = await runKiln(config, ["upscale", ...inputs, "--json", ...flags], {
    timeoutMs: timeoutMs ?? DEFAULT_PATIENCE_MS,
  });
  if (detach) {
    ensure(ran, eventsIn(ran.out));
    const ids = ran.out
      .split("\n")
      .map((line) => line.trim())
      .filter((line) => line !== "");
    return { ids };
  }
  return doneEvent(ran);
};

export { confineOptional };
