#!/bin/sh
# The public command line of kiln 0.4: strict options, one job shape, exact ids, events and the ledger.
set -eu
unset KILN_BIN KILN_DIR KILN_HOME KILN_MODELS
here=$(cd "$(dirname "$0")/.." && pwd); d=$(mktemp -d); trap 'rm -rf "$d"' EXIT
mkdir -p "$d/m/diffusion_models" "$d/m/text_encoders" "$d/m/vae" "$d/m/loras" "$d/home/kiln"
name() { sed -n "s/^pub const $1: str = \"\(.*\)\"/\1/p" "$here/kiln/recipe.blood"; }
echo base >"$d/m/diffusion_models/$(name BASE)"; echo te >"$d/m/text_encoders/$(name TEXT_ENCODER)"; echo vae >"$d/m/vae/$(name VAE)"
echo lora >"$d/m/loras/a.safetensors"; echo 'exit 0' >"$d/home/kiln/start.sh"
export KILN_HOME="$d/home" KILN_MODELS="$d/m"; k="$here/bin/kiln"
mkrun() {
  D="$d/$1"; rm -rf "$D"; mkdir -p "$D/engine"
  echo up >"$D/engine/$(name UPSCALER)"; echo tok >"$D/engine/tokenizer.json"; echo v0 >"$D/engine/version"
  export KILN_DIR="$D"
}
refuse() { if "$@" >/dev/null 2>&1; then echo "accepted: $*"; exit 1; fi; }
# Version, help and strict options with the nearest word.
[ "$("$k" --version)" = "0.4.1" ]
"$k" help | grep -q 'kiln draw'; "$k" help draw | grep -q -- '--steps'
e=0; "$k" help nope >"$d/o" 2>"$d/e" || e=$?; [ $e = 2 ]
mkrun opt
e=0; "$k" draw 'a fox' --step 40 --detach >"$d/o" 2>"$d/e" || e=$?
[ $e = 2 ]; grep -F 'unknown option --step; did you mean --steps?' "$d/e" >/dev/null
[ -z "$(ls "$D/queue" 2>/dev/null || true)" ]
id=$("$k" draw 'a fox' --steps 40 --detach); jq -e '.steps == 40 and .prompt == "a fox"' "$D/queue/$id.json" >/dev/null
refuse "$k" draw --prompt --x --detach
refuse "$k" draw 'a fox' --negative --preview --detach
refuse "$k" draw --detach
# With --json a job field flag is refused, because one fact would have two sources.
e=0; printf '{"prompt":"x","steps":30}' | "$k" draw --json --steps 40 --detach >"$d/o" 2>"$d/e" || e=$?
[ $e = 2 ]; grep -q -- '--steps' "$d/e"
# Unknown fields and wrong types are errors, not ignored.
mkrun bad
for bad in '{"prompt":"x","shift":3}' '{"prompt":4}' '{"prompt":"x","loras":[{"file":"a.safetensors"}]}'; do
  e=0; printf %s "$bad" | "$k" draw --json --detach >"$d/o" 2>"$d/e" || e=$?
  [ $e = 2 ]
