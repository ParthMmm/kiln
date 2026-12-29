import { execFile } from "node:child_process";
import { createHash } from "node:crypto";
import {
  appendFileSync,
  copyFileSync,
  existsSync,
  mkdirSync,
  readFileSync,
  renameSync,
  statSync,
  writeFileSync,
} from "node:fs";
import { promisify } from "node:util";

import nodePath from "node:path";

import { SERVER_VERSION } from "./config.ts";
import type { Config } from "./config.ts";
import { ToolError } from "./errors.ts";
import { confinePath } from "./paths.ts";

const execFileAsync = promisify(execFile);
const pieceName = /^[a-z0-9][a-z0-9-]{0,63}$/u;

export const sha256Of = (file: string): string =>
  createHash("sha256").update(readFileSync(file)).digest("hex");

export const lineageFile = (config: Config): string =>
  nodePath.join(config.creativeDir, "lineage.jsonl");

export const verdictsFile = (config: Config): string =>
  nodePath.join(config.creativeDir, "verdicts.jsonl");

export interface LineageRecord {
  readonly path: string;
  readonly piece?: string | undefined;
  readonly tool: string;
  readonly version: string;
  readonly id?: string | undefined;
  readonly recipe?: string | undefined;
  readonly again: string;
  readonly inputs?: unknown;
  readonly facts?: unknown;
}

export interface PieceRecord {
  readonly name: string;
  readonly folder: string;
  readonly picture: string;
  readonly note: string;
}

export interface RegisteredOutput {
  readonly path: string;
  readonly sha256: string;
  readonly lineage: string;
  readonly piece?: PieceRecord;
}

const writeAtomic = (file: string, bytes: string | Uint8Array): void => {
  const draft = `${file}.tmp-${process.pid}-${Date.now()}`;
  writeFileSync(draft, bytes);
  renameSync(draft, file);
};

export const registerOutput = (config: Config, record: LineageRecord): RegisteredOutput => {
  const file = nodePath.resolve(record.path);
  if (!existsSync(file) || !statSync(file).isFile()) {
    throw new ToolError("NotFound", `Output file does not exist: ${record.path}`);
  }
  const bytes = readFileSync(file);
  const sha256 = createHash("sha256").update(bytes).digest("hex");
  const lineage = lineageFile(config);
  mkdirSync(nodePath.dirname(lineage), { recursive: true });
  const line: Record<string, unknown> = {
    v: 1,
    at: new Date().toISOString(),
    sha256,
    tool: record.tool,
    version: record.version,
    path: file,
    again: record.again,
  };
  if (record.id !== undefined) line.id = record.id;
  if (record.recipe !== undefined) line.recipe = record.recipe;
  if (record.piece !== undefined) line.piece = record.piece;
  if (record.inputs !== undefined) line.inputs = record.inputs;
  if (record.facts !== undefined) line.facts = record.facts;
  appendFileSync(lineage, `${JSON.stringify(line)}\n`);

  if (record.piece === undefined) return { path: file, sha256, lineage };
  if (!pieceName.test(record.piece)) {
    throw new ToolError(
      "BadInput",
      `A piece is named with small letters, digits and hyphens, not ${record.piece}.`,
    );
  }
  const folder = nodePath.join(config.piecesDir, record.piece);
  const picture = nodePath.join(folder, "picture.png");
  const note = nodePath.join(folder, "picture.json");
  mkdirSync(folder, { recursive: true, mode: 0o700 });
  const draft = `${picture}.tmp-${process.pid}`;
  copyFileSync(file, draft);
  renameSync(draft, picture);
  const part = {
    by: `${record.tool} ${record.version}`,
    files: ["picture.png"],
    again: record.again,
    sha256,
  };
  writeAtomic(note, `${JSON.stringify(part, null, 2)}\n`);
  return { path: file, sha256, lineage, piece: { name: record.piece, folder, picture, note } };
};

