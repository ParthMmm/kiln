#!/bin/sh
# `kiln run`: var block, @input, --list, --set, the queue and worker, private files, and the file check.
set -eu
unset KILN_BIN KILN_DIR KILN_HOME KILN_MODELS
here=$(cd "$(dirname "$0")/.." && pwd); d=$(mktemp -d -p "${TMPDIR:-/tmp}"); k="$here/bin/kiln"
cleanup() { for x in "$d/data" "$d/pdata"; do [ -e "$x/leave" ] || [ -d "$x" ] && touch "$x/leave" 2>/dev/null || true; done; sleep 0.3; rm -rf "$d"; }
trap cleanup EXIT

# A stand-in engine: it calls the file access callback and writes only what the script asks.
cat >"$d/stub.c" <<'C'
#include "stable-diffusion.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
static sd_dgl_ctx_t *dgl;
static int runs;
static sd_generation_progress_cb_t tell;
static sd_dgl_file_access_cb_t access_cb;
static void *access_data;
static const char *last_error = "none";
static volatile int cancelled;
static const unsigned char pixels[8 * 8 * 3];
static bool log_setting(const char *k, const char *v) {
    const char *dir = getenv("KILN_DIR");
    if (!dir || !*dir) return true;
    char path[4096]; snprintf(path, sizeof path, "%s/set", dir);
    FILE *f = fopen(path, "a"); if (!f) return true;
    fprintf(f, "%s=%s\n", k, v ? v : ""); fclose(f); return true;
}
sd_dgl_ctx_t *sd_dgl_ctx_create(void) { return (sd_dgl_ctx_t *)&dgl; }
bool sd_dgl_ctx_set(sd_dgl_ctx_t *c, const char *k, const char *v) { (void)c; return log_setting(k, v); }
sd_status_t sd_dgl_ctx_set_progress_callback(sd_dgl_ctx_t *c, sd_generation_progress_cb_t f, void *d, const sd_progress_options_t *o) { (void)c; (void)d; (void)o; tell = f; return SD_STATUS_OK; }
sd_status_t sd_dgl_ctx_unload_models(sd_dgl_ctx_t *c) { (void)c; char p[4096]; snprintf(p, sizeof p, "%s/unloads", getenv("KILN_DIR")); FILE *f = fopen(p, "a"); if (f) { fputs("unload\n", f); fclose(f); } return SD_STATUS_OK; }
sd_status_t sd_dgl_ctx_set_file_access_callback(sd_dgl_ctx_t *c, sd_dgl_file_access_cb_t f, void *d) { (void)c; access_cb = f; access_data = d; return SD_STATUS_OK; }
void sd_set_log_callback(sd_log_cb_t f, void *d, bool q) { (void)f; (void)d; (void)q; }
const char *sd_get_last_error(void) { return last_error; }
sd_status_t sd_dgl_check(const char *s, bool t) { (void)s; (void)t; return SD_STATUS_OK; }
sd_status_t sd_dgl_ctx_cancel(sd_dgl_ctx_t *c) { (void)c; cancelled = 1; return SD_STATUS_OK; }
static void step(int pass, int n, int all) {
    sd_sampling_progress_t p = {.sample_pass = pass, .step_seconds = 0.01f};
    const sd_tensor_t *fr = (const sd_tensor_t *)pixels;
    p.denoised.frames = &fr; p.denoised.frame_count = 1;
    tell(&(sd_generation_progress_t){"sampling", "", "steps", n, all, &p}, NULL);
    struct timespec ts = {.tv_nsec = 60000000}; nanosleep(&ts, NULL);
}
static bool allowed(const char *path, sd_dgl_file_access_t what) {
    return access_cb ? access_cb(path, what, access_data) : false;
}
sd_status_t sd_dgl_run(sd_dgl_ctx_t *c, const char *src, const sd_dgl_input_t *in, size_t n, sd_dgl_result_t **out) {
    (void)c; (void)in; (void)n; cancelled = 0;
    *out = (sd_dgl_result_t *)&runs;
    const char *dir = getenv("KILN_DIR");
    if (dir && *dir) {
        char path[4096]; snprintf(path, sizeof path, "%s/last-script", dir);
        FILE *f = fopen(path, "w"); if (f) { fputs(src, f); fclose(f); }
    }
    /* Direct file-check harness: TRY <kind> <path>. */
    if (strstr(src, "TRY ")) {
        const char *log = getenv("CHECK_LOG");
        FILE *f = log ? fopen(log, "a") : NULL;
        for (const char *p = src; *p;) {
            const char *end = strchr(p, '\n'); if (!end) end = p + strlen(p);
            if (end - p > 4 && !strncmp(p, "TRY ", 4)) {
                char line[4096]; size_t len = (size_t)(end - p); if (len >= sizeof line) len = sizeof line - 1;
                memcpy(line, p, len); line[len] = 0;
                char kind[16], path[4000];
                if (sscanf(line + 4, "%15s %3999s", kind, path) == 2) {
                    sd_dgl_file_access_t what = SD_DGL_FILE_READ;
                    if (!strcmp(kind, "write")) what = SD_DGL_FILE_WRITE;
                    else if (!strcmp(kind, "model")) what = SD_DGL_FILE_READ_MODEL;
                    bool ok = allowed(path, what);
                    if (f) fprintf(f, "%s %d %s\n", kind, ok ? 1 : 0, path);
                    if (ok && what == SD_DGL_FILE_WRITE) {
                        const char *slash = strrchr(path, '/'); (void)slash;
                        FILE *w = fopen(path, "w"); if (w) { fputs("saved\n", w); fclose(w); }
                    }
                }
            }
            p = *end ? end + 1 : end;
        }
        if (f) fclose(f);
        runs++; return SD_STATUS_OK;
    }
    bool slow = strstr(src, "# @fake-slow") != NULL;
    if (strstr(src, "# @fake-steps")) {
        step(1, 1, 2); step(1, 2, 2); step(2, 1, 1);
    }
    if (slow) {
        for (int i = 0; i < 100; i++) {
            if (tell) step(1, i % 4 + 1, 4);
            struct timespec ts = {.tv_nsec = 40000000}; nanosleep(&ts, NULL);
            if (cancelled) return SD_STATUS_CANCELLED;
        }
    }
    if (strstr(src, "# @fake-fail")) { last_error = "failed to allocate buffer"; return SD_STATUS_GENERATION_FAILED; }
    for (const char *p = src; *p;) {
        const char *end = strchr(p, '\n'); if (!end) end = p + strlen(p);
        const char *q = p;
        while (q < end && (*q == ' ' || *q == '\t')) q++;
        const char *mark = "# @fake-save ";
        if (end - q > (long)strlen(mark) && !strncmp(q, mark, strlen(mark))) {
            char path[4000]; size_t len = (size_t)(end - q - strlen(mark));
            if (len >= sizeof path) len = sizeof path - 1;
            memcpy(path, q + strlen(mark), len); path[len] = 0;
            while (len && (path[len - 1] == '\r' || path[len - 1] == ' ')) path[--len] = 0;
            if (!*path) { p = *end ? end + 1 : end; continue; }
            if (!allowed(path, SD_DGL_FILE_WRITE)) { last_error = "file write denied"; return SD_STATUS_INVALID_ARGUMENT; }
            FILE *f = fopen(path, "wb");
            if (!f) { last_error = "cannot write"; return SD_STATUS_GENERATION_FAILED; }
            fputs("png", f); fclose(f);
        }
        p = *end ? end + 1 : end;
    }
    runs++; return SD_STATUS_OK;
}
void sd_dgl_result_free(sd_dgl_result_t *r) { (void)r; }
const sd_tensor_t *sd_dgl_result_tensor(const sd_dgl_result_t *r, const char *n) { (void)r; (void)n; return NULL; }
const void *sd_tensor_data(const sd_tensor_t *t) { return t == (const sd_tensor_t *)pixels ? pixels : NULL; }
int64_t sd_tensor_dim(const sd_tensor_t *t, size_t a) { return t == (const sd_tensor_t *)pixels ? (a ? 8 : 3) : 0; }
sd_tensor_type_t sd_tensor_type(const sd_tensor_t *t) { (void)t; return SD_TENSOR_U8; }
size_t sd_tensor_rank(const sd_tensor_t *t) { return t == (const sd_tensor_t *)pixels ? 3 : 0; }
bool sd_device_memory(const char *d, size_t *f, size_t *a) { (void)d; (void)f; (void)a; return false; }
C
gcc -std=c2x -D_GNU_SOURCE -Wall -Wextra -O2 -shared -fPIC -I"$here/kiln" "$d/stub.c" -o "$d/stub.so"

