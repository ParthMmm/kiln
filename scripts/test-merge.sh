#!/bin/sh
# Merged LoRAs with a stand-in engine, no card: the joined file is merged, a merge that fails still gives a picture, and `facts` says so.
set -eu
unset KILN_BIN KILN_DIR KILN_HOME KILN_MODELS
here=$(cd "$(dirname "$0")/.." && pwd); d=$(mktemp -d); trap 'rm -rf "$d"' EXIT
mkdir -p "$d/m/diffusion_models" "$d/m/text_encoders" "$d/m/vae" "$d/m/loras" "$d/data/engine" "$d/home/kiln"; echo 'exit 0' >"$d/home/kiln/start.sh"
name() { sed -n "s/^pub const $1: str = \"\(.*\)\"/\1/p" "$here/kiln/recipe.blood"; }
echo base >"$d/m/diffusion_models/$(name BASE)"; echo te >"$d/m/text_encoders/$(name TEXT_ENCODER)"; echo vae >"$d/m/vae/$(name VAE)"
echo up >"$d/data/engine/$(name UPSCALER)"; echo tok >"$d/data/engine/tokenizer.json"
# A LoRA of rank 1 for one layer, all zeros.
head='{"diffusion_model.layers.0.proj.ffn_down.lora_A.weight":{"dtype":"BF16","shape":[1,8192],"data_offsets":[0,16384]},"diffusion_model.layers.0.proj.ffn_down.lora_B.weight":{"dtype":"BF16","shape":[3072,1],"data_offsets":[16384,22528]}}'
for f in a b; do { printf "\\$(printf %o $((${#head} % 256)))\\$(printf %o $((${#head} / 256)))\\0\\0\\0\\0\\0\\0"; printf %s "$head"; head -c 22528 /dev/zero; } >"$d/m/loras/$f.safetensors"; done
# Keeps each script. `short` in the folder makes a merge fail, `broken` everything, `stop` answers a merge as `kiln stop` does.
cat >"$d/engine.c" <<'C'
#include "stable-diffusion.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
static sd_generation_progress_cb_t tell; static int runs; static const unsigned char pixels[12];
static bool has(const char *n) { char p[4096]; snprintf(p, sizeof p, "%s/%s", getenv("KILN_DIR"), n); return !access(p, F_OK); }
sd_dgl_ctx_t *sd_dgl_ctx_create(void) { return (sd_dgl_ctx_t *)&runs; }
bool sd_dgl_ctx_set(sd_dgl_ctx_t *c, const char *k, const char *v) { (void)c; char p[4096]; snprintf(p, sizeof p, "%s/set", getenv("KILN_DIR")); FILE *f = fopen(p, "a"); if (f) { fprintf(f, "%s=%s\n", k, v); fclose(f); } return true; }
sd_status_t sd_dgl_ctx_set_progress_callback(sd_dgl_ctx_t *c, sd_generation_progress_cb_t f, void *d, const sd_progress_options_t *o) { (void)c, (void)d, (void)o; tell = f; return SD_STATUS_OK; }
void sd_set_log_callback(sd_log_cb_t f, void *d, bool q) { (void)f, (void)d, (void)q; }
sd_status_t sd_dgl_run(sd_dgl_ctx_t *c, const char *s, const sd_dgl_input_t *in, size_t n, sd_dgl_result_t **r) {
    (void)c, (void)in, (void)n; char p[4096]; snprintf(p, sizeof p, "%s/script-%d", getenv("KILN_DIR"), ++runs); FILE *f = fopen(p, "w"); if (f) { fputs(s, f); fclose(f); }
    bool merge = strstr(s, "mode = \"merge\"");
    if (merge && has("stop")) return SD_STATUS_CANCELLED;
    if (has("broken") || (merge && has("short"))) return SD_STATUS_INVALID_ARGUMENT;
    *r = (sd_dgl_result_t *)&runs; return SD_STATUS_OK; }
