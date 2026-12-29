import { execFile } from "node:child_process";
import { existsSync } from "node:fs";
import { promisify } from "node:util";

import type { Config } from "./config.ts";
import { ToolError } from "./errors.ts";
import { confineOptional, confinePath } from "./paths.ts";

const execFileAsync = promisify(execFile);
const SPRITE_TIMEOUT_MS = 5 * 60 * 1000;

export interface SpriteMetrics {
  readonly cmd: string;
  readonly out: string;
  readonly width: number;
  readonly height: number;
  readonly ms: number;
  readonly sha256: string;
  readonly [key: string]: unknown;
}

const runSprite = async (config: Config, args: readonly string[]): Promise<SpriteMetrics> => {
  if (!existsSync(config.sprite)) {
    throw new ToolError(
      "MissingBinary",
      `spritekiln is not built at ${config.sprite}; build it with sh spritekiln/scripts/blood.sh from the repo root or sh ../spritekiln/scripts/blood.sh from mcp/.`,
    );
  }
  try {
    const { stdout } = await execFileAsync(config.sprite, [...args], {
      killSignal: "SIGKILL",
      maxBuffer: 8 * 1024 * 1024,
      timeout: SPRITE_TIMEOUT_MS,
    });
    const line = stdout.trim().split("\n").at(-1) ?? "";
    try {
      return JSON.parse(line) as SpriteMetrics;
    } catch {
      throw new ToolError("SpriteFailed", `spritekiln printed no JSON metrics: ${line.slice(0, 200)}`);
    }
  } catch (error) {
    if (error instanceof ToolError) throw error;
    const err = error as NodeJS.ErrnoException & {
      code?: number | string;
      stderr?: string;
      killed?: boolean;
      message?: string;
    };
    const code = (err as { code?: number | string }).code;
    if (err.killed) throw new ToolError("TimeoutExceeded", "spritekiln did not finish in time.");
    const stderr = (err.stderr ?? "").trim().split("\n").at(-1) ?? "";
    const detail = stderr || err.message || "no message";
    const kind = code === 2 ? "BadInput" : "SpriteFailed";
    throw new ToolError(kind, `spritekiln failed: ${detail}`);
  }
};

export interface CutoutOptions {
  readonly bg?: string | undefined;
  readonly tol?: number | undefined;
  readonly trim?: boolean | undefined;
  readonly hard?: boolean | undefined;
  readonly margin?: number | undefined;
  readonly silhouette?: string | undefined;
}

export const spriteCutout = async (
  config: Config,
  input: string,
  output: string,
  options: CutoutOptions = {},
): Promise<SpriteMetrics> => {
  const inPath = confinePath(config, input, "input", { mustExist: true });
  const outPath = confinePath(config, output, "output");
  const args = ["cutout", inPath, outPath];
  if (options.bg !== undefined) args.push("--bg", options.bg);
  if (options.tol !== undefined) args.push("--tol", String(options.tol));
  if (options.trim === true) args.push("--trim");
  if (options.hard === true) args.push("--hard");
  if (options.margin !== undefined) args.push("--margin", String(options.margin));
  if (options.silhouette !== undefined) {
    args.push("--silhouette", confinePath(config, options.silhouette, "silhouette"));
  }
  return runSprite(config, args);
};

export interface GridOptions {
  readonly cell?: number | undefined;
  readonly size?: string | undefined;
  readonly mode?: "nearest" | "mode" | undefined;
}

export const spriteGrid = async (
  config: Config,
  input: string,
  output: string,
  options: GridOptions = {},
): Promise<SpriteMetrics> => {
  const inPath = confinePath(config, input, "input", { mustExist: true });
  const outPath = confinePath(config, output, "output");
  const args = ["grid", inPath, outPath];
  if (options.cell !== undefined) args.push("--cell", String(options.cell));
  if (options.size !== undefined) args.push("--size", options.size);
  if (options.mode !== undefined) args.push("--mode", options.mode);
  return runSprite(config, args);
};

export interface PaletteOptions {
  readonly colors?: number | undefined;
  readonly palette?: string | undefined;
  readonly dither?: "none" | "bayer4" | undefined;
}

