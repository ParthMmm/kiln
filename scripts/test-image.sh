#!/bin/sh
# `kiln draw --image`, `--strength`, `--mask` and `--edit` with stand-in models and engine.
set -eu
unset KILN_BIN KILN_DIR KILN_HOME KILN_MODELS
here=$(cd "$(dirname "$0")/.." && pwd); d=$(mktemp -d); trap 'rm -rf "$d"' EXIT
k="$here/bin/kiln"
name() { sed -n "s/^pub const $1: str = \"\(.*\)\"/\1/p" "$here/kiln/recipe.blood"; }
ref() { jq -r "$2" "$here/recipes/$1.json"; }
mkdir -p "$d/home/kiln" "$d/models" "$d/data/engine"
echo 'exit 0' >"$d/home/kiln/start.sh"
for r in moss z-image-turbo flux2-klein-4b; do
  for role in base textEncoder vae; do
    file=$(ref "$r" ".files.$role.file"); folder=$(ref "$r" ".files.$role.folder")
    mkdir -p "$d/models/$folder"; echo "$role-$r" >"$d/models/$folder/$file"
  done
done
mkdir -p "$d/models/upscale_models" "$d/models/text_encoders"
up=$(name UPSCALER); tok=$(ref moss .files.tokenizer.file)
echo up >"$d/models/upscale_models/$up"; echo up >"$d/data/engine/$up"
echo tok >"$d/models/text_encoders/$tok"; echo tok >"$d/data/engine/tokenizer.json"; echo v0 >"$d/data/engine/version"
magick -size 1000x750 "xc:rgb(200,100,50)" "$d/pic.png"
magick -size 1000x750 xc:black -fill white -draw 'rectangle 400,300 600,450' "$d/mask.png"
magick -size 500x375 xc:black "$d/small-mask.png"
magick -size 640x480 "xc:rgb(20,150,80)" "$d/edit.png"
echo 'this is not a picture' >"$d/bad.png"
source_pic="$d/pic.png"; source_mask="$d/mask.png"; source_edit="$d/edit.png"

