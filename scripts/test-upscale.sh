#!/bin/sh
# `kiln upscale`: a job for each picture through the run script queue, strict refusals and a stand-in engine.
set -eu
unset KILN_BIN KILN_DIR KILN_HOME KILN_MODELS
here=$(cd "$(dirname "$0")/.." && pwd); d=$(mktemp -d -p "${TMPDIR:-/tmp}"); k="$here/bin/kiln"
cleanup() {
  for x in "$d"/data "$d"/miss "$d"/train "$d"/engineonly "$d"/priv; do
    [ -d "$x" ] && touch "$x/leave" 2>/dev/null || true
  done
  sleep 0.5
  chmod 644 "$d/caller/locked.png" 2>/dev/null || true
  rm -rf "$d" || true
}
trap cleanup EXIT
up=$(sed -n 's/^pub const UPSCALER: str = "\(.*\)"/\1/p' "$here/kiln/recipe.blood")
mkdir -p "$d/home/kiln" "$d/m/upscale_models" "$d/caller/sub" "$d/empty"
echo 'exit 0' >"$d/home/kiln/start.sh"
cat >"$d/home/kiln/start.sh" <<'W'
#!/bin/sh
umask 077; exec 9>"$1/worker.lock"; flock -n 9 || exit 0
export KILN_DIR="$1"
exec "$2" work >/dev/null 2>&1
W
export PATH="/usr/bin:/bin" KILN_HOME="$d/home" KILN_MODELS="$d/m"
unset KILN_DIR KILN_LORA_MODE KILN_MAX_VRAM KILN_SET || true
make_st() {
  python3 - "$1" "$2" <<'P'
import json, struct, sys
names = [n for n in sys.argv[2].split(",") if n]
header = json.dumps({n: {"dtype": "F32", "shape": [1], "data_offsets": [0, 4]} for n in names}).encode()
open(sys.argv[1], "wb").write(struct.pack("<Q", len(header)) + header + b"\0\0\0\0")
P
}
make_st "$d/m/upscale_models/$up" "block_1.c1_r.eval_conv.weight,conv_cat.weight,upsampler.0.weight"
printf 'original photo\n' >"$d/caller/photo.png"
printf 'original other\n' >"$d/caller/other.jpg"
printf 'original secret\n' >"$d/caller/secret_name.png"
mkdir -p "$d/caller/locked.png" 2>/dev/null || true
rmdir "$d/caller/locked.png"; printf 'locked\n' >"$d/caller/locked.png"; chmod 000 "$d/caller/locked.png"
cp "$d/caller/photo.png" "$d/orig.photo"