void sd_dgl_result_free(sd_dgl_result_t *r) { (void)r; }
const char *sd_get_last_error(void) { return "no room"; }
const sd_tensor_t *sd_dgl_result_tensor(const sd_dgl_result_t *r, const char *n) { (void)r; return strcmp(n, "image") ? NULL : (const sd_tensor_t *)pixels; }
const void *sd_tensor_data(const sd_tensor_t *t) { return t; }
int64_t sd_tensor_dim(const sd_tensor_t *t, size_t a) { (void)t; return a ? 2 : 3; }
sd_tensor_type_t sd_tensor_type(const sd_tensor_t *t) { (void)t; return SD_TENSOR_U8; }
size_t sd_tensor_rank(const sd_tensor_t *t) { (void)t; return 3; }
sd_status_t sd_dgl_ctx_cancel(sd_dgl_ctx_t *c) { (void)c; return SD_STATUS_OK; }
bool sd_device_memory(const char *d, size_t *f, size_t *a) { (void)d, (void)f, (void)a; return false; }
C
gcc -std=c2x -D_GNU_SOURCE -Wall -Wextra -O2 -shared -fPIC -I"$here/kiln" "$d/engine.c" -o "$d/data/engine/libstable-diffusion.so"
D="$d/data"; export KILN_DIR="$D" KILN_HOME="$d/home" KILN_MODELS="$d/m"; k="$here/bin/kiln"
unset KILN_LORA_MODE KILN_MAX_VRAM || true
mode=
run_mode() { if [ -n "$mode" ]; then KILN_LORA_MODE="$mode" "$@"; else "$@"; fi; }
# One picture in a worker of its own; prints its result.
draw() { rm -f "$D"/script-* "$D/set" "$D/stay.json"; id=$(run_mode "$k" draw x --warm 1s --detach "$@"); run_mode timeout 20 "$k" work >"$d/log" 2>&1 || true; cat "$D/done/$id.json"; }
is() { jq -e "$1" "$d/r" >/dev/null || { echo "not so: $1"; cat "$d/r" "$d/log"; exit 1; }; }
# Runs that draw 832 wide; after a failure the worker also tries to load its models with a small one.
scripts() { n=$(grep -l 'width = 832' "$D"/script-* | wc -l); [ "$n" = "$1" ] || { echo "$n runs, not $1"; cat "$d/r"; exit 1; }; }
two="--priority interactive --lora a.safetensors=0.5 --lora b.safetensors=2"
draw $two >"$d/r"; is '.event == "done" and .facts.loraMode == "merge" and .facts.lorasJoined == 2 and (.facts.mergeFailed|not) and .facts.maxVramGiB == 11.2'; scripts 1
grep -q '/joined/.*weights = \[1.0\], mode = "merge"' "$D/script-1"; grep -qx 'max_vram=11.2' "$D/set"
touch "$D/short"; draw $two >"$d/r"; is '.event == "done" and .facts.loraMode == "joined" and .facts.lorasJoined == 2 and .facts.mergeFailed'; scripts 2; grep -q '/joined/.*mode = "forward"' "$D/script-2"
# Without LoRAs the limit is the same, so nothing loads again; another mode has none.
draw --priority interactive >"$d/r"; is '.event == "done" and .facts.maxVramGiB == 11.2 and (.facts.mergeFailed|not)'; scripts 1
mode=joined; draw $two >"$d/r"; is '.event == "done" and .facts.loraMode == "joined" and .facts.maxVramGiB == 0 and (.facts.mergeFailed|not)'; scripts 1; mode=
# A stop is no failed merge, and a second failure is the picture's own.
touch "$D/stop"; draw $two >"$d/r"; is '.event == "failed" and .kind == "Stopped"'; scripts 1; rm "$D/stop"
touch "$D/broken"; draw $two >"$d/r"; is '.event == "failed" and .kind == "Engine"'; scripts 2
echo "merge: ok"
