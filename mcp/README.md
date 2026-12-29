# kiln-mcp

Code Mode MCP server for Kiln drawing, the pure-Blood `spritekiln` pixel/PBR engine, and the creative studio store.

- **Kiln** (`kiln.*`): recipes, doctor, draw, submit, wait, result, again, approved, run, status, stop, warm, sheet, upscale, and all 14 named ComfyUI-replacement workflows (`workflow`, `workflows`).
- **SpriteKiln** (`sprite.*`): pure-Blood 0.0.26 pixel and PBR passes — cutout, grid, palette, seamless, normal, atlas, pbr, sheet, thumb. Each returns one-line JSON metrics with width, height, ms, sha256 and out. No GPU, no Python.
- **Studio** (`studio.*`): piece registration (`~/.local/share/pieces/<piece>/picture.png` + `picture.json`), unified `~/.local/share/creative/lineage.jsonl`, read-only trust-gated `taste()` over `verdicts.jsonl`, and speech-only `recordVerdict()` delegating to the `review` CLI.

The server exposes two MCP tools: `execute` (one PsychoScript JavaScript program against the `kiln`, `sprite` and `studio` namespaces) and `feedback` (through `agent-feedback`, spooled if absent). It serves dual-era MCP (2026-07-28 and the 2025 versions) over stdio and Streamable HTTP (`--http`, default `:9522`), plus the `kiln-codemode` skill and generated declarations.

## Use

The sibling `../spritekiln/` engine builds its binary to `../spritekiln/bin/spritekiln`.

```sh
sh ../spritekiln/scripts/blood.sh   # Blood 0.0.26 check, lint, test, build -> ../spritekiln/bin/spritekiln
npm ci
ln -sf "$PWD/../spritekiln/bin/spritekiln" ~/.local/bin/spritekiln
node bin/kiln-mcp.ts                # MCP over stdio
node bin/kiln-mcp.ts --http 9522    # MCP over Streamable HTTP on 127.0.0.1
```

Skill: `skills/kiln-codemode/SKILL.md` (served at `skill://kiln/kiln-codemode/SKILL.md`). Generated declarations: `skills/kiln-codemode/references/declarations.md`. Workflow registry and DGL templates: `workflows/recipes.json`, `workflows/*.dgl`, `workflows/dgl/*.dgl`.

Examples of programs are in `skills/kiln-codemode/references/recipes.md`. The 14 workflow names: `pixel-prop`, `pixel-sprite`, `pixel-style-match`, `pixel-cutout`, `pixel-texture`, `pixel-grid`, `pixel-palette`, `pixel-board`, `pixel-board-masked`, `pixel-normal-map`, `pixel-atlas`, `cutout-silhouette`, `material-texture`, `z-image-turbo`.

## Check

`npm run check` runs typecheck, `docs:check` and the Node tests (`node --test test/*.test.ts`). Tests use fake kiln/review scripts and the real `../spritekiln/bin/spritekiln`; they never touch live Kiln or creative data. Build `../spritekiln/bin/spritekiln` first with `sh ../spritekiln/scripts/blood.sh`.

After a change to `src/catalog.ts` or `src/workflows.ts`, run `npm run gen:docs` to refresh the declarations and workflow registry.

Feedback: use the MCP `feedback` tool, or `agent-feedback submit --tool kiln-mcp --kind bug --text '...'`. Problems stay in `~/.local/state/agent-feedback/spool.jsonl` if `agent-feedback` is missing.

## Deploy and paths

Live servers start from this checkout (`node bin/kiln-mcp.ts`); a merge needs a restart. Path inputs are confined to named roots (`KILN_MCP_ROOTS`, default `~/.local/share/pieces`, `~/.local/share/creative`, `~/.local/share/kiln`, `~/.cache`, `/tmp`, this repo). `KILN_MCP_KILN`, `KILN_MCP_KILN_DIR`, `KILN_MCP_SPRITE`, `KILN_MCP_REVIEW`, `KILN_MCP_HOME`, `KILN_MCP_PIECES_DIR`, `KILN_MCP_CREATIVE_DIR` override defaults. The `spritekiln` binary defaults to `SPRITEKILN_BIN` when set, then the sibling `../spritekiln/bin/spritekiln`, then `spritekiln` on `PATH`.