done
e=0; printf '{"prompt":"x","shift":3}' | "$k" draw --json --detach >"$d/o" 2>"$d/e" || e=$?
[ $e = 2 ]; grep -q 'unknown field "shift"' "$d/e"; grep -q 'did you mean' "$d/e"
[ -z "$(ls "$D/queue" 2>/dev/null || true)" ]
# One LoRA shape: objects with file and strength, never pairs.
mkrun shape
e=0; printf '{"prompt":"x","loras":[["a.safetensors",0.4]]}' | "$k" draw --json --detach >"$d/o" 2>"$d/e" || e=$?; [ $e = 2 ]
id=$(printf '{"prompt":"x","loras":[{"file":"a.safetensors","strength":0.4}]}' | "$k" draw --json --detach)
jq -e '.loras[0].file == "a.safetensors" and .loras[0].strength == 0.4 and .priority == "normal" and .recipe == "moss" and .warm == "2m" and .cache == 0.8 and .takes == 1' "$D/queue/$id.json" >/dev/null
id2=$("$k" draw x --lora a.safetensors=0.4 --id one --detach)
jq -e '.id == "one" and .loras[0].file == "a.safetensors" and .loras[0].strength == 0.4' "$D/queue/$id2.json" >/dev/null
# An id is matched whole: stop 17 leaves 170 alone.
mkrun ids
"$k" draw x --id 17 --detach >/dev/null; "$k" draw x --id 170 --detach >/dev/null
"$k" stop 17 >/dev/null
jq -e '.event == "failed" and .id == "17" and .kind == "Stopped"' "$D/done/17.json" >/dev/null
[ -e "$D/queue/170.json" ] && [ ! -e "$D/done/170.json" ]
"$k" stop --all >/dev/null
jq -e '.event == "failed" and .id == "170" and .kind == "Stopped"' "$D/done/170.json" >/dev/null
[ -z "$(ls "$D/queue" 2>/dev/null || true)" ]
refuse "$k" stop; refuse "$k" stop x --all
# status --json and warm.
mkrun stat
id=$("$k" draw x --priority interactive --detach)
"$k" status --json | jq -e --arg id "$id" '.state == "cold" and (.waiting | index($id) != null) and (.running | length == 0)' >/dev/null
"$k" warm --for 1s >/dev/null
jq -e '.priority == "interactive" and .now == true' "$D/stay.json" >/dev/null
refuse "$k" warm --for nonsense
# A real worker writes the last event and the ledger, with one shape.
cat >"$d/engine.c" <<'C'
#include "stable-diffusion.h"
#include <stdio.h>
#include <string.h>
static sd_generation_progress_cb_t tell; static int runs; static const unsigned char pixels[12];
sd_dgl_ctx_t *sd_dgl_ctx_create(void) { return (sd_dgl_ctx_t *)&runs; }
bool sd_dgl_ctx_set(sd_dgl_ctx_t *c, const char *k, const char *v) { (void)c; (void)k; (void)v; return true; }
sd_status_t sd_dgl_ctx_set_progress_callback(sd_dgl_ctx_t *c, sd_generation_progress_cb_t f, void *d, const sd_progress_options_t *o) { (void)c; (void)d; (void)o; tell = f; return SD_STATUS_OK; }
void sd_set_log_callback(sd_log_cb_t f, void *d, bool q) { (void)f; (void)d; (void)q; }
sd_status_t sd_dgl_run(sd_dgl_ctx_t *c, const char *s, const sd_dgl_input_t *in, size_t n, sd_dgl_result_t **r) { (void)c; (void)s; (void)in; (void)n; *r = (sd_dgl_result_t *)&runs; runs++; return SD_STATUS_OK; }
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
gcc -std=c2x -D_GNU_SOURCE -Wall -Wextra -O2 -shared -fPIC -I"$here/kiln" "$d/engine.c" -o "$d/fake.so"
mkrun ledger; cp "$d/fake.so" "$D/engine/libstable-diffusion.so"
id=$("$k" draw 'ledger prompt' --seed 7 --steps 30 --warm 1s --why check --detach)
timeout 20 "$k" work >"$d/wlog" 2>&1 || true
jq -e --arg id "$id" '.event == "done" and .id == $id and .seed == 7 and .facts.scheduler == "discrete" and .facts.totalSeconds >= 0' "$D/done/$id.json" >/dev/null
jq -e --slurpfile done "$D/done/$id.json" '. as $row | ($row | del(.job, .created)) == $done[0] and .event == "done" and .job.prompt == "ledger prompt" and .job.seed == 7 and .job.priority == "normal" and .job.recipe == "moss" and .facts.scheduler == "discrete" and (.test == null) and (.inputs == null) and (.created | length > 0)' "$D/ledger.jsonl" >/dev/null
! grep -q '"scheduler":"normal"' "$D/ledger.jsonl"; ! grep -q '"test":true' "$D/ledger.jsonl"
# wait prints the path of a detached picture.
mkrun wait; cp "$d/fake.so" "$D/engine/libstable-diffusion.so"
id=$("$k" draw 'wait prompt' --seed 3 --warm 1s --detach)
timeout 20 "$k" wait "$id" >"$d/waitout" & p=$!
timeout 20 "$k" work >"$d/wlog2" 2>&1 || true
wait $p
[ "$(cat "$d/waitout")" = "$D/out/$id.png" ]; [ -e "$D/out/$id.png" ]
# draw PROMPT --json emits JSON events with a worker.
mkdir -p "$d/whome/kiln"
cat >"$d/whome/kiln/start.sh" <<'W'
umask 077; exec 9>"$1/worker.lock"; flock -n 9 || exit 0
for j in "$1"/queue/*.json; do
  [ -e "$j" ] || continue; id=$(basename "$j" .json); mv "$j" "$1/running/"; sleep 0.08
  echo png >"$1/out/$id.png"; seed=$(jq -r .seed "$1/running/$id.json")
  printf '{"event":"done","id":"%s","file":"%s","seed":%s,"width":1664,"height":2432,"seconds":1,"warm":true,"facts":{}}' "$id" "$1/out/$id.png" "$seed" >"$1/done/$id.tmp"
  mv "$1/done/$id.tmp" "$1/done/$id.json"; rm "$1/running/$id.json"
done
W
mkrun events
KILN_HOME="$d/whome" "$k" draw 'a fox' --json --steps 30 --private --label private --id ev1 >"$d/ev" 2>"$d/eve"
jq -s -e '.[0] == {event:"queued",id:"ev1",ahead:0} and .[1] == {event:"started",id:"ev1"} and .[-1].event == "done" and .[-1].id == "ev1" and ([.[]|select(.event=="done")]|length == 1)' "$d/ev" >/dev/null
[ ! -e "$D/done/ev1.json" ]
# An id that already has a picture is refused, so nobody gets the old picture for a new prompt.
sleep 0.2; KILN_HOME="$d/whome" "$k" draw first --id same >/dev/null; sleep 0.2
e=0; KILN_HOME="$d/whome" "$k" draw second --id same >"$d/o" 2>"$d/e" || e=$?
[ $e = 2 ] && grep -q 'already has a picture' "$d/e" && [ ! -s "$d/o" ]
# Seed 0 is a seed.
mkrun small
"$k" draw x --seed 0 --id s0 --detach >/dev/null; jq -e '.seed == 0' "$D/queue/s0.json" >/dev/null
printf '{"prompt":"x","seed":0,"id":"s1"}' | "$k" draw --json --detach >/dev/null; jq -e '.seed == 0' "$D/queue/s1.json" >/dev/null
printf '{"prompt":"x","id":"s2"}' | "$k" draw --json --detach >/dev/null; jq -e '.seed > 0 and .seed < 1000000007' "$D/queue/s2.json" >/dev/null
# A private picture lives as long as its caller, so it cannot be left behind.
e=0; "$k" draw x --private --detach --id p1 2>"$d/e" || e=$?; [ $e = 2 ]; [ ! -e "$D/queue/p1.json" ]
# Stopping an unknown id is an error, and then nothing is stopped.
e=0; "$k" stop s0 nosuch >"$d/o" 2>"$d/e" || e=$?; [ $e = 2 ]; grep -q nosuch "$d/e"; [ -e "$D/queue/s0.json" ]
"$k" status --json | jq -e '(keys == ["running","state","waiting"]) and .state == "cold" and .waiting == ["s0","s1","s2"]' >/dev/null
echo "cli: ok"
