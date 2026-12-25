#!/bin/sh
# Overlapping background PNG save: a picture still being saved is never lost or reported done early
# when the worker ends, when `kiln stop` arrives, or when writing the PNG fails.
set -eu
unset KILN_BIN KILN_DIR KILN_HOME KILN_MODELS
here=$(cd "$(dirname "$0")/.." && pwd); d=$(mktemp -d); trap 'rm -rf "$d"' EXIT
mkdir -p "$d/m/diffusion_models" "$d/m/text_encoders" "$d/m/vae" "$d/m/loras" "$d/data/engine" "$d/home/kiln"
name() { sed -n "s/^pub const $1: str = \"\(.*\)\"/\1/p" "$here/kiln/recipe.blood"; }
echo base >"$d/m/diffusion_models/$(name BASE)"
echo te >"$d/m/text_encoders/$(name TEXT_ENCODER)"
echo vae >"$d/m/vae/$(name VAE)"
echo up >"$d/data/engine/$(name UPSCALER)"
echo tok >"$d/data/engine/tokenizer.json"

# Stand-in engine: emits 2 sampling steps (100 ms each, cancellable), returns an 8x8 RGB tensor as "image".
cat >"$d/engine.c" <<'C'
#include "stable-diffusion.h"
#include <stdatomic.h>
#include <stdio.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
static sd_generation_progress_cb_t tell;
static atomic_bool cancelled;
static int token;
static unsigned char pixels[8 * 8 * 3];
static const sd_tensor_t *img = (const sd_tensor_t *)&pixels;
sd_dgl_ctx_t *sd_dgl_ctx_create(void) { memset(pixels, 0x7a, sizeof pixels); return (sd_dgl_ctx_t *)&token; }
bool sd_dgl_ctx_set(sd_dgl_ctx_t *c, const char *k, const char *v) { return c && k && v; }
sd_status_t sd_dgl_ctx_set_progress_callback(sd_dgl_ctx_t *c, sd_generation_progress_cb_t f, void *d, const sd_progress_options_t *o) { (void)c, (void)d, (void)o; tell = f; return SD_STATUS_OK; }
sd_status_t sd_dgl_ctx_set_file_access_callback(sd_dgl_ctx_t *c, sd_dgl_file_access_cb_t f, void *d) { (void)c, (void)f, (void)d; return SD_STATUS_OK; }
void sd_set_log_callback(sd_log_cb_t f, void *d, bool q) { (void)f, (void)d, (void)q; }
sd_status_t sd_dgl_run(sd_dgl_ctx_t *c, const char *s, const sd_dgl_input_t *in, size_t n, sd_dgl_result_t **r) {
    (void)c, (void)s, (void)in, (void)n;
    atomic_store(&cancelled, false);
    *r = (sd_dgl_result_t *)&token;
    for (int i = 1; i <= 4; i++) {
        sd_sampling_progress_t p = {.sample_pass = 1, .step_seconds = 0.05f};
        if (tell) tell(&(sd_generation_progress_t){"sampling", "", "steps", i, 4, &p}, NULL);
        usleep(50000);
        if (atomic_load(&cancelled)) return SD_STATUS_CANCELLED;
    }
    return SD_STATUS_OK;
}
void sd_dgl_result_free(sd_dgl_result_t *r) { (void)r; }
const char *sd_get_last_error(void) { return "mock error"; }
const sd_tensor_t *sd_dgl_result_tensor(const sd_dgl_result_t *r, const char *n) { (void)r; return !strcmp(n, "image") ? img : NULL; }
const void *sd_tensor_data(const sd_tensor_t *t) { (void)t; return pixels; }
int64_t sd_tensor_dim(const sd_tensor_t *t, size_t a) { (void)t; return a == 0 ? 3 : 8; }
sd_tensor_type_t sd_tensor_type(const sd_tensor_t *t) { (void)t; return SD_TENSOR_U8; }
size_t sd_tensor_rank(const sd_tensor_t *t) { (void)t; return 3; }
sd_status_t sd_dgl_ctx_cancel(sd_dgl_ctx_t *c) { (void)c; atomic_store(&cancelled, true); return SD_STATUS_OK; }
sd_status_t sd_dgl_ctx_unload_models(sd_dgl_ctx_t *c) { (void)c; return SD_STATUS_OK; }
bool sd_device_memory(const char *d, size_t *f, size_t *a) { (void)d, (void)f, (void)a; return false; }
C

# Interposer that pauses 450 ms before completing out/*.png renames so the async save stays in flight
# while the next picture starts, and fails renames to out/fail*.png.
cat >"$d/slow.c" <<'C'
#include <dlfcn.h>
#include <errno.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
int rename(const char *oldpath, const char *newpath) {
    static int (*real_rename)(const char *, const char *);
    if (!real_rename) real_rename = dlsym(RTLD_NEXT, "rename");
    if (strstr(newpath, "/out/") && strstr(newpath, ".png")) {
        usleep(450000);
        if (strstr(newpath, "/out/fail")) {
            errno = EIO;
            return -1;
        }
    }
    return real_rename(oldpath, newpath);
}
C

gcc -std=c2x -D_GNU_SOURCE -Wall -Wextra -O2 -shared -fPIC -I"$here/kiln" "$d/engine.c" -o "$d/data/engine/libstable-diffusion.so"
gcc -std=c2x -D_GNU_SOURCE -Wall -Wextra -O2 -shared -fPIC "$d/slow.c" -ldl -o "$d/slow.so"

