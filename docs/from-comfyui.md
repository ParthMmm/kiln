# From a ComfyUI workflow to a kiln script

`kiln run` runs a DGL script. A DGL script has a `var { ... }` block for its inputs and a `fn main() { ... }` that loads models, runs conditioning, samples, decodes and saves. kiln gives the script the model folder and a run folder, and handles the queue and the graphics card.

There is no workflow importer. You read the ComfyUI workflow and write the script.

## When `kiln draw` already does the job

Use `kiln draw` when the workflow is ordinary text-to-image, image-to-image, masked inpainting, or editing with a model that can edit. These all fit `draw`:

- one model, its text encoder, and its VAE from a recipe
- one prompt, one size, steps, sampler, scheduler and seed
- image-to-image from one picture with `--image` and `--strength`
- masked inpainting from `--image` and `--mask`
- editing with `--edit` for recipes that can edit
- recipe LoRAs with `--lora FILE=STRENGTH`
- upscaling with `--upscale` or `kiln upscale`
- choosing LoRAs with `kiln sheet`

`kiln recipes z-image-turbo --json` lists what a recipe can do and the defaults of `draw`.

Write a script with `kiln run` when the workflow has a ControlNet, several input pictures, reference latents, a model patch, a detector, video output, tensor preprocessing, or a model or option that `draw` does not expose. ControlNet is not a `draw` option in 0.4.

## Steps

1. **Read the workflow.** In ComfyUI, export the workflow in API format when possible. That is a flat object of `{id: {class_type, inputs}}`. A saved UI workflow is different: nodes are in `nodes`, links in `links`, widget values in `widgets_values`, and subgraphs in `definitions.subgraphs`. Expand subgraphs, drop bypassed or muted nodes (`mode` 4), and ignore notes, previews and layout nodes. List every effective node that changes the picture, with its widget values and connected inputs. Done when every effective node is on your list.

2. **Pick the nearest template.** The engine's source tree has templates in `dgl-templates/` for each model family and task, such as `z_image/z-image-turbo-txt2img.dgl`, `z_image/z-image-turbo-controlnet.dgl`, `flux2/flux2-klein-4b-txt2img.dgl`, `sd/sd1-5-controlnet.dgl` and `sd/sdxl-txt2img.dgl`. Start from the closest one. Read its `var` block and `main`. Done when you know every line you must change for your model files, prompt, size, steps and other settings.

3. **Map the nodes.** Use the table below. Copy the workflow's values, not the template's defaults. Keep only what affects the output. Put tunable values and file paths in `var`, with an `@input` comment above each line when you want `--list` to show a label and type. Put model files in `$KILN_MODELS` or `DIR/models` in the ComfyUI folder layout (`diffusion_models`, `text_encoders`, `vae`, `loras`, `controlnet`). Write model paths as `models/<folder>/<file>`; the run folder links `models` to the model folder. Done when every effective node is in the script or deliberately dropped, and every input of the workflow is in `var` or `main`.

4. **List the inputs.** Run `--list`. It reads the `var` block without loading models:

   ```sh
   kiln run examples/z-image-txt2img.dgl --list
   ```

   `--list --json` gives the same list as JSON. Check that every name, type and default matches what the workflow needs. `--set NAME=VALUE` replaces one value in the `var` block. Text is taken as is; numbers, integers, booleans and lists must have the type of the default. Relative paths in `--set` for pictures or models start in your current folder. Done when `--list` shows the values you intend.

5. **Run it.**

   ```sh
   kiln run examples/z-image-txt2img.dgl --warm 1s
   ```

   kiln waits for the graphics card, runs the script and prints the path of each saved file. `--warm 1s` releases the card soon after the run; use a longer warm time when making many pictures. It exits 2 if the request or script is wrong and nothing is queued. A failed run names the line and what the engine said. Done when the command exits 0 and prints a path.

6. **Look at the picture.** Open the saved file and compare it with the prompt, and with the control or input picture when there is one. Check its size and that it is not blank or corrupt. If it is wrong, change the workflow values you mapped, the sampler, steps, strength, or preprocessing, and run again. Done when the picture follows the prompt and any control picture.

