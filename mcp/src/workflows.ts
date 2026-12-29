import { mkdir, mkdtemp } from "node:fs/promises";
import path from "node:path";

import type { Config } from "./config.ts";
import { ToolError } from "./errors.ts";
import { kilnDraw } from "./kiln.ts";
import { confinePath } from "./paths.ts";
import {
  spriteAtlas,
  spriteCutout,
  spriteGrid,
  spriteNormal,
  spritePalette,
  spriteSeamless,
} from "./sprite.ts";

type Json = Record<string, unknown>;

export interface WorkflowInfo {
  readonly name: string;
  readonly description: string;
  readonly inputs: Record<string, string>;
}

const PIXEL_LORA = "limbicnation_klein4b_pixel_art.fixmod.safetensors";

const pixelLoras = (lora: unknown, strength: unknown): Array<Record<string, unknown>> => {
  const file = typeof lora === "string" && lora !== "" ? lora : PIXEL_LORA;
  const weight = typeof strength === "number" && Number.isFinite(strength) ? strength : 0.85;
  return weight > 0 ? [{ file, strength: weight }] : [];
};

const check = (name: string, params: Json, allowed: readonly string[]): void => {
  const unknown = Object.keys(params).filter((key) => !allowed.includes(key));
  if (unknown.length > 0) {
    throw new ToolError(
      "InvalidArguments",
      `workflow ${name}: unknown params: ${unknown.join(", ")}`,
      allowed.slice(0, 12),
    );
  }
};

const text = (params: Json, key: string, fallback?: string): string => {
  const value = params[key];
  if (typeof value === "string" && value !== "") return value;
  if (fallback !== undefined) return fallback;
  throw new ToolError("InvalidArguments", `workflow param '${key}' must be a non-empty string.`);
};

const optText = (params: Json, key: string): string | undefined => {
  const value = params[key];
  return typeof value === "string" && value !== "" ? value : undefined;
};

const optNumber = (params: Json, key: string, fallback: number): number => {
  const value = params[key];
  return typeof value === "number" && Number.isFinite(value) ? value : fallback;
};

const number = (params: Json, key: string, fallback: number): number => optNumber(params, key, fallback);

const fit = (w: number, h: number, longest: number): [number, number] => {
  const side = Math.max(w, h, 1);
  if (side <= longest) return [w, h];
  const ow = Math.max(1, Math.round((w * longest) / side));
  const oh = Math.max(1, Math.round((h * longest) / side));
  return [ow, oh];
};

const makeDir = async (config: Config): Promise<string> => {
  await mkdir(config.home, { recursive: true });
  return mkdtemp(path.join(config.home, "wf-"));
};

const gridMode = (method: unknown): "nearest" | "mode" => {
  if (typeof method === "string" && method.toLowerCase() === "nearest") return "nearest";
  return "mode";
};

const normalizeDither = (value: unknown): "none" | "bayer4" => {
  if (typeof value !== "string" || value === "" || value === "none") return "none";
  if (value === "bayer4" || value === "bayer-4" || value === "bayer-2" || value === "bayer-8" || value === "floyd-steinberg") {
    return "bayer4";
  }
  throw new ToolError("InvalidArguments", `dither must be none, bayer4 or floyd-steinberg, not ${value}`);
};

const draw = async (
  config: Config,
  dir: string,
  job: Json,
  piece?: string,
): Promise<Record<string, unknown>> => {
  const done = await kilnDraw(config, job, piece === undefined ? {} : { piece });
  if (typeof done.file !== "string") {
    throw new ToolError("JobFailed", "kiln draw completed without a picture file.");
  }
  return done;
};

const pngW = (m: Json): number => Number(m.width);
const pngH = (m: Json): number => Number(m.height);