# 1. The file check itself: .., a symlink, a hard link, an absolute path outside, and the model folder.
chk="$d/check"; mkdir -p "$chk/data" "$chk/run/output" "$chk/outside" "$chk/realmodel/vae" "$chk/elsewhere"
echo model >"$chk/realmodel/vae/x.safetensors"
echo fit >"$chk/elsewhere/model-fit.gguf"
ln -s "$chk/elsewhere/model-fit.gguf" "$chk/realmodel/vae/linked.safetensors"
ln -s "$chk/realmodel" "$chk/modelslink"
ln -s "$chk/modelslink" "$chk/run/models"
ln -s "$chk/outside" "$chk/run/output/linkout"
ln -s "$chk/run/output" "$chk/run/output/linkin"
echo hard >"$chk/outside/hard"
ln "$chk/outside/hard" "$chk/run/output/hard"
ln -s "$chk/no-such" "$chk/run/output/dangling"
echo secret >"$chk/outside/secret"
echo named >"$chk/outside/named.txt"
cat >"$chk/script.txt" <<T
TRY write ../outside/esc.txt
TRY write output/linkout/esc.txt
TRY write output/linkin/inside.txt
TRY write output/hard
TRY write $chk/outside/abs.txt
TRY write models/vae/new.safetensors
TRY write models/vae/x.safetensors
TRY write output/ok.txt
TRY read ../outside/secret
TRY read $chk/outside/secret
TRY read output/linkout/secret
TRY read output/dangling
TRY read models/vae/linked.safetensors
TRY model models/vae/x.safetensors
TRY model models/vae/linked.safetensors
TRY model $chk/elsewhere/model-fit.gguf
TRY model $chk/outside/named.txt
TRY read $chk/outside/named.txt
T
cat >"$d/check.c" <<'C'
#include "stable-diffusion.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
uint32_t kiln_open(const char *, size_t, const char *, size_t);
uint32_t kiln_run_script(const char *, size_t, const char *, size_t, const char *, size_t, const char *, size_t, uint32_t, uint32_t, uint32_t);
int main(int argc, char **v) {
    if (argc != 7) return 20;
    FILE *f = fopen(v[6], "rb"); if (!f) return 21;
    fseek(f, 0, SEEK_END); long n = ftell(f); rewind(f);
    char *src = malloc((size_t)n + 1); if (!src) return 22;
    if (fread(src, 1, (size_t)n, f) != (size_t)n) return 23;
    src[n] = 0; fclose(f);
    if (kiln_open(v[1], strlen(v[1]), v[2], strlen(v[2]))) return 24;
    uint32_t r = kiln_run_script(src, (size_t)n, v[3], strlen(v[3]), v[4], strlen(v[4]), v[5], strlen(v[5]), 10, 0, 0);
    free(src);
    if (r) fprintf(stderr, "kiln_run_script returned %u\n", r);
    return r ? 25 : 0;
}
C
gcc -std=c2x -D_GNU_SOURCE -Wall -Wextra -O2 -I"$here/kiln" "$d/check.c" "$here/kiln/engine.c" "$here/kiln/png.c" -lz -ldl -lpthread -o "$d/check_bin"
CHECK_LOG="$chk/log" "$d/check_bin" "$d/stub.so" "$chk/data" "$chk/run" "$chk/modelslink" "$chk/outside/named.txt" "$chk/script.txt"
expect() { grep -Fx "$1" "$chk/log" >/dev/null || { echo "file check: missing [$1]"; cat "$chk/log"; exit 1; }; }
expect "write 0 ../outside/esc.txt"
expect "write 0 output/linkout/esc.txt"
expect "write 0 output/linkin/inside.txt"
expect "write 0 output/hard"
expect "write 0 $chk/outside/abs.txt"
expect "write 0 models/vae/new.safetensors"
expect "write 0 models/vae/x.safetensors"
expect "write 1 output/ok.txt"
expect "read 0 ../outside/secret"
expect "read 0 $chk/outside/secret"
expect "read 0 output/linkout/secret"
expect "read 0 output/dangling"
expect "read 1 models/vae/linked.safetensors"
expect "model 1 models/vae/x.safetensors"
expect "model 1 models/vae/linked.safetensors"
expect "model 0 $chk/elsewhere/model-fit.gguf"
expect "model 1 $chk/outside/named.txt"
expect "read 1 $chk/outside/named.txt"
[ -e "$chk/run/output/ok.txt" ] && [ ! -e "$chk/outside/esc.txt" ] && [ ! -e "$chk/run/output/linkout/esc.txt" ]
[ "$(cat "$chk/outside/hard")" = hard ] && [ "$(cat "$chk/realmodel/vae/x.safetensors")" = model ]
jq -e 'length == 1 and (.[0] | endswith("/run/output/ok.txt"))' "$chk/data/files" >/dev/null