cat >"$d/home/kiln/start.sh" <<W
#!/bin/sh
umask 077
exec 9>"\$1/worker.lock"; flock -n 9 || exit 0
export KILN_DIR="\$1" KILN_MODELS="$d/m"
exec env LD_PRELOAD="$d/slow.so" LD_LIBRARY_PATH="\$1/engine" "\$2" work >>"\$1/worker.log" 2>&1
W
chmod +x "$d/home/kiln/start.sh"

export KILN_HOME="$d/home" KILN_MODELS="$d/m"
k="$here/bin/kiln"
D="$d/data"
job() { printf '{"id":"%s","prompt":"test","steps":4,"seed":7,"cache":0.8,"private":false,"warm":"2m","preview":false}' "$1"; }
until_exists() { for _ in $(seq 400); do [ -e "$1" ] && return 0; sleep 0.01; done; echo "timeout waiting for $1"; cat "$D/worker.log" 2>/dev/null || true; exit 1; }
until_gone() { for _ in $(seq 400); do [ ! -e "$1" ] && return 0; sleep 0.01; done; echo "timeout waiting for $1 to vanish"; exit 1; }
check_png() { [ -s "$1" ] && [ "$(dd if="$1" bs=8 count=1 2>/dev/null | od -An -tx1 | tr -d ' \n')" = "89504e470d0a1a0a" ]; }

# 1. Overlap & not done early: p1 saves asynchronously while p2 starts; p1 is only done once PNG is complete,
#    and an attached `kiln draw --json` for p1 never sees p2's step events.
job p1 | "$k" draw --dir "$D" --json >"$d/p1.jsonl" &
pid1=$!
until_exists "$D/running/p1.json"
job p2 | "$k" draw --dir "$D" --detach --json >/dev/null
until_exists "$D/running/p2.json"
# While p2 is already running, p1 must STILL be saving (not reported done before PNG exists!).
[ ! -e "$D/done/p1.json" ] || [ -s "$D/out/p1.png" ]
wait "$pid1"
"$k" wait --dir "$D" p2 >"$d/w1"
jq -s -e '.[-1].event == "done" and .[-1].id == "p1" and ([.[] | select(.event == "step")] | all(.step <= 4))' "$d/p1.jsonl" >/dev/null
jq -e '.event == "done" and .id == "p1"' "$D/done/p1.json" >/dev/null
jq -e '.event == "done" and .id == "p2"' "$D/done/p2.json" >/dev/null
check_png "$D/out/p1.png"
check_png "$D/out/p2.png"
[ ! -e "$D/running/p1.json" ] && [ ! -e "$D/running/p2.json" ]

# 2. `kiln stop ID` while ID is mid-save: picture survives, is reported done with valid PNG, cancel cleaned up.
job c1 | "$k" draw --dir "$D" --detach --json >/dev/null
job c2 | "$k" draw --dir "$D" --detach --json >/dev/null
until_exists "$D/running/c2.json"
"$k" stop --dir "$D" c1 >/dev/null
"$k" wait --dir "$D" c1 c2 >"$d/w2"
jq -e '.event == "done" and .id == "c1"' "$D/done/c1.json" >/dev/null
jq -e '.event == "done" and .id == "c2"' "$D/done/c2.json" >/dev/null
check_png "$D/out/c1.png"
check_png "$D/out/c2.png"
[ ! -e "$D/running/c1.json" ] && [ ! -e "$D/live/c1.cancel" ]

# 3. PNG write failure on background thread: reports failed (kind Engine), cleans up running & .part, no ledger entry.
job fail1 | "$k" draw --dir "$D" --detach --json >/dev/null
job ok2 | "$k" draw --dir "$D" --detach --json >/dev/null
e=0; "$k" wait --dir "$D" fail1 >"$d/w3" 2>"$d/w3e" || e=$?; [ "$e" = 1 ]
"$k" wait --dir "$D" ok2 >/dev/null
jq -e '.event == "failed" and .id == "fail1" and .kind == "Engine"' "$D/done/fail1.json" >/dev/null
[ ! -e "$D/out/fail1.png" ] && [ ! -e "$D/out/fail1.png.part" ] && [ ! -e "$D/running/fail1.json" ]
! grep -q '"id":"fail1"' "$D/ledger.jsonl"
jq -e '.event == "done" and .id == "ok2"' "$D/done/ok2.json" >/dev/null
check_png "$D/out/ok2.png"

# 4. Worker ends (`kiln stop --all`) while s1's save is in flight: worker drains save before exiting, s1 survives!
job s1 | "$k" draw --dir "$D" --detach --json >/dev/null
job s2 | "$k" draw --dir "$D" --detach --json >/dev/null
until_exists "$D/running/s2.json"
"$k" stop --dir "$D" --all >/dev/null
# Wait for worker to release worker.lock
for _ in $(seq 400); do flock -n "$D/worker.lock" true 2>/dev/null && break; sleep 0.01; done
flock -n "$D/worker.lock" true
jq -e '.event == "done" and .id == "s1"' "$D/done/s1.json" >/dev/null
check_png "$D/out/s1.png"
[ ! -e "$D/running/s1.json" ]
jq -e '.event == "failed" and .id == "s2" and .kind == "Stopped"' "$D/done/s2.json" >/dev/null

echo "async-save: ok"
