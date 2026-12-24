#!/bin/sh
# Portability: home from the binary, start failures, card HTTP limit, one card lock per user,
# no port 9500 without gpu-cell, env limits, labels and feedback, with stand-ins.
set -eu
unset KILN_BIN KILN_DIR KILN_HOME KILN_MODELS
here=$(cd "$(dirname "$0")/.." && pwd)
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
k="$here/bin/kiln"
name() { sed -n "s/^pub const $1: str = \"\(.*\)\"/\1/p" "$here/kiln/recipe.blood"; }
fail() { echo "portable: $*" >&2; exit 1; }
models() {
    m=$1
    mkdir -p "$m/diffusion_models" "$m/text_encoders" "$m/vae" "$m/loras"
    echo base >"$m/diffusion_models/$(name BASE)"
    echo te >"$m/text_encoders/$(name TEXT_ENCODER)"
    echo vae >"$m/vae/$(name VAE)"
}
engine_files() {
    mkdir -p "$1"
    echo up >"$1/$(name UPSCALER)"
    echo tok >"$1/tokenizer.json"
    echo v0 >"$1/version"
}

# 1. Home and KILN_BIN come from the running binary, not a fixed folder.
mkdir -p "$d/tree/bin" "$d/tree/kiln" "$d/data1"
models "$d/m1"; engine_files "$d/data1/engine"
cp "$k" "$d/tree/bin/kiln"; cp -r "$here/recipes" "$d/tree/recipes"
cat >"$d/tree/kiln/start.sh" <<W
#!/bin/sh
printf '%s\n%s\n' "\$0" "\$2" >"$d/started"
W
env -u KILN_HOME -u KILN_BIN KILN_MODELS="$d/m1" KILN_DIR="$d/data1" PATH="/usr/bin:/bin" "$d/tree/bin/kiln" warm --dir "$d/data1" --for 1s >/dev/null 2>&1 || true
i=0; while [ ! -s "$d/started" ] && [ "$i" -lt 100 ]; do sleep 0.02; i=$((i + 1)); done
[ -s "$d/started" ] || fail "no start.sh from the binary's home"
[ "$(sed -n 1p "$d/started")" = "$d/tree/kiln/start.sh" ] || fail "wrong KILN_HOME"
[ "$(sed -n 2p "$d/started")" = "$d/tree/bin/kiln" ] || fail "wrong KILN_BIN: $(sed -n 2p "$d/started")"
mkdir -p "$d/other/kiln"
cat >"$d/other/kiln/start.sh" <<W
#!/bin/sh
printf '%s\n%s\n' "\$0" "\$2" >"$d/started2"
W
env KILN_HOME="$d/other" KILN_BIN="$d/tree/bin/kiln" KILN_MODELS="$d/m1" KILN_DIR="$d/data1" PATH="/usr/bin:/bin" "$k" warm --dir "$d/data1" --for 1s >/dev/null 2>&1 || true
i=0; while [ ! -s "$d/started2" ] && [ "$i" -lt 100 ]; do sleep 0.02; i=$((i + 1)); done
[ "$(sed -n 1p "$d/started2")" = "$d/other/kiln/start.sh" ] || fail "KILN_HOME override"
[ "$(sed -n 2p "$d/started2")" = "$d/tree/bin/kiln" ] || fail "KILN_BIN override"