# A stand-in engine: reads only the named picture and upscaler, writes output/upscaled.png, and logs scripts.
cat >"$d/stub.c" <<'C'
#include "stable-diffusion.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
static sd_dgl_ctx_t *dgl;
static int runs;
static sd_dgl_file_access_cb_t access_cb;
static void *access_data;
static char last[8192] = "none";
static bool allowed(const char *path, sd_dgl_file_access_t what) {
    return access_cb ? access_cb(path, what, access_data) : false;
}
static void logline(const char *name) {
    const char *dir = getenv("KILN_DIR");
    if (!dir || !*dir) return;
    char p[4096]; snprintf(p, sizeof p, "%s/%s", dir, name);
    FILE *f = fopen(p, "a"); if (f) { fputs("x\n", f); fclose(f); }
}
static int field(const char *src, const char *name, char *out, size_t cap) {
    char key[64]; snprintf(key, sizeof key, "%s = \"", name);
    const char *p = strstr(src, key); if (!p) return 0;
    p += strlen(key); size_t n = 0;
    while (*p && *p != '"' && n + 1 < cap) {
        if (*p == '\\' && p[1]) p++;
        out[n++] = *p++;
    }
    out[n] = 0; return n > 0;
}
sd_dgl_ctx_t *sd_dgl_ctx_create(void) { return (sd_dgl_ctx_t *)&dgl; }
bool sd_dgl_ctx_set(sd_dgl_ctx_t *c, const char *k, const char *v) {
    (void)c; const char *dir = getenv("KILN_DIR");
    if (dir && *dir) {
        char p[4096]; snprintf(p, sizeof p, "%s/set", dir);
        FILE *f = fopen(p, "a"); if (f) { fprintf(f, "%s=%s\n", k, v ? v : ""); fclose(f); }
    }
    return true;
}
sd_status_t sd_dgl_ctx_set_progress_callback(sd_dgl_ctx_t *c, sd_generation_progress_cb_t f, void *d, const sd_progress_options_t *o) {
    (void)c; (void)f; (void)d; (void)o; return SD_STATUS_OK;
}
sd_status_t sd_dgl_ctx_set_file_access_callback(sd_dgl_ctx_t *c, sd_dgl_file_access_cb_t f, void *d) {
    (void)c; access_cb = f; access_data = d; return SD_STATUS_OK;
}
sd_status_t sd_dgl_ctx_unload_models(sd_dgl_ctx_t *c) { (void)c; logline("unloads"); return SD_STATUS_OK; }
void sd_set_log_callback(sd_log_cb_t f, void *d, bool q) { (void)f; (void)d; (void)q; }
const char *sd_get_last_error(void) { return last; }
sd_status_t sd_dgl_check(const char *s, bool t) { (void)s; (void)t; return SD_STATUS_OK; }
sd_status_t sd_dgl_ctx_cancel(sd_dgl_ctx_t *c) { (void)c; return SD_STATUS_OK; }
sd_status_t sd_dgl_run(sd_dgl_ctx_t *c, const char *src, const sd_dgl_input_t *in, size_t n, sd_dgl_result_t **out) {
    (void)c; (void)in; (void)n; runs++; *out = (sd_dgl_result_t *)&runs;
    const char *dir = getenv("KILN_DIR");
    if (dir && *dir) {
        char p[4096]; snprintf(p, sizeof p, "%s/script-%d", dir, runs);
        FILE *f = fopen(p, "w"); if (f) { fputs(src, f); fclose(f); }
    }
    char input[4096] = "", model[4096] = "";
    if (!field(src, "input_path", input, sizeof input) || !field(src, "upscaler_path", model, sizeof model)) {
        snprintf(last, sizeof last, "script lacks input or upscaler"); return SD_STATUS_INVALID_ARGUMENT;
    }
    if (!allowed(input, SD_DGL_FILE_READ) || !allowed(model, SD_DGL_FILE_READ_MODEL)) {
        snprintf(last, sizeof last, "file read denied for '%s'", input); return SD_STATUS_INVALID_ARGUMENT;
    }
    if (dir && *dir) {
        char flag[4096]; snprintf(flag, sizeof flag, "%s/fail", dir);
        if (!access(flag, F_OK)) {
            snprintf(last, sizeof last, "cannot load picture %s", input);
            return SD_STATUS_GENERATION_FAILED;
        }
    }
    if (!allowed("output/upscaled.png", SD_DGL_FILE_WRITE)) {
        snprintf(last, sizeof last, "file write denied"); return SD_STATUS_INVALID_ARGUMENT;
    }
    FILE *f = fopen("output/upscaled.png", "w");
    if (!f) { snprintf(last, sizeof last, "cannot write output"); return SD_STATUS_GENERATION_FAILED; }
    fputs("upscaled\n", f); fclose(f);
    return SD_STATUS_OK;
}
void sd_dgl_result_free(sd_dgl_result_t *r) { (void)r; }
const sd_tensor_t *sd_dgl_result_tensor(const sd_dgl_result_t *r, const char *n) { (void)r; (void)n; return NULL; }
const void *sd_tensor_data(const sd_tensor_t *t) { return t; }
int64_t sd_tensor_dim(const sd_tensor_t *t, size_t a) { (void)t; (void)a; return 0; }
sd_tensor_type_t sd_tensor_type(const sd_tensor_t *t) { (void)t; return SD_TENSOR_U8; }
size_t sd_tensor_rank(const sd_tensor_t *t) { (void)t; return 0; }
bool sd_device_memory(const char *d, size_t *f, size_t *a) { (void)d; (void)f; (void)a; return false; }
C
gcc -std=c2x -D_GNU_SOURCE -Wall -Wextra -O2 -shared -fPIC -I"$here/kiln" "$d/stub.c" -o "$d/stub.so"
mkdata() {
  rm -rf "$1"; mkdir -p "$1/engine"
  cp "$d/stub.so" "$1/engine/libstable-diffusion.so"; echo v0 >"$1/engine/version"
}
D="$d/data"; mkdata "$D"
bad() {
  e=0; "$@" >"$d/o" 2>"$d/e" || e=$?
  [ "$e" = 2 ] || { echo "not exit 2 ($e): $*"; cat "$d/e"; exit 1; }
  [ -z "$(ls "$D/queue" 2>/dev/null || true)" ] || { echo "queued after bad: $*"; exit 1; }
}
# Bad requests, missing or unreadable pictures, missing or training-form upscalers: exit 2 and queue nothing.
bad "$k" upscale --dir "$D"
bad "$k" upscale "$d/caller/photo.png" --recipe nope --dir "$D"
bad "$k" upscale "$d/caller/missing.png" --dir "$D"
grep -q 'cannot read the picture' "$d/e"
bad "$k" upscale "$d/caller" --dir "$D"
bad "$k" upscale "$d/caller/locked.png" --dir "$D"
bad "$k" upscale "$d/caller/photo.png" --priority soon --dir "$D"
bad "$k" upscale "$d/caller/photo.png" --private --detach --dir "$D"
bad "$k" upscale "$d/caller/photo.png" --step 4 --dir "$D"
bad "$k" upscale "$d/caller/photo.png" --id fixed --dir "$D"
DM="$d/miss"; mkdata "$DM"
e=0; KILN_MODELS="$d/empty" "$k" upscale "$d/caller/photo.png" --dir "$DM" >"$d/o" 2>"$d/e" || e=$?
[ "$e" = 2 ]; grep -q 'no upscaler file' "$d/e"; [ ! -e "$DM/queue" ]
mkdir -p "$d/badmodels/upscale_models"; make_st "$d/badmodels/upscale_models/$up" "block_1.c1_r.sk.bias,block_1.c1_r.eval_conv.weight"
DT="$d/train"; mkdata "$DT"
e=0; KILN_MODELS="$d/badmodels" "$k" upscale "$d/caller/photo.png" --dir "$DT" >"$d/o" 2>"$d/e" || e=$?
[ "$e" = 2 ]; grep -qi 'SPAN.*training' "$d/e"; [ ! -e "$DT/queue" ]