const runPixelProp = async (config: Config, dir: string, params: Json) => {
  check("pixel-prop", params, [
    "prompt", "style", "sizes", "colors", "palette_image", "method", "seed", "lora", "lora_strength",
    "recipe", "style_prefix", "width", "height", "steps", "cfg",
  ]);
  const prompt = text(params, "prompt");
  const style = text(
    params,
    "style",
    "pixel-art prop, seen from the front and slightly above, flat neutral light, no ground, no base, no shadow, plain grey backdrop, $prompt",
  );
  const full = style.includes("$prompt") ? style.replace("$prompt", prompt) : `${style} ${prompt}`;
  const recipe = text(params, "recipe", "flux2-klein-4b");
  const raw = await draw(config, dir, {
    prompt: full,
    recipe,
    width: number(params, "width", 1024),
    height: number(params, "height", 1024),
    steps: number(params, "steps", 4),
    cfg: number(params, "cfg", 1.0),
    ...(typeof params.seed === "number" ? { seed: params.seed } : {}),
    loras: pixelLoras(params.lora, params.lora_strength),
  });
  const cutout = await spriteCutout(config, String(raw.file), path.join(dir, "cutout.png"), {
    bg: "auto",
    trim: true,
  });
  const sizes = Array.isArray(params.sizes)
    ? params.sizes.filter((one): one is number => typeof one === "number" && one > 0)
    : [128, 256, 384];
  if (sizes.length === 0) throw new ToolError("InvalidArguments", "pixel-prop sizes must hold positive numbers.");
  const colors = number(params, "colors", 64);
  const paletteImage = optText(params, "palette_image");
  const mode = gridMode(params.method ?? "median");
  const outputs: Json[] = [];
  for (const size of sizes) {
    const [gw, gh] = fit(pngW(cutout), pngH(cutout), size);
    const gridded = await spriteGrid(config, String(cutout.out), path.join(dir, `prop-${size}-grid.png`), {
      size: `${gw}x${gh}`,
      mode,
    });
    const remapped = await spritePalette(config, String(gridded.out), path.join(dir, `prop-${size}.png`), {
      ...(paletteImage
        ? { palette: confinePath(config, paletteImage, "palette_image", { mustExist: true }), colors }
        : { colors }),
      dither: "none",
    });
    outputs.push({ size, grid: gridded, palette: remapped, file: remapped.out });
  }
  return { raw, cutout, outputs, file: outputs[0]?.file, files: outputs.map((one) => one.file) };
};

const runPixelSprite = async (config: Config, dir: string, params: Json) => {
  check("pixel-sprite", params, [
    "prompt", "style", "seed", "art_width", "art_height", "colors", "lora", "lora_strength",
    "recipe", "width", "height", "steps",
  ]);
  const prompt = text(params, "prompt");
  const style = text(
    params,
    "style",
    "hand-painted pixel-art prop, warm evening light, grey backdrop. $prompt",
  );
  const full = style.includes("$prompt") ? style.replace("$prompt", prompt) : `${style} ${prompt}`;
  const raw = await draw(config, dir, {
    prompt: full,
    recipe: text(params, "recipe", "flux2-klein-4b"),
    width: number(params, "width", 1024),
    height: number(params, "height", 1024),
    steps: number(params, "steps", 4),
    ...(typeof params.seed === "number" ? { seed: params.seed } : {}),
    loras: pixelLoras(params.lora, params.lora_strength),
  });
  const cutout = await spriteCutout(config, String(raw.file), path.join(dir, "cutout.png"), {
    bg: "auto",
    trim: true,
  });
  const w = number(params, "art_width", 256);
  const h = number(params, "art_height", 256);
  const gridded = await spriteGrid(config, String(cutout.out), path.join(dir, "sprite-grid.png"), {
    size: `${w}x${h}`,
    mode: "mode",
  });
  const palette = await spritePalette(config, String(gridded.out), path.join(dir, "sprite.png"), {
    colors: number(params, "colors", 48),
    dither: "none",
  });
  return { raw, cutout, grid: gridded, palette, sprite: palette.out, file: palette.out };
};

