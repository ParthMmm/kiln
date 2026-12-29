# kiln-mcp

Code Mode MCP server (`execute` + `feedback`) over the `kiln` CLI (drawing), the sibling `../spritekiln/native/spritekiln` engine (pure-Blood 0.0.26 pixel/PBR passes) and the creative studio store. `src/catalog.ts` is the single source for functions, schemas, declarations and help; `src/workflows.ts` holds the 14 ComfyUI-replacement workflows; `workflows/recipes.json` and DGL templates live under `workflows/`.

## Check

- `sh ../spritekiln/scripts/blood.sh` builds/tests/lints `../spritekiln/native/spritekiln` with Blood 0.0.26 and writes `../spritekiln/bin/spritekiln` (pinned at `~/.blood/toolchains/v0.0.26/blood`). `blood lint` must be clean.
- `npm run check` runs typecheck, `docs:check`, and `node --test test/*.test.ts`.
- After changing `src/catalog.ts` or `src/workflows.ts`, run `npm run gen:docs`; it updates `skills/kiln-codemode/references/declarations.md` and `workflows/recipes.json`.
- Tests drive fake `test/fake-kiln.mjs` and `test/fake-review.mjs` and the real `../spritekiln/bin/spritekiln`. Never point tests at live `~/.local/share/kiln`, `~/.local/share/creative` or `~/.local/share/pieces`; env overrides do that.

## Contract and traps

- `execute` programs use positional arguments as declared in the catalog; the result envelope reports `ok`, `value`/`error`, `logs`, `warnings`, `toolCalls`, `toolCallsDropped`, `truncated`, `limits`.
- Every path input goes through `src/paths.ts` (`confinePath`): stays inside named roots and cannot escape through symlinks. Do not add a path parameter that skips it.
- PsychoScript runs in a `worker_thread`; `src/worker.ts` ends it at `timeoutMs`. Keep `translate.promises: "await"` and leave `typescript` off.
- The server advertises 2026-07-28 and the 2025 versions; every served method must work on all of them. HTTP mode requires `MCP-Protocol-Version` and `Mcp-Method` headers from modern clients (the SDK enforces this).
- `studio.taste` is read-only and never approves anything. `studio.recordVerdict` accepts speech only with the person's exact quoted words (`why`), never paraphrases, and delegates to `review record --source speech --json`; never allow agent/judge sources or write `keep` from an agent.
- `../spritekiln/native/spritekiln` is pure Blood 0.0.26; it depends only on the `image` package from Blood. Do not add Python, C or runtime builds. Keep one-line JSON metrics on stdout for every command.
- A change to `src/` is live in the next server process started from this checkout; rebuilt `../spritekiln/bin/spritekiln` is picked up immediately. This package only talks to the `kiln` CLI; it never modifies kiln itself.