# 2. A missing start.sh fails at once with kind Engine, exit 1, and names the file.
models "$d/m2"; mkdir -p "$d/nodata/engine" "$d/emptyhome"; engine_files "$d/nodata/engine"
e=0
KILN_HOME="$d/emptyhome" KILN_MODELS="$d/m2" KILN_DIR="$d/nodata" PATH="/usr/bin:/bin" timeout 5 "$k" draw 'a fox' --json >"$d/miss.out" 2>"$d/miss.err" || e=$?
[ "$e" = 1 ] || fail "missing start.sh exit $e"
jq -e '.event == "failed" and .kind == "Engine" and (.message | contains("start.sh"))' "$d/miss.out" >/dev/null || fail "missing start.sh event"
grep -F "$d/emptyhome/kiln/start.sh" "$d/miss.out" >/dev/null || fail "missing start.sh path"
[ -z "$(ls "$d/nodata/queue" 2>/dev/null || true)" ] || fail "queued after missing start.sh"
# A start.sh that fails at once is also an error at once.
mkdir -p "$d/failhome/kiln" "$d/faildata/engine"; engine_files "$d/faildata/engine"; printf '#!/bin/sh\nexit 7\n' >"$d/failhome/kiln/start.sh"
e=0
KILN_HOME="$d/failhome" KILN_MODELS="$d/m2" KILN_DIR="$d/faildata" PATH="/usr/bin:/bin" timeout 5 "$k" draw 'a fox' --json >"$d/fail.out" 2>"$d/fail.err" || e=$?
[ "$e" = 1 ] || fail "failing start.sh exit $e"
jq -e '.event == "failed" and .kind == "Engine"' "$d/fail.out" >/dev/null || fail "failing start.sh event"

# 3. A server that accepts and never answers is left after about a second.
cat >"$d/hang.c" <<'C'
#include <arpa/inet.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>
int main(int n, char **v) {
    (void)n;
    int s = socket(AF_INET, SOCK_STREAM, 0), one = 1;
    setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
    struct sockaddr_in a = {0}; a.sin_family = AF_INET; a.sin_port = htons(9500); a.sin_addr.s_addr = htonl(0x7f000001);
    if (bind(s, (struct sockaddr *)&a, sizeof a) || listen(s, 8)) return 1;
    int fd = open(v[1], O_WRONLY | O_CREAT | O_APPEND, 0644);
    if (fd >= 0) { write(fd, "ready\n", 6); close(fd); }
    int held[64], h = 0;
    for (;;) {
        int c = accept(s, NULL, NULL);
        if (c < 0) break;
        int l = open(v[1], O_WRONLY | O_APPEND);
        if (l >= 0) { write(l, "accept\n", 7); close(l); }
        if (h < 64) held[h++] = c;
    }
    return 0;
}
C
gcc "$d/hang.c" -o "$d/hang"
# A stand-in engine that sleeps, for the guard and picture-time checks.
cat >"$d/fake.c" <<'C'
#include "stable-diffusion.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
static sd_generation_progress_cb_t tell; static int runs; static const unsigned char pixels[12];
sd_dgl_ctx_t *sd_dgl_ctx_create(void) { return (sd_dgl_ctx_t *)&runs; }
bool sd_dgl_ctx_set(sd_dgl_ctx_t *c, const char *k, const char *v) { (void)c; (void)k; (void)v; return true; }
sd_status_t sd_dgl_ctx_set_progress_callback(sd_dgl_ctx_t *c, sd_generation_progress_cb_t f, void *d, const sd_progress_options_t *o) { (void)c; (void)d; (void)o; tell = f; return SD_STATUS_OK; }
void sd_set_log_callback(sd_log_cb_t f, void *d, bool q) { (void)f; (void)d; (void)q; }
sd_status_t sd_dgl_run(sd_dgl_ctx_t *c, const char *s, const sd_dgl_input_t *in, size_t n, sd_dgl_result_t **r) {
    (void)c; (void)s; (void)in; (void)n; const char *ms = getenv("FAKE_DELAY");
    if (ms) usleep((useconds_t)atoi(ms) * 1000);
    *r = (sd_dgl_result_t *)&runs; runs++; return SD_STATUS_OK;
}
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
gcc -std=c2x -D_GNU_SOURCE -shared -fPIC -I"$here/kiln" "$d/fake.c" -o "$d/fake.so"