# One picture, relative to where the caller stands; only the upscaler loads, and the original stays.
( cd "$d/caller/sub" && "$k" upscale ../photo.png --recipe z-image-turbo --json --dir "$D" >"$d/one" 2>"$d/onee" )
jq -s -e '
  (map(select(.event == "queued")) | length == 1)
  and (map(select(.event == "started")) | length == 1)
  and (.[-1] | .event == "done" and (.files | length == 1))
  and (.[-1].files[0] | endswith("/output/upscaled.png"))
  and (.[-1] | has("file") | not) and (.[-1] | has("seed") | not)
' "$d/one" >/dev/null || { cat "$d/one"; cat "$d/onee"; exit 1; }
onefile=$(jq -rs '.[-1].files[0]' "$d/one"); oneid=$(jq -rs '.[-1].id' "$d/one")
[ -f "$onefile" ] && [ "$(cat "$onefile")" = upscaled ]
cmp "$d/caller/photo.png" "$d/orig.photo"
grep -q 'upscaler_path = "'"$d"'/m/upscale_models/'"$up"'"' "$D/script-1"
grep -q 'input_path = "'"$d"'/caller/photo.png"' "$D/script-1"
grep -q 'load_upscaler(upscaler_path)' "$D/script-1" && grep -q 'image::load(input_path)' "$D/script-1"
! grep -q 'load_dit\|load_unet\|load_text_encoder\|load_vae\|encode_prompt\|sample(' "$D/script-1"
[ "$(cat "$D/label")" = kiln ]; ! grep -q 'photo\|caller' "$D/label"
[ ! -e "$D/unloads" ]
# Two pictures at once: two jobs with their own ids, outputs and ahead counts; one upscaler load.
"$k" upscale "$d/caller/photo.png" "$d/caller/other.jpg" --recipe z-image-turbo --json --dir "$D" >"$d/two"
jq -s -e '
  (map(select(.event == "queued")) | .[0].ahead == 0 and .[1].ahead == 1 and .[0].id != .[1].id)
  and (map(select(.event == "done")) | length == 2 and (all(.files[0] | endswith("/output/upscaled.png"))) and .[0].files[0] != .[1].files[0])
