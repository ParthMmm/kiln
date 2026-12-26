#!/bin/sh
# `again` with a stand-in worker: the same settings, a variation, what has changed, and what cannot be made again.
set -eu
unset KILN_BIN KILN_DIR KILN_HOME KILN_MODELS
here=$(cd "$(dirname "$0")/.." && pwd); d=$(mktemp -d); trap 'rm -rf "$d"' EXIT
mkdir -p "$d/m/diffusion_models" "$d/m/text_encoders" "$d/m/vae" "$d/m/loras" "$d/data/engine" "$d/home/kiln"
name() { sed -n "s/^pub const $1: str = \"\(.*\)\"/\1/p" "$here/kiln/recipe.blood"; }
base="$d/m/diffusion_models/$(name BASE)"; echo base >"$base"; echo te >"$d/m/text_encoders/$(name TEXT_ENCODER)"; echo vae >"$d/m/vae/$(name VAE)"
echo up >"$d/data/engine/$(name UPSCALER)"; echo tok >"$d/data/engine/tokenizer.json"; echo v1 >"$d/data/engine/version"
echo a >"$d/m/loras/a.safetensors"; echo b >"$d/m/loras/b.safetensors"
# Draws a flat picture whose colour is the seed, and keeps the ledger as the worker does.
cat >"$d/home/kiln/start.sh" <<'W'
exec 9>"$1/worker.lock"; flock -n 9 || exit 0
sha() { sha256sum "$1" | cut -c1-64; }
while j=$(ls "$1"/queue/*.json 2>/dev/null | head -1); [ -n "$j" ]; do
  id=$(basename "$j" .json); mv "$j" "$1/running/"; r="$1/running/$id.json"
  magick -size 8x8 "xc:rgb($(jq .seed "$r"),90,$(cat "$1/blue" 2>/dev/null || echo 120))" "$1/out/$id.png"
  b=$(jq -r .base "$r"); f=$(printf '{"role":"base","name":"%s","sha256":"%s"}' "$b" "$(sha "$KILN_MODELS/diffusion_models/$b")")
  for l in $(jq -r '.loras[].file' "$r"); do f="$f,$(printf '{"role":"lora","name":"%s","sha256":"%s"}' "$l" "$(sha "$KILN_MODELS/loras/$l")")"; done
  e=$(printf '{"event":"done","id":"%s","file":"%s","seed":%s,"width":8,"height":8,"seconds":1,"warm":true,"facts":{"kiln":"%s","engine":"%s","files":[%s],"loraMode":"merge","shift":5.0}' "$id" "$1/out/$id.png" "$(jq .seed "$r")" "$(cat "$1/kiln-was")" "$(cat "$1/engine/version")" "$f")
  [ "$(jq .private "$r")" = true ] || printf '%s,"job":%s,"created":"%s"}\n' "$e" "$(cat "$r")" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >>"$1/ledger.jsonl"
  printf '%s}' "$e" >"$1/done/$id.tmp"; mv "$1/done/$id.tmp" "$1/done/$id.json"; rm "$r"
done
W
export KILN_DIR="$d/data" KILN_HOME="$d/home" KILN_MODELS="$d/m"; k="$here/bin/kiln"; D="$d/data"; "$k" --version >"$D/kiln-was"
job() { tail -1 "$D/ledger.jsonl" | jq -c "$@" >/dev/null || { echo "wrong: $*"; tail -1 "$D/ledger.jsonl"; exit 1; }; }
said() { grep -qF -- "$1" "$d/e" || { echo "not said: $1"; cat "$d/e"; exit 1; }; }
no() { e=0; "$k" again "$@" >"$d/o" 2>"$d/e" || e=$?; [ $e = 2 ] || { echo "accepted: $*"; exit 1; }; }
"$k" draw 'a "secret" fox' --id one --seed 7 --steps 30 --cfg 3 --lora a.safetensors=0.4 --priority batch --why reason --no-upscale >/dev/null
# The same settings under a new id, by id and by path; who asked and why does not come along. The prompt is not said.
p=$("$k" again one 2>"$d/e"); [ -s "$p" ]; said 'nothing that the ledger knows has changed since one'; said 'pixel for pixel'
job '.job | .prompt == "a \"secret\" fox" and .seed == 7 and .steps == 30 and .cfg == 3 and .loras == [{"file":"a.safetensors","strength":0.4}] and (.upscale | not) and .priority == "normal" and .why == "" and .id != "one"'
if grep -q secret "$d/e"; then echo "the prompt was said"; exit 1; fi
"$k" again "$D/out/one.png" >/dev/null 2>&1
# A variation keeps the rest. A LoRA replaces the LoRAs, and takes count on from the seed.
"$k" again one --seed 8 --lora b.safetensors=0.2 >/dev/null 2>"$d/e"; said 'a variation of one'; if grep -q pixel "$d/e"; then echo "compared a variation"; exit 1; fi
job '.job | .seed == 8 and .steps == 30 and .loras == [{"file":"b.safetensors","strength":0.2}]'
[ "$("$k" again one --takes 3 2>/dev/null | wc -l)" = 3 ]; job '.job.seed == 9'
"$k" again one --json 2>/dev/null >"$d/j"; jq -s -e '.[0] == {event:"again",of:"one",sameSettings:true,changed:[]} and .[1].event == "queued" and .[-1].event == "done"' "$d/j" >/dev/null
# What has changed since: engine, a model's contents, kiln itself. Files that a variation leaves out do not count.
echo v2 >"$D/engine/version"; echo other >"$base"; echo x >>"$d/m/loras/a.safetensors"; sed -i 's/"kiln":"[^"]*"/"kiln":"0.4.0"/' "$D/ledger.jsonl"; echo 121 >"$D/blue"
"$k" again one >/dev/null 2>"$d/e"; said 'the engine: it was v1, now it is v2'; said "the base $(name BASE): the file has other contents now"; said 'the lora a.safetensors: the file has'; said 'kiln: it was 0.4.0'; said 'not the same as before'
"$k" again one --lora b.safetensors=1 >/dev/null 2>"$d/e"; if grep -q a.safetensors "$d/e"; then echo "named a file that is not used"; exit 1; fi
rm "$D/out/one.png"; "$k" again one >/dev/null 2>"$d/e"; said 'the old picture is gone'
# A start picture: its size and strength come back, and a changed file is named.
magick -size 640x480 xc:red "$d/start.png"; touch -d '1 hour ago' "$d/start.png"
"$k" draw 'a fox' --id img --seed 5 --image "$d/start.png" --strength 0.3 >/dev/null; w=$(tail -1 "$D/ledger.jsonl" | jq .job.width)
"$k" again img >/dev/null 2>"$d/e"; said 'nothing that the ledger knows'; job ".job | .strength == 0.3 and .width == $w and (.image | endswith(\"start.png\"))"
touch -d '1 hour' "$d/start.png"; "$k" again img >/dev/null 2>"$d/e"; said 'start.png: the file was changed'
magick -size 640x480 xc:white "$d/mask.png"; "$k" draw 'a fox' --id msk --image "$d/start.png" --mask "$d/mask.png" --strength 1 >/dev/null; "$k" again msk >/dev/null 2>"$d/e"; said pixel
# Another recipe brings its own steps and models, so its missing models are named and nothing is queued.
no one --recipe z-image-turbo; said 'z_image_turbo'
# What cannot be made again says why, and draws nothing.
n=$(ls "$D/out" | wc -l)
"$k" draw 'a hidden fox' --id priv --private >/dev/null; no priv; said 'A private picture leaves no settings behind'; no nothing; said 'the ledger has no picture nothing'
if grep -q hidden "$D/ledger.jsonl"; then echo "a private picture is in the ledger"; exit 1; fi
printf '{"type":"png","id":"old","path":"x","recipe":"moss","inputs":{}}\n' >>"$D/ledger.jsonl"; no old; said 'before kiln 0.4'
printf '{"event":"done","id":"scr","files":[],"facts":{},"job":{"id":"scr","script":"/x.dgl","sets":[],"timeout":"30m"},"created":"2026-01-01T00:00:00Z"}\n' >>"$D/ledger.jsonl"; no scr; said 'kiln run'
no; no one two; no one --step 3; said 'did you mean --steps?'; no one --cfg 1 --steady-cfg
[ "$(ls "$D/out" | wc -l)" = $((n + 1)) ]
echo "again: ok"
