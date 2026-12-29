// The one source for the program's functions: their names, schemas, declarations and help.
import * as z from "zod/v4";

export interface Parameter {
  readonly name: string;
  readonly schema: z.ZodType;
  readonly optional?: boolean;
  readonly rest?: boolean;
}

export interface Capability {
  readonly namespace: Namespace;
  readonly name: string;
  readonly path: FunctionPath;
  readonly description: string;
  readonly parameters: readonly Parameter[];
  readonly output: z.ZodType;
}

export const NAMESPACES = ["kiln", "sprite", "studio"] as const;
export type Namespace = (typeof NAMESPACES)[number];

const pieceName = z
  .string()
  .regex(/^[a-z0-9][a-z0-9-]{0,63}$/u, "use small letters, digits and hyphens, up to 64")
  .describe("Piece folder name under ~/.local/share/pieces");
const pathString = z.string().min(1).describe("A path inside the named roots");

const JsonValue: z.ZodType = z.unknown().describe("Any JSON value");

const DrawInput = z
  .union([z.string(), z.record(z.string(), JsonValue)])
  .describe("A prompt string or a kiln draw job object (prompt, recipe, width, height, seed, image, mask, edit, loras, ...)");
const RunOptions = z.record(z.string(), JsonValue).describe("Kiln options: set, list, timeout, priority, warm, embed, private, why, id, preview, detach");
const PieceOption = z.strictObject({ piece: pieceName.optional() });

const ApproveOptions = z.strictObject({ accept: z.string().optional().describe("Accept this drawn picture id as approved") });
const WarmOptions = z.strictObject({
  for: z.string().optional().describe("How long to keep the models warm, such as 15m"),
  recipe: z.string().optional().describe("Recipe to load; all when omitted"),
});
const StopOptions = z.strictObject({ all: z.boolean().optional().describe("Stop all jobs and the worker") });
const RecipeList = z.union([z.string(), z.array(z.string())]).describe("One recipe name or a list");
const PictureList = z.union([z.string(), z.array(z.string())]).describe("One picture path or a list");

const CutoutOptions = z.strictObject({
  bg: z.string().optional().describe("auto, white, black, magenta or #RRGGBB (default auto)"),
  hard: z.boolean().optional().describe("Hard matte at the flood threshold instead of soft edge alpha"),
  margin: z.int().min(0).optional().describe("Margin kept around the trimmed object"),
  silhouette: pathString.optional().describe("Write a silhouette mask PNG here"),
  tol: z.int().min(0).max(255).optional().describe("Backdrop colour tolerance 0-255 (default 24)"),
  trim: z.boolean().optional().describe("Crop to the object's bounding box"),
});
const GridOptions = z.strictObject({
  cell: z.int().min(1).optional().describe("Integer cell size to snap, as an alternative to size"),
  mode: z.enum(["nearest", "mode"]).optional().describe("nearest center sample or mode majority colour (default nearest)"),
  size: z.string().regex(/^\d{1,5}x\d{1,5}$/u, "size is WIDTHxHEIGHT").optional().describe("Output size WIDTHxHEIGHT"),
});
const PaletteOptions = z.strictObject({
  colors: z.int().min(1).max(256).optional().describe("Number of palette colours (default 16 with a palette image)"),
  dither: z.enum(["none", "bayer4"]).optional().describe("Ordered dither (default none)"),
  palette: z.string().optional().describe("Reference picture path or comma-separated #RRGGBB list"),
});
const SeamlessOptions = z.strictObject({
  blend: z.number().min(0).max(1).optional().describe("Seam crossfade fraction (default 0.18)"),
});
const NormalOptions = z.strictObject({
  strength: z.number().min(0).optional().describe("Relief strength (default 2.0)"),
});
const AtlasOptions = z.strictObject({
  cols: z.int().min(1).optional().describe("Fixed columns; omit for shelf packing"),
  pad: z.int().min(0).optional().describe("Transparent padding between frames (default 1)"),
});
const PbrOptions = z.strictObject({
  strength: z.number().min(0).optional().describe("Normal map relief strength (default 2.0)"),
});
const SheetOptions = z.strictObject({
  cols: z.int().min(1).optional().describe("Columns (default ceil(sqrt(n)))"),
  tile: z.int().min(1).optional().describe("Tile size in px (default 256)"),
});
const ThumbOptions = z.strictObject({
  max: z.int().min(1).optional().describe("Longest side in px (default 512)"),
});