export interface PieceInput {
  readonly piece: string;
  readonly path: string;
  readonly tool?: string | undefined;
  readonly version?: string | undefined;
  readonly id?: string | undefined;
  readonly recipe?: string | undefined;
  readonly again?: string | undefined;
  readonly inputs?: unknown;
  readonly facts?: unknown;
}

export const studioPiece = (config: Config, input: PieceInput): RegisteredOutput => {
  const file = confinePath(config, input.path, "path", { mustExist: true });
  return registerOutput(config, {
    path: file,
    piece: input.piece,
    tool: input.tool ?? "kiln-mcp",
    version: input.version ?? SERVER_VERSION,
    id: input.id,
    recipe: input.recipe,
    again: input.again ?? `studio.piece("${input.piece}")`,
    inputs: input.inputs,
    facts: input.facts,
  });
};

// ---- Taste model (read-only over the canonical verdicts store) ----

interface Case {
  readonly id: string;
  readonly at: number;
  readonly features: readonly string[];
  readonly asked: string;
  readonly yes: number;
}

const answered = new Map<string, number>([
  ["keep", 1],
  ["maybe", 0.5],
  ["reject", 0],
]);

const day = 86_400_000;
const halfLives = [60, 30, 14, 7] as const;
const clearlyBetter = 0.03;
const sureErrors = 3;
const checkShare = 0.15;
const shrinkCases = 4;
const siblingsWithin = 15 * 60_000;
const cuts = [0.5, 0.6, 0.7, 0.8] as const;
const enoughToCheck = 3;
const heldShare = 0.75;
const fewChecked = 5;

export type Trust = "fact" | "guess" | "out";

interface Held {
  readonly sure: number;
  readonly checked: number;
  readonly held: number;
  readonly trust: Trust;
}

const plainWords = (text: string): string =>
  text
    .toLowerCase()
    .replaceAll(/[^\p{L}\p{N}]+/gu, " ")
    .trim();

const isScalar = (value: unknown): value is string | number | boolean =>
  typeof value === "string" || typeof value === "number" || typeof value === "boolean";

const lineageFeatures = (lineage: Record<string, unknown>): string[] => {
  const out: string[] = [];
  for (const [key, item] of Object.entries(lineage)) {
    if (item === null || item === undefined) continue;
    if (isScalar(item)) out.push(`${key}:${String(item)}`);
    else if (Array.isArray(item)) {
      for (const one of item) if (isScalar(one)) out.push(`${key}:${String(one)}`);
    } else if (typeof item === "object") {
      for (const [sub, inner] of Object.entries(item as Record<string, unknown>)) {
        if (isScalar(inner)) out.push(`${key}.${sub}:${String(inner)}`);
      }
    }
  }
  return out;
};

const featuresOfRow = (row: Record<string, any>): string[] => {
  const asset = row.asset as Record<string, any> | undefined;
  const reasons: string[] = Array.isArray(row.reasons) ? row.reasons.map(String) : [];
  const given: string[] = Array.isArray(row.features) ? row.features.map(String) : [];
  const lineage = (asset?.lineage ?? {}) as Record<string, unknown>;
  return [
    ...new Set([
      ...reasons.map((one) => `reason:${plainWords(one).replaceAll(" ", "-")}`),
      ...given,
      ...(asset?.kind ? [`kind:${String(asset.kind)}`] : []),
      ...(asset?.tool ? [`tool:${String(asset.tool)}`] : []),
      ...(asset?.piece ? [`piece:${String(asset.piece)}`] : []),
      ...lineageFeatures(lineage),
    ]),
  ];
};