mkdir -p "$d/gpu" "$d/fakehome/kiln"
printf '#!/bin/sh\nexit 0\n' >"$d/gpu/gpu"; chmod +x "$d/gpu/gpu"
cat >"$d/fakehome/kiln/start.sh" <<'W'
#!/bin/sh
exit 0
W
models "$d/wmodels"
mkdir -p "$d/wdata/engine"; engine_files "$d/wdata/engine"; cp "$d/fake.so" "$d/wdata/engine/libstable-diffusion.so"
cat >"$d/net-test.sh" <<'N'
#!/bin/sh
set -eu
d=$1; k=$2
fail() { echo "portable/net: $*" >&2; exit 1; }
command -v ip >/dev/null 2>&1 && ip link set lo up 2>/dev/null || true
"$d/hang" "$d/hang.log" & sp=$!
trap 'kill $sp 2>/dev/null || true' EXIT
i=0; while ! grep -q ready "$d/hang.log" 2>/dev/null; do i=$((i + 1)); [ "$i" -lt 200 ] || fail "server did not start"; sleep 0.02; done
mkdir -p "$d/ready-data"
now=$(date +%s%3N); printf '{"until":%s,"priority":"normal","vram":"0","now":false}' $((now + 1200)) >"$d/ready-data/stay.json"
start=$(date +%s%N); e=0
PATH="$d/gpu:/usr/bin:/bin" timeout 6 "$k" ready --dir "$d/ready-data" >"$d/ready.out" 2>"$d/ready.err" || e=$?
end=$(date +%s%N); elapsed=$(( (end - start) / 1000000 ))
[ "$e" = 1 ] || { cat "$d/ready.err"; fail "ready with hanging server exit $e"; }
[ "$elapsed" -lt 4500 ] || fail "hanging server blocked $elapsed ms"
grep -q accept "$d/hang.log" || fail "server was not asked"
# Without gpu on PATH, no request to port 9500.
: >"$d/hang.log"
now=$(date +%s%3N); printf '{"until":%s,"priority":"normal","vram":"0","now":false}' $((now + 1200)) >"$d/ready-data/stay.json"
e=0; PATH="/usr/bin:/bin" timeout 6 "$k" ready --dir "$d/ready-data" >/dev/null 2>&1 || e=$?
[ "$e" = 1 ] || fail "ready without gpu exit $e"
if grep -q accept "$d/hang.log"; then fail "asked port 9500 without gpu"; fi
# A worker without gpu starts no guard and asks port 9500 nowhere.
id=$(PATH="/usr/bin:/bin" KILN_HOME="$d/fakehome" KILN_MODELS="$d/wmodels" KILN_DIR="$d/wdata" "$k" draw 'no guard' --seed 1 --warm 1s --detach)
if grep -q accept "$d/hang.log"; then fail "draw asked port 9500 without gpu"; fi
PATH="/usr/bin:/bin" KILN_HOME="$d/fakehome" KILN_MODELS="$d/wmodels" KILN_DIR="$d/wdata" FAKE_DELAY=800 timeout 6 "$k" work >/dev/null 2>&1 || true
[ -e "$d/wdata/done/$id.json" ] || fail "worker without gpu did not finish"
if grep -q accept "$d/hang.log"; then fail "guard asked port 9500 without gpu"; fi
echo net-ok
N
if unshare -Urn true 2>/dev/null; then
    net=$(unshare -Urn sh "$d/net-test.sh" "$d" "$k") || fail "network test"
else
    net=$(sh "$d/net-test.sh" "$d" "$k") || fail "network test"
fi
[ "$net" = "net-ok" ] || fail "network test: $net"

# 9b. KILN_PICTURE_SECONDS is used as the limit of one picture.
mkdir -p "$d/secdata/engine"; engine_files "$d/secdata/engine"; cp "$d/fake.so" "$d/secdata/engine/libstable-diffusion.so"
id=$(PATH="/usr/bin:/bin" KILN_HOME="$d/fakehome" KILN_MODELS="$d/wmodels" KILN_DIR="$d/secdata" "$k" draw 'slow' --seed 1 --warm 1s --detach)
e=0
PATH="/usr/bin:/bin" KILN_HOME="$d/fakehome" KILN_MODELS="$d/wmodels" KILN_DIR="$d/secdata" sh -c 'FAKE_DELAY=2000 KILN_PICTURE_SECONDS=1 timeout 5 "$1" work; exit $?' sh "$k" >/dev/null 2>"$d/sec.err" || e=$?
[ "$e" != 0 ] || fail "picture limit did not end the worker"
[ ! -e "$d/secdata/done/$id.json" ] || fail "picture finished past its limit"