const runPixelStyleMatch = async (config: Config, dir: string, params: Json) => {
  check("pixel-style-match", params, [
    "content", "style", "prompt", "seed", "pixel_scale", "lora", "lora_strength", "recipe", "colors",
  ]);
  const content = confinePath(config, text(params, "content"), "content", { mustExist: true });
  const stylePath = optText(params, "style");
  const style = stylePath ? confinePath(config, stylePath, "style", { mustExist: true }) : undefined;
  const prompt = text(
    params,
    "prompt",
    "Redraw the same shapes and composition as the content image in hand-painted pixel art.",
  );
  const raw = await draw(config, dir, {
    prompt,
    recipe: text(params, "recipe", "flux2-klein-4b"),
    image: content,
    strength: 0.65,
    ...(typeof params.seed === "number" ? { seed: params.seed } : {}),
    loras: pixelLoras(params.lora, params.lora_strength),
  });
  const scale = Math.max(1, Math.round(number(params, "pixel_scale", 2)));
  const gridded = await spriteGrid(config, String(raw.file), path.join(dir, "grid.png"), {
    cell: scale,
    mode: "mode",
  });
  let final: Json = gridded;
  if (style !== undefined) {
    final = await spritePalette(config, String(gridded.out), path.join(dir, "style-match.png"), {
      palette: style,
      colors: number(params, "colors", 48),
      dither: "none",
    });
  }
  return { raw, grid: gridded, result: final, file: final.out };
};

const runPixelCutout = async (config: Config, dir: string, params: Json) => {
  check("pixel-cutout", params, [
    "image", "mode", "tolerance", "margin", "trim", "tol", "silhouette", "hard",
  ]);
  const image = confinePath(config, text(params, "image"), "image", { mustExist: true });
  const tolerance = optNumber(params, "tolerance", 0.08);
  const tol = typeof params.tol === "number" ? params.tol : Math.max(0, Math.min(255, Math.round(tolerance * 255)));
  const mode = optText(params, "mode") ?? "auto";
  const bg = ["white", "black", "magenta"].includes(mode) || mode.startsWith("#") ? mode : "auto";
  const margin = Math.max(0, Math.round(number(params, "margin", 2)));
  const silhouette = optText(params, "silhouette");
  const metrics = await spriteCutout(config, image, path.join(dir, "cutout.png"), {
    bg,
    tol,
    trim: params.trim !== false,
    margin,
    hard: params.hard === true,
    ...(silhouette ? { silhouette: confinePath(config, silhouette, "silhouette") } : {}),
  });
  return { image, cutout: metrics, file: metrics.out };
};

const runPixelTexture = async (config: Config, dir: string, params: Json) => {
  check("pixel-texture", params, [
    "prompt", "seed", "art_width", "art_height", "colors", "lora", "lora_strength", "recipe", "width", "height",
  ]);
  const prompt = text(params, "prompt");
  const full = `seamless tileable top-down texture, $prompt`;
  const raw = await draw(config, dir, {
    prompt: full,
    recipe: text(params, "recipe", "flux2-klein-4b"),
    width: number(params, "width", 1024),
    height: number(params, "height", 1024),
    steps: 4,
    ...(typeof params.seed === "number" ? { seed: params.seed } : {}),
    loras: pixelLoras(params.lora, params.lora_strength),
  });
  const seamless = await spriteSeamless(config, String(raw.file), path.join(dir, "seamless.png"), {
    blend: 0.18,
  });
  const gridded = await spriteGrid(config, String(seamless.out), path.join(dir, "tile-grid.png"), {
    size: `${number(params, "art_width", 128)}x${number(params, "art_height", 128)}`,
    mode: "mode",
  });
  const palette = await spritePalette(config, String(gridded.out), path.join(dir, "tile.png"), {
    colors: number(params, "colors", 32),
    dither: "none",
  });
  return { raw, seamless, grid: gridded, palette, tile: palette.out, file: palette.out };
};

