# kiln

Local pictures from the command line, for people and their agents. You give a prompt, kiln prints the path of a PNG. No server, no node graph, no Python.

```sh
kiln draw "A brass telescope on a wooden desk, morning light" --recipe z-image-turbo
```

| `kiln draw` | `--edit`, "… cobalt blue" | `--mask`, "A cactus in a clay pot" | `kiln run`, [ControlNet](examples/z-image-controlnet.dgl) from [a sketch](examples/z-image-controlnet-control.png) |
|---|---|---|---|
| <img src="docs/pictures/draw.jpg" alt="A brass telescope on a desk" width="145"> | <img src="docs/pictures/edit.jpg" alt="The same telescope, now blue" width="145"> | <img src="docs/pictures/mask.jpg" alt="The same picture with a cactus in place of the cup" width="145"> | <img src="docs/pictures/controlnet.jpg" alt="A stone cottage that follows a line drawing" width="145"> |

One small program, written in [Blood](https://github.com/anomalyco/blood), queues the jobs, keeps the models loaded between pictures, and gives the graphics card back when it is idle. [stable-diffusion.cpp](https://github.com/leejet/stable-diffusion.cpp) does the drawing.

This is an early release, built in a few days for one machine. Fork it, or point your agent at it.

## What it does

- Draws with three model families: MOSS Image, Z-Image-Turbo and FLUX.2 [klein] 4B.
- Starts from a picture, repaints a masked part, or edits a picture by instruction.
- Applies LoRAs, and compares them side by side on one sheet.
- Makes existing pictures twice as large.
- Runs any script of the engine: ControlNet, several input pictures, video (not tested yet). An agent can turn a ComfyUI workflow into such a script with [this guide](docs/from-comfyui.md).
- Uses the model folder of a ComfyUI that you already have.

It has no graphical interface, no plugins and no training, and it does not open ComfyUI workflow files.

## What you need

- Linux on x86-64, and an NVIDIA card with 8 GB of memory or more. MOSS needs about 11 GB free, the other two about 6 GB.
- To build: Blood 0.0.23, git, cmake, ninja, a C++ compiler and the CUDA toolkit 12.8 or newer.

Tested on one RTX 5070 Ti. The engine also builds for RTX 40, but has never run on one. RTX 20 and 30 have not been built.

## Install

```sh
git clone https://github.com/ParthMmm/kiln && cd kiln
scripts/blood.sh                   # checks, tests and builds bin/kiln
scripts/build-engine.sh            # builds the engine for your card; about half an hour
export PATH="$PWD/bin:$PATH"
export KILN_MODELS=~/ComfyUI/models    # only if you have one
kiln setup z-image-turbo           # downloads and checks the models
kiln doctor z-image-turbo          # says what is still missing, and the command for it
```

kiln keeps its queue, engine and pictures in `~/.local/share/kiln`; `KILN_DIR` moves it. [docs/engine.md](docs/engine.md) has the build options.

## Use

```sh
kiln draw "A red fox in snow" --recipe z-image-turbo --seed 7 --takes 4
kiln draw "A red fox in snow, oil painting" --recipe z-image-turbo --image photo.png --strength 0.5
kiln draw "A cactus in a clay pot" --recipe moss --image photo.png --mask cup.png --strength 1
kiln draw "Make the umbrella blue" --recipe flux2-klein-4b --edit photo.png
kiln sheet "A red fox in snow" --try "film.safetensors=0.2,0.4"
kiln upscale photo.png --recipe z-image-turbo
kiln again 1798257179005-984 --seed 8    # an old picture again, here with another seed
kiln run examples/z-image-txt2img.dgl --set seed=7
kiln status
```

`kiln help draw` lists the options, `kiln recipes NAME --json` what a model can follow. With `--json`, progress comes as one JSON object a line. [docs/api.md](docs/api.md) is the whole contract.

A recipe is a JSON file in `recipes/`: model files, where they come from, and good settings. Put your own in `~/.local/share/kiln/recipes/`.

## For agents

Paste this to yours:

```text
Set up kiln, local pictures from the command line
(https://github.com/ParthMmm/kiln):
1. Clone it and read README.md and AGENTS.md.
2. Check what this machine lacks from "What you need", and ask me before you install it.
3. Follow "Install" with the recipe z-image-turbo. The engine build takes about
   half an hour and the models are about 7 GB. If I have a ComfyUI model folder, use it.
4. Draw one picture, open it, and show it to me.
```

[AGENTS.md](AGENTS.md) tells an agent how to draw with kiln and how to change it.

## For agents: MCP server and spritekiln

- [`mcp/`](mcp/README.md) is a Code Mode MCP server (`execute` and `feedback` tools) over kiln, the creative studio store and the pixel/PBR passes below. It serves the `kiln-codemode` skill.
- [`spritekiln/`](spritekiln/) is a pure-Blood 0.0.26 pixel and PBR engine (cutout, grid, palette, seamless, normal, atlas, pbr, sheet, thumb) with no GPU or Python. `mcp/` calls it through `sprite.*` and the 14 named workflows.

```sh
sh spritekiln/scripts/blood.sh       # Blood 0.0.26 check, lint, test, build -> spritekiln/bin/spritekiln
cd mcp && npm ci && npm run check
```

## Licences

kiln is MIT. The models are not part of it: `kiln setup` downloads each from its publisher, and `kiln recipes NAME --json` gives the licence of each file. [NOTICE.md](NOTICE.md) names what kiln contains or builds on.
