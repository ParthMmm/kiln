# kiln declarations

Generated from `src/catalog.ts`. Programs passed to `execute` are plain JavaScript with top-level `await` and `return`.

```ts
type ApproveOptions = {
  /** Accept this drawn picture id as approved */
  accept?: string;
};
type AtlasOptions = {
  /** Fixed columns; omit for shelf packing */
  cols?: number;
  /** Transparent padding between frames (default 1) */
  pad?: number;
};
type CutoutOptions = {
  /** auto, white, black, magenta or #RRGGBB (default auto) */
  bg?: string;
  /** Hard matte at the flood threshold instead of soft edge alpha */
  hard?: boolean;
  /** Margin kept around the trimmed object */
  margin?: number;
  /** Write a silhouette mask PNG here */
  silhouette?: string;
  /** Backdrop colour tolerance 0-255 (default 24) */
  tol?: number;
  /** Crop to the object's bounding box */
  trim?: boolean;
};
type DrawInput = string | Record<string, unknown>;
type GridOptions = {
  /** Integer cell size to snap, as an alternative to size */
  cell?: number;
  /** nearest center sample or mode majority colour (default nearest) */
  mode?: "nearest" | "mode";
  /** Output size WIDTHxHEIGHT */
  size?: string;
};
type NormalOptions = {
  /** Relief strength (default 2.0) */
  strength?: number;
};
type PaletteOptions = {
  /** Number of palette colours (default 16 with a palette image) */
  colors?: number;
  /** Ordered dither (default none) */
  dither?: "none" | "bayer4";
  /** Reference picture path or comma-separated #RRGGBB list */
  palette?: string;
};
type PbrOptions = {
  /** Normal map relief strength (default 2.0) */
  strength?: number;
};
type PieceInput = {
  /** How to make it again, such as kiln again ID */
  again?: string;
  /** Any JSON value */
  facts?: unknown;
  id?: string;
  /** Any JSON value */
  inputs?: unknown;
  /** Existing picture to register */
  path: string;
  /** Piece folder name under ~/.local/share/pieces */
  piece: string;
  recipe?: string;
  /** Tool that made it (default kiln-mcp) */
  tool?: string;
  version?: string;
};
type PieceOption = {
  /** Piece folder name under ~/.local/share/pieces */
  piece?: string;
};
type RunOptions = Record<string, unknown>;
type SeamlessOptions = {
  /** Seam crossfade fraction (default 0.18) */
  blend?: number;
};
type SheetOptions = {
  /** Columns (default ceil(sqrt(n))) */
  cols?: number;
  /** Tile size in px (default 256) */
  tile?: number;
};
type StopOptions = {
  /** Stop all jobs and the worker */
  all?: boolean;
};
type TasteOptions = {
  /** Minimum trust level (default fact) */
  minTrust?: "fact" | "guess" | "out";
};
type ThumbOptions = {
  /** Longest side in px (default 512) */
  max?: number;
};
type VerdictInput = {
  /** Picture path whose SHA-256 keys the verdict */
  asset: string;
  kind?: string;
  piece?: string;
  /** Optional exact quote; must match why */
  quoted?: string;
  reasons?: string[];
  /** Only speech is accepted; defaults to speech */
  source?: "speech";
  tool?: string;
  verdict: "keep" | "maybe" | "reject" | "unjudged";
  /** the person's exact quoted words; never paraphrased */
  why: string;
};
type WarmOptions = {
  /** How long to keep the models warm, such as 15m */
  for?: string;
  /** Recipe to load; all when omitted */
  recipe?: string;
};
type Held = {
  checked: number;
  held: number;
  sure: number;
  trust: "fact" | "guess" | "out";
};
type KilnEvent = {
  event: string;
  /** Any JSON value */
  facts?: unknown;
  file?: string;
  files?: string[];
  height?: number;
  id?: string;
  kind?: string;
  message?: string;
  recipe?: string;
  seconds?: number;
  seed?: number;
  width?: number;
};
type PieceResult = {
  lineage: string;
  path: string;
  piece?: { folder: string; name: string; note: string; picture: string };
  sha256: string;
};
type RecipesOut = (Record<string, unknown>)[] | Record<string, unknown>;
type SpriteMetrics = {
  cmd: string;
  height: number;
  ms: number;
  out: string;
  sha256: string;
  width: number;
};
type TasteLine = {
  feature: string;
  kept: number;
  kind: "lora" | "other";
  n: number;
  no: number;
  score: number;
  sure: boolean;
  together: string[];
  trust: "fact" | "guess" | "out";
  yes: number;
};
type TasteReport = {
  approves: false;
  at: string;
  average: number;
  cases: number;
  halfLifeDays: number;
  lines: TasteLine[];
  minTrust: "fact" | "guess" | "out";
  sources: { creative: number };
  trust: { lora: Held; other: Held };
};
type VerdictResult = {
  ok?: boolean;
  row?: Record<string, unknown>;
};
type WorkflowInfo = {
  description: string;
  inputs: Record<string, string>;
  name: string;
};
type WorkflowResult = {
  dir: string;
  workflow: string;
};

declare namespace kiln {
  /** Lists Kiln's recipes, or one recipe in full including the options it supports. */
  function recipes(name?: string): Promise<RecipesOut>;
  /** Checks what Kiln needs on this machine and the commands that fix missing pieces. */
  function doctor(recipe?: string): Promise<Record<string, unknown>>;
  /** Draws with Kiln from a prompt string or a JSON job; options.piece registers the output in ~/.local/share/pieces/<piece>/ and appends lineage keyed by its SHA-256. */
  function draw(input: DrawInput, options?: PieceOption): Promise<KilnEvent>;
  /** Queues a Kiln draw job with --detach and returns its ids at once; collect them with kiln.wait or kiln.result. */
  function submit(input: DrawInput): Promise<{ id?: string; ids: string[] }>;
  /** Waits for detached Kiln jobs and returns the files they saved. */
  function wait(ids: string[]): Promise<{ ids: string[]; paths: string[] }>;
  /** A job's state now: done/failed from done/ID.json, or running/waiting from kiln status. */
  function result(id: string): Promise<{ id: string; path?: string; result?: Record<string, unknown>; state: string }>;
  /** Draws a recorded Kiln picture again from its ledger row, optionally with changes such as seed, steps or recipe; options.detach queues it. */
  function again(id: string, options?: RunOptions): Promise<Record<string, unknown>>;
  /** Checks the approved picture of each recipe again, or accepts a drawn picture with options.accept. */
  function approved(recipes?: string[], options?: ApproveOptions): Promise<Record<string, unknown>>;
  /** Runs a Kiln DGL script, or lists its inputs with options.list. options.set replaces script variables. */
  function run(script: string, options?: RunOptions): Promise<Record<string, unknown>>;
  /** Whether Kiln's worker is warm, what it runs and what waits. */
  function status(): Promise<Record<string, unknown>>;
  /** Stops Kiln jobs by id, or all jobs and the worker with options.all. */
  function stop(ids?: string[], options?: StopOptions): Promise<Record<string, unknown>>;
  /** Loads Kiln's models now, optionally for one recipe and a duration such as 15m. */
  function warm(options?: WarmOptions): Promise<Record<string, unknown>>;
  /** Draws one prompt and seed with each LoRA try spec (--try FILE=0.2 or a + mix) and returns the sheet JSON. */
  function sheet(prompt: string, options: RunOptions): Promise<Record<string, unknown>>;
  /** Upscales existing Kiln pictures without drawing, returning the new files or ids with options.detach. */
  function upscale(pictures: string | string[], options?: RunOptions): Promise<Record<string, unknown>>;
  /** Runs one of the 14 named pixel-art workflows (the ComfyUI workflow replacements) with its params. */
  function workflow(name: string, params?: Record<string, unknown>): Promise<WorkflowResult>;
  /** Lists the 14 named pixel-art workflows with their descriptions and inputs. */
  function workflows(): Promise<WorkflowInfo[]>;
}

declare namespace sprite {
  /** Border flood-fill and soft or hard alpha matte cutout, optional silhouette PNG and tight trim. Pure Blood, zero GPU. */
  function cutout(input: string, output: string, options?: CutoutOptions): Promise<SpriteMetrics>;
  /** Pixel-grid snapping or integer downscale with majority/mode or center-sample per cell, zero blur. */
  function grid(input: string, output: string, options: GridOptions): Promise<SpriteMetrics>;
  /** Deterministic median-cut quantization or locked palette remap with optional Bayer 4x4 ordered dither. */
  function palette(input: string, output: string, options: PaletteOptions): Promise<SpriteMetrics>;
  /** Wrap-around offset seam-blending to make a tileable texture, with an edge continuity metric. */
  function seamless(input: string, output: string, options?: SeamlessOptions): Promise<SpriteMetrics>;
  /** Scharr luminance-height to tangent-space RGB normal map PNG. */
  function normal(input: string, output: string, options?: NormalOptions): Promise<SpriteMetrics>;
  /** Deterministic spritesheet atlas packer writing a packed PNG and a JSON frame/bounds/pivot manifest. */
  function atlas(output: string, manifest: string, files: string[], options?: AtlasOptions): Promise<SpriteMetrics>;
  /** Writes basecolor.png, normal.png, height.png, roughness.png and ao.png from an albedo picture into outDir. */
  function pbr(input: string, outDir: string, options?: PbrOptions): Promise<SpriteMetrics>;
  /** Fast contact sheet PNG from pictures, with columns and tile size. */
  function sheet(output: string, files: string[], options?: SheetOptions): Promise<SpriteMetrics>;
  /** Fast thumbnail PNG/JPEG with the longest side bounded by options.max. */
  function thumb(input: string, output: string, options?: ThumbOptions): Promise<SpriteMetrics>;
}

declare namespace studio {
  /** Registers a picture in ~/.local/share/pieces/<piece>/picture.png + picture.json and appends ~/.local/share/creative/lineage.jsonl keyed by SHA-256. */
  function piece(input: PieceInput): Promise<PieceResult>;
  /** Read-only taste report from ~/.local/share/creative/verdicts.jsonl with trust gating; never approves anything or writes. */
  function taste(options?: TasteOptions): Promise<TasteReport>;
  /** Records the person's verdict from speech only, with exact quoted words in why, delegating to the review CLI. Agents can never paraphrase or auto-approve. */
  function recordVerdict(input: VerdictInput): Promise<VerdictResult>;
}

/** Text about 'flow', 'kiln', 'sprite', 'studio', 'types' or 'errors'. */
declare function help(topic?: string): string;
```