const PieceInput = z.strictObject({
  again: z.string().optional().describe("How to make it again, such as kiln again ID"),
  facts: JsonValue.optional(),
  id: z.string().optional(),
  inputs: JsonValue.optional(),
  path: pathString.describe("Existing picture to register"),
  piece: pieceName,
  recipe: z.string().optional(),
  tool: z.string().optional().describe("Tool that made it (default kiln-mcp)"),
  version: z.string().optional(),
});
const TasteOptions = z.strictObject({
  minTrust: z.enum(["fact", "guess", "out"]).optional().describe("Minimum trust level (default fact)"),
});
const VerdictInput = z.strictObject({
  asset: pathString.describe("Picture path whose SHA-256 keys the verdict"),
  kind: z.string().optional(),
  piece: z.string().optional(),
  quoted: z.string().optional().describe("Optional exact quote; must match why"),
  reasons: z.array(z.string()).max(32).optional(),
  source: z.literal("speech").optional().describe("Only speech is accepted; defaults to speech"),
  tool: z.string().optional(),
  verdict: z.enum(["keep", "maybe", "reject", "unjudged"]),
  why: z.string().min(1).describe("the person's exact quoted words; never paraphrased"),
});

const KilnEvent = z.looseObject({
  event: z.string(),
  facts: JsonValue.optional(),
  file: z.string().optional(),
  files: z.array(z.string()).optional(),
  height: z.number().optional(),
  id: z.string().optional(),
  kind: z.string().optional(),
  message: z.string().optional(),
  recipe: z.string().optional(),
  seconds: z.number().optional(),
  seed: z.number().optional(),
  width: z.number().optional(),
});
const RecipesOut = z.union([z.array(z.record(z.string(), JsonValue)), z.record(z.string(), JsonValue)]);
const JsonOut = z.looseObject({});
const SpriteMetrics = z.looseObject({
  cmd: z.string(),
  height: z.number(),
  ms: z.number(),
  out: z.string(),
  sha256: z.string(),
  width: z.number(),
});
const WorkflowInfo = z.looseObject({
  description: z.string(),
  inputs: z.record(z.string(), z.string()),
  name: z.string(),
});
const WorkflowResult = z.looseObject({
  dir: z.string(),
  workflow: z.string(),
});
const Held = z.looseObject({
  checked: z.number(),
  held: z.number(),
  sure: z.number(),
  trust: z.enum(["fact", "guess", "out"]),
});
const TasteLine = z.looseObject({
  feature: z.string(),
  kept: z.number(),
  kind: z.enum(["lora", "other"]),
  n: z.number(),
  no: z.number(),
  score: z.number(),
  sure: z.boolean(),
  together: z.array(z.string()),
  trust: z.enum(["fact", "guess", "out"]),
  yes: z.number(),
});
const TasteReport = z.looseObject({
  approves: z.literal(false),
  at: z.string(),
  average: z.number(),
  cases: z.number(),
  halfLifeDays: z.number(),
  lines: z.array(TasteLine),
  minTrust: z.enum(["fact", "guess", "out"]),
  sources: z.strictObject({ creative: z.number() }),
  trust: z.strictObject({ lora: Held, other: Held }),
});
const PieceResult = z.looseObject({
  lineage: z.string(),
  path: z.string(),
  piece: z.looseObject({ folder: z.string(), name: z.string(), note: z.string(), picture: z.string() }).optional(),
  sha256: z.string(),
});
const VerdictResult = z.looseObject({
  ok: z.boolean().optional(),
  row: JsonOut.optional(),
});

const param = (name: string, schema: z.ZodType, optional = false, rest = false): Parameter =>
  rest ? { name, schema, rest: true } : optional ? { name, schema, optional: true } : { name, schema };

const capability = (
  namespace: Namespace,
  name: string,
  description: string,
  parameters: readonly Parameter[],
  output: z.ZodType,
): Capability => ({
  namespace,
  name,
  path: `${namespace}.${name}` as FunctionPath,
  description,
  parameters,
  output,
});