# A stand-in engine records each script, answers the file check, and returns a 2x2 picture.
cat >"$d/engine.c" <<'C'
#include "stable-diffusion.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
static sd_generation_progress_cb_t tell; static sd_dgl_file_access_cb_t access_cb; static void *access_data;
static int runs; static const unsigned char pixels[12];
static void logline(const char *s) { char p[4096]; snprintf(p, sizeof p, "%s/log", getenv("KILN_DIR")); FILE *f = fopen(p, "a"); if (f) { fputs(s, f); fputc('\n', f); fclose(f); } }
sd_dgl_ctx_t *sd_dgl_ctx_create(void) { return (sd_dgl_ctx_t *)&runs; }
bool sd_dgl_ctx_set(sd_dgl_ctx_t *c, const char *k, const char *v) { (void)c; (void)k; (void)v; return true; }
sd_status_t sd_dgl_ctx_set_progress_callback(sd_dgl_ctx_t *c, sd_generation_progress_cb_t f, void *d, const sd_progress_options_t *o) { (void)c; (void)d; (void)o; tell = f; return SD_STATUS_OK; }
void sd_set_log_callback(sd_log_cb_t f, void *d, bool q) { (void)f; (void)d; (void)q; }
sd_status_t sd_dgl_ctx_unload_models(sd_dgl_ctx_t *c) { (void)c; logline("unload"); return SD_STATUS_OK; }
sd_status_t sd_dgl_ctx_set_file_access_callback(sd_dgl_ctx_t *c, sd_dgl_file_access_cb_t f, void *d) { (void)c; access_cb = f; access_data = d; return SD_STATUS_OK; }
static bool has(const char *n) { char p[4096]; snprintf(p, sizeof p, "%s/%s", getenv("KILN_DIR"), n); return !access(p, F_OK); }
static void probe(const char *name, const char *path, sd_dgl_file_access_t what) {
    bool ok = access_cb ? access_cb(path, what, access_data) : false;
    char line[4096]; snprintf(line, sizeof line, "access %s %s %d", name, what == SD_DGL_FILE_READ_MODEL ? "model" : "read", ok);
    logline(line);
}
sd_status_t sd_dgl_run(sd_dgl_ctx_t *c, const char *s, const sd_dgl_input_t *in, size_t n, sd_dgl_result_t **r) {
    (void)c; (void)in; (void)n; runs++;
    char p[4096]; snprintf(p, sizeof p, "%s/script-%d", getenv("KILN_DIR"), runs);
    FILE *f = fopen(p, "w"); if (f) { fputs(s, f); fclose(f); }
    if (access_cb) {
        const char *v;
        if ((v = getenv("PROBE_IMAGE"))) probe("image", v, SD_DGL_FILE_READ);
        if ((v = getenv("PROBE_MASK"))) probe("mask", v, SD_DGL_FILE_READ);
        if ((v = getenv("PROBE_MODEL"))) probe("model", v, SD_DGL_FILE_READ_MODEL);
        if ((v = getenv("PROBE_SECRET"))) { probe("secret", v, SD_DGL_FILE_READ); probe("secret-model", v, SD_DGL_FILE_READ_MODEL); }
    } else logline("access none");
    if (has("oom") && !strstr(s, "\"warm\"")) { *r = (sd_dgl_result_t *)&runs; return SD_STATUS_GENERATION_FAILED; }
    *r = (sd_dgl_result_t *)&runs; return SD_STATUS_OK;
}
void sd_dgl_result_free(sd_dgl_result_t *r) { (void)r; }
const char *sd_get_last_error(void) { return "cannot allocate buffer for secret-file.png"; }
const sd_tensor_t *sd_dgl_result_tensor(const sd_dgl_result_t *r, const char *n) { (void)r; return strcmp(n, "image") ? NULL : (const sd_tensor_t *)pixels; }
const void *sd_tensor_data(const sd_tensor_t *t) { return t; }
int64_t sd_tensor_dim(const sd_tensor_t *t, size_t a) { (void)t; return a ? 2 : 3; }
sd_tensor_type_t sd_tensor_type(const sd_tensor_t *t) { (void)t; return SD_TENSOR_U8; }
size_t sd_tensor_rank(const sd_tensor_t *t) { (void)t; return 3; }
sd_status_t sd_dgl_ctx_cancel(sd_dgl_ctx_t *c) { (void)c; return SD_STATUS_OK; }
bool sd_device_memory(const char *d, size_t *f, size_t *a) { (void)d; (void)f; (void)a; return false; }
C
gcc -std=c2x -D_GNU_SOURCE -Wall -Wextra -O2 -shared -fPIC -I"$here/kiln" "$d/engine.c" -o "$d/data/engine/libstable-diffusion.so"
export KILN_HOME="$d/home" KILN_MODELS="$d/models" KILN_DIR="$d/data"
D="$d/data"

# A job can be queued with the real worker left for us to start.
Q() { "$k" "$@"; }
refuse() { e=0; "$@" >"$d/o" 2>"$d/e" || e=$?; [ "$e" = 2 ] || { echo "not refused ($e): $*"; cat "$d/e"; exit 1; }; [ ! -s "$d/o" ] || { echo "wrote output: $*"; exit 1; }; }
nojob() { [ ! -e "$D/queue/$1.json" ] || { echo "queued after error: $1"; exit 1; }; }
work_all() { rm -f "$D/stay.json"; timeout 20 "$k" work >"$d/work.log" 2>&1 || { cat "$d/work.log"; exit 1; }; }
newscript() { n=$(ls "$D"/script-* 2>/dev/null | wc -l); echo $((n + 1)); }