# 4. Without gpu-cell one worker per user holds the card; two folders do not overlap.
mkdir -p "$d/mark" "$d/A" "$d/B" "$d/run"
cat >"$d/worker" <<W
#!/bin/sh
if [ "\$1" = ready ]; then echo batch; exit 0; fi
if ! mkdir "$d/mark/busy" 2>/dev/null; then echo overlap >>"$d/mark/bad"; fi
echo start >>"$d/mark/log"; sleep 0.3; echo end >>"$d/mark/log"; rmdir "$d/mark/busy" 2>/dev/null || true
W
chmod +x "$d/worker"
( PATH="/usr/bin:/bin" KILN_DIR="$d/A" XDG_RUNTIME_DIR="$d/run" timeout 8 sh "$here/kiln/start.sh" "$d/A" "$d/worker" >/dev/null 2>&1 ) & a=$!
( PATH="/usr/bin:/bin" KILN_DIR="$d/B" XDG_RUNTIME_DIR="$d/run" timeout 8 sh "$here/kiln/start.sh" "$d/B" "$d/worker" >/dev/null 2>&1 ) & b=$!
wait "$a"; wait "$b"
[ ! -e "$d/mark/bad" ] || fail "two folders held the card at once"
[ "$(tr '\n' ' ' <"$d/mark/log")" = "start end start end " ] || fail "workers did not run one after the other"
[ "$(stat -c %a "$d/run/kiln")" = 700 ] || fail "lock folder mode"
[ "$(stat -c %u "$d/run/kiln")" = "$(id -u)" ] || fail "lock folder owner"
# With gpu-cell the per-user lock is not taken.
mkdir -p "$d/gpubin" "$d/gfolder" "$d/run2"
cat >"$d/gpubin/gpu" <<'G'
#!/bin/sh
while [ "$1" != -- ]; do shift; done; shift
exec "$@"
G
chmod +x "$d/gpubin/gpu"
PATH="$d/gpubin:/usr/bin:/bin" KILN_DIR="$d/gfolder" XDG_RUNTIME_DIR="$d/run2" timeout 8 sh "$here/kiln/start.sh" "$d/gfolder" "$d/worker" >/dev/null 2>&1 || fail "start.sh with gpu"
[ ! -e "$d/run2/kiln" ] || fail "per-user lock taken with gpu-cell"
# Without XDG_RUNTIME_DIR the fallback is /tmp/kiln-UID, private to this user.
mkdir -p "$d/folder3"
env -u XDG_RUNTIME_DIR PATH="/usr/bin:/bin" KILN_DIR="$d/folder3" timeout 8 sh "$here/kiln/start.sh" "$d/folder3" "$d/worker" >/dev/null 2>&1 || fail "start.sh fallback lock"
[ "$(stat -c %a "/tmp/kiln-$(id -u)")" = 700 ] || fail "fallback lock folder mode"
[ "$(stat -c %u "/tmp/kiln-$(id -u)")" = "$(id -u)" ] || fail "fallback lock folder owner"

# 5. blood.sh finds a compiler or says what to install.
if env -i PATH="/usr/bin:/bin" HOME="$d/noblood" sh "$here/scripts/blood.sh" >"$d/b.out" 2>"$d/b.err"; then fail "blood.sh without blood"; fi
grep -F 'https://github.com/anomalyco/blood' "$d/b.err" >/dev/null || fail "blood.sh URL"
grep -F '0.0.22' "$d/b.err" >/dev/null || fail "blood.sh version"