# 2. Word-level checks on a script, and --list that loads nothing.
mkdir -p "$d/m/diffusion_models" "$d/m/text_encoders" "$d/m/vae" "$d/scripts" "$d/caller"
echo m >"$d/m/vae/ae.safetensors"; echo t >"$d/m/text_encoders/te.gguf"; echo b >"$d/m/diffusion_models/model.gguf"; echo pic >"$d/caller/pic.png"
cat >"$d/scripts/good.dgl" <<'D'
var {
    # @input {"type":"model","label":"Model"}
    model_path = "models/vae/ae.safetensors"
    # @input {"type":"image","label":"Input"}
    input_path = "input/in.png"
    # @input {"type":"integer","label":"Seed"}
    seed = 42
    # @input {"type":"textarea","label":"Prompt"}
    prompt = "a cat"
    # @input {"type":"number","label":"Strength"}
    strength = 0.5
}
fn main() {
    # @fake-steps
    # @fake-save output/a.png
    # @fake-save output/b.png
    return {}
}
D
cat >"$d/scripts/missing.dgl" <<'D'
var {
    # @input {"type":"model","label":"Model"}
    model_path = "models/missing-one.gguf"
    # @input {"type":"model","label":"VAE"}
    vae_path = "models/missing-two.safetensors"
}
fn main() { return {} }
D
cat >"$d/scripts/empty.dgl" <<'D'
var {
    # @input {"type":"integer"}
    seed = 1
}
fn main() { return {} }
D
cat >"$d/scripts/slow.dgl" <<'D'
var { seed = 1 }
fn main() {
    # @fake-slow
    # @fake-save output/slow.png
    return {}
}
D
export PATH="/usr/bin:/bin" KILN_HOME="$d/home" KILN_MODELS="$d/m"
mkdir -p "$d/home/kiln" "$d/listdata"
cat >"$d/home/kiln/start.sh" <<'W'
#!/bin/sh
umask 077; exec 9>"$1/worker.lock"; flock -n 9 || exit 0
export KILN_DIR="$1"
exec "$2" work >/dev/null 2>&1
W
$k run "$d/scripts/good.dgl" --list --dir "$d/listdata" >"$d/list.txt"
grep -q 'seed = 42  (integer, Seed)' "$d/list.txt" && grep -q 'prompt = "a cat"  (textarea, Prompt)' "$d/list.txt"
[ ! -e "$d/listdata/queue" ]
$k run "$d/scripts/good.dgl" --list --json --dir "$d/listdata" | jq -e 'length == 5 and (map(select(.name=="seed"))[0].default == 42) and (map(select(.name=="input_path"))[0].type == "image")' >/dev/null
[ ! -e "$d/listdata/queue" ]