# Wrong combinations are refused with exit 2 before anything is queued.
refuse "$k" draw 'a fox' --image "$source_pic" --edit "$source_edit" --recipe flux2-klein-4b --id bad1 --detach; nojob bad1
refuse "$k" draw 'a fox' --mask "$source_mask" --id bad2 --detach; nojob bad2
refuse "$k" draw 'a fox' --strength 0.5 --id bad3 --detach; nojob bad3
refuse "$k" draw 'a fox' --strength 0 --image "$source_pic" --id bad4 --detach; nojob bad4
refuse "$k" draw 'a fox' --strength 1.1 --image "$source_pic" --id bad5 --detach; nojob bad5
refuse "$k" draw 'a fox' --image "$source_pic" --mask "$source_mask" --width 512 --height 512 --id bad6 --detach; nojob bad6
refuse "$k" draw 'a fox' --image "$source_pic" --mask "$source_mask" --upscale --id bad7 --detach; nojob bad7
refuse "$k" draw 'a fox' --image "$source_pic" --width 512 --id bad8 --detach; nojob bad8
refuse "$k" draw 'a fox' --image "$source_pic" --height 512 --id bad9 --detach; nojob bad9
refuse "$k" draw 'a fox' --edit "$source_edit" --recipe moss --id bad10 --detach; nojob bad10
grep -q 'flux2-klein-4b' "$d/e"
refuse "$k" draw 'a fox' --edit "$source_edit" --recipe z-image-turbo --id bad11 --detach; nojob bad11
grep -q 'flux2-klein-4b' "$d/e"
refuse "$k" draw 'a fox' --edit "$source_edit" --strength 0.5 --recipe flux2-klein-4b --id bad12 --detach; nojob bad12
# Missing, unreadable and wrongly sized files are found before queuing, and name no path.
refuse "$k" draw 'a fox' --image "$d/missing.png" --id bad13 --detach; nojob bad13
refuse "$k" draw 'a fox' --image "$d/bad.png" --id bad14 --detach; nojob bad14
refuse "$k" draw 'a fox' --image "$source_pic" --mask "$d/missing.png" --id bad15 --detach; nojob bad15
refuse "$k" draw 'a fox' --image "$source_pic" --mask "$d/small-mask.png" --id bad16 --detach; nojob bad16
refuse "$k" draw 'a fox' --edit "$d/bad.png" --recipe flux2-klein-4b --id bad17 --detach; nojob bad17
! grep -q 'pic.png\|mask.png\|bad.png\|edit.png' "$d/e"
# JSON fields are the same facts, with the same refusals.
e=0; printf '{"prompt":"x","image":"%s","edit":"%s"}' "$source_pic" "$source_edit" | "$k" draw --json --detach >"$d/o" 2>"$d/e" || e=$?; [ "$e" = 2 ]; nojob bad18
e=0; printf '{"prompt":"x","strength":0.5}' | "$k" draw --json --detach >"$d/o" 2>"$d/e" || e=$?; [ "$e" = 2 ]
e=0; printf '{"prompt":"x","image":"%s","mask":"%s","upscale":true}' "$source_pic" "$source_mask" | "$k" draw --json --detach >"$d/o" 2>"$d/e" || e=$?; [ "$e" = 2 ]
e=0; printf '{"prompt":"x","image":5}' | "$k" draw --json --detach >"$d/o" 2>"$d/e" || e=$?; [ "$e" = 2 ]
[ ! -e "$D/queue" ] || [ -z "$(ls "$D/queue")" ]

# `takes` shows the new options, and edit only for the recipe that can.
"$k" recipes z-image-turbo --json | jq -e '.takes.image == "" and .takes.strength == 0.6 and .takes.mask == "" and (.takes | has("edit") | not)' >/dev/null
"$k" recipes moss --json | jq -e '.takes.image == "" and .takes.strength == 0.6 and .takes.mask == "" and (.takes | has("edit") | not)' >/dev/null
"$k" recipes flux2-klein-4b --json | jq -e '.takes.image == "" and .takes.strength == 0.6 and .takes.mask == "" and .takes.edit == ""' >/dev/null

