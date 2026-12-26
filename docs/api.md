# The kiln API

The contract for version 0.4, the first public one. Where the code and this file differ, that is a bug. There are no compatibility aliases: old flags, verbs and job fields are errors.

## Rules

1. Nothing is ignored. An unknown flag, a flag without its value, a flag that this verb does not take, an unknown job field or a wrong type is an error with exit code 2, and nothing is queued. The error names the nearest known word: `unknown option --step; did you mean --steps?` The same holds for an option that the recipe cannot follow, such as `--edit` with a model that cannot edit, or `--negative` when `cfg` is 1: the error names the recipes, or the setting, that can.
2. One job format, one verb that draws. The flags and the JSON fields are the same facts under the same names.
3. An id is matched whole, never by its beginning.
4. Prompts, file names of LoRAs and picture paths never appear in labels or in the messages of `failed`. The one exception is a script that is not private: its message is the engine's.
5. How kiln does it (LoRA mode, VRAM placement, gpu-cell) is not part of the API. Environment variables marked "experiment" may change it for a measurement.

## Commands

```
kiln draw PROMPT [options]     draw, wait, print the path of each picture
kiln draw --json               the job as JSON on standard input, events as JSON lines on standard output
kiln again ID [options]        make a picture again from the ledger, and say what has changed since
kiln wait ID...                wait for detached pictures; prints like draw
kiln status [--json]           what runs, what waits, whether the models are loaded
kiln stop ID... | --all        end these pictures (an unknown id is an error and stops none), or all of them and the worker
kiln upscale PICTURE...        make existing pictures larger, without drawing
kiln run SCRIPT.dgl [options]  run an engine script, wait, print the path of each file it saves
kiln warm [--recipe NAME] [--for 15m]  load the models now
kiln sheet PROMPT --try SPEC   one prompt and seed with each LoRA, strength or mix
kiln setup [RECIPE]            download and verify what a recipe needs
kiln doctor [RECIPE] [--json]  what is missing on this machine, and the command that fixes it
kiln recipes [NAME] [--json]   the recipes, or one in full
kiln feedback                  write down a problem without prompts or file names; prints where the report is kept
kiln approved [RECIPE...]      draw each recipe's approved picture again and compare it; --accept ID approves one
kiln bench                     compare two settings, for people who work on kiln
kiln help [VERB], kiln --version
```

Every verb takes `--dir DIR` (default `$KILN_DIR`, else `~/.local/share/kiln`). `ready`, `work` and `join` are internal and not in the help.

## Options of draw

| Flag | JSON field | Default |
|---|---|---|
| (the words) | `prompt` | needed |
| `--negative TEXT` | `negative` | "" |
| `--recipe NAME` | `recipe` | `moss` |
| `--base FILE`, `--text-encoder FILE`, `--vae FILE` | `base`, `textEncoder`, `vae` | from the recipe |
| `--width N`, `--height N` | `width`, `height` | from the recipe |
| `--steps N`, `--cfg X`, `--cache X` | `steps`, `cfg`, `cache` (numbers) | from the recipe |
| `--steady-cfg` | `steadyCfg` | false: the second half of the steps has cfg 1, which is faster. true keeps `cfg` for every step. Needs `cfg` above 1 |
| `--refine` | `refine` | false; true draws a second pass, see "Finer faces and skin" |
| `--refine-scale X`, `--refine-strength X`, `--refine-steps N`, `--refine-cfg X` | `refineScale`, `refineStrength`, `refineSteps`, `refineCfg` | 1.5, 0.2, 10, 2.5. Only with `--refine` |
| `--refine-face` | `refineFace` | false; true draws each small face again, see "Only the faces" |
| `--face-model FILE`, `--face-strength X`, `--face-steps N` | `faceModel`, `faceStrength`, `faceSteps` | `face_yolov8n.safetensors`, 0.35, 10. Only with `--refine-face` |
| `--edit FILE` | `edit` | none; the picture that the prompt changes. Not with `--image` |
| `--sampler NAME`, `--scheduler NAME` | `sampler`, `scheduler` | from the recipe; a wrong name lists the right ones |
| `--image FILE` | `image` | none; the picture to start from |
| `--strength X` | `strength` | 0.6; above 0, at most 1. Only with `--image` |
| `--mask FILE` | `mask` | none; white is painted, black is kept. Only with `--image` |
| `--seed N` | `seed` | a new one; the result says which |
| `--lora FILE=STRENGTH`, again for more | `loras: [{"file": "...", "strength": 0.4}]` | none |
| `--upscale`, `--no-upscale` | `upscale` | from the recipe; false with `--mask` and with `--refine` |
| `--takes N` | `takes` | 1; 1 to 16, seeds in a row |
| `--priority interactive\|normal\|batch` | `priority` | `normal` |
| `--warm 15m` | `warm` (the same text) | 15m for interactive, 2m for others |
| `--embed` | `embed` | false; true puts the recipe and prompt in the PNG |
| `--private` | `private` | false; true leaves nothing behind but the picture, and ends it when the caller dies, so not with `--detach` |
| `--why TEXT` | `why` | "" |
| `--id ID` | `id` | made by kiln. 1 to 64 of `A-Z a-z 0-9 - _`; only with one take. An id that has a picture is refused |
| `--detach` | | print the ids and return |
| `--preview` | `preview` | false; true puts a small PNG in the step events |