export const CAPABILITIES: readonly Capability[] = [
  capability("kiln", "recipes", "Lists Kiln's recipes, or one recipe in full including the options it supports.", [param("name", z.string().optional(), true)], RecipesOut),
  capability("kiln", "doctor", "Checks what Kiln needs on this machine and the commands that fix missing pieces.", [param("recipe", z.string().optional(), true)], JsonOut),
  capability("kiln", "draw", "Draws with Kiln from a prompt string or a JSON job; options.piece registers the output in ~/.local/share/pieces/<piece>/ and appends lineage keyed by its SHA-256.", [param("input", DrawInput), param("options", PieceOption, true)], KilnEvent),
  capability("kiln", "submit", "Queues a Kiln draw job with --detach and returns its ids at once; collect them with kiln.wait or kiln.result.", [param("input", DrawInput)], z.looseObject({ id: z.string().optional(), ids: z.array(z.string()) })),
  capability("kiln", "wait", "Waits for detached Kiln jobs and returns the files they saved.", [param("ids", z.array(z.string()))], z.looseObject({ ids: z.array(z.string()), paths: z.array(z.string()) })),
  capability("kiln", "result", "A job's state now: done/failed from done/ID.json, or running/waiting from kiln status.", [param("id", z.string())], z.looseObject({ id: z.string(), path: z.string().optional(), result: JsonOut.optional(), state: z.string() })),
  capability("kiln", "again", "Draws a recorded Kiln picture again from its ledger row, optionally with changes such as seed, steps or recipe; options.detach queues it.", [param("id", z.string()), param("options", RunOptions, true)], JsonOut),
  capability("kiln", "approved", "Checks the approved picture of each recipe again, or accepts a drawn picture with options.accept.", [param("recipes", z.array(z.string()).optional(), true), param("options", ApproveOptions, true)], JsonOut),
  capability("kiln", "run", "Runs a Kiln DGL script, or lists its inputs with options.list. options.set replaces script variables.", [param("script", pathString), param("options", RunOptions, true)], JsonOut),
  capability("kiln", "status", "Whether Kiln's worker is warm, what it runs and what waits.", [], JsonOut),
  capability("kiln", "stop", "Stops Kiln jobs by id, or all jobs and the worker with options.all.", [param("ids", z.array(z.string()).optional(), true), param("options", StopOptions, true)], JsonOut),
  capability("kiln", "warm", "Loads Kiln's models now, optionally for one recipe and a duration such as 15m.", [param("options", WarmOptions, true)], JsonOut),
  capability("kiln", "sheet", "Draws one prompt and seed with each LoRA try spec (--try FILE=0.2 or a + mix) and returns the sheet JSON.", [param("prompt", z.string()), param("options", RunOptions)], JsonOut),
  capability("kiln", "upscale", "Upscales existing Kiln pictures without drawing, returning the new files or ids with options.detach.", [param("pictures", PictureList), param("options", RunOptions, true)], JsonOut),
  capability("kiln", "workflow", "Runs one of the 14 named pixel-art workflows (the ComfyUI workflow replacements) with its params.", [param("name", z.string()), param("params", JsonOut, true)], WorkflowResult),
  capability("kiln", "workflows", "Lists the 14 named pixel-art workflows with their descriptions and inputs.", [], z.array(WorkflowInfo)),

  capability("sprite", "cutout", "Border flood-fill and soft or hard alpha matte cutout, optional silhouette PNG and tight trim. Pure Blood, zero GPU.", [param("input", pathString), param("output", pathString), param("options", CutoutOptions, true)], SpriteMetrics),
  capability("sprite", "grid", "Pixel-grid snapping or integer downscale with majority/mode or center-sample per cell, zero blur.", [param("input", pathString), param("output", pathString), param("options", GridOptions)], SpriteMetrics),
  capability("sprite", "palette", "Deterministic median-cut quantization or locked palette remap with optional Bayer 4x4 ordered dither.", [param("input", pathString), param("output", pathString), param("options", PaletteOptions)], SpriteMetrics),
  capability("sprite", "seamless", "Wrap-around offset seam-blending to make a tileable texture, with an edge continuity metric.", [param("input", pathString), param("output", pathString), param("options", SeamlessOptions, true)], SpriteMetrics),
  capability("sprite", "normal", "Scharr luminance-height to tangent-space RGB normal map PNG.", [param("input", pathString), param("output", pathString), param("options", NormalOptions, true)], SpriteMetrics),
  capability("sprite", "atlas", "Deterministic spritesheet atlas packer writing a packed PNG and a JSON frame/bounds/pivot manifest.", [param("output", pathString), param("manifest", pathString), param("files", z.array(z.string()).describe("Input pictures to pack")), param("options", AtlasOptions, true)], SpriteMetrics),
  capability("sprite", "pbr", "Writes basecolor.png, normal.png, height.png, roughness.png and ao.png from an albedo picture into outDir.", [param("input", pathString), param("outDir", pathString), param("options", PbrOptions, true)], SpriteMetrics),
  capability("sprite", "sheet", "Fast contact sheet PNG from pictures, with columns and tile size.", [param("output", pathString), param("files", z.array(z.string())), param("options", SheetOptions, true)], SpriteMetrics),
  capability("sprite", "thumb", "Fast thumbnail PNG/JPEG with the longest side bounded by options.max.", [param("input", pathString), param("output", pathString), param("options", ThumbOptions, true)], SpriteMetrics),

  capability("studio", "piece", "Registers a picture in ~/.local/share/pieces/<piece>/picture.png + picture.json and appends ~/.local/share/creative/lineage.jsonl keyed by SHA-256.", [param("input", PieceInput)], PieceResult),
  capability("studio", "taste", "Read-only taste report from ~/.local/share/creative/verdicts.jsonl with trust gating; never approves anything or writes.", [param("options", TasteOptions, true)], TasteReport),
  capability("studio", "recordVerdict", "Records the person's verdict from speech only, with exact quoted words in why, delegating to the review CLI. Agents can never paraphrase or auto-approve.", [param("input", VerdictInput)], VerdictResult),
];