export const spritePalette = async (
  config: Config,
  input: string,
  output: string,
  options: PaletteOptions = {},
): Promise<SpriteMetrics> => {
  const inPath = confinePath(config, input, "input", { mustExist: true });
  const outPath = confinePath(config, output, "output");
  const args = ["palette", inPath, outPath];
  if (options.colors !== undefined) args.push("--colors", String(options.colors));
  if (options.palette !== undefined) {
    const isHex = options.palette.startsWith("#");
    const palette = isHex ? options.palette : confinePath(config, options.palette, "palette", { mustExist: true });
    args.push("--palette", palette);
  }
  if (options.dither !== undefined) args.push("--dither", options.dither);
  return runSprite(config, args);
};

export const spriteSeamless = async (
  config: Config,
  input: string,
  output: string,
  options: { readonly blend?: number | undefined } = {},
): Promise<SpriteMetrics> => {
  const inPath = confinePath(config, input, "input", { mustExist: true });
  const outPath = confinePath(config, output, "output");
  const args = ["seamless", inPath, outPath];
  if (options.blend !== undefined) args.push("--blend", String(options.blend));
  return runSprite(config, args);
};

export const spriteNormal = async (
  config: Config,
  input: string,
  output: string,
  options: { readonly strength?: number | undefined } = {},
): Promise<SpriteMetrics> => {
  const inPath = confinePath(config, input, "input", { mustExist: true });
  const outPath = confinePath(config, output, "output");
  const args = ["normal", inPath, outPath];
  if (options.strength !== undefined) args.push("--strength", String(options.strength));
  return runSprite(config, args);
};

export const spriteAtlas = async (
  config: Config,
  output: string,
  manifest: string,
  files: readonly string[],
  options: { readonly pad?: number | undefined; readonly cols?: number | undefined } = {},
): Promise<SpriteMetrics> => {
  if (files.length === 0) throw new ToolError("BadInput", "atlas needs at least one file.");
  const outPath = confinePath(config, output, "output");
  const manifestPath = confinePath(config, manifest, "manifest");
  const inputs = files.map((file, index) => confinePath(config, file, `files[${index}]`, { mustExist: true }));
  const args = ["atlas", outPath, manifestPath, ...inputs];
  if (options.pad !== undefined) args.push("--pad", String(options.pad));
  if (options.cols !== undefined) args.push("--cols", String(options.cols));
  return runSprite(config, args);
};

export const spritePbr = async (
  config: Config,
  input: string,
  outDir: string,
  options: { readonly strength?: number | undefined } = {},
): Promise<SpriteMetrics> => {
  const inPath = confinePath(config, input, "input", { mustExist: true });
  const dirPath = confinePath(config, outDir, "outDir");
  const args = ["pbr", inPath, dirPath];
  if (options.strength !== undefined) args.push("--strength", String(options.strength));
  return runSprite(config, args);
};

export const spriteSheet = async (
  config: Config,
  output: string,
  files: readonly string[],
  options: { readonly cols?: number | undefined; readonly tile?: number | undefined } = {},
): Promise<SpriteMetrics> => {
  if (files.length === 0) throw new ToolError("BadInput", "sheet needs at least one file.");
  const outPath = confinePath(config, output, "output");
  const inputs = files.map((file, index) => confinePath(config, file, `files[${index}]`, { mustExist: true }));
  const args = ["sheet", outPath, ...inputs];
  if (options.cols !== undefined) args.push("--cols", String(options.cols));
  if (options.tile !== undefined) args.push("--tile", String(options.tile));
  return runSprite(config, args);
};

export const spriteThumb = async (
  config: Config,
  input: string,
  output: string,
  options: { readonly max?: number | undefined } = {},
): Promise<SpriteMetrics> => {
  const inPath = confinePath(config, input, "input", { mustExist: true });
  const outPath = confinePath(config, output, "output");
  const args = ["thumb", inPath, outPath];
  if (options.max !== undefined) args.push("--max", String(options.max));
  return runSprite(config, args);
};

export { confineOptional };