const runPixelGrid = async (config: Config, dir: string, params: Json) => {
  check("pixel-grid", params, [
    "image", "mode", "width", "height", "scale", "cell", "method", "mode_name",
  ]);
  const image = confinePath(config, text(params, "image"), "image", { mustExist: true });
  const method = gridMode(params.method ?? "dominant");
  const cell = typeof params.cell === "number" ? params.cell : typeof params.scale === "number" ? params.scale : 0;
  const options =
    cell > 0
      ? { cell: Math.max(1, Math.round(cell)), mode: method }
      : {
          size: `${number(params, "width", 640)}x${number(params, "height", 360)}`,
          mode: method,
        };
  const metrics = await spriteGrid(config, image, path.join(dir, "grid.png"), options);
  return { grid: metrics, file: metrics.out };
};

const runPixelPalette = async (config: Config, dir: string, params: Json) => {
  check("pixel-palette", params, ["image", "palette_image", "colors", "dither"]);
  const image = confinePath(config, text(params, "image"), "image", { mustExist: true });
  const paletteImage = optText(params, "palette_image");
  const palette = paletteImage ? confinePath(config, paletteImage, "palette_image", { mustExist: true }) : undefined;
  const metrics = await spritePalette(config, image, path.join(dir, "palette.png"), {
    colors: number(params, "colors", 48),
    ...(palette ? { palette } : {}),
    dither: normalizeDither(params.dither),
  });
  return { palette: metrics, file: metrics.out };
};

const runPixelBoard = async (config: Config, dir: string, params: Json) => {
  check("pixel-board", params, [
    "render", "swatches", "key", "prompt", "seed", "lora_strength", "lora", "recipe",
    "art_width", "art_height", "colors",
  ]);
  const render = confinePath(config, text(params, "render"), "render", { mustExist: true });
  const swatchesText = optText(params, "swatches");
  const swatches = swatchesText ? confinePath(config, swatchesText, "swatches", { mustExist: true }) : undefined;
  const keyText = optText(params, "key");
  const key = keyText ? confinePath(config, keyText, "key", { mustExist: true }) : undefined;
  const prompt = text(
    params,
    "prompt",
    "Paint over the render in hand-painted pixel art. Keep the same shapes, layout and camera. Match the textures and palette of the reference style images.",
  );
  const full = swatches || key ? `${prompt} References: ${[swatches, key].filter(Boolean).join(", ")}.` : prompt;
  const raw = await draw(config, dir, {
    prompt: full,
    recipe: text(params, "recipe", "flux2-klein-4b"),
    image: render,
    strength: 0.55,
    ...(typeof params.seed === "number" ? { seed: params.seed } : {}),
    loras: pixelLoras(params.lora, params.lora_strength),
  });
  const gridded = await spriteGrid(config, String(raw.file), path.join(dir, "board-grid.png"), {
    size: `${number(params, "art_width", 640)}x${number(params, "art_height", 360)}`,
    mode: "mode",
  });
  let final: Json = gridded;
  if (swatches !== undefined) {
    final = await spritePalette(config, String(gridded.out), path.join(dir, "board.png"), {
      palette: swatches,
      colors: number(params, "colors", 48),
      dither: "none",
    });
  }
  return { raw, grid: gridded, result: final, file: final.out };
};