## Node to DGL table

| ComfyUI node | DGL |
|---|---|
| `CheckpointLoaderSimple` | `load_dit(path)`, `load_text_encoder(path)`, `load_vae(path)` on the same file |
| `UNETLoader` | `load_dit(path, family = "...")`; `load_unet` is an alias |
| `CLIPLoader`, `DualCLIPLoader` | `load_text_encoder(path, family = "...", tokenizer = "...", t5_path = "...", clip_l_path = "...")` |
| `VAELoader` | `load_vae(path, family = "...")` |
| `LoraLoader`, `LoraLoaderModelOnly` | `apply_loras(model, load_loras(paths), weights = [...])`; use `apply_lora` for one; pair text LoRAs with `require_match = false` |
| `CLIPTextEncode` | `encode_prompt(text, prompt, width = W, height = H)`; `""` for an empty negative |
| `ConditioningZeroOut` | `zero_out(condition)`; for SDXL also clear the pooled text as the SDXL template shows |
| `FluxGuidance` | `predictor(model, condition, guidance = N)` |
| `ReferenceLatent` | `vae_encode`, then `vae_to_dit_latents`, then `predictor(..., ref_latents = [...], ref_index_mode = "increase")` |
| `ControlNetLoader` + `ControlNetApplyAdvanced` | `controlnet::load(path, family = "...")` then `controlnet::apply(condition, net, hint, strength = ..., start_sigma = ..., end_sigma = ..., type = "...")` |
| `EmptyLatentImage`, `EmptySD3LatentImage`, `EmptyFlux2LatentImage` | `tensor::zeros(latent_shape(vae, width = W, height = H))` |
| `KSampler` | `make_sigmas(predict, latent = base, scheduler = "...", steps = N, flow_shift = ...)`, `tensor::randn_like`, `add_noise`, `sample(..., method = "...")`; use `cfg(pos, neg, scale = X)` when CFG is above 1 |
| `KSamplerSelect` | the `method` string in `sample` |
| `RandomNoise` | `make_rng("cuda", seed = N)` and `tensor::randn_like(base, rng = rng)` |
| `SamplerCustomAdvanced` | `add_noise` and `sample` with the selected sigmas and method |
| `CFGGuider` | `cfg(pos, neg, scale = X)`; with CFG 1 use one `predictor(model, condition)` |
| `Flux2Scheduler`, `BasicScheduler`, `ModelSamplingAuraFlow` | `make_sigmas(..., scheduler = "...", steps = N, flow_shift = shift)`; `flow_shift = 0` uses the model default |
| `VAEEncode` | `vae_encode(vae, pixels, rng = rng)` then `vae_to_dit_latents(vae, latent)` |
| `VAEDecode` | `dit_to_vae_latents(vae, latent)` then `vae_decode(vae, latent)` |
| `LoadImage` | `image::load(path)`; `image::canny(image)` makes an edge hint |
| `SaveImage` | `image::save(path, image)`; a `%05d` name writes the next number |
| `PreviewImage`, `PreviewAny`, `ImageCompare`, notes | drop them; use `preview(decoder = vae)` and `sample(..., observer = observer)` for a live preview |
| `ImageInvert` | `tensor::affine(image, scale = -1, offset = 1)` |
| `Canny` | `image::canny(image, high_threshold = ..., low_threshold = ...)` |
| `SkipLayerGuidanceDiTSimple` | `predictor(model, condition, skip_layers = [...])`, or `slg(...)` for a separate branch |
| `GetImageSize`, `ImageScaleToTotalPixels`, `ResizeImageMaskNode`, `FluxKontextImageScale` | `tensor::shape`, `tensor::interpolate`, `tensor::crop`; write the resize rule with ordinary tensor operations |
| `PrimitiveInt`, `PrimitiveFloat`, `PrimitiveBoolean`, `PrimitiveStringMultiline` | resolve their values into the script's `var` block |
| `InpaintModelConditioning` | encode pixels and mask separately, pack the mask into the latent channels when the model needs it, and pass `denoise_mask` to `sample` |
| `LoadImage` + `Canny` + `ControlNetApplyAdvanced` | `image::canny(image::load(path))` or a prepared edge picture, then `controlnet::apply` |

