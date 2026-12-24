#!/bin/sh
# Recipes and families: defaults from the recipe, strict sampler/scheduler names, what a recipe cannot
# follow, model folders and fallbacks, `takes`, and a warm worker that switches family. With stand-ins.
set -eu
unset KILN_BIN KILN_DIR KILN_HOME KILN_MODELS
here=$(cd "$(dirname "$0")/.." && pwd); d=$(mktemp -d); trap 'rm -rf "$d"' EXIT
mkdir -p "$d/home/kiln" "$d/home/recipes" "$d/models" "$d/qdata/engine" "$d/qdata/recipes"
ln -s "$here/recipes" "$d/home/recipes" 2>/dev/null || cp "$here/recipes"/*.json "$d/home/recipes/"
echo 'exit 0' >"$d/home/kiln/start.sh"
k="$here/bin/kiln"
ref() { jq -r "$2" "$here/recipes/$1.json"; }
# Every stand-in model file that the official recipes name.
for r in moss z-image-turbo flux2-klein-4b; do
  for role in base textEncoder vae; do
    file=$(ref "$r" ".files.$role.file"); folder=$(ref "$r" ".files.$role.folder")
    mkdir -p "$d/models/$folder"; echo "$role-$r" >"$d/models/$folder/$file"
  done
done
mkdir -p "$d/models/upscale_models" "$d/models/text_encoders" "$d/models/diffusion_models" "$d/models/vae"
up=$(ref moss .files.upscaler.file); tok=$(ref moss .files.tokenizer.file)
echo up-model >"$d/models/upscale_models/$up"; echo tok-model >"$d/models/text_encoders/$tok"
echo up-engine >"$d/qdata/engine/$up"; echo tok-engine >"$d/qdata/engine/tokenizer.json"; echo v0 >"$d/qdata/engine/version"
echo alt >"$d/models/diffusion_models/alt-base.gguf"; echo alt >"$d/models/text_encoders/alt-te.gguf"; echo alt >"$d/models/vae/alt-vae.safetensors"
# Custom recipes: an unknown family, and narrow step limits.
jq '.name="badfamily" | .family="nope"' "$here/recipes/z-image-turbo.json" >"$d/qdata/recipes/badfamily.json"
jq '.name="narrow" | .limits.minSteps=10 | .limits.maxSteps=20' "$here/recipes/moss.json" >"$d/qdata/recipes/narrow.json"
Q() { KILN_DIR="$d/qdata" KILN_HOME="$d/home" KILN_MODELS="$d/models" "$k" "$@"; }
no() { e=0; Q "$@" >"$d/o" 2>"$d/e" || e=$?; [ "$e" = 2 ] || { echo "not refused ($e): $*"; cat "$d/e"; exit 1; }; }
# Defaults come from each recipe.
id=$(Q draw 'a fox' --recipe z-image-turbo --detach)
jq -e --arg base "$(ref z-image-turbo .files.base.file)" --arg te "$(ref z-image-turbo .files.textEncoder.file)" --arg vae "$(ref z-image-turbo .files.vae.file)" \
  '.recipe == "z-image-turbo" and .width == 1024 and .height == 1024 and .steps == 8 and .cfg == 1 and .cache == 0 and .upscale == true and .sampler == "euler" and .scheduler == "discrete" and .base == $base and .textEncoder == $te and .vae == $vae' "$d/qdata/queue/$id.json" >/dev/null
id=$(Q draw 'a fox' --detach)
jq -e '.recipe == "moss" and .width == 832 and .height == 1216 and .steps == 25 and .cfg == 2 and .cache == 0.8 and .sampler == "er_sde" and .scheduler == "discrete"' "$d/qdata/queue/$id.json" >/dev/null
id=$(Q draw 'a fox' --recipe flux2-klein-4b --detach)
jq -e '.recipe == "flux2-klein-4b" and .width == 1024 and .steps == 4 and .cfg == 1 and .sampler == "euler" and .scheduler == "flux2"' "$d/qdata/queue/$id.json" >/dev/null
# Every default can be overridden, by flags and by JSON.
id=$(Q draw 'a fox' --recipe z-image-turbo --width 512 --height 768 --steps 3 --cfg 2 --cache 0.5 --no-upscale --sampler heun --scheduler karras --base alt-base.gguf --text-encoder alt-te.gguf --vae alt-vae.safetensors --id over --detach)
jq -e '.width == 512 and .height == 768 and .steps == 3 and .cfg == 2 and .cache == 0.5 and .upscale == false and .sampler == "heun" and .scheduler == "karras" and .base == "alt-base.gguf" and .textEncoder == "alt-te.gguf" and .vae == "alt-vae.safetensors"' "$d/qdata/queue/over.json" >/dev/null
printf '{"id":"jover","prompt":"a fox","recipe":"z-image-turbo","sampler":"heun","scheduler":"karras","steps":2}' | Q draw --json --detach >/dev/null
jq -e '.sampler == "heun" and .scheduler == "karras" and .steps == 2 and .width == 1024' "$d/qdata/queue/jover.json" >/dev/null
# Wrong sampler or scheduler names are refused and list the right names.
no draw 'a fox' --sampler nope --detach
grep -q 'euler' "$d/e" && grep -q 'er_sde' "$d/e"
no draw 'a fox' --scheduler nope --detach
grep -q 'discrete' "$d/e" && grep -q 'flux2' "$d/e"
e=0; printf '{"prompt":"a fox","sampler":"nope"}' | Q draw --json --detach >"$d/o" 2>"$d/e" || e=$?
[ "$e" = 2 ] && grep -q 'euler' "$d/e"
# A negative needs cfg above 1, and BREAK in capitals is refused.
no draw 'a fox' --recipe z-image-turbo --negative blurry --cfg 1 --id neg1 --detach
[ ! -e "$d/qdata/queue/neg1.json" ]
id=$(Q draw 'a fox' --recipe z-image-turbo --negative blurry --cfg 2 --id neg2 --detach)
jq -e '.negative == "blurry" and .cfg == 2' "$d/qdata/queue/neg2.json" >/dev/null
no draw 'a fox BREAK a moon' --id brk1 --detach
[ ! -e "$d/qdata/queue/brk1.json" ]
no draw 'a fox' --negative 'a BREAK' --id brk2 --detach
id=$(Q draw 'BREAKFAST at noon' --id okbrk --detach)
[ -e "$d/qdata/queue/okbrk.json" ]
# Step limits come from the recipe.
id=$(Q draw 'a fox' --steps 8 --id few --detach)
jq -e '.steps == 8' "$d/qdata/queue/few.json" >/dev/null
no draw 'a fox' --recipe narrow --steps 9 --detach
no draw 'a fox' --recipe narrow --steps 21 --detach
id=$(Q draw 'a fox' --recipe narrow --steps 10 --detach)
# An unknown family is an input error before anything is queued.
no draw 'a fox' --recipe badfamily --id badfam --detach
grep -q 'nope' "$d/e"; [ ! -e "$d/qdata/queue/badfam.json" ]
# A missing model file is an Input error before anything is queued, and says what to run.
rm -rf "$d/missing"; mkdir -p "$d/missing"
e=0; KILN_DIR="$d/qdata" KILN_HOME="$d/home" KILN_MODELS="$d/missing" "$k" draw 'a fox' --recipe z-image-turbo --id miss1 --detach >"$d/o" 2>"$d/e" || e=$?
[ "$e" = 2 ]; grep -q 'kiln setup z-image-turbo' "$d/e"; [ ! -e "$d/qdata/queue/miss1.json" ]; [ ! -e "$d/qdata/done/miss1.json" ]
# recipes NAME --json adds takes, from the same table that checks a job.
Q recipes z-image-turbo --json | jq -e '.takes.width == 1024 and .takes.height == 1024 and .takes.steps == 8 and .takes.cfg == 1 and .takes.cache == 0 and .takes.upscale == true and .takes.sampler == "euler" and .takes.scheduler == "discrete" and (.takes | has("negative") | not) and .takes.base == "z_image_turbo-Q4_K.gguf"' >/dev/null
Q recipes flux2-klein-4b --json | jq -e '.takes.steps == 4 and .takes.scheduler == "flux2" and (.takes | has("negative") | not)' >/dev/null
Q recipes moss --json | jq -e '.takes.steps == 25 and .takes.sampler == "er_sde" and .takes.negative == ""' >/dev/null
# A stand-in engine records each script and every unload, and saves a 2x2 picture.
cat >"$d/engine.c" <<'C'
#include "stable-diffusion.h"
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <unistd.h>
static sd_generation_progress_cb_t tell; static int runs; static const unsigned char pixels[12];
static void logline(const char *s) { char p[4096]; snprintf(p, sizeof p, "%s/engine.log", getenv("KILN_DIR")); FILE *f = fopen(p, "a"); if (f) { fputs(s, f); fputc('\n', f); fclose(f); } }
sd_dgl_ctx_t *sd_dgl_ctx_create(void) { return (sd_dgl_ctx_t *)&runs; }
bool sd_dgl_ctx_set(sd_dgl_ctx_t *c, const char *k, const char *v) { (void)c; (void)k; (void)v; return true; }
sd_status_t sd_dgl_ctx_set_progress_callback(sd_dgl_ctx_t *c, sd_generation_progress_cb_t f, void *d, const sd_progress_options_t *o) { (void)c; (void)d; (void)o; tell = f; return SD_STATUS_OK; }
void sd_set_log_callback(sd_log_cb_t f, void *d, bool q) { (void)f; (void)d; (void)q; }
sd_status_t sd_dgl_ctx_unload_models(sd_dgl_ctx_t *c) { (void)c; logline("unload"); return SD_STATUS_OK; }
sd_status_t sd_dgl_run(sd_dgl_ctx_t *c, const char *s, const sd_dgl_input_t *in, size_t n, sd_dgl_result_t **r) {
    (void)c; (void)in; (void)n; runs++; char p[4096]; snprintf(p, sizeof p, "%s/script-%d", getenv("KILN_DIR"), runs); FILE *f = fopen(p, "w"); if (f) { fputs(s, f); fclose(f); }
    logline("run"); *r = (sd_dgl_result_t *)&runs; return SD_STATUS_OK; }
void sd_dgl_result_free(sd_dgl_result_t *r) { (void)r; }
const char *sd_get_last_error(void) { return "none"; }
const sd_tensor_t *sd_dgl_result_tensor(const sd_dgl_result_t *r, const char *n) { (void)r; return strcmp(n, "image") ? NULL : (const sd_tensor_t *)pixels; }
const void *sd_tensor_data(const sd_tensor_t *t) { return t; }
int64_t sd_tensor_dim(const sd_tensor_t *t, size_t a) { (void)t; return a ? 2 : 3; }
sd_tensor_type_t sd_tensor_type(const sd_tensor_t *t) { (void)t; return SD_TENSOR_U8; }
size_t sd_tensor_rank(const sd_tensor_t *t) { (void)t; return 3; }
sd_status_t sd_dgl_ctx_cancel(sd_dgl_ctx_t *c) { (void)c; return SD_STATUS_OK; }
bool sd_device_memory(const char *d, size_t *f, size_t *a) { (void)d; (void)f; (void)a; return false; }
C
gcc -std=c2x -D_GNU_SOURCE -Wall -Wextra -O2 -shared -fPIC -I"$here/kiln" "$d/engine.c" -o "$d/qdata/engine/libstable-diffusion.so"
W() { mkdir -p "$1/engine"; cp "$d/qdata/engine/libstable-diffusion.so" "$1/engine/"; echo v0 >"$1/engine/version"; cp "$d/qdata/engine/$up" "$1/engine/$up"; cp "$d/qdata/engine/tokenizer.json" "$1/engine/tokenizer.json"; }
# One warm worker draws moss, then z-image twice, then flux: it unloads once for each new family.
D="$d/worker1"; W "$D"; mkdir -p "$D/recipes"
id1=$(KILN_DIR="$D" KILN_HOME="$d/home" KILN_MODELS="$d/models" "$k" draw 'a moss fox' --warm 1s --seed 1 --detach)
id2=$(KILN_DIR="$D" KILN_HOME="$d/home" KILN_MODELS="$d/models" "$k" draw 'a z fox' --recipe z-image-turbo --warm 1s --seed 2 --detach)
id3=$(KILN_DIR="$D" KILN_HOME="$d/home" KILN_MODELS="$d/models" "$k" draw 'a z fox again' --recipe z-image-turbo --warm 1s --seed 3 --detach)
id4=$(KILN_DIR="$D" KILN_HOME="$d/home" KILN_MODELS="$d/models" "$k" draw 'a flux fox' --recipe flux2-klein-4b --warm 1s --seed 4 --detach)
KILN_DIR="$D" KILN_HOME="$d/home" KILN_MODELS="$d/models" timeout 20 "$k" work >"$d/wlog" 2>&1 || true
for id in "$id1" "$id2" "$id3" "$id4"; do jq -e '.event == "done"' "$D/done/$id.json" >/dev/null || { cat "$d/wlog"; exit 1; }; done
[ "$(grep -c '^unload$' "$D/engine.log")" = 2 ]
[ "$(grep -c '^run$' "$D/engine.log")" = 4 ]
grep -q 'load_dit("'"$d"'/models/diffusion_models/moss_image_sft_int8_convrot.safetensors", family = "moss_image", attn_type = "int8")' "$D/script-1"
grep -q 'tokenizer = "'"$d"'/models/text_encoders/'"$tok"'"' "$D/script-1"
grep -q 'upscale(load_upscaler("'"$d"'/models/upscale_models/'"$up"'", tile_size = 0), image)' "$D/script-1"
grep -q 'load_dit("'"$d"'/models/diffusion_models/'"$(ref z-image-turbo .files.base.file)"'", family = "z_image", params_backend = "cpu")' "$D/script-2"
grep -q 'load_text_encoder("'"$d"'/models/text_encoders/'"$(ref z-image-turbo .files.textEncoder.file)"'", family = "z_image", params_backend = "cpu")' "$D/script-2"
grep -q 'load_vae("'"$d"'/models/vae/'"$(ref z-image-turbo .files.vae.file)"'", family = "z_image", params_backend = "cpu")' "$D/script-2"
grep -q 'positive = encode_prompt' "$D/script-2"; ! grep -q 'negative' "$D/script-2"; ! grep -q 'cfg(' "$D/script-2"
grep -q 'scheduler = "discrete", flow_shift = 3' "$D/script-2"; grep -q 'method = "euler"' "$D/script-2"
grep -q 'params_backend = "cpu"' "$D/script-2"; grep -q 'load_upscaler("'"$d"'/models/upscale_models/'"$up"'", tile_size = 0, params_backend = "cpu")' "$D/script-2"
grep -q 'family = "flux2_klein"' "$D/script-4"; grep -q 'scheduler = "flux2", flow_shift = 1' "$D/script-4"; grep -q 'params_backend = "cpu"' "$D/script-4"
# Each of several takes is a picture of its own, with seeds in a row, and the worker draws them all.
DT="$d/takes"; W "$DT"
ids=$(KILN_DIR="$DT" KILN_HOME="$d/home" KILN_MODELS="$d/models" "$k" draw 'three foxes' --recipe z-image-turbo --takes 3 --warm 1s --seed 7 --detach)
KILN_DIR="$DT" KILN_HOME="$d/home" KILN_MODELS="$d/models" timeout 20 "$k" work >"$d/wlogt" 2>&1 || true
[ "$(for id in $ids; do jq -r '"\(.event) \(.seed)"' "$DT/done/$id.json"; done | tr '\n' ' ')" = "done 7 done 8 done 9 " ] || { echo "takes were not drawn"; cat "$DT"/done/*.json; exit 1; }
# The old places beside the engine are a fallback only when the model folders have no such file.
rm "$d/models/text_encoders/$tok" "$d/models/upscale_models/$up"
D2="$d/worker2"; W "$D2"; mkdir -p "$D2/recipes"
id5=$(KILN_DIR="$D2" KILN_HOME="$d/home" KILN_MODELS="$d/models" "$k" draw 'a moss fox' --warm 1s --seed 5 --detach)
KILN_DIR="$D2" KILN_HOME="$d/home" KILN_MODELS="$d/models" timeout 20 "$k" work >"$d/wlog2" 2>&1 || true
jq -e '.event == "done"' "$D2/done/$id5.json" >/dev/null
grep -q 'tokenizer = "'"$D2"'/engine/tokenizer.json"' "$D2/script-1"
grep -q 'load_upscaler("'"$D2"'/engine/'"$up"'", tile_size = 0)' "$D2/script-1"
# Warming loads the recipe that is asked for, in place of another, and encodes the empty negative where cfg needs it.
D3="$d/worker3"; W "$D3"; w() { KILN_DIR="$D3" KILN_HOME="$d/home" KILN_MODELS="$d/models" "$k" "$@"; }
w warm --for 4s >/dev/null; w work >"$d/wlog3" 2>&1 & a=$!
until [ -e "$D3/script-1" ]; do sleep 0.05; done; sleep 0.3
w warm --recipe z-image-turbo --for 1s >/dev/null; until [ -e "$D3/script-2" ]; do sleep 0.05; done; wait $a || true
grep -q 'family = "moss_image"' "$D3/script-1"; grep -q 'negative = encode_prompt(text, "")' "$D3/script-1"
grep -q 'family = "z_image"' "$D3/script-2"; [ "$(cat "$D3/engine.log" | tr '\n' ' ')" = "run unload run " ]
e=0; w warm --recipe nope >/dev/null 2>&1 || e=$?; [ "$e" = 2 ]
# The shell that starts a worker keeps no lock of its caller, or it would wait for the card that it holds itself.
echo 'sleep 3' >"$d/home/kiln/start.sh"; : >"$d/card.lock"
( exec 5>"$d/card.lock"; flock -s 5; w warm --for 1s >/dev/null )
flock -w 1 "$d/card.lock" true || { echo "the starter holds its caller's lock"; exit 1; }
echo "families: ok"