export const CAPABILITY_BY_PATH = new Map(CAPABILITIES.map((entry) => [entry.path, entry]));

export type FunctionPath =
  | "kiln.recipes" | "kiln.doctor" | "kiln.draw" | "kiln.submit" | "kiln.wait" | "kiln.result"
  | "kiln.again" | "kiln.approved" | "kiln.run" | "kiln.status" | "kiln.stop" | "kiln.warm"
  | "kiln.sheet" | "kiln.upscale" | "kiln.workflow" | "kiln.workflows"
  | "sprite.cutout" | "sprite.grid" | "sprite.palette" | "sprite.seamless" | "sprite.normal"
  | "sprite.atlas" | "sprite.pbr" | "sprite.sheet" | "sprite.thumb"
  | "studio.piece" | "studio.taste" | "studio.recordVerdict";

export const functionNames = (namespace: Namespace): string[] =>
  CAPABILITIES.filter((entry) => entry.namespace === namespace).map((entry) => entry.name);

export const NAMESPACE_DESCRIPTIONS: Record<Namespace, string> = {
  kiln: "Kiln's fast local painter: recipes, doctor, draw, submit, wait, result, again, approved, run, status, stop, warm, sheet, upscale, and the 14 named pixel-art workflows (workflow, workflows).",
  sprite: "Pure-Blood spritekiln pixel and PBR passes: cutout, grid, palette, seamless, normal, atlas, pbr, sheet and thumb. Each returns one-line JSON metrics with width, height, ms, sha256 and out.",
  studio: "The creative studio store: register a piece (picture.png + picture.json and lineage.jsonl), read the trust-gated taste model (read-only, never approves), and record a speech-only verdict via review.",
};

type JsonSchema = Record<string, unknown>;
type Io = "input" | "output";

const toJson = (schema: z.ZodType, io: Io): JsonSchema => {
  const { $schema: _, ...json } = z.toJSONSchema(schema, { io, unrepresentable: "any" }) as JsonSchema;
  return json;
};

const NAMED: Record<Io, Record<string, z.ZodType>> = {
  input: {
    ApproveOptions,
    AtlasOptions,
    CutoutOptions,
    DrawInput,
    GridOptions,
    NormalOptions,
    PaletteOptions,
    PbrOptions,
    PieceInput,
    PieceOption,
    RunOptions,
    SeamlessOptions,
    SheetOptions,
    StopOptions,
    TasteOptions,
    ThumbOptions,
    VerdictInput,
    WarmOptions,
  },
  output: {
    Held,
    KilnEvent,
    PieceResult,
    RecipesOut,
    SpriteMetrics,
    TasteLine,
    TasteReport,
    VerdictResult,
    WorkflowInfo,
    WorkflowResult,
  },
};

const namesByShape = (io: Io): Map<string, string> =>
  new Map(Object.entries(NAMED[io]).map(([name, schema]) => [JSON.stringify(toJson(schema, io)), name]));

