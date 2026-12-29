---
name: kiln-codemode
description: Draw and edit pictures with kiln, run pure-Blood spritekiln pixel and PBR passes and the 14 named ComfyUI-replacement workflows, and use the creative studio piece, lineage, taste and speech-only verdict store through the kiln MCP server's execute tool.
---

# kiln codemode

The server's `execute` tool runs one JavaScript program against the `kiln`, `sprite` and `studio` functions. Programs are plain JavaScript with top-level `await` and `return`; functions take positional arguments as listed in [references/declarations.md](references/declarations.md). Answers hold JSON metrics and file paths, never pictures: open the files yourself.

## Flow

1. `kiln.recipes()` lists recipes and their supported options; `kiln.doctor(recipe)` says what is missing and how to fix it.
2. Draw with `kiln.draw(promptOrJob, { piece })`, or queue detached jobs with `kiln.submit(input)` then `kiln.wait(ids)` / `kiln.result(id)`. Pass `piece` to copy the result into `~/.local/share/pieces/<piece>/picture.png` and `picture.json` and append to `~/.local/share/creative/lineage.jsonl`.
3. For pixel art without ComfyUI, call `kiln.workflows()` to see the 14 named workflows, then `kiln.workflow(name, params)` (for example `kiln.workflow("pixel-prop", { prompt: "a red toadstool", sizes: [32, 64] })`). Each composes `kiln draw`/`kiln run` with `spritekiln` passes.
4. For custom pipelines call the pure-Blood passes directly: `sprite.cutout`, `sprite.grid`, `sprite.palette`, `sprite.seamless`, `sprite.normal`, `sprite.pbr`, `sprite.atlas`, `sprite.sheet`, `sprite.thumb`. Every answer is one line of metrics (`width`, `height`, `ms`, `sha256`, `out` and command-specific fields).
5. `studio.taste({ minTrust })` reads `~/.local/share/creative/verdicts.jsonl` read-only, reports measured trust (fact, guess, out) and never approves anything.
6. `studio.recordVerdict({ asset, verdict, why })` records only the person's exact quoted speech, delegating to the `review` CLI. It refuses empty or paraphrased words and never accepts agent or judge sources.

## Things that matter

- Paths passed to functions must resolve inside the named roots (by default `~/.local/share/pieces`, `~/.local/share/creative`, `~/.local/share/kiln`, `~/.cache`, `/tmp` and the repo). A path outside them fails with `PathRefused`.
- `kiln.draw` waits; use `kiln.submit` + `kiln.wait` for batches, or pass a larger `timeoutMs` to `execute`.
- Never report a picture without opening it. Report bugs or friction with the `feedback` tool.

Signatures: [references/declarations.md](references/declarations.md). Ready programs: [references/recipes.md](references/recipes.md).