# 6. A sheet label that starts with @ stays text, never reads a file.
models "$d/sheet/models"; mkdir -p "$d/sheet/data/engine" "$d/sheet/home/kiln"
engine_files "$d/sheet/data/engine"; echo lora >"$d/sheet/models/loras/@a.safetensors"
magick -size 83x121 "xc:rgb(10,90,120)" "$d/fixed.png" || fail "magick fixed picture"
cat >"$d/sheet/home/kiln/start.sh" <<'W'
exec 9>"$1/worker.lock"; flock -n 9 || exit 0
for j in "$1"/queue/*.json; do
  [ -e "$j" ] || continue
  id=$(basename "$j" .json); mv "$j" "$1/running/"
  cp "$FIXED" "$1/out/$id.png"
  seed=$(jq -r .seed "$1/running/$id.json")
  printf '{"event":"done","id":"%s","file":"%s","seed":%s,"width":1664,"height":2432,"seconds":1,"warm":true,"facts":{}}' "$id" "$1/out/$id.png" "$seed" >"$1/done/$id.tmp"
  mv "$1/done/$id.tmp" "$1/done/$id.json"; rm "$1/running/$id.json"
done
W
export FIXED="$d/fixed.png" KILN_HOME="$d/sheet/home" KILN_MODELS="$d/sheet/models" KILN_DIR="$d/sheet/data"
printf 'SECRET FILE TEXT THAT MUST NOT BE LABEL\n' >"$d/a.safetensors 0.4"
( cd "$d" && PATH="/usr/bin:/bin" "$k" sheet 'a fox' --seed 7 --try '@a.safetensors=0.4' >"$d/sheet1.json" 2>"$d/sheet1.err" ) || { cat "$d/sheet1.err"; fail "sheet with @ label"; }
s1=$(jq -r .sheet "$d/sheet1.json"); [ -s "$s1" ] || fail "no sheet 1"
magick "$s1" -depth 8 "rgb:$d/sheet1.rgb"
rm -f "$d/a.safetensors 0.4"
( cd "$d" && PATH="/usr/bin:/bin" "$k" sheet 'a fox' --seed 7 --try '@a.safetensors=0.4' >"$d/sheet2.json" 2>"$d/sheet2.err" ) || { cat "$d/sheet2.err"; fail "sheet without decoy"; }
s2=$(jq -r .sheet "$d/sheet2.json"); [ -s "$s2" ] || fail "no sheet 2"
magick "$s2" -depth 8 "rgb:$d/sheet2.rgb"
cmp "$d/sheet1.rgb" "$d/sheet2.rgb" || fail "@ label read a file instead of showing text"
unset FIXED KILN_HOME KILN_MODELS KILN_DIR

# 7. Control characters in model and LoRA names are refused.
mkdir -p "$d/names"
tab=$(printf '\t'); nl=$(printf 'x\nx'); nl=${nl#x}; nl=${nl%x}; cr=$(printf '\r'); soh=$(printf '\001')
for bad in "a${tab}b.safetensors" "a${nl}b.safetensors" "a${cr}b.safetensors" "a${soh}b.safetensors"; do
    e=0; "$k" draw x --dir "$d/names" --base "$bad" --detach >/dev/null 2>&1 || e=$?
    [ "$e" = 2 ] || fail "accepted base with control character"
    e=0; "$k" draw x --dir "$d/names" --lora "$bad=1" --detach >/dev/null 2>&1 || e=$?
    [ "$e" = 2 ] || fail "accepted LoRA with control character"
done
e=0; printf '{"prompt":"x","base":"a\\tb.safetensors"}' | "$k" draw --json --dir "$d/names" --detach >/dev/null 2>&1 || e=$?
[ "$e" = 2 ] || fail "accepted JSON base with control character"

# 8. Feedback refuses every prompt and LoRA name, leaves out the thread id, and keeps a report when
# agent-feedback is missing.
mkdir -p "$d/fb/models/loras"
echo lora >"$d/fb/models/loras/cat.safetensors"
echo lora >"$d/fb/models/loras/a.safetensors"
echo lora >"$d/fb/models/loras/.safetensors"
printf '{"event":"done","job":{"prompt":"x","negative":""}}\n{"event":"done","job":{"prompt":"","negative":""}}\n' >"$d/fb/ledger.jsonl"
for word in x cat a; do
    e=0; PATH="/usr/bin:/bin" T3CODE_THREAD_ID=secret-thread "$k" feedback --dir "$d/fb" --kind bug --text "the $word broke" >"$d/fb.out" 2>"$d/fb.err" || e=$?
    [ "$e" = 2 ] || fail "feedback accepted $word"
    grep -q 'not sent:' "$d/fb.err" || fail "feedback refusal text for $word"
done
PATH="/usr/bin:/bin" T3CODE_THREAD_ID=secret-thread "$k" feedback --dir "$d/fb" --kind bug --text "hello" >"$d/fb.out" 2>"$d/fb.err" || fail "feedback fallback"
grep -q 'agent-feedback is not installed' "$d/fb.out" || fail "feedback missing tool message"
grep -q 'kept in' "$d/fb.out" || fail "feedback kept message"
[ -s "$d/fb/feedback-unsent.jsonl" ] || fail "feedback report not kept"
jq -e 'select(.kind == "bug" and .text == "hello" and (has("thread") | not))' "$d/fb/feedback-unsent.jsonl" >/dev/null || fail "feedback report shape"
if grep -q 'secret-thread' "$d/fb/feedback-unsent.jsonl"; then fail "feedback kept thread id"; fi

# 9. KILN_MEMORY and KILN_PICTURE_SECONDS: bad values are errors, the values reach start.sh.
mkdir -p "$d/lim"
e=0; KILN_MEMORY=lots "$k" warm --dir "$d/lim" --for 1s >"$d/lm.out" 2>"$d/lm.err" || e=$?
[ "$e" = 2 ] || fail "bad KILN_MEMORY exit $e"; grep -q 'KILN_MEMORY' "$d/lm.err" || fail "bad KILN_MEMORY message"
e=0; KILN_PICTURE_SECONDS=0 "$k" warm --dir "$d/lim" --for 1s >"$d/lp.out" 2>"$d/lp.err" || e=$?
[ "$e" = 2 ] || fail "bad KILN_PICTURE_SECONDS exit $e"; grep -q 'KILN_PICTURE_SECONDS' "$d/lp.err" || fail "bad KILN_PICTURE_SECONDS message"
e=0; KILN_MEMORY=lots sh "$here/kiln/start.sh" "$d/lim" "$d/worker" >/dev/null 2>"$d/sm.err" || e=$?
[ "$e" != 0 ] || fail "start.sh accepted bad KILN_MEMORY"; grep -q 'KILN_MEMORY' "$d/sm.err" || fail "start.sh bad memory message"
mkdir -p "$d/sysbin" "$d/sdrun" "$d/sd1" "$d/sd2"
cat >"$d/sysbin/systemd-run" <<'S'
#!/bin/sh
printf '%s\n' "$*" >>"$SYSLOG"
exit 0
S
chmod +x "$d/sysbin/systemd-run"
cat >"$d/sdworker" <<'W'
#!/bin/sh
[ "$1" = ready ] && { echo batch; exit 0; }
exit 0
W
chmod +x "$d/sdworker"
SYSLOG="$d/sd.log" PATH="$d/sysbin:/usr/bin:/bin" KILN_DIR="$d/sd1" XDG_RUNTIME_DIR="$d/sdrun" KILN_MEMORY=2G timeout 8 sh "$here/kiln/start.sh" "$d/sd1" "$d/sdworker" >/dev/null 2>&1 || fail "start.sh systemd branch"
grep -q 'MemoryMax=2G' "$d/sd.log" || fail "KILN_MEMORY not passed"
: >"$d/sd.log"
env -u KILN_MEMORY SYSLOG="$d/sd.log" PATH="$d/sysbin:/usr/bin:/bin" KILN_DIR="$d/sd2" XDG_RUNTIME_DIR="$d/sdrun" timeout 8 sh "$here/kiln/start.sh" "$d/sd2" "$d/sdworker" >/dev/null 2>&1 || fail "start.sh default memory"
grep -q 'MemoryMax=14G' "$d/sd.log" || fail "default KILN_MEMORY"

echo "portable: ok"