const tsType = (node: JsonSchema, names: Map<string, string>, indent: string, self?: string): string => {
  const name = names.get(JSON.stringify(node));
  if (name && name !== self) return name;
  if (node.const !== undefined) return JSON.stringify(node.const);
  if (Array.isArray(node.enum)) return node.enum.map((value) => JSON.stringify(value)).join(" | ");
  if (Array.isArray(node.anyOf)) {
    return (node.anyOf as JsonSchema[]).map((option) => tsType(option, names, indent)).join(" | ");
  }
  if (node.type === "string" || node.type === "boolean") return node.type;
  if (node.type === "number" || node.type === "integer") return "number";
  if (node.type === "null") return "null";
  if (node.type === "array") {
    const items = node.items as JsonSchema | undefined;
    if (!items || Object.keys(items).length === 0) return "unknown[]";
    const item = tsType(items, names, indent);
    return item.includes(" | ") || item.includes(" ") ? `(${item})[]` : `${item}[]`;
  }
  if (node.type !== "object") return "unknown";
  const required = new Set((node.required as string[] | undefined) ?? []);
  const inner = `${indent}  `;
  const fields = Object.entries((node.properties as Record<string, JsonSchema> | undefined) ?? {}).map(
    ([key, value]) => ({
      doc: typeof value.description === "string" ? value.description : "",
      text: `${key}${required.has(key) ? "" : "?"}: ${tsType(value, names, inner)}`,
    }),
  );
  if (fields.length === 0) {
    const additional = node.additionalProperties;
    if (additional && typeof additional === "object") return `Record<string, ${tsType(additional as JsonSchema, names, indent)}>`;
    return "Record<string, unknown>";
  }
  const short = `{ ${fields.map((field) => field.text).join("; ")} }`;
  if (!self && short.length <= 100 && fields.every((field) => !field.doc) && !short.includes("\n")) return short;
  const lines = fields.map(
    (field) => `${field.doc ? `${inner}/** ${field.doc} */\n` : ""}${inner}${field.text};`,
  );
  return `{\n${lines.join("\n")}\n${indent}}`;
};

const namespaceDeclarations = (namespace: Namespace): string => {
  const inputs = namesByShape("input");
  const outputs = namesByShape("output");
  const members = CAPABILITIES.filter((entry) => entry.namespace === namespace).map((entry) => {
    const args = entry.parameters.map((parameter) => {
      const optional = parameter.optional === true ? "?" : "";
      const prefix = parameter.rest === true ? "..." : "";
      const type = tsType(toJson(parameter.schema, "input"), inputs, "  ");
      const typeText = parameter.rest === true && !type.endsWith("[]") ? `${type}[]` : type;
      return `${prefix}${parameter.name}${optional}: ${typeText}`;
    });
    const output = tsType(toJson(entry.output, "output"), outputs, "  ");
    return `  /** ${entry.description} */\n  function ${entry.name}(${args.join(", ")}): Promise<${output}>;`;
  });
  return `declare namespace ${namespace} {\n${members.join("\n")}\n}`;
};

const typeDeclarations = (): string =>
  (["input", "output"] as const)
    .flatMap((io) => {
      const names = namesByShape(io);
      return Object.entries(NAMED[io]).map(
        ([name, schema]) => `type ${name} = ${tsType(toJson(schema, io), names, "", name)};`,
      );
    })
    .join("\n");

export const renderDeclarations = (): string =>
  [
    typeDeclarations(),
    ...NAMESPACES.map(namespaceDeclarations),
    "/** Text about 'flow', 'kiln', 'sprite', 'studio', 'types' or 'errors'. */\ndeclare function help(topic?: string): string;",
  ].join("\n\n");

export const renderDeclarationsMarkdown = (): string =>
  [
    "# kiln declarations",
    "",
    "Generated from `src/catalog.ts`. Programs passed to `execute` are plain JavaScript with top-level `await` and `return`.",
    "",
    "```ts",
    renderDeclarations(),
    "```",
    "",
  ].join("\n");

export const API_INDEX = CAPABILITIES.map((entry) => `${entry.path}(${entry.parameters.map((parameter) => `${parameter.name}${parameter.optional === true ? "?" : ""}`).join(", ")})`).join("\n");

