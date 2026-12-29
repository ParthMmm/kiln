import type { FunctionPath } from "./catalog.ts";
import type { Config } from "./config.ts";
import {
  kilnAgain,
  kilnApproved,
  kilnDoctor,
  kilnDraw,
  kilnRecipes,
  kilnResult,
  kilnRun,
  kilnSheet,
  kilnStatus,
  kilnStop,
  kilnSubmit,
  kilnUpscale,
  kilnWait,
  kilnWarm,
} from "./kiln.ts";
import {
  spriteAtlas,
  spriteCutout,
  spriteGrid,
  spriteNormal,
  spritePalette,
  spritePbr,
  spriteSeamless,
  spriteSheet,
  spriteThumb,
} from "./sprite.ts";
import { recordVerdict, studioPiece, tasteReport } from "./studio.ts";
import { listWorkflows, runWorkflow } from "./workflows.ts";
import type { PieceInput, RecordVerdictInput, TasteOptions } from "./studio.ts";

export interface ApiContext {
  readonly config: Config;
  readonly deadlineMs: number;
}

const left = (context: ApiContext): number => Math.max(2_000, context.deadlineMs - Date.now());

export const API: {
  readonly [P in FunctionPath]: (args: readonly any[], context: ApiContext) => Promise<unknown>;
} = {
  "kiln.recipes": ([name], context) => kilnRecipes(context.config, name, left(context)),
  "kiln.doctor": ([recipe], context) => kilnDoctor(context.config, recipe, left(context)),
  "kiln.draw": ([input, options], context) =>
    kilnDraw(context.config, input, options ?? {}, left(context)),
  "kiln.submit": ([input], context) => kilnSubmit(context.config, input, left(context)),
  "kiln.wait": ([ids], context) => kilnWait(context.config, Array.isArray(ids) ? ids : [ids], left(context)),
  "kiln.result": ([id], context) => kilnResult(context.config, id, left(context)),
  "kiln.again": ([id, options], context) => kilnAgain(context.config, id, options ?? {}, left(context)),
  "kiln.approved": ([recipes, options], context) =>
    kilnApproved(context.config, Array.isArray(recipes) ? recipes : [], options ?? {}, left(context)),
  "kiln.run": ([script, options], context) => kilnRun(context.config, script, options ?? {}, left(context)),
  "kiln.status": (_args, context) => kilnStatus(context.config, left(context)),
  "kiln.stop": ([ids, options], context) =>
    kilnStop(context.config, Array.isArray(ids) ? ids : ids === undefined ? [] : [ids], options ?? {}, left(context)),
  "kiln.warm": ([options], context) => kilnWarm(context.config, options ?? {}, left(context)),
  "kiln.sheet": ([prompt, options], context) =>
    kilnSheet(context.config, prompt, options ?? {}, left(context)),
  "kiln.upscale": ([pictures, options], context) =>
    kilnUpscale(
      context.config,
      Array.isArray(pictures) ? pictures : [pictures],
      options ?? {},
      left(context),
    ),
  "kiln.workflow": ([name, params], context) => runWorkflow(context.config, name, params ?? {}),
  "kiln.workflows": () => Promise.resolve(listWorkflows()),

  "sprite.cutout": ([input, output, options], context) =>
    spriteCutout(context.config, input, output, options ?? {}),
  "sprite.grid": ([input, output, options], context) =>
    spriteGrid(context.config, input, output, options ?? {}),
  "sprite.palette": ([input, output, options], context) =>
    spritePalette(context.config, input, output, options ?? {}),
  "sprite.seamless": ([input, output, options], context) =>
    spriteSeamless(context.config, input, output, options ?? {}),
  "sprite.normal": ([input, output, options], context) =>
    spriteNormal(context.config, input, output, options ?? {}),
  "sprite.atlas": ([output, manifest, files, options], context) =>
    spriteAtlas(context.config, output, manifest, files, options ?? {}),
  "sprite.pbr": ([input, outDir, options], context) =>
    spritePbr(context.config, input, outDir, options ?? {}),
  "sprite.sheet": ([output, files, options], context) =>
    spriteSheet(context.config, output, files, options ?? {}),
  "sprite.thumb": ([input, output, options], context) =>
    spriteThumb(context.config, input, output, options ?? {}),

  "studio.piece": ([input], context) => Promise.resolve(studioPiece(context.config, input as PieceInput)),
  "studio.taste": ([options], context) =>
    Promise.resolve(tasteReport(context.config, (options ?? {}) as TasteOptions)),
  "studio.recordVerdict": ([input], context) =>
    recordVerdict(context.config, input as RecordVerdictInput),
};