const runPixelBoardMasked = async (config: Config, dir: string, params: Json) => {
  check("pixel-board-masked", params, [
    "render", "mask", "grow", "feather", "context", "paint_size", "max_scale", "prompt", "seed",
    "denoise", "steps", "lora_strength", "lora", "swatches", "key", "recipe", "grid", "art_width", "art_height",
  ]);
  const render = confinePath(config, text(params, "render"), "render", { mustExist: true });
  const mask = confinePath(config, text(params, "mask"), "mask", { mustExist: true });
  const swatchesText = optText(params, "swatches");
  const swatches = swatchesText ? confinePath(config, swatchesText, "swatches", { mustExist: true }) : undefined;
  const keyText = optText(params, "key");
  const key = keyText ? confinePath(config, keyText, "key", { mustExist: true }) : undefined;
  const prompt = text(
    params,
    "prompt",
    "Paint the masked area in hand-painted pixel art matching the surrounding render's light, line and clusters.",
  );
  const full = swatches || key ? `${prompt} References: ${[swatches, key].filter(Boolean).join(", ")}.` : prompt;
  const raw = await draw(config, dir, {
    prompt: full,
    recipe: text(params, "recipe", "flux2-klein-4b"),
    image: render,
    mask,
    strength: number(params, "denoise", 1),
    steps: number(params, "steps", 4),
    ...(typeof params.seed === "number" ? { seed: params.seed } : {}),
    loras: pixelLoras(params.lora, params.lora_strength),
  });
  let grid: Json | undefined;
  if (params.grid === true) {
    grid = await spriteGrid(config, String(raw.file), path.join(dir, "masked-grid.png"), {
      size: `${number(params, "art_width", 640)}x${number(params, "art_height", 360)}`,
      mode: "mode",
    });
  }
  return { raw, masked: raw, ...(grid ? { grid } : {}), file: raw.file };
};

const runPixelNormalMap = async (config: Config, dir: string, params: Json) => {
  check("pixel-normal-map", params, [
    "image", "inflate", "detail", "convention", "strength",
  ]);
  const image = confinePath(config, text(params, "image"), "image", { mustExist: true });
  const strength = typeof params.strength === "number" ? params.strength : 2.0;
  const metrics = await spriteNormal(config, image, path.join(dir, "normal.png"), { strength });
  return { normal: metrics, file: metrics.out, strength };
};

const runPixelAtlas = async (config: Config, dir: string, params: Json) => {
  check("pixel-atlas", params, [
    "prompt0", "prompt1", "prompt2", "prompt3",
    "seed0", "seed1", "seed2", "seed3",
    "cell_width", "cell_height", "colors", "lora", "lora_strength", "recipe",
  ]);
  const defaults = [
    "a mossy boulder",
    "a small wooden lantern post",
    "a clump of ferns with mushrooms",
    "a cut log with growth rings",
  ];
  const cellW = number(params, "cell_width", 64);
  const cellH = number(params, "cell_height", 64);
  const colors = number(params, "colors", 32);
  const frames: string[] = [];
  const props: Json[] = [];
  for (let i = 0; i < 4; i += 1) {
    const prompt = text(params, `prompt${i}`, defaults[i]!);
    const full = `hand-painted pixel-art prop, flat neutral light, no ground, plain grey backdrop. ${prompt}`;
    const seed = params[`seed${i}`];
    const raw = await draw(config, dir, {
      prompt: full,
      recipe: text(params, "recipe", "flux2-klein-4b"),
      width: 1024,
      height: 1024,
      steps: 4,
      ...(typeof seed === "number" ? { seed } : {}),
      loras: pixelLoras(params.lora, params.lora_strength),
    });
    const cutout = await spriteCutout(config, String(raw.file), path.join(dir, `c${i}-cutout.png`), {
      bg: "auto",
      trim: true,
    });
    const gridded = await spriteGrid(config, String(cutout.out), path.join(dir, `c${i}-grid.png`), {
      size: `${cellW}x${cellH}`,
      mode: "mode",
    });
    const paletted = await spritePalette(config, String(gridded.out), path.join(dir, `c${i}.png`), {
      colors,
      dither: "none",
    });
    frames.push(String(paletted.out));
    props.push({ raw, cutout, grid: gridded, palette: paletted, file: paletted.out });
  }
  const atlas = await spriteAtlas(
    config,
    path.join(dir, "atlas.png"),
    path.join(dir, "atlas.json"),
    frames,
    { pad: 1, cols: 4 },
  );
  return { props, frames, atlas, file: atlas.out, manifest: atlas.manifest };
};

