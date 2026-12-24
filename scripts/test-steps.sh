#!/bin/sh
# The bridge to the engine with a stand-in engine, no card: seconds for each step without loading, and which steps the cache gave.
# On a disk that takes 0.3 s for a preview the steps do not wait, and no preview comes after its picture has ended.
set -eu
unset KILN_BIN KILN_DIR KILN_HOME KILN_MODELS
here=$(cd "$(dirname "$0")/.." && pwd); d=$(mktemp -d); trap 'rm -rf "$d"' EXIT
cat >"$d/engine.c" <<'C'
#include "stable-diffusion.h"
#include <stdio.h>
#include <string.h>
#include <time.h>
static sd_log_cb_t say; static sd_generation_progress_cb_t tell; static int runs;
sd_dgl_ctx_t *sd_dgl_ctx_create(void) { return (sd_dgl_ctx_t *)&runs; }
bool sd_dgl_ctx_set(sd_dgl_ctx_t *c, const char *k, const char *v) { return c && k && v; }
sd_status_t sd_dgl_ctx_set_progress_callback(sd_dgl_ctx_t *c, sd_generation_progress_cb_t f, void *d, const sd_progress_options_t *o) { (void)c, (void)d, (void)o; tell = f; return SD_STATUS_OK; }
void sd_set_log_callback(sd_log_cb_t f, void *d, bool q) { (void)d, (void)q; say = f; }
static const sd_tensor_t *frame = (const sd_tensor_t *)&tell; static const unsigned char grey[8 * 8 * 3];
static const int64_t boxes[] = {0, 2, 30, 40, 100, 200, 600, 800}; static const sd_tensor_t *found = (const sd_tensor_t *)&boxes[0], *drawn = (const sd_tensor_t *)&boxes[1];
static void step(int n, int all, float s) { sd_sampling_progress_t p = {.sample_pass = 1, .step_seconds = s}; if (runs == 3) p.denoised.frames = &frame, p.denoised.frame_count = 1; tell(&(sd_generation_progress_t){"sampling", "", "steps", n, all, &p}, NULL); }
// First run: two faces found and one of them drawn. Cold, 5 s of loading before the steps and 2 s inside the first; steps 3 and 5 come from the cache. Second: warm, 150 steps, no cache. Third: 4 steps with a preview each.
sd_status_t sd_dgl_run(sd_dgl_ctx_t *c, const char *s, const sd_dgl_input_t *in, size_t n, sd_dgl_result_t **r) {
    (void)c, (void)s, (void)in, (void)n; *r = (sd_dgl_result_t *)&runs;
    if (runs == 2) { runs++; struct timespec a, b; clock_gettime(CLOCK_MONOTONIC, &a); for (int i = 1; i <= 4; i++) { step(i, 4, 0.25f); if (i == 1) nanosleep(&(struct timespec){.tv_nsec = 100000000}, NULL); } clock_gettime(CLOCK_MONOTONIC, &b);
        double took = (double)(b.tv_sec - a.tv_sec) + (double)(b.tv_nsec - a.tv_nsec) / 1e9; if (took > 0.3) fprintf(stderr, "the steps waited %.2f s for the disk\n", took); return took > 0.3 ? SD_STATUS_CANCELLED : SD_STATUS_OK; }
    if (runs++) { step(0, 150, 0); for (int i = 1; i <= 150; i++) step(i, 150, 0.25f); say(SD_LOG_INFO, "EasyCache completed without skipping steps", NULL); return SD_STATUS_OK; }
    say(SD_LOG_INFO, "loading tensors completed, taking 5.00s", NULL); step(0, 6, 0); say(SD_LOG_INFO, "loading tensors completed, taking 2.00s", NULL);
    const float took[] = {2.5f, 0.45f, 0.004f, 0.24f, 0.012f, 0.23f};
    for (int i = 0; i < 6; i++) step(i + 1, 6, took[i]);
    say(SD_LOG_INFO, "EasyCache skipped 2/6 steps (1.50x estimated speedup)", NULL); say(SD_LOG_INFO, "sample completed in 1.00 s", NULL); say(SD_LOG_INFO, "parse '/m/face_yolov8n.safetensors'", NULL); say(SD_LOG_INFO, "detections::detect completed in 200.00 ms", NULL); nanosleep(&(struct timespec){.tv_nsec = 50000000}, NULL); say(SD_LOG_INFO, "sample completed in 1.00 s", NULL); return SD_STATUS_OK; }