With `--json` the job comes from standard input. Other flags that name a job field are then an error, because one fact would have two sources. `--dir`, `--label` and `--detach` stay allowed. With a PROMPT and `--json`, the flags are the job and only the output is JSON.

Brackets in a prompt set the weight of words, as in ComfyUI: `(red:1.3)` is stronger, `(red:0.8)` weaker, `(red)` a little stronger, `[red]` a little weaker. Write `\(` and `\[` for brackets that are only text. There are no wildcards and no embeddings, and the word `BREAK` in capitals is an error: the engine would give it a negative weight.

## Starting from a picture

`--image` reads a PNG or JPEG. Low `strength` stays close to it, 1 starts from noise. The prompt describes the whole result; it is not an instruction such as "remove the hat".

Without `--mask`, the size is that of the picture, made smaller if it has more pixels than the recipe's size, each side rounded to what the model needs. `--width` and `--height` together set another size: the picture is scaled to cover it and cut around the centre.

With `--mask`, only the white part is painted:

- The mask must have the size of the picture. Another size is an error.
- The result has the size of the picture too, so `--width`, `--height` and `--upscale` are errors.
- Every pixel where the mask is black is the original one, unchanged. The seam is blended inside the white part only.
- A PNG with 16 bits a channel or with transparency comes back as 8-bit RGB. The rotation that a phone writes into a JPEG is not read.
- To put a new object into a picture, use `moss`, with a `strength` near 1: it matches light and lines around the mask. `z-image-turbo` and `flux2-klein-4b` draw in few steps and often paint a scene of their own into the hole; they are good for a change of what is there, at 0.6 or less. `--edit` is the other way with `flux2-klein-4b`.

The paths of `image` and `mask` are private in the same way as the prompt. A missing or unreadable file is found before anything is queued.

## Finer faces and skin

`--refine` draws the picture a second time: kiln makes the first picture `refineScale` times larger (Lanczos), adds a little noise and draws the last steps again at that size. The composition stays, and small faces, eyes and skin get detail that an upscaler cannot invent. It is for `moss`; other recipes refuse it.

- `refineStrength`, 0.05 to 1, is how much may change. Only 0.2 was measured.
- `refineSteps`, 1 to 50, is the number of steps really drawn, whatever the strength.
- `refineScale` is 1 to 2. Each side is rounded down to a multiple of 16, and the result has at most 3,732,480 pixels, such as 1728x2160.
- `refineCfg`, 0 to 30, is the guidance in every step of the second pass, which uses no cache. 1 is none and halves the time of these steps; faces come out nearly as good, with slightly duller eyes. `--refine-cfg 1 --refine-steps 6` is the quick form: about 6 s more than a plain picture at 832x1216 on an RTX 5070 Ti, where the defaults take 14 s more. It is 1 when `cfg` is 1.
- The upscaler stays off unless `--upscale` asks for it: it makes a refined picture larger, not better.
- It works with `--image`, not with `--mask` or `--edit`. The step events count on through the second pass: 35 steps for 25 and 10.
- `facts.refine` has its settings, its size and `seconds`, the time from the end of the first pass to the end of the second. Without it, `facts.refine` is null.

## Only the faces

`--refine-face` leaves the picture as it is, upscaler included, and works on the faces in it. kiln finds them, cuts a square around each, draws the last steps of that square again at 768x768 and blends it back with a soft edge. Every pixel outside the squares stays the same, and so does the size of the picture. It is for `moss`; other recipes refuse it.

- `faceStrength`, 0.05 to 1, is how much of a face may change, and `faceSteps`, 1 to 50, is the number of steps really drawn. Only 0.35 and 10 were measured. The whole prompt guides each face, without cfg and without a cache.
- The square is 1.45 times the longer side of the face and at least 256 pixels, moved inside the picture where it would cross an edge.
- Each face takes about 2 s more on an RTX 5070 Ti with warm models, and the search alone 0.2 s.
- At most 4 faces are drawn again, the largest first. A face box of more than 168,500 pixels, about 340x500, has enough detail and is left alone. No face is no error: the picture is the usual one.
- It works with `--image`, `--lora`, `--no-upscale` and `--refine`, and then comes last. It does not work with `--mask` or `--edit`.
- The step events count on through the faces. How many there are shows only while they are drawn, so `steps` counts one face until there are more, and a picture without faces is done before the last step.
- `facts.refineFace` has the settings, `found` and `drawn` with a box `[x, y, width, height]` for each face in pixels of the finished picture, and `seconds` for all of it. Without the option, `facts.refineFace` is null.