# Bad requests are exit 2 and queue nothing.
D="$d/data"; mkdir -p "$D/engine"; cp "$d/stub.so" "$D/engine/libstable-diffusion.so"; echo sd-test >"$D/engine/version"
bad() { e=0; "$@" >"$d/o" 2>"$d/e" || e=$?; [ "$e" = 2 ] || { echo "run bad exit $e: $*"; cat "$d/e"; exit 1; }; [ -z "$(ls "$D/queue" 2>/dev/null || true)" ] || { echo "queued after bad: $*"; exit 1; }; }
bad $k run "$d/scripts/good.dgl" --set nose=1 --dir "$D" --detach
bad $k run "$d/scripts/good.dgl" --set seed=1.5 --dir "$D" --detach
bad $k run "$d/scripts/good.dgl" --set seed=1 --set seed=2 --dir "$D" --detach
bad $k run "$d/scripts/good.dgl" --timeout nope --dir "$D" --detach
bad $k run "$d/scripts/good.dgl" --step 4 --dir "$D" --detach
bad $k run "$d/scripts/good.dgl" --private --detach --dir "$D"
echo 'this is not a script' >"$d/scripts/bad.dgl"
bad $k run "$d/scripts/bad.dgl" --dir "$D" --detach
bad $k run "$D/no-such.dgl" --dir "$D" --detach
$k run "$d/scripts/good.dgl" --set nose=1 --dir "$D" --detach 2>&1 | grep -q 'unknown name nose' || { echo "unknown set text"; exit 1; }