void sd_dgl_result_free(sd_dgl_result_t *r) { (void)r; }
const char *sd_get_last_error(void) { return "none"; }
const sd_tensor_t *sd_dgl_result_tensor(const sd_dgl_result_t *r, const char *n) { (void)r; return runs != 1 ? NULL : !strcmp(n, "facesFound") ? found : !strcmp(n, "facesDrawn") ? drawn : NULL; }
const void *sd_tensor_data(const sd_tensor_t *t) { return t == frame ? (const void *)grey : boxes; }
int64_t sd_tensor_dim(const sd_tensor_t *t, size_t a) { return t == frame ? (a ? 8 : 3) : a ? (t == found ? 2 : 1) : 4; }
sd_tensor_type_t sd_tensor_type(const sd_tensor_t *t) { return t == frame ? SD_TENSOR_U8 : SD_TENSOR_I64; }
size_t sd_tensor_rank(const sd_tensor_t *t) { return t == frame ? 3 : 0; }
sd_status_t sd_dgl_ctx_cancel(sd_dgl_ctx_t *c) { (void)c; return SD_STATUS_OK; }
bool sd_device_memory(const char *d, size_t *f, size_t *a) { (void)d, (void)f, (void)a; return false; }
C
cat >"$d/t.c" <<'C'
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
uint32_t kiln_open(const char *, size_t, const char *, size_t); uint32_t kiln_run(const char *, size_t, uint32_t, const char *, size_t, uint32_t, uint32_t);
static int slow;
int rename(const char *from, const char *to) { if (strstr(to, "preview.png")) slow++, usleep(300000); return renameat(-100, from, -100, to); }
int main(int n, char **v) { // t library folder
    char ran[4096]; if (n < 3 || kiln_open(v[1], strlen(v[1]), v[2], strlen(v[2]))) return 2;
    for (int i = 0; i < 2; i++) { if (kiln_run("x", 1, 60, "", 0, 0, 0)) return 3; snprintf(ran, sizeof ran, "%s/ran", v[2]); char to[4096]; snprintf(to, sizeof to, "%s/ran-%d", v[2], i); if (rename(ran, to)) return 4; }
    char seen[4096]; snprintf(seen, sizeof seen, "%s/preview.png", v[2]);
    if (kiln_run("x", 1, 60, "", 0, 0, 0)) return 5;
    if (!slow || access(seen, F_OK) || unlink(seen)) return 6;
    usleep(400000); return access(seen, F_OK) ? 0 : 7; }
C
flags="-std=c2x -D_GNU_SOURCE -Wall -Wextra -O2 ${SAN:-}"
gcc $flags -shared -fPIC -I"$here/kiln" "$d/engine.c" -o "$d/engine.so"; gcc $flags -I"$here/kiln" "$d/t.c" "$here/kiln/engine.c" "$here/kiln/png.c" -lz -ldl -lpthread -o "$d/t"
"$d/t" "$d/engine.so" "$d"
jq -e '.stepSeconds == [0.5,0.45,0.004,0.24,0.012,0.23] and .stepCached == [0,0,1,0,1,0] and .cachedSteps == 2 and .seconds.load == 7 and .sigmas == [] and .facesFound == [[0,2,30,40],[100,200,600,800]] and .facesDrawn == [[0,2,30,40]] and .faceSeconds >= 0.25 and .faceSeconds < 5 and .refineSeconds == 0' "$d/ran-0" >/dev/null || { cat "$d/ran-0"; exit 1; }
jq -e '(.stepSeconds|length == 150 and all(. == 0.25)) and (.stepCached|length == 150 and all(. == 0)) and .faceSeconds == 0 and (has("facesFound")|not)' "$d/ran-1" >/dev/null || { cat "$d/ran-1"; exit 1; }
echo "steps: ok"