const runCutoutSilhouette = async (config: Config, dir: string, params: Json) => {
  check("cutout-silhouette", params, [
    "prompt", "style", "size", "seed", "threshold", "min_speck", "recipe", "width", "height",
  ]);
  const prompt = text(params, "prompt");
  const style = text(
    params,
    "style",
    "one flat solid dark shape on a plain light background, silhouette, $prompt",
  );
  const full = style.includes("$prompt") ? style.replace("$prompt", prompt) : `${style} ${prompt}`;
  const size = Math.max(64, Math.round(number(params, "size", 1024)));
  const raw = await draw(config, dir, {
    prompt: full,
    recipe: text(params, "recipe", "z-image-turbo"),
    width: size,
    height: number(params, "height", size),
    steps: 8,
    ...(typeof params.seed === "number" ? { seed: params.seed } : {}),
  });
  const threshold = optNumber(params, "threshold", 0.5);
  const tol = Math.max(1, Math.min(255, Math.round(threshold * 255)));
  const cutout = await spriteCutout(config, String(raw.file), path.join(dir, "cutout.png"), {
    bg: "auto",
    tol,
    trim: false,
    hard: true,
    silhouette: path.join(dir, "silhouette.png"),
  });
  return { raw, cutout, silhouette: path.join(dir, "silhouette.png"), file: cutout.out };
};

const runMaterialTexture = async (config: Config, dir: string, params: Json) => {
  check("material-texture", params, [
    "prompt", "size", "seed", "normal_map", "normal_strength", "recipe", "width", "height", "steps",
  ]);
  const prompt = text(params, "prompt");
  const size = Math.max(64, Math.round(number(params, "size", 1024) / 16) * 16);
  const raw = await draw(config, dir, {
    prompt: `seamless tileable top-down material texture, ${prompt}`,
    recipe: text(params, "recipe", "flux2-klein-4b"),
    width: size,
    height: number(params, "height", size),
    steps: number(params, "steps", 4),
    ...(typeof params.seed === "number" ? { seed: params.seed } : {}),
  });
  const tile = await spriteSeamless(config, String(raw.file), path.join(dir, "tile.png"), {
    blend: 0.18,
  });
  let normal: Json | undefined;
  if (params.normal_map === true) {
    normal = await spriteNormal(config, String(tile.out), path.join(dir, "normal.png"), {
      strength: number(params, "normal_strength", 1),
    });
  }
  return { raw, tile, seam: tile.seam, ...(normal ? { normal } : {}), file: tile.out };
};

const runZImageTurbo = async (config: Config, dir: string, params: Json) => {
  check("z-image-turbo", params, [
    "prompt", "width", "height", "steps", "seed", "negative", "cfg", "recipe",
  ]);
  const prompt = text(params, "prompt");
  const done = await draw(config, dir, {
    prompt,
    recipe: text(params, "recipe", "z-image-turbo"),
    width: number(params, "width", 1024),
    height: number(params, "height", 1024),
    steps: number(params, "steps", 8),
    cfg: number(params, "cfg", 1.0),
    ...(typeof params.negative === "string" && params.negative !== "" ? { negative: params.negative } : {}),
    ...(typeof params.seed === "number" ? { seed: params.seed } : {}),
  });
  return { raw: done, result: done, file: done.file };
};

interface Workflow {
  readonly description: string;
  readonly inputs: Record<string, string>;
  readonly run: (config: Config, dir: string, params: Json) => Promise<Json>;
}