**The face finder is a file you bring.** kiln does not ship or download one: the known models that fit are made with Ultralytics YOLOv8, whose makers put them under AGPL-3.0, and kiln is MIT. Any YOLOv8 *detection* model for faces works, once `scripts/convert_yolov8_to_safetensors.py` of stable-diffusion.cpp has converted it. Put it in the `detectors` folder of the models as `face_yolov8n.safetensors`, or give another name or a path with `--face-model`. A missing file is found before anything is queued.

## Changing a picture with words

`kiln draw "Make the umbrella blue" --edit photo.png --recipe flux2-klein-4b` changes what the prompt asks for and keeps the rest, though not pixel for pixel. The size follows the same rule as `--image`. A recipe whose model cannot edit gives an `Input` error that names the recipes that can. The path of `edit` is private like the prompt.

## Making a picture again

`kiln again ID` draws a picture of `kiln draw` again from its row in the ledger, under a new id. `ID` is the id or the path of the picture.

- The same settings, model files and engine give the same pixels on the same machine. This was measured with MOSS on an RTX 5070 Ti, with cold and warm models and other pictures in between. Another engine or another card gives a picture that looks the same or nearly so, but has other pixels.
- Before it draws, kiln says on standard error what has changed since: the engine, kiln's version, the contents of a model or LoRA file, the recipe's tokenizer, upscaler or shift, and a start picture that was written later. The ledger does not know the driver or the card.
- Afterwards it compares the new picture with the old one, if that still exists, and says whether the pixels are the same.
- An option of `draw` replaces that setting, for a variation: `--seed 8`, `--takes 4`, `--steps 30`. `--lora` replaces all LoRAs. `--recipe` brings the models and settings of the other recipe and keeps the prompt, seed and size. A switch that the picture had, such as `--refine`, cannot be taken back here.
- `priority`, `warm`, `why` and `preview` belong to the request and not to the picture, so they start from their defaults.
- With `--json`, the first event is `{"event":"again","of":"a1","sameSettings":true,"changed":["..."]}`. The events of `draw` follow.
- A private picture leaves no settings behind, so it cannot be made again. Pictures from before 0.4 and those of `kiln run` and `kiln upscale` are refused too. These are errors with exit code 2.

## Approved pictures

An approved picture is one for each recipe that a person looked at and found right. `kiln approved` draws it again with the same prompt and seed and the recipe's settings of today, and compares. Run it before and after a change of the engine, a model, a recipe or Blood.

- It names what has changed since the approval, then says for each recipe that the picture holds pixel for pixel, that it holds within the limit, or to look at it.
- The limit is on the worst of 16 by 24 parts of the picture: 0.004 of full brightness. The reason is beside `SPOT_LIMIT` in `kiln/bench.blood`.
- A recipe without an approved picture draws the first one. Look at it, then `kiln approved --accept ID`.
- The settings and hashes are in `approved/RECIPE.json` of the repository. The picture is on the machine that drew it, in `approved/` of kiln's own folder, because another card may draw other pixels. Approve your own there.
- A recipe whose models are not installed is skipped.
- Exit code 0: at least one recipe was checked, and all that were checked hold. 1: look at one, one could not be compared, or all were skipped. 2: the request was wrong.

## Making a picture larger

`kiln upscale` uses the upscaler of the recipe (`--recipe NAME`), waits for the card like a drawing, and prints the new paths. It takes `--json` for events, `--priority`, `--private` and `--detach`. The original file is never changed. An upscaler file in SPAN's training form (it has `.sk.` tensors) is an error, because it loads and gives a ruined picture.

## Running a script

`kiln run` is for what the other verbs do not cover. It runs any DGL script, such as the ones in the engine's `dgl-templates`, without changes to the file.

```
kiln run script.dgl --list [--json]          its inputs, their types and defaults; loads nothing
kiln run script.dgl --set seed=7 --set prompt="a brass telescope"
```