' "$d/two" >/dev/null || { cat "$d/two"; exit 1; }
grep -q 'input_path = "'"$d"'/caller/other.jpg"' "$D/script-3"
[ ! -e "$D/unloads" ]
# Detached: its id waits and prints the new path.
id=$("$k" upscale "$d/caller/photo.png" --recipe z-image-turbo --detach --dir "$D")
timeout 20 "$k" wait "$id" --dir "$D" >"$d/wait"
[ "$(wc -l <"$d/wait")" = 1 ] && grep -q "/runs/$id/output/upscaled.png$" "$d/wait"
[ -f "$D/runs/$id/output/upscaled.png" ]
cmp "$d/caller/photo.png" "$d/orig.photo"
# A failure keeps the picture path out of its message, while the engine's error names it.
touch "$D/fail"
e=0; "$k" upscale "$d/caller/secret_name.png" --recipe z-image-turbo --json --dir "$D" >"$d/failout" || e=$?
rm "$D/fail"
[ "$e" = 1 ]
jq -s -e '.[-1].event == "failed" and .[-1].kind == "Model" and .[-1].message == "A model or LoRA file cannot be used."' "$d/failout" >/dev/null
! grep -q 'secret_name\|/caller/' "$d/failout"
! grep -q 'secret_name\|/caller/' "$D/label"
# The recipe's upscaler is also found beside the engine when the model folders have none.
DE="$d/engineonly"; mkdata "$DE"; make_st "$DE/engine/$up" "block_1.c1_r.eval_conv.weight"
KILN_MODELS="$d/empty" "$k" upscale "$d/caller/photo.png" --recipe z-image-turbo --json --dir "$DE" >"$d/eng"
jq -s -e '.[-1].event == "done" and (.[-1].files[0] | endswith("/output/upscaled.png"))' "$d/eng" >/dev/null
grep -q 'upscaler_path = "'"$DE"'/engine/'"$up"'"' "$DE/script-1"
# Private: only the picture stays, under out/ID, and the caller owns it.
DP="$d/priv"; mkdata "$DP"
"$k" upscale "$d/caller/photo.png" --recipe z-image-turbo --private --json --dir "$DP" >"$d/pv"
jq -s -e '.[-1].event == "done" and (.[-1].files | length == 1) and (.[-1].files[0] | startswith("'"$DP"'/out/"))' "$d/pv" >/dev/null
pv=$(jq -rs '.[-1].files[0]' "$d/pv"); pid=$(jq -rs '.[-1].id' "$d/pv")
[ -f "$pv" ] && [ "$(cat "$pv")" = upscaled ]
[ ! -e "$DP/ledger.jsonl" ] && [ ! -e "$DP/done/$pid.json" ] && [ ! -e "$DP/runs/$pid" ]
[ -z "$(find "$DP/runs" "$DP/live" "$DP/queue" "$DP/running" -mindepth 1 2>/dev/null || true)" ]
cmp "$d/caller/photo.png" "$d/orig.photo"
echo "upscale: ok"