const readCases = (config: Config, now: number): Case[] => {
  const file = verdictsFile(config);
  if (!existsSync(file)) return [];
  const text = readFileSync(file, "utf8");
  const cases: Case[] = [];
  let index = 0;
  for (const raw of text.split("\n")) {
    const line = raw.trim();
    index += 1;
    if (line === "") continue;
    let row: Record<string, any>;
    try {
      row = JSON.parse(line) as Record<string, any>;
    } catch {
      continue;
    }
    const yes = answered.get(String(row.verdict ?? ""));
    if (yes === undefined) continue;
    const asset = row.asset as Record<string, any> | undefined;
    let id = `creative-${index}`;
    if (typeof row.id === "string" && row.id !== "") id = row.id;
    else if (typeof asset?.sha256 === "string") id = `sha256:${asset.sha256}`;
    let asked = "";
    if (typeof row.why === "string") asked = plainWords(row.why);
    else if (isScalar(asset?.lineage?.prompt)) asked = plainWords(String(asset.lineage.prompt));
    const parsedAt = Date.parse(String(row.at ?? ""));
    cases.push({
      id,
      at: Number.isFinite(parsedAt) ? parsedAt : now,
      features: featuresOfRow(row),
      asked,
      yes,
    });
  }
  return cases;
};

const sumOf = (values: readonly number[]): number => values.reduce((a, b) => a + b, 0);
const meanOf = (values: readonly number[]): number => sumOf(values) / Math.max(1, values.length);
const weightOf = (at: number, now: number, halfLifeDays: number): number =>
  0.5 ** (Math.max(0, now - at) / (halfLifeDays * day));

interface Line {
  readonly feature: string;
  readonly n: number;
  readonly kept: number;
  readonly yes: number;
  readonly no: number;
  readonly score: number;
  readonly sure: boolean;
  readonly together: readonly string[];
}

interface Taste {
  readonly at: number;
  readonly halfLifeDays: number;
  readonly cases: number;
  readonly average: number;
  readonly lines: readonly Line[];
}

const linesOf = (
  cases: readonly Case[],
  now: number,
  average: number,
  halfLifeDays: number,
): Line[] => {
  const sums = new Map<string, { n: number; kept: number; yes: number; no: number }>();
  const pictures = new Map<string, string[]>();
  for (const one of cases) {
    const weight = weightOf(one.at, now, halfLifeDays);
    for (const feature of one.features) {
      const sum = sums.get(feature) ?? { n: 0, kept: 0, yes: 0, no: 0 };
      if (feature.startsWith("lora:")) {
        pictures.set(feature, [...(pictures.get(feature) ?? []), one.id]);
      }
      sums.set(feature, {
        n: sum.n + 1,
        kept: sum.kept + (one.yes === 1 ? 1 : 0),
        yes: sum.yes + weight * one.yes,
        no: sum.no + weight * (1 - one.yes),
      });
    }
  }
  return [...sums]
    .map(([feature, { kept, n, no, yes }]) => {
      const score = (yes + shrinkCases * average) / (yes + no + shrinkCases);
      const error = Math.sqrt((average * (1 - average)) / (yes + no + shrinkCases));
      const mine = pictures.get(feature)?.join("\n");
      const together = [...pictures].flatMap(([other, ids]) =>
        other !== feature && mine !== undefined && ids.join("\n") === mine ? [other] : [],
      );
      return {
        feature,
        n,
        kept,
        yes,
        no,
        score,
        sure: Math.abs(score - average) > sureErrors * error,
        together,
      };
    })
    .toSorted((a, b) => b.score - a.score || b.n - a.n);
};

const learnWith = (cases: readonly Case[], now: number, halfLifeDays: number): Taste => {
  const known = cases.filter(({ at }) => at <= now);
  const weights = known.map(({ at }) => weightOf(at, now, halfLifeDays));
  const total = sumOf(weights);
  const average =
    total === 0 ? 0.5 : sumOf(known.map((one, index) => one.yes * (weights[index] ?? 0))) / total;
  return {
    at: now,
    halfLifeDays,
    cases: known.length,
    average,
    lines: linesOf(known, now, average, halfLifeDays),
  };
};

const lorasAlone = (taste: Taste, features: readonly string[]): number => {
  const scores = features.flatMap((feature) =>
    feature.startsWith("lora:")
      ? taste.lines.filter((line) => line.feature === feature).map(({ score }) => score)
      : [],
  );
  return scores.length === 0 ? taste.average : meanOf(scores);
};

