# kiln, for agents

kiln draws pictures on the local NVIDIA card: a command line program in Blood, a C bridge, and a patched stable-diffusion.cpp. To install it, follow "What you need" and "Install" in `README.md`.

## To make pictures

1. `kiln doctor RECIPE --json` says what is missing and the command that fixes it.
2. `kiln recipes RECIPE --json`: `takes` lists the options this model can follow, with defaults. Another option is an error, never ignored.
3. `kiln draw PROMPT --recipe RECIPE --json` waits and prints events. The last line is `done` with `file`, or `failed` with `kind` and `message`.
4. Open the picture and compare it with what was asked before you report it.

- For several pictures, use `--takes N`, or queue them all with `--detach` and then `kiln wait ID...`. One worker draws them in turn with the models loaded. kiln starts and ends the worker itself; `kiln stop ID` ends one picture. Killing the worker loses the loaded models and the picture it is drawing.
- `kiln again ID` makes an older picture again, and with options a variation of it. It says what has changed since, and whether the pixels are the same.
- Exit codes: 0 done, 1 a picture failed, 2 the request was wrong and nothing was queued.
- Use `--private` when nothing but the picture may stay on disk.
- For what `draw` cannot do, write a script: `docs/from-comfyui.md`.

## To change kiln

- `docs/api.md` is the contract. Change it in the same commit as the behaviour.
- While you work, run `scripts/blood.sh` and the `scripts/test-NAME.sh` that covers your change. At the end, run `scripts/test.sh` once: it builds, runs every test and exits 0 only if all passed. It needs no graphics card. A test that fails only sometimes has a cause to find; a second run that passes proves nothing.
- The tests use a stand-in engine that draws nothing. After a change to what is drawn or how jobs run, also draw a real picture and look at it. `--dir` with a folder of your own, whose `engine` links to `~/.local/share/kiln/engine`, keeps it out of the user's pictures and queue; set `KILN_MODELS` to the user's model folder.
- After a change of the engine, a recipe, a model file or Blood, run `kiln approved`. Only a person who looked at the picture runs `kiln approved --accept`.
- Prompts, picture paths and LoRA names stay out of labels, logs and error messages, because other programs can read those.
- Blood is young and changes often. This code is for 0.0.22; try a newer version in a change of its own.

| File | What it holds |
|---|---|
| `kiln/main.blood` | the verbs and the worker |
| `kiln/cli.blood` | every option, once |
| `kiln/job.blood` | the job format, events and results |
| `kiln/recipe.blood`, `kiln/recipes.blood` | the script for each model family; recipe files |
| `kiln/again.blood`, `kiln/approved.blood`, `kiln/run.blood`, `kiln/upscale.blood`, `kiln/sheet.blood`, `kiln/setup.blood` | one verb each |
| `kiln/engine.c` | the bridge to the engine, and which files a script may touch |
| `kiln/start.sh` | starts one worker and holds the lock on the card |
| `engine/sdcpp.patch`, `scripts/build-engine.sh` | the engine; see `docs/engine.md` |

A new model family needs a recipe file, a script in `kiln/recipe.blood`, and a test in `scripts/test-families.sh`.