Names to check when converting:

- Sampler names are not all the same. `euler`, `er_sde`, `heun`, `lms`, `lcm`, `ipndm`, `ipndm_v` and `res_multistep` match. Rename `euler_ancestral` to `euler_a`, `dpmpp_2m` to `dpm++2m`, `dpmpp_2s_ancestral` to `dpm++2s_a`, and `dpmpp_2m_sde` to `dpm++2m_sde`. ComfyUI-only names such as `uni_pc` have no DGL method.
- Scheduler names mostly match: `simple`, `sgm_uniform`, `karras`, `exponential`, `beta` and `kl_optimal`. ComfyUI `normal` is `discrete` in DGL. `ddim_uniform` and `linear_quadratic` have no DGL scheduler.
- Defaults differ. ComfyUI `KSampler` defaults to 20 steps, CFG 8 and scheduler `normal`. DGL `make_sigmas` defaults to scheduler `discrete`, and `sample` defaults to `euler`. Copy the workflow's values explicitly.
- CFG 1 means one prediction, not a CFG pair. Use `predictor(model, condition)` and skip the negative branch.
- A score or noise formula in a custom node can often be written with tensor operations, but only if the names in the built-in list exist. Read `docs/dgl-builtins.md` in the engine source for the full list and exact arguments.

## Worked example

This is a small Z-Image-Turbo text-to-image workflow in ComfyUI API format:

```json
{
  "1": {"class_type": "UNETLoader", "inputs": {"unet_name": "z_image_turbo_bf16.safetensors", "weight_dtype": "default"}},
  "2": {"class_type": "CLIPLoader", "inputs": {"clip_name": "qwen_3_4b.safetensors", "type": "lumina2"}},
  "3": {"class_type": "VAELoader", "inputs": {"vae_name": "ae.safetensors"}},
  "4": {"class_type": "CLIPTextEncode", "inputs": {"text": "A brass telescope on a wooden desk beside a window at blue hour, warm lamp light, 35mm film photograph", "clip": ["2", 0]}},
  "5": {"class_type": "EmptySD3LatentImage", "inputs": {"width": 1024, "height": 1024, "batch_size": 1}},
  "6": {"class_type": "ModelSamplingAuraFlow", "inputs": {"model": ["1", 0], "shift": 3}},
  "7": {"class_type": "ConditioningZeroOut", "inputs": {"conditioning": ["4", 0]}},
  "8": {"class_type": "KSampler", "inputs": {"model": ["6", 0], "positive": ["4", 0], "negative": ["7", 0], "latent_image": ["5", 0], "seed": 42, "steps": 8, "cfg": 1, "sampler_name": "res_multistep", "scheduler": "simple", "denoise": 1}},
  "9": {"class_type": "VAEDecode", "inputs": {"samples": ["8", 0], "vae": ["3", 0]}},
  "10": {"class_type": "SaveImage", "inputs": {"images": ["9", 0], "filename_prefix": "z-image-turbo"}}
}
```

The model files in your model folder have local names. Here they are the Z-Image-Turbo files from the recipe. The conversion is:

- Nodes 1, 2 and 3 become `load_dit`, `load_text_encoder` and `load_vae` with `family = "z_image"`.
- Node 5 is `latent_shape` and `tensor::zeros`.
- Node 6 sets `flow_shift = 3.0` in `make_sigmas`.
- Node 7 is the negative branch. CFG is 1, so the script uses one `predictor` and drops the negative.
- Node 8 sets steps 8, scheduler `simple`, method `res_multistep`, seed 42 and no CFG pair.
- Nodes 9 and 10 become `dit_to_vae_latents`, `vae_decode` and `image::save`.

The complete script is `examples/z-image-txt2img.dgl`:

```dgl
var {
    # @input {"type":"model","label":"Diffusion model","category":"diffusion_models"}
    model_path = "models/diffusion_models/z_image_turbo-Q4_K.gguf"
    # @input {"type":"model","label":"Text encoder","category":"text_encoders"}
    text_path = "models/text_encoders/Qwen3-4B-Instruct-2507-Q4_K_M.gguf"
    # @input {"type":"model","label":"VAE","category":"vae"}
    vae_path = "models/vae/ae.safetensors"

    # @output {"label":"Output image"}
    output_path = "output/z-image-turbo_%05d.png"

    # @input {"type":"textarea","label":"Prompt"}
    prompt = "A brass telescope on a wooden desk beside a window at blue hour, warm lamp light, 35mm film photograph"

    # @input {"type":"integer","label":"Seed"}
    seed = 42
    # @input {"type":"integer","label":"Width"}
    width = 1024
    # @input {"type":"integer","label":"Height"}
    height = 1024
    # @input {"type":"integer","label":"Steps","min":1}
    steps = 8
}

fn main() {
    model = load_dit(model_path, family = "z_image", params_backend = "cpu")
    text = load_text_encoder(text_path, family = "z_image", params_backend = "cpu")
    vae = load_vae(vae_path, family = "z_image", params_backend = "cpu")

    base = tensor::zeros(latent_shape(vae, width = width, height = height))
    condition = encode_prompt(text, prompt, width = width, height = height)
    predict = predictor(model, condition)
    sigmas = make_sigmas(predict, latent = base, scheduler = "simple", steps = steps, flow_shift = 3.0)
    rng = make_rng("cuda", seed = seed)
    start = add_noise(predict, base, tensor::randn_like(base, rng = rng), sigma = sigmas[0])
    latent = sample(start, sigmas, predict = predict, method = "res_multistep", rng = rng)
    image = vae_decode(vae, dit_to_vae_latents(vae, latent))
    saved_path = image::save(output_path, image)
    return {output_path = saved_path}
}
```

Run it and look at the printed picture:

```sh
kiln run examples/z-image-txt2img.dgl --list
kiln run examples/z-image-txt2img.dgl --warm 1s
```

## ControlNet example

`examples/z-image-controlnet.dgl` is a ready Z-Image-Turbo ControlNet script. It uses the 33-channel latent hint that Z-Image ControlNet expects: encode the control picture with the VAE in posterior mode, convert it to diffusion latents, then pad 17 channels. The original first Union file does not load; use the 2.1 lite file named in the script. Download it from https://huggingface.co/alibaba-pai/Z-Image-Turbo-Fun-Controlnet-Union-2.1 (2.0 GB, Apache-2.0) into `controlnet` in your model folder. The control picture is drawn edges in `examples/z-image-controlnet-control.png`.

```sh
kiln run examples/z-image-controlnet.dgl --list
kiln run examples/z-image-controlnet.dgl --set input_path=examples/z-image-controlnet-control.png --warm 1s
```

Look at both pictures. The output keeps the house outline, roof, windows, door, chimney, sun, tree and path from the control picture.

## What has no counterpart

- No workflow importer, node graph, custom-node runtime or plugin packs. You write a self-contained script. There is no `include` in DGL; put helper functions in the same file.
- No depth, pose, lineart, segmentation or tile preprocessors. Only `image::canny` exists. Prepare other hints in another tool, or supply a prepared hint image.
- No `DifferentialDiffusion`, `LotusConditioning`, Anima `ModelPatchLoader` or `AnimaLLLiteApply`.
- No Qwen-Image InstantX ControlNet. `controlnet::load` accepts SD1.x, SD2.x, SDXL UNet ControlNet and Z-Image ControlNet. Flux native control is a different model family, `flux_control`.
- No Control-LoRA or ControlLoRA v3 loader. A LoRA is applied as weights only.
- No LLM text generation or prompt rewriting node such as `TextGenerateV2`. Resolve the prompt outside kiln or skip that branch.
- No wildcards, regional prompts, background removal, face swap or training.
- No automatic model download inside `kiln run`. Put files in the model folder; missing files fail before anything is queued.
- `kiln draw` in 0.4 has no ControlNet, no more than one input picture, no video output and no workflow files. `kiln run` can save video and take several inputs in a script.