const halfLifeFor = (cases: readonly Case[]): number => {
  const inOrder = cases.toSorted((a, b) => a.at - b.at);
  const cut = Math.floor(inOrder.length * (1 - checkShare));
  const checked = inOrder.slice(cut).filter(({ yes }) => yes !== 0.5);
  const before = inOrder.slice(0, cut);
  if (checked.length < 20 || before.length === 0) return 30;
  const scored = halfLives.map((halfLifeDays) => {
    const taste = learnWith(before, before.at(-1)?.at ?? 0, halfLifeDays);
    const surprise = meanOf(
      checked.map((one) => {
        const chance = Math.min(0.99, Math.max(0.01, lorasAlone(taste, one.features)));
        return -Math.log(one.yes === 1 ? chance : 1 - chance);
      }),
    );
    return { halfLifeDays, surprise };
  });
  let best = { halfLifeDays: 30, surprise: Number.POSITIVE_INFINITY };
  for (const one of scored) {
    if (one.surprise < best.surprise - clearlyBetter) best = one;
  }
  return best.halfLifeDays;
};

export const tasteOf = (cases: readonly Case[], now: number): Taste =>
  learnWith(cases, now, halfLifeFor(cases.filter(({ at }) => at <= now)));

export const requestsOf = (cases: readonly Case[]): Case[][] => {
  const groups: Case[][] = [];
  const lastOf = new Map<string, Case[]>();
  for (const one of cases.toSorted((a, b) => a.at - b.at)) {
    const key = `${one.asked}\n${one.features.toSorted().join("\n")}`;
    const open = lastOf.get(key);
    const last = open?.at(-1);
    if (open !== undefined && last !== undefined && one.at - last.at <= siblingsWithin) {
      open.push(one);
    } else {
      const fresh = [one];
      groups.push(fresh);
      lastOf.set(key, fresh);
    }
  }
  return groups;
};

export const trustOf = (cases: readonly Case[]): Record<"lora" | "other", Held> => {
  const counts = { lora: { sure: 0, checked: 0, held: 0 }, other: { sure: 0, checked: 0, held: 0 } };
  const requests = requestsOf(cases);
  for (const cut of cuts) {
    const learnedUpTo = Math.floor(requests.length * cut);
    const nextUpTo = Math.floor(requests.length * (cuts[cuts.indexOf(cut) + 1] ?? 1));
    const learned = requests.slice(0, learnedUpTo).flat();
    const next = requests.slice(learnedUpTo, nextUpTo).flat();
    const taste = tasteOf(learned, learned.at(-1)?.at ?? 0);
    const nextShare = meanOf(next.map(({ yes }) => yes));
    for (const line of taste.lines.filter(({ sure }) => sure)) {
      const kind = line.feature.startsWith("lora:") ? "lora" : "other";
      const count = counts[kind];
      const later = next.filter(({ features }) => features.includes(line.feature));
      count.sure += 1;
      if (later.length >= enoughToCheck) {
        const leansYes = line.score > taste.average;
        const laterLeansYes = meanOf(later.map(({ yes }) => yes)) > nextShare;
        count.checked += 1;
        count.held += leansYes === laterLeansYes ? 1 : 0;
      }
    }
  }
  const trusted = ({ checked, held, sure }: (typeof counts)["lora"]): Held => {
    if (checked < fewChecked) return { sure, checked, held, trust: "guess" };
    return { sure, checked, held, trust: held / checked >= heldShare ? "fact" : "out" };
  };
  return { lora: trusted(counts.lora), other: trusted(counts.other) };
};

export interface TasteOptions {
  readonly minTrust?: Trust | undefined;
}

export interface TasteReport {
  readonly at: string;
  readonly halfLifeDays: number;
  readonly cases: number;
  readonly average: number;
  readonly minTrust: Trust;
  readonly approves: false;
  readonly trust: Record<"lora" | "other", Held>;
  readonly lines: readonly (Line & { readonly kind: "lora" | "other"; readonly trust: Trust })[];
  readonly sources: { readonly creative: number };
}