- `--set NAME=VALUE`, again for more, replaces the value of a variable in the script's `var` block. Text is taken as it is; other values must have the type of the default. An unknown name, a wrong type or a script that does not parse is an error, and nothing is queued.
- `--list` reads the `var` block and the `@input` comments above its lines. A variable without a comment is listed too.
- It also takes `--priority`, `--warm`, `--private`, `--why`, `--id`, `--detach`, `--preview`, `--embed` and `--json` (events), as `draw` does, and `--timeout 30m`, the longest that it may hold the card (at most 2h).
- A relative path in the script starts in a folder of this run, `DIR/runs/ID`. There `models` is the model folder, so `models/vae/ae.sft` finds a ComfyUI file. A relative path in `--set` for a picture or model starts where the caller stands.
- The models stay loaded for the next script when it loads the same models, so queue scripts together.
- Missing model files are an error that names them all, and nothing is queued. kiln does not download them.
- `done` has `files`, the absolute path of everything the script saved, in place of `file`, `seed`, `width` and `height`. They stay in `DIR/runs/ID`; with `--private` they move to `DIR/out/ID`. A script that saves nothing has failed. When a script fails, `message` is what the engine said, with the line; a private run keeps the general message. A script may save video; `draw` cannot.

A script can come from a stranger, so kiln limits its files: it writes only in the folder of its run, and reads only that folder, the model folders and the files that `--set` names. This is a check in the engine, not a sandbox: a damaged model file can still attack the program that reads it.

Not in 0.4: ControlNet in `draw` (the engine has none for MOSS), edits with MOSS (they need a separate edit LoRA), more than one input picture in `draw`, video in `draw`, and ComfyUI workflow files.

## Events

One JSON object on each line of standard output. With more than one take, each picture has its own events.

```json
{"event":"queued","id":"a1","ahead":0}
{"event":"started","id":"a1"}
{"event":"step","id":"a1","step":7,"steps":25,"preview":"<base64 PNG>"}
{"event":"done","id":"a1","file":"/.../out/a1.png","seed":7,"width":1664,"height":2432,"seconds":6.4,"warm":true,"facts":{}}
{"event":"failed","id":"a1","kind":"Memory","message":"The graphics card has too little free memory for this picture."}
```

`kind` is `Input`, `Model`, `Memory`, `Stopped` or `Engine`. `done` and `failed` are the only last events. A picture has `file` (a script `files`) or `kind`, never both.

Exit codes: 0 all pictures done, 1 a picture failed, 2 the request was wrong and nothing was queued.

`status --json` is one object: `state` (`cold`, `loading`, `warm` or why the worker waits), `running` (`[{"id","progress"}]`) and `waiting` (ids, oldest first).

SIGTERM, SIGINT or SIGHUP to `kiln draw` ends its pictures and keeps the models. `--detach` gives them up to `kiln stop`.

## Results and the ledger

`done/ID.json` holds the last event, whole. `ledger.jsonl` gets the same object plus `job` and `created`, one line for each picture that is not private. It is kiln's own format, not ComfyUI's.

## Recipes

A recipe is a JSON file: which model files, where they come from, and what is good for them. Taste lives here, not in the code.

```json
{
  "name": "moss",
  "about": "MOSS Image SFT, int8. Needs about 11 GB of VRAM.",
  "family": "moss_image",
  "vramGb": 11,
  "files": {
    "base": { "file": "moss_image_sft_int8_convrot.safetensors", "folder": "diffusion_models", "url": "https://...", "sha256": "...", "bytes": 0, "license": "Apache-2.0" },
    "textEncoder": {}, "vae": {}, "tokenizer": {}, "upscaler": {}
  },
  "defaults": { "width": 832, "height": 1216, "steps": 25, "cfg": 2.0, "cache": 0.8, "upscale": true },
  "limits": { "minSteps": 1, "maxSteps": 150 }
}
```

Three recipes come with 0.4: `moss` (about 11 GB of VRAM), and for smaller cards `z-image-turbo` and `flux2-klein-4b` (about 5 GB each at 1024x1024, with the models kept in main memory). `kiln recipes NAME --json` adds `takes` to the file: the options of `draw` that this recipe can follow, each with its default, from the same table that checks a job. An agent can read there what a model can do. `family` picks the script that draws; kiln has one for each family it knows, and another family is an error.

kiln looks in `DIR/recipes/NAME.json`, then in the `recipes/` that comes with it. A recipe of the user with the same name wins.

Model folders are searched in this order: `$KILN_MODELS`, `DIR/models`. The layout inside is ComfyUI's (`diffusion_models`, `text_encoders`, `vae`, `loras`, `upscale_models`), so `KILN_MODELS=~/ComfyUI/models` uses what is there already. `kiln setup` writes to the first one that exists, else `DIR/models`.

## The graphics card

`interactive` goes before `normal`, `normal` before `batch`. kiln can share the card with other programs through gpu-cell, the author's GPU queue, which is not public. If a command named `gpu` is on `PATH`, kiln takes it for gpu-cell and asks it for the card (`interactive` is its class `screen`, `normal` its `agent`). So keep another program of that name off the `PATH` of kiln. Without `gpu` kiln takes the card itself, and one worker per user holds it: a lock in `$XDG_RUNTIME_DIR/kiln`, else `/tmp/kiln-UID`.