export const WORKFLOWS: Record<string, Workflow> = {
  "pixel-prop": {
    description:
      "Pixel-art prop at several sizes from a klein draw: cutout, per-size grid snap and palette with N colours or a reference picture.",
    inputs: {
      prompt: "The object only, e.g. 'a red toadstool'.",
      style: "Style prefix; '$prompt' is replaced with prompt.",
      sizes: "Art sizes in px of the object's longest side (default [128, 256, 384]).",
      colors: "Colours per size (default 64).",
      palette_image: "Optional reference picture whose palette to lock.",
      method: "Grid sampling: mode (default) or nearest.",
      seed: "Random when absent.",
      lora: "Pixel LoRA file (default Limbicnation klein pixel art).",
      lora_strength: "LoRA strength (default 0.85).",
      recipe: "Kiln recipe (default flux2-klein-4b).",
    },
    run: runPixelProp,
  },
  "pixel-sprite": {
    description:
      "One transparent pixel-art sprite from a klein draw: cutout, grid to art size and median-cut palette.",
    inputs: {
      prompt: "The object only.",
      style: "Style prefix; '$prompt' is replaced with prompt.",
      art_width: "Art width in pixels (default 256).",
      art_height: "Art height in pixels (default 256).",
      colors: "Palette size (default 48).",
      seed: "Random when absent.",
      lora_strength: "LoRA strength (default 0.85).",
    },
    run: runPixelSprite,
  },
  "pixel-style-match": {
    description:
      "Redraw a content picture in pixel art with klein, grid it, and optionally lock colours to a style picture.",
    inputs: {
      content: "Picture to redraw (required).",
      style: "Optional style picture whose palette to lock.",
      prompt: "Edit instruction.",
      pixel_scale: "Source px per art px for the grid pass (default 2).",
      seed: "Random when absent.",
    },
    run: runPixelStyleMatch,
  },
  "pixel-cutout": {
    description:
      "Border flood-fill and soft/hard alpha cutout to a trimmed RGBA PNG, with optional silhouette. No diffusion.",
    inputs: {
      image: "Picture to cut out (required).",
      mode: "auto, white, black, magenta or #RRGGBB (default auto).",
      tolerance: "Backdrop tolerance 0-1 (default 0.08) or use tol 0-255.",
      margin: "Transparent margin kept around the object (default 2).",
      trim: "Crop to the object (default true).",
      silhouette: "Optional silhouette mask PNG path.",
    },
    run: runPixelCutout,
  },
  "pixel-texture": {
    description:
      "Seamless pixel-art texture tile from klein, wrap-seam blended, gridded and palettised, with seam metrics.",
    inputs: {
      prompt: "The surface, e.g. 'packed dirt path with roots and pebbles'.",
      art_width: "Tile width in art pixels (default 128).",
      art_height: "Tile height in art pixels (default 128).",
      colors: "Palette size (default 32).",
      seed: "Random when absent.",
      lora_strength: "LoRA strength (default 0.85).",
    },
    run: runPixelTexture,
  },
  "pixel-grid": {
    description: "Snap or downscale pixel art to a true grid with majority/mode or nearest sampling, zero blur.",
    inputs: {
      image: "Picture to snap (required).",
      width: "Art width for fixed-size snapping (default 640).",
      height: "Art height for fixed-size snapping (default 360).",
      scale: "Integer downscale factor.",
      cell: "Integer cell size (alternative to scale).",
      method: "mode (dominant/median/mean) or nearest.",
      mode: "fixed_size (default) or scale_factor.",
    },
    run: runPixelGrid,
  },
  "pixel-palette": {
    description: "Remap a picture to a reference picture's palette or N median-cut colours, with optional Bayer dither.",
    inputs: {
      image: "Picture to recolour (required).",
      palette_image: "Reference picture for the palette.",
      colors: "Colours (default 48).",
      dither: "none (default), bayer4 or floyd-steinberg (mapped to bayer4).",
    },
    run: runPixelPalette,
  },
  "pixel-board": {
    description:
      "Paint over a render with klein + pixel LoRA using optional swatches/key references, cut to a pixel grid and palette-locked to swatches.",
    inputs: {
      render: "Picture to paint over (required).",
      swatches: "Optional texture swatches reference.",
      key: "Optional style board reference.",
      prompt: "Edit instruction.",
      art_width: "Art width (default 640).",
      art_height: "Art height (default 360).",
      seed: "Random when absent.",
      lora_strength: "LoRA strength (default 0.85).",
    },
    run: runPixelBoard,
  },
  "pixel-board-masked": {
    description:
      "Masked paint-over with klein + pixel LoRA; pixels outside the mask stay byte for byte (kiln draw --image --mask). Optional grid cut.",
    inputs: {
      render: "Picture to edit (required).",
      mask: "Mask PNG of the same size; white paints, black stays (required).",
      prompt: "What the masked area should hold.",
      denoise: "Strength 0-1 (default 1).",
      steps: "Sampling steps (default 4).",
      seed: "Random when absent.",
      lora_strength: "LoRA strength (default 0.85).",
      swatches: "Optional swatches reference.",
      key: "Optional style board reference.",
      grid: "Also save a grid cut at art_width x art_height (default false).",
    },
    run: runPixelBoardMasked,
  },
  "pixel-normal-map": {
    description: "Model-free tangent-space normal map from a painted or transparent sprite via Scharr luminance height.",
    inputs: {
      image: "Picture (required).",
      strength: "Relief strength (default 2.0).",
      inflate: "Accepted for compatibility; silhouette roundness is not used by the Scharr pass.",
      detail: "Accepted for compatibility; strength defaults from detail when strength is absent.",
      convention: "opengl (default) or directx.",
    },
    run: runPixelNormalMap,
  },
  "pixel-atlas": {
    description:
      "Four prompted props drawn with klein, cut out, gridded, palettised and packed into one 4-column atlas PNG + JSON manifest.",
    inputs: {
      prompt0: "Prop 0 prompt.",
      prompt1: "Prop 1 prompt.",
      prompt2: "Prop 2 prompt.",
      prompt3: "Prop 3 prompt.",
      seed0: "Prop 0 seed.",
      seed1: "Prop 1 seed.",
      seed2: "Prop 2 seed.",
      seed3: "Prop 3 seed.",
      cell_width: "Cell width (default 64).",
      cell_height: "Cell height (default 64).",
      colors: "Palette per prop (default 32).",
    },
    run: runPixelAtlas,
  },
  "cutout-silhouette": {
    description:
      "Draw a solid dark shape on a light ground with Z-Image-Turbo, then cut out and save an antialiased RGBA silhouette PNG.",
    inputs: {
      prompt: "The subject, e.g. 'a fir tree'.",
      style: "Words after the subject.",
      size: "Longest side of output in px (default 1024).",
      seed: "Random when absent.",
      threshold: "Brightness cut 0-1 (default 0.5).",
      min_speck: "Accepted for compatibility.",
    },
    run: runCutoutSilhouette,
  },
  "material-texture": {
    description:
      "Seamless material tile with klein + seam blending; optional tile-safe Scharr normal map. Reports seam continuity.",
    inputs: {
      prompt: "The material, e.g. 'cork board'.",
      size: "Tile side in px, multiple of 16 (default 1024).",
      seed: "Random when absent.",
      normal_map: "true also saves a normal map (default false).",
      normal_strength: "Normal relief strength (default 1).",
    },
    run: runMaterialTexture,
  },
  "z-image-turbo": {
    description: "Text to image with Z-Image-Turbo via kiln draw: 8 steps, cfg 1.",
    inputs: {
      prompt: "What to draw, in plain sentences.",
      width: "Pixels, a multiple of 16 (default 1024).",
      height: "Pixels, a multiple of 16 (default 1024).",
      steps: "Sampling steps (default 8).",
      seed: "Random when absent.",
      cfg: "Guidance (default 1.0).",
      negative: "Negative prompt.",
    },
    run: runZImageTurbo,
  },
};

export const listWorkflows = (): WorkflowInfo[] =>
  Object.entries(WORKFLOWS).map(([name, flow]) => ({
    name,
    description: flow.description,
    inputs: flow.inputs,
  }));

export const runWorkflow = async (
  config: Config,
  name: string,
  params: Json = {},
): Promise<Json> => {
  const flow = WORKFLOWS[name];
  if (flow === undefined) {
    throw new ToolError(
      "NotFound",
      `No workflow named ${name}.`,
      Object.keys(WORKFLOWS),
    );
  }
  const dir = await makeDir(config);
  const result = await flow.run(config, dir, params);
  return { workflow: name, dir, ...result };
};