export const FLOW = [
  "kiln-mcp draws with Kiln, post-processes with pure-Blood spritekiln, and records lineage and taste in the creative store.",
  "1. `kiln.recipes()` shows models; `kiln.doctor(recipe)` checks what is missing; `kiln.draw(promptOrJob, { piece })` draws and waits (or `kiln.submit` then `kiln.wait(ids)` / `kiln.result(id)`).",
  "2. For pixel art without ComfyUI use a named workflow: `kiln.workflows()` lists the 14, then `kiln.workflow(\"pixel-prop\", { prompt: \"a red toadstool\", sizes: [32, 64] })` composes kiln draw/run with spritekiln passes.",
  "3. Call sprite passes directly when composing your own pipeline: `sprite.cutout`, `sprite.grid`, `sprite.palette`, `sprite.seamless`, `sprite.normal`, `sprite.pbr`, `sprite.atlas`, `sprite.sheet`, `sprite.thumb`. Inputs and outputs stay inside named roots and each answer is one-line JSON metrics.",
  "4. `kiln.draw(..., { piece: \"lantern\" })` or `studio.piece({ piece, path })` copies to ~/.local/share/pieces/<piece>/picture.png and picture.json and appends ~/.local/share/creative/lineage.jsonl keyed by SHA-256.",
  "5. `studio.taste({ minTrust })` reads ~/.local/share/creative/verdicts.jsonl read-only, filters by measured trust (fact/guess/out), and never approves anything.",
  "6. `studio.recordVerdict({ asset, verdict, why })` records only the person's exact quoted speech through the review CLI; agents cannot paraphrase, invent or auto-approve.",
  "7. Open every picture before reporting it. Report bugs or friction with the `feedback` tool.",
].join("\n");

export const EXECUTE_DESCRIPTION = [
  "Run one JavaScript program (PsychoScript: plain JS, top-level await and return, no TypeScript). Functions take positional arguments as declared below and answer with file paths and JSON metrics, never pictures.",
  "",
  FLOW,
  "",
  "Function index:",
  API_INDEX,
  "",
  "```ts",
  renderDeclarations(),
  "```",
].join("\n");

export const SERVER_INSTRUCTIONS = [
  "kiln-mcp draws and edits pictures with Kiln, runs pure-Blood spritekiln pixel/PBR passes and the 14 named ComfyUI-replacement workflows, and keeps the creative lineage and taste store.",
  "In `execute`, call kiln.draw, kiln.submit, kiln.wait, kiln.result, kiln.workflow, kiln.workflows and the other kiln.* tools, sprite.cutout, sprite.grid, sprite.palette, sprite.seamless, sprite.normal, sprite.pbr, sprite.atlas, sprite.sheet, sprite.thumb, or studio.piece, studio.taste and studio.recordVerdict.",
  "Call help() inside a program for the flow or declarations, and the feedback tool for bugs or friction.",
].join(" ");

const ERRORS = [
  "InvalidArguments: a field or argument is wrong or unknown; the message names it and close misspellings are suggested.",
  "BadInput: Kiln or spritekiln refused the request (exit code 2); nothing was queued.",
  "PathRefused: a path is outside the configured roots (KILN_MCP_ROOTS, default ~/.local/share/pieces, ~/.local/share/creative, ~/.local/share/kiln, ~/.cache, /tmp, repo).",
  "NotFound: a workflow, recipe, id or file does not exist.",
  "MissingBinary: kiln, spritekiln or review is not installed or built; build spritekiln with sh spritekiln/scripts/blood.sh.",
  "TimeoutExceeded: the program or a kiln/sprite child took too long.",
  "GpuBusy / JobFailed / Refused: Kiln failed or review refused a verdict.",
  "studio.recordVerdict takes speech only, with the person's exact quoted words; agents can never write keep or paraphrase.",
].join("\n");

export const helpText = (topic?: string): string => {
  const key = (topic ?? "").trim().toLowerCase();
  if (key === "flow") return FLOW;
  if (key === "types") return typeDeclarations();
  if (key === "errors") return ERRORS;
  if ((NAMESPACES as readonly string[]).includes(key)) return namespaceDeclarations(key as Namespace);
  return `${FLOW}\n\nFunctions: ${CAPABILITIES.map((entry) => entry.path).join(", ")}.\nhelp('flow' | 'kiln' | 'sprite' | 'studio' | 'types' | 'errors') for details.`;
};