# Relative paths start where the caller stands; the size follows the picture and the recipe.
( cd "$d" && "$k" draw 'a fox' --image pic.png --strength 0.4 --recipe z-image-turbo --priority interactive --warm 1s --id img_rel --detach >/dev/null )
jq -e --arg p "$source_pic" '.image == $p and .strength == 0.4 and .width == 1008 and .height == 752 and .mask == "" and .edit == "" and .upscale == true' "$D/queue/img_rel.json" >/dev/null
( cd "$d" && "$k" draw 'a fox' --image pic.png --width 512 --height 768 --no-upscale --priority interactive --warm 1s --id img_wh --detach >/dev/null )
jq -e '.width == 512 and .height == 768 and .upscale == false' "$D/queue/img_wh.json" >/dev/null
# Every family starts from the picture's latent at the requested strength.
for r in moss z-image-turbo flux2-klein-4b; do
  "$k" draw 'a fox' --image "$source_pic" --strength 0.35 --recipe "$r" --priority interactive --warm 1s --id "img_$r" --detach >/dev/null
done
# Mask jobs keep the picture size, force upscale off, and crop around the white part.
"$k" draw 'a fox' --image "$source_pic" --mask "$source_mask" --strength 0.65 --recipe z-image-turbo --priority interactive --warm 1s --id mask_z --detach >/dev/null
jq -e '.width == 1000 and .height == 750 and .upscale == false and .strength == 0.65 and .mask != "" and .image != ""' "$D/queue/mask_z.json" >/dev/null
"$k" draw 'a fox' --image "$source_pic" --mask "$source_mask" --no-upscale --recipe moss --priority interactive --warm 1s --id mask_m --detach >/dev/null
# Edit uses the flux2_klein recipe only, and its size follows the edit picture.
"$k" draw 'make it blue' --edit "$source_edit" --recipe flux2-klein-4b --priority interactive --warm 1s --id edit_f --detach >/dev/null
jq -e '.edit != "" and .image == "" and .width == 640 and .height == 480 and .recipe == "flux2-klein-4b"' "$D/queue/edit_f.json" >/dev/null
# JSON supplies the same fields.
printf '{"prompt":"a fox","image":"%s","mask":"%s","strength":0.7,"recipe":"z-image-turbo","priority":"interactive","warm":"1s","id":"mask_j"}' "$source_pic" "$source_mask" | ( cd "$d" && "$k" draw --json --detach >/dev/null )
jq -e '.strength == 0.7 and .width == 1000 and .height == 750 and .upscale == false' "$D/queue/mask_j.json" >/dev/null
# The worker draws all of them; probe the file check while the drawings run.
echo secret >"$d/secret.txt"
(
  export PROBE_IMAGE="$source_pic" PROBE_MASK="$source_mask" PROBE_SECRET="$d/secret.txt"
  export PROBE_MODEL="$d/models/$(ref z-image-turbo .files.base.folder)/$(ref z-image-turbo .files.base.file)"
  work_all
)
for id in img_rel img_wh img_moss img_z-image-turbo img_flux2-klein-4b mask_z mask_m mask_j edit_f; do
  jq -e '.event == "done"' "$D/done/$id.json" >/dev/null || { echo "not done: $id"; exit 1; }
done
jq -e '.width == 1000 and .height == 750' "$D/done/mask_z.json" >/dev/null
# The probe allowed the named picture, mask and model, and refused anything else.
grep -Fx 'access image read 1' "$D/log" >/dev/null || { cat "$D/log"; exit 1; }
grep -Fx 'access mask read 1' "$D/log" >/dev/null || { cat "$D/log"; exit 1; }
grep -Fx 'access model model 1' "$D/log" >/dev/null || { cat "$D/log"; exit 1; }
grep -Fx 'access secret read 0' "$D/log" >/dev/null || { cat "$D/log"; exit 1; }
grep -Fx 'access secret-model model 0' "$D/log" >/dev/null || { cat "$D/log"; exit 1; }