const rank: Record<Trust, number> = { out: 1, guess: 2, fact: 3 };

export const tasteReport = (config: Config, options: TasteOptions = {}): TasteReport => {
  const now = Date.now();
  const cases = readCases(config, now);
  const taste = tasteOf(cases, now);
  const trust = trustOf(cases);
  const minTrust = options.minTrust ?? "fact";
  const lines = taste.lines.flatMap((line) => {
    const kind = line.feature.startsWith("lora:") ? ("lora" as const) : ("other" as const);
    const level = trust[kind].trust;
    return rank[level] >= rank[minTrust] ? [{ ...line, kind, trust: level }] : [];
  });
  return {
    at: new Date(now).toISOString(),
    halfLifeDays: taste.halfLifeDays,
    cases: cases.length,
    average: taste.average,
    minTrust,
    approves: false,
    trust,
    lines,
    sources: { creative: cases.length },
  };
};

export interface RecordVerdictInput {
  readonly asset: string;
  readonly verdict: "keep" | "maybe" | "reject" | "unjudged";
  readonly why: string;
  readonly source?: "speech" | undefined;
  readonly quoted?: string | undefined;
  readonly piece?: string | undefined;
  readonly reasons?: readonly string[] | undefined;
  readonly tool?: string | undefined;
  readonly kind?: string | undefined;
}

export const recordVerdict = async (
  config: Config,
  input: RecordVerdictInput,
): Promise<Record<string, unknown>> => {
  if (input.source !== undefined && input.source !== "speech") {
    throw new ToolError(
      "BadInput",
      "recordVerdict accepts speech only: the person's exact quoted words, with source 'speech'.",
    );
  }
  const why = input.why.trim();
  if (why === "") {
    throw new ToolError(
      "BadInput",
      "recordVerdict needs the person's exact quoted words in why; speech cannot be empty.",
    );
  }
  if (input.quoted !== undefined && input.quoted.trim() !== why) {
    throw new ToolError("BadInput", "quoted must match why exactly; do not paraphrase the person.");
  }
  const asset = confinePath(config, input.asset, "asset", { mustExist: true });
  if (!existsSync(config.review)) {
    throw new ToolError("MissingBinary", `review is not installed at ${config.review}.`);
  }
  const args = [
    "record",
    asset,
    "--verdict",
    input.verdict,
    "--why",
    why,
    "--source",
    "speech",
    "--json",
  ];
  if (input.piece !== undefined && input.piece !== "") args.push("--piece", input.piece);
  if (input.reasons !== undefined && input.reasons.length > 0) {
    args.push("--reasons", input.reasons.join(","));
  }
  if (input.tool !== undefined && input.tool !== "") args.push("--tool", input.tool);
  if (input.kind !== undefined && input.kind !== "") args.push("--kind", input.kind);
  const env = {
    ...config.env,
    CREATIVE_DATA: config.creativeDir,
    MOTE_PAINT_PIECES: config.piecesDir,
  };
  try {
    const { stdout } = await execFileAsync(config.review, args, {
      env,
      killSignal: "SIGKILL",
      maxBuffer: 8 * 1024 * 1024,
      timeout: 30_000,
    });
    const last = stdout.trim().split("\n").at(-1) ?? "";
    const parsed = JSON.parse(last) as Record<string, unknown>;
    if (parsed.ok !== true) {
      throw new ToolError("Refused", String((parsed as any).error ?? "review refused the verdict."));
    }
    return parsed;
  } catch (error) {
    if (error instanceof ToolError) throw error;
    const err = error as NodeJS.ErrnoException & { stderr?: string; killed?: boolean; code?: number };
    if (err.killed) throw new ToolError("TimeoutExceeded", "review record timed out.");
    const detail = (err.stderr ?? err.message ?? "").trim().split("\n").at(-1) ?? "no message";
    throw new ToolError(
      err.code === 2 ? "BadInput" : "Refused",
      `review record refused or failed: ${detail}`,
    );
  }
};