# Missing models: one Input error naming both, before anything is queued.
e=0; $k run "$d/scripts/missing.dgl" --json --dir "$D" >"$d/miss" 2>"$d/misse" || e=$?
[ "$e" = 2 ] && [ ! -s "$d/miss" ]
grep -q "models/missing-one.gguf" "$d/misse" && grep -q "models/missing-two.safetensors" "$d/misse"
[ -z "$(ls "$D/queue" 2>/dev/null || true)" ]

e=0; echo '{"script":"/x.dgl"}' | $k draw --json --dir "$D" >"$d/o" 2>"$d/e" || e=$?
[ "$e" = 2 ] && grep -q 'use kiln run' "$d/e"

# A run goes through the shared queue, worker, events and ledger.
$k run "$d/scripts/good.dgl" --json --id r1 --set seed=7 --set 'prompt=a "brass" telescope' --dir "$D" >"$d/r1" 2>"$d/r1e"
jq -s -e '
  .[0] == {event:"queued",id:"r1",ahead:0}
  and .[1] == {event:"started",id:"r1"}
  and ([.[]|select(.event=="step")]|length >= 2 and all(.id=="r1" and .steps <= 2 and .step >= 1 and .steps != 25))
  and (.[-1] | .event == "done" and .id == "r1" and (has("file")|not) and (has("seed")|not) and (has("width")|not) and (has("height")|not)
       and (.files|length == 2) and (.files[0]|endswith("/runs/r1/output/a.png")) and (.files[1]|endswith("/runs/r1/output/b.png")))
' "$d/r1" >/dev/null || { cat "$d/r1"; exit 1; }
[ -e "$D/runs/r1/output/a.png" ] && [ -e "$D/runs/r1/output/b.png" ] && [ -L "$D/runs/r1/models" ] && [ "$(readlink "$D/runs/r1/models")" = "$d/m" ]
jq -e --slurpfile done "$D/done/r1.json" '$done[0] | .event == "done" and .id == "r1" and (.files|length==2)' "$D/done/r1.json" >/dev/null
jq -e '.job.id == "r1" and .job.script == "'"$d/scripts/good.dgl"'" and .job.timeout == "30m" and (.job.sets | index("seed=7") != null) and .event == "done" and (.files|length==2)' "$D/ledger.jsonl" >/dev/null
grep -q 'embed_metadata=off' "$D/set"