# Each drawing script uses the right operations, including crop, grow, feather and the original mask weight.
# Every family's image script starts from the picture's latent at the requested strength.
for r in moss z-image-turbo flux2-klein-4b; do
  found=0
  for s in "$D"/script-*; do
    if grep -q "$source_pic" "$s" && grep -q "family = \"$(ref "$r" .family)\"" "$s" && grep -q 'slice_sigmas_by_strength(make_sigmas(.*, 0.35)' "$s"; then
      grep -q 'image::load' "$s" && grep -q 'fit_canvas' "$s" && grep -q 'vae_encode' "$s" && grep -q 'vae_to_dit_latents' "$s"
      found=1
    fi
  done
  [ "$found" = 1 ] || { echo "no image script for $r"; exit 1; }
done
# The mask script crops around the white part with context, grows and feathers the mask, draws at the model's size and pastes back.
ms=$(grep -l 'regions::plan_mask_crops' "$D"/script-* | head -1)
grep -q "$source_mask" "$ms" && grep -q "$source_pic" "$ms"
grep -q 'regions::plan_mask_crops(\[mask\], aspect = \[1024, 1024\], padding = 32)' "$ms"
grep -q 'mask_draw = tensor::interpolate' "$ms" && grep -q 'grown_draw = grow_mask(mask_draw)' "$ms"
grep -q 'tensor::max_pool2d' "$ms" && grep -q 'tensor::gaussian_blur' "$ms"
grep -q 'feather_draw = tensor::gaussian_blur' "$ms" && grep -q 'denoise_mask = latent_mask(feather_draw' "$ms"
grep -q 'tensor::lerp(background, foreground, weight)' "$ms"
grep -q 'weight = tensor::mul(white, tensor::clamp(' "$ms"
grep -q 'white = tensor::affine(tensor::cast(region_mask' "$ms"
grep -q 'tensor::replace_slice' "$ms" && grep -q 'return paste_region' "$ms"
grep -q 'base = base, denoise_mask = denoise_mask' "$ms"
# A mask job of moss draws at the recipe's model size too.
mm=$(grep -l 'aspect = \[832, 1216\]' "$D"/script-* | head -1)
[ -n "$mm" ] && grep -q 'regions::plan_mask_crops' "$mm"
# The edit script uses flux2's reference latent path.
es=$(grep -l 'ref_latents = reference_latents' "$D"/script-* | head -1)
grep -q "$source_edit" "$es" && grep -q 'encode_reference' "$es" && grep -q 'prepare_reference' "$es"
grep -q 'ref_index_mode = "increase"' "$es" && grep -q 'encode_prompt' "$es"
! grep -q 'slice_sigmas_by_strength' "$es"

# Private paths stay out of labels, failed messages and facts.
"$k" draw 'a fox' --image "$source_pic" --mask "$source_mask" --recipe z-image-turbo --label private --priority interactive --warm 1s --id priv_ok --detach >/dev/null
work_all
jq -e '.event == "done" and (.facts | tostring | contains("pic.png") | not) and (.facts | tostring | contains("mask.png") | not)' "$D/done/priv_ok.json" >/dev/null
[ "$(cat "$D/label")" = private ]
touch "$D/oom"
"$k" draw 'a fox' --image "$source_pic" --mask "$source_mask" --recipe z-image-turbo --priority interactive --warm 1s --label private --id priv_fail --detach >/dev/null
work_all
jq -e '.event == "failed" and .kind == "Memory" and (.message | contains("pic.png") | not) and (.message | contains("mask.png") | not) and (.message | contains("secret-file.png") | not)' "$D/done/priv_fail.json" >/dev/null
rm "$D/oom"
! grep -R -q 'pic.png\|mask.png\|edit.png' "$D/label" "$D/done/priv_ok.json" "$D/done/priv_fail.json"
echo "image: ok"
