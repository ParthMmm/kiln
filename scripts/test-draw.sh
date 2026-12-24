#!/bin/sh
# `kiln draw` against its contract, with a stand-in worker in place of the models.
set -eu
unset KILN_BIN KILN_DIR KILN_HOME KILN_MODELS
here=$(cd "$(dirname "$0")/.." && pwd); d=$(mktemp -d); trap 'rm -rf "$d"' EXIT
mkdir -p "$d/m/diffusion_models" "$d/m/text_encoders" "$d/m/vae" "$d/m/loras" "$d/data/engine" "$d/home/kiln"
name() { sed -n "s/^pub const $1: str = \"\(.*\)\"/\1/p" "$here/kiln/recipe.blood"; }
echo base >"$d/m/diffusion_models/$(name BASE)"; echo te >"$d/m/text_encoders/$(name TEXT_ENCODER)"; echo vae >"$d/m/vae/$(name VAE)"
echo up >"$d/data/engine/$(name UPSCALER)"; echo tok >"$d/data/engine/tokenizer.json"; echo a >"$d/m/loras/secret_name.safetensors"
# Draws 25 steps of 40 ms, stands still while `hold` exists, and looks for the cancel file and the caller's life after each, as the engine does.
cat >"$d/home/kiln/start.sh" <<'W'
umask 077; exec 9>"$1/worker.lock"; flock -n 9 || exit 0
while j=$(ls "$1"/queue/*.json 2>/dev/null | head -1); [ -n "$j" ]; do
  id=$(basename "$j" .json); mv "$j" "$1/running/"; rm -f "$1/preview.png"; e=
  for n in $(seq 25); do sleep 0.04; echo tiny >"$1/preview.tmp"; mv "$1/preview.tmp" "$1/preview.png"; printf 'sampling %s/25' "$n" >"$1/progress"; while [ -e "$1/hold" ] && [ ! -e "$1/live/$id.cancel" ] && ! flock -n "$1/live/$id.lock" true; do sleep 0.02; done; [ -e "$1/live/$id.cancel" ] && e=1; flock -n "$1/live/$id.lock" true && e=1; [ -z "$e" ] || break; done
  if [ "$e" ]; then r='"event":"failed","id":"'$id'","kind":"Stopped","message":"The picture was stopped."'; echo "$id" >>"$1/cancelled"
  elif [ -e "$1/oom" ]; then r='"event":"failed","id":"'$id'","kind":"Memory","message":"The graphics card has too little free memory for this picture."'
  else echo png >"$1/out/$id.png"; r='"event":"done","id":"'$id'","file":"'$1/out/$id.png'","seed":7,"width":1664,"height":2432,"seconds":6.4,"warm":true,"facts":{"outputWidth":1664,"outputHeight":2432,"cold":false,"totalSeconds":6.4,"seed":7}'; fi
  printf '{%s}' "$r" >"$1/done/$id.tmp"; mv "$1/done/$id.tmp" "$1/done/$id.json"; rm "$1/running/$id.json"
done
W
export KILN_HOME="$d/home" KILN_MODELS="$d/m"; k="$here/bin/kiln"; D="$d/data"
job() { printf '{"id":"%s","prompt":"a secret fox","loras":[{"file":"secret_name.safetensors","strength":0.4}],"steps":25,"seed":7,"cache":0.8,"private":true,"warm":"5m","preview":%s}' "$1" "${2:-true}"; }
until_has() { for _ in $(seq 500); do grep -q "$1" "$2" 2>/dev/null && return; sleep 0.02; done; echo "no $1 in 10 s"; exit 1; }
draw() { exec "$k" draw --dir "$D" --label private --json; }
# One picture, start to end. The worker removes its own note just after the result, so that a crash loses nothing.
job p_1 | draw >"$d/1" 2>"$d/1e"
jq -s -e '.[0] == {event:"queued",id:"p_1",ahead:0} and .[1] == {event:"started",id:"p_1"} and ([.[]|select(.event=="step")]|length > 1 and all(.id == "p_1" and .steps == 25 and .step >= 1 and .preview == "dGlueQo=")) and (.[-1] | .event == "done" and .id == "p_1" and .width == 1664 and .height == 2432 and .seconds == 6.4 and .warm and .seed == 7 and .facts.seed == 7 and (.file|endswith("/out/p_1.png")))' "$d/1" >/dev/null
[ ! -s "$d/1e" ] || { cat "$d/1e"; exit 1; }; [ -e "$D/out/p_1.png" ]; for _ in $(seq 100); do [ -e "$D/running/p_1.json" ] || break; sleep 0.02; done; [ -z "$(ls "$D/done" "$D/queue" "$D/running" "$D/live" | grep p_1 || true)" ]; [ ! -e "$D/ledger.jsonl" ]
# A bad experiment variable is refused, and nothing is queued.
if job p_11 false | KILN_LORA_MODE=odd "$k" draw --dir "$D" --label private --json >"$d/11" 2>"$d/11e"; then echo "odd mode accepted"; exit 1; fi
[ ! -s "$d/11" ] && grep -q KILN_LORA_MODE "$d/11e" && [ ! -e "$D/queue/p_11.json" ]
# Two at once; the first is stopped while it runs, the second goes on.
touch "$D/hold"; job p_2 false | draw >"$d/2" & a=$!; until_has started "$d/2"; job p_3 false | draw >"$d/3" & b=$!; until_has queued "$d/3"; kill -TERM $a; rm "$D/hold"; e=0; wait $a || e=$?; [ $e = 1 ]; wait $b
jq -s -e '.[-1] == {event:"failed",id:"p_2",kind:"Stopped",message:"The picture was stopped."} and all(has("preview")|not)' "$d/2" >/dev/null; jq -s -e '.[0].ahead == 1 and .[-1].event == "done" and .[-1].id == "p_3"' "$d/3" >/dev/null
# Stopped while it waits, and a caller that dies without a word.
touch "$D/hold"; job p_4 false | draw >"$d/4" & a=$!; until_has started "$d/4"; job p_5 false | draw >"$d/5" & b=$!; until_has queued "$d/5"; kill -TERM $b; wait $b || true; jq -s -e '.[-1].kind == "Stopped" and all(.event != "started")' "$d/5" >/dev/null; kill -KILL $a; wait $a 2>/dev/null || true; until_has p_4 "$D/cancelled"; rm "$D/hold"
# Failures: a sentence without names, and the right kind.
touch "$D/oom"; job p_6 false | draw >"$d/6" || true; rm "$D/oom"; jq -s -e '.[-1].kind == "Memory" and (.[-1].message|contains("secret")|not)' "$d/6" >/dev/null
e=0; printf '{"id":"p_7","prompt":"x","shift":3}' | draw >"$d/7" 2>"$d/7e" || e=$?; [ $e = 2 ]; grep -q 'unknown field "shift"' "$d/7e"; [ ! -e "$D/queue/p_7.json" ]
e=0; printf '{"id":"p_8","prompt":"x","loras":[{"file":"gone.safetensors","strength":1}]}' | draw >"$d/8" 2>"$d/8e" || e=$?; [ $e = 2 ]; grep -q 'no LoRA gone.safetensors' "$d/8e"; [ ! -e "$D/queue/p_8.json" ]
# The face finder is a file the person brings. Without it nothing is queued, and the message says what is missing.
face() { printf '{"id":"%s","prompt":"x","refineFace":true,"steps":25%s}' "$1" "$2"; }
e=0; face p_9 '' | draw >"$d/9" 2>"$d/9e" || e=$?; [ $e = 2 ]; grep -q 'no face model face_yolov8n.safetensors.*does not ship' "$d/9e"; [ ! -e "$D/queue/p_9.json" ]
e=0; face p_10 ',"faceModel":"/gone/f.safetensors"' | draw >"$d/10" 2>"$d/10e" || e=$?; [ $e = 2 ]; grep -q 'no face model /gone/f.safetensors' "$d/10e"
e=0; "$k" draw x --dir "$D" --face-steps 8 2>"$d/12e" || e=$?; [ $e = 2 ]; grep -q 'need --refine-face' "$d/12e"
echo f >"$d/f.safetensors"; face p_13 ',"faceModel":"'"$d"'/f.safetensors"' | draw >"$d/13"; jq -s -e '.[-1].event == "done" and all(.[]|select(.event=="step"); .steps == 35)' "$d/13" >/dev/null
# No worker can start: the picture fails after the second try. A lost turn (75) is no failure.
mkdir -p "$d/dead/kiln" "$d/lost/kiln" "$d/dead/bin" "$d/lost/bin"; cp "$here/kiln/start.sh" "$d/dead/kiln/"; cp "$here/kiln/start.sh" "$d/lost/kiln/"
printf '#!/bin/sh\nexit 127\n' >"$d/dead/bin/gpu"; printf '#!/bin/sh\nexit 75\n' >"$d/lost/bin/gpu"; chmod +x "$d/dead/bin/gpu" "$d/lost/bin/gpu"
alone() { ln -s "$D/engine" "$d/$1/engine"; job "p_$1" false | KILN_BIN="$k" KILN_HOME="$d/$1" PATH="$d/$1/bin:$PATH" timeout 14 "$k" draw --dir "$d/$1" --label private --json >"$d/$1/said" || true; }
alone dead & a=$!; alone lost & b=$!; wait $a; wait $b
jq -s -e '.[-1].kind == "Engine"' "$d/dead/said" >/dev/null; [ ! -e "$d/lost/failed" ]; jq -s -e '.[-1].kind == "Stopped"' "$d/lost/said" >/dev/null
# Only the owner reads it.
[ "$(find "$D" -path "$D/engine" -prune -o -type f -perm /077 -print | wc -l)" = 0 ]; [ "$(stat -c %a "$D/queue")" = 700 ]; [ "$(cat "$D/label")" = private ]
echo "draw: ok"