# The script source got the rewritten values; a relative --set path starts where the caller stands.
( cd "$d/caller" && $k run "$d/scripts/good.dgl" --id s1 --set seed=8 --set input_path=pic.png --set 'prompt=a "red" fox' --dir "$D" >/dev/null )
$k wait s1 --dir "$D" >/dev/null
grep -q 'seed = 8' "$D/last-script" && grep -q "input_path = \"$d/caller/pic.png\"" "$D/last-script" && grep -q 'prompt = "a \\"red\\" fox"' "$D/last-script"

# A plain run prints every saved file, and --embed turns metadata on.
$k run "$d/scripts/good.dgl" --id r2 --embed --timeout 5m --dir "$D" >"$d/r2"
[ "$(wc -l <"$d/r2")" = 2 ] && grep -q '/runs/r2/output/a.png$' "$d/r2" && grep -q '/runs/r2/output/b.png$' "$d/r2"
grep -q 'embed_metadata=on' "$D/set"
jq -e 'select(.job.id == "r2") | .job.timeout == "5m"' "$D/ledger.jsonl" >/dev/null
# The models stay for every script that loads the same ones; a script with other models unloads them once.
sed "s/a cat/a dog/" "$d/scripts/good.dgl" >"$d/scripts/alike.dgl"
$k run "$d/scripts/alike.dgl" --id alike --dir "$D" >/dev/null
[ ! -e "$D/unloads" ]
# Preview frames come back with step events, from the same engine callback as draw.
$k run "$d/scripts/good.dgl" --id pv1 --preview --json --dir "$D" >"$d/pv"
jq -s -e '([.[] | select(.event == "step" and (.preview // "") != "")] | length >= 1)' "$d/pv" >/dev/null
e=0; $k run "$d/scripts/good.dgl" --id r1 --dir "$D" >"$d/o" 2>"$d/e" || e=$?
[ "$e" = 2 ] && grep -q 'already has a picture' "$d/e"

# Detached run: wait prints its files like draw.
id=$($k run "$d/scripts/good.dgl" --id r3 --detach --dir "$D")
[ "$id" = r3 ]
$k wait r3 --dir "$D" >"$d/wait"
[ "$(wc -l <"$d/wait")" = 2 ] && grep -q '/runs/r3/output/a.png$' "$d/wait"

# A script that saves nothing fails.
e=0; $k run "$d/scripts/empty.dgl" --json --id e1 --dir "$D" >"$d/empty" || e=$?
[ "$e" = 1 ]
jq -s -e '.[-1].event == "failed" and .[-1].kind == "Engine"' "$d/empty" >/dev/null

[ "$(cat "$D/unloads")" = unload ]
# Stop a running script through the shared cancel file.
$k run "$d/scripts/slow.dgl" --id stop1 --detach --dir "$D" >/dev/null
i=0; while [ ! -e "$D/running/stop1.json" ] && [ "$i" -lt 100 ]; do sleep 0.05; i=$((i + 1)); done
$k stop stop1 --dir "$D" >/dev/null
i=0; while [ ! -e "$D/done/stop1.json" ] && [ "$i" -lt 100 ]; do sleep 0.05; i=$((i + 1)); done
jq -e '.event == "failed" and .id == "stop1" and .kind == "Stopped"' "$D/done/stop1.json" >/dev/null

# Private run: only its saved files remain, under DIR/out/ID.
DP="$d/pdata"; mkdir -p "$DP/engine"; cp "$d/stub.so" "$DP/engine/libstable-diffusion.so"; echo sd-test >"$DP/engine/version"
$k run "$d/scripts/good.dgl" --private --id p1 --json --dir "$DP" >"$d/p1"
jq -s -e '.[-1] | .event == "done" and .id == "p1" and (.files|length == 2) and (.files[0]|startswith("'"$DP"'/out/p1/output/"))' "$d/p1" >/dev/null
[ -e "$DP/out/p1/output/a.png" ] && [ -e "$DP/out/p1/output/b.png" ]
[ ! -e "$DP/runs/p1" ] && [ ! -e "$DP/done/p1.json" ] && [ ! -e "$DP/ledger.jsonl" ]
[ -z "$(find "$DP/runs" "$DP/live" "$DP/queue" "$DP/running" -mindepth 1 2>/dev/null || true)" ]

echo "run: ok"
