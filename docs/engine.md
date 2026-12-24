# The engine

kiln draws pictures with [stable-diffusion.cpp](https://github.com/leejet/stable-diffusion.cpp) at commit
`addada676a2a1f23b49c69ad416185b72b74084d`, plus `engine/sdcpp.patch`. The engine is a shared library,
`libstable-diffusion.so`, loaded by `kiln/engine.c` through `dlopen`.

## What the patch changes

All line numbers below are in the patched source tree.

- **SPAN upscaler** — `src/model/upscaler/span.hpp` adds the inference form of
  [SPAN](https://github.com/hongyuanyu/SPAN): weight detection from `conv_1.eval_conv`, six residual blocks
  with 3x3 convolutions, feature concatenation, pixel shuffle, and direct convolution where the backend
  supports it (`src/dgl/models/image_upscale.cpp`). kiln's `2xNomosUni_span_merged.safetensors` is SPAN.
- **INT8 RMS_MOD quantization** — `src/core/cuda/convrot.cu:301` adds `quantize_rms_mod_saved`, which keeps a
  row in shared memory through rotation and quantization; `src/core/cuda/convrot.cu:437` selects it for
  `group == 256` without indices.
- **INT8 gated residual tile** — `src/core/cuda/i8_gated_residual.cu:381` lowers the row threshold for the
  fast SiTU-shaped tile from 4096 to 3072.
- **INT8 GEMM for SM120** — `src/core/cuda/i8_gemm.cu:432` prefers a 128x128x64, three-stage CUTLASS tile on
  compute capability 12.0 for rows 256 to 8191 and `k % 64 == 0`. The other generations keep the existing
  selector (`src/core/cuda/i8_gemm.cu:438`), including the Ada Situ rule at `src/core/cuda/i8_gemm.cu:450`.
- **Fused SageAttention INT8 query/key preparation** — `src/core/cuda/sage_kernels.cuh:238` adds fused
  RMSNorm + RoPE + INT8 quantization kernels, and `src/core/cuda/sage_attention.cu:276` uses them for
  `sage::Kernel::Int8`, avoiding separate norm, RoPE and quantize passes. The graph matcher can also fuse
  INT8 query/key chains (`src/core/cuda/sage_attention.cu:53`, `:169`, `:191`, `:236`).
- **LoRA names and rank 1** — `src/name_conversion.cpp` maps the MOSS `ffn_up_gate` and `ffn_down` names.
  `src/model/adapter/lora.hpp` fixes the rank of a rank-1 linear LoRA: `ggml_n_dims` drops a trailing
  dimension of 1, so the old code read 3072 or 8192 as the rank and applied the LoRA at the wrong strength.
- **Weights leaving VRAM** — `src/weights/residency_reclaim.cpp:85` marks an idle base weight shared with a
  LoRA variant as superseded once the variant's merged copy exists, so the clean copy can be reclaimed.
- **Faster model loading progress** — `src/model_loader.cpp` replaces the progress thread's fixed sleep with a
  condition variable and a worker count, so loading finishes without the old 10 ms or 200 ms poll delay.
- **Parallel Philox noise generation** — `src/core/rng_philox.hpp:75` and `:98` samples Philox in parallel
  with `sd::parallel_for`, keeping the same values.
- **Tokenizer cache** — `src/tokenizers/hf_tokenizer.cpp` writes a binary copy of the parsed tokenizer to
  `$KILN_TOKENIZER_CACHE`, which `kiln/start.sh` sets to a folder of this user, keyed
  by the tokenizer file's size and modification time, so workers do not parse the JSON each time.
- **Preview timing** — `src/dgl/ops/preview.cpp:162` checks `(step.index - 1) % interval == 0`, keeping the
  first step from triggering a preview write at the wrong boundary.

## Build

Prerequisites: git, `cmake`, `ninja` (or make), `readelf`, a C/C++ compiler compatible with the CUDA toolkit,
and a CUDA toolkit 12.8 or newer (13.0 is what the existing builds use). A conda environment with
`cuda-nvcc`, `cuda-cudart-dev`, `libcublas-dev`, `cmake`, `ninja` and `gxx` also works.

```sh
# default: clone the pinned commit into ~/.cache/kiln-engine, build for the card in this machine,
# and replace ${KILN_DIR:-~/.local/share/kiln}/engine
scripts/build-engine.sh

# choose folders, cards and build parallelism
scripts/build-engine.sh --dir /path/to/kiln --src /path/to/work \
  --arch 8.9,12.0 --jobs 4 --cuda /path/to/cuda

# print the plan without changing anything
scripts/build-engine.sh --arch all --dry-run
```

Options:

| Option | Meaning |
|---|---|
| `--dir DIR` | kiln data folder; the engine is installed at `DIR/engine`. Default `$KILN_DIR` or `~/.local/share/kiln`. |
| `--src DIR` | workspace for `src/` (the git checkout) and `build/`. Default `~/.cache/kiln-engine`. |
| `--arch LIST` | Compute capabilities such as `8.9,12.0`, card names such as `rtx50`, or `all`. Default: the compute capability reported by `nvidia-smi`. `all` builds `75-real;86-real;89-real;120a-real` for RTX 20, 30, 40 and 50. |
| `--jobs N` | Passed to `cmake --build --parallel N`. Default: online processors. |
| `--cuda DIR` | Use this toolkit instead of searching. Without it the script checks `CUDA_HOME`, `CUDA_PATH`, `CONDA_PREFIX`, `MAMBA_PREFIX`, `/opt/cuda`, `/usr/local/cuda`, and common conda installations and their `envs/*`. |
| `--dry-run` | Check the checkout, patch and toolkit, print the plan, and exit without writing anything. |

The script clones the pinned commit with all submodules (`ggml`, `cutlass`, `libwebp`, `libwebm` and the
server frontend), checks that an existing checkout is at that commit, and applies `engine/sdcpp.patch` only
if it is not already applied. A patch that does not apply is an error, not a silent partial build.

The build is configured with `SD_CUDA=ON`, shared `libstable-diffusion.so`, examples/WebP/WebM/OpenSSL off,
and `CMAKE_CUDA_ARCHITECTURES` from `--arch`. A stamp in the build folder records the commit, patch hash,
architecture list, toolkit and CMake arguments. Running the script again with no changes skips configure,
build and install; changing the architecture, toolkit or patch rebuilds from a clean build folder.

The install is staged in a new folder beside the destination (`DIR/.engine.new.PID`), with:

- `libstable-diffusion.so` (installed through `cmake --install` so the build-toolkit rpath is removed),
- the CUDA runtime libraries named by its `DT_NEEDED` entries, normally `libcudart.so.13`,
  `libcublas.so.13` and `libcublasLt.so.13`, copied from the toolkit,
- `version`, for example `stable-diffusion.cpp addada6 + kiln patch 0123456789ab`.

The new folder is moved into place with a rename, after the old `DIR/engine` is moved aside, and the old
folder is then deleted. A worker that already loaded the old library keeps its mapping; a new worker sees
either the old folder or the complete new one, never a partially filled folder. `DIR/engine.stamp` records
the installed build and CUDA files so a second run can tell that nothing changed.

Other files in the old `DIR/engine` move along. A folder `build` in `--src` that this script did not make is an
error, because a new configuration deletes it.

## Moving to a newer upstream commit

The commit is pinned in `scripts/build-engine.sh` as `commit` (overridable for work with
`KILN_SDCPP_COMMIT`, `KILN_SDCPP_REPO` and `KILN_SDCPP_PATCH`).

1. Put the new full commit SHA in `scripts/build-engine.sh`. Update the pin in the README/docs if they name it.
2. Use a fresh `--src` folder (or remove the old `src/`). The script refuses an existing checkout at a
   different commit rather than silently switching it.
3. Try the patch: `git -C WORK/src apply --check /path/to/engine/sdcpp.patch`. Resolve conflicts in the new
   upstream code, then regenerate the patch from the checkout:
   `git -C WORK/src diff --binary > engine/sdcpp.patch` (new files such as `span.hpp` must first be
   `git add -N`). Run `scripts/test-engine.sh` and rebuild with `scripts/build-engine.sh`.
4. Check that architecture-specific code still matches the new upstream: CUDA arch rewriting (`120` to
   `120a`), CUTLASS tile APIs, and the SageAttention/INT8 kernel signatures.

## Compute capability 12.0 and the other generations

The only compute-capability-12.0 gate added by the patch is in `src/core/cuda/i8_gemm.cu:432`:

```c
if (p.device.major == 12 && !p.packed_w4 && !p.split && p.rows >= 256 && p.rows < 8192 && p.k % 64 == 0) {
    ...
    configure_kernel<GatedTypes<TileConfig<128, 128, 64, 3, 4>, false>>(p)
    ...
    configure_kernel<DenseTypes<TileConfig<128, 128, 64, 3, 4>, false>>(p)
}
```

On an RTX 50 card (compute capability 12.0) this prefers the three-stage 128x128x64 tile for those shapes.
On every other card that block is skipped and execution falls through to `select_tile()` at
`src/core/cuda/i8_gemm.cu:438`, which is the upstream tile selection; RTX 40 cards keep their separate
compute-capability-8.9 Situ rule at `src/core/cuda/i8_gemm.cu:450`. RTX 20 (7.5) and RTX 30 (8.6) get the
same generic `select_tile` path as before.

The patch's other new kernels are not gated to 12.0: `convrot.cu:437` selects the shared-memory
quantization for `group == 256` on all generations, `i8_gated_residual.cu:381` changes the row threshold on
all generations, and the fused SageAttention INT8 path in `sage_attention.cu:276` runs on any device where
upstream's Sage INT8 attention is supported (compute capability 7.5 and newer). The `120a` CUDA
architecture is needed by upstream's Blackwell FP4 tensor-core code (`src/core/cuda/sage_fp4.cuh:10`,
`:145`), not by the SM120 INT8 GEMM branch alone; ggml's CMake also rewrites a plain `120` architecture to
`120a`.

The patch contains no `__CUDA_ARCH__`-guarded code of its own; it uses standard shuffles, shared memory and
CUTLASS templates that build for all target architectures. The combined build for compute capabilities 8.9
and 12.0 is the check made here: with CUDA 13.0.88, `--arch 8.9,12.0 --jobs 4`, it took 30 min 18 s and
produced a 727 MB engine folder whose library contains both `sm_89` and `sm_120a` device code. Compute
capabilities 7.5 and 8.6 are expected to compile from the same source but were not built in this check.

## Licences

- kiln itself and `engine/sdcpp.patch` are MIT licensed; see `LICENSE`.
- stable-diffusion.cpp is MIT licensed, copyright (c) 2023 leejet; see the `LICENSE` in the pinned source
  tree. The `ggml` submodule is also MIT licensed; CUTLASS, libwebp, libwebm and the other submodules and
  third-party libraries inside stable-diffusion.cpp have their own notices in their directories.
- The CUDA runtime files copied into `DIR/engine` (`libcudart.so`, `libcublas.so`, `libcublasLt.so`, with
  their versioned file names) come from the NVIDIA CUDA Toolkit and are not MIT licensed. They are
  redistributable under the NVIDIA CUDA Toolkit End User License Agreement (EULA):
  https://docs.nvidia.com/cuda/eula/ (PDF: https://docs.nvidia.com/cuda/pdf/EULA.pdf).

What the CUDA EULA permits for shipping them (sections of the current EULA at that URL):

- Section 1.1.1 grants the right to distribute those portions of the SDK identified as distributable,
  incorporated in object code format into a software application that meets the distribution requirements.
- Section 1.1.2 requires that the application have material additional functionality beyond the SDK
  portions, that the distributable portions be accessed only by the application, and that the terms under
  which the application is distributed be consistent with the EULA; the SDK may not be distributed as a
  stand-alone product (section 1.2).
- Section 2.2 and Attachment A list the distributable files. On Linux these include `libcudart.so` (CUDA
  Runtime) and `libcublas.so` and `libcublasLt.so` (CUDA BLAS Library), including version-specific file
  names such as the `.so.13` files installed here.
- Section 2.3 allows copying and redistributing Linux object code files without modifying them.

The driver library `libcuda.so.1` is not copied into `DIR/engine`; it belongs to the installed NVIDIA driver.
