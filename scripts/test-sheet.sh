#!/bin/sh
# `sheet` with a stand-in worker: no LoRA first, every setting kept, stopped half way, shown again.
set -eu
unset KILN_BIN KILN_DIR KILN_HOME KILN_MODELS
here=$(cd "$(dirname "$0")/.." && pwd); d=$(mktemp -d); trap 'rm -rf "$d"' EXIT
mkdir -p "$d/m/diffusion_models" "$d/m/text_encoders" "$d/m/vae" "$d/m/loras" "$d/data/engine" "$d/home/kiln"
name() { sed -n "s/^pub const $1: str = \"\(.*\)\"/\1/p" "$here/kiln/recipe.blood"; }
echo base >"$d/m/diffusion_models/$(name BASE)"; echo te >"$d/m/text_encoders/$(name TEXT_ENCODER)"; echo vae >"$d/m/vae/$(name VAE)"
echo up >"$d/data/engine/$(name UPSCALER)"; echo tok >"$d/data/engine/tokenizer.json"; echo a >"$d/m/loras/a.safetensors"; echo b >"$d/m/loras/b%d.safetensors"
# Draws until the file `halt` says how many pictures are enough.
cat >"$d/home/kiln/start.sh" <<'W'
exec 9>"$1/worker.lock"; flock -n 9 || exit 0
for j in "$1"/queue/*.json; do
  [ -e "$j" ] || continue
  if [ -e "$1/halt" ] && [ "$(ls "$1/out" | wc -l)" -ge "$(cat "$1/halt")" ]; then exit 0; fi
  id=$(basename "$j" .json); mv "$j" "$1/running/"; magick -size 83x121 "xc:rgb($(ls "$1/out" | wc -l)0,90,120)" "$1/out/$id.png"
  jf="$1/running/$id.json"; seed=$(jq -r .seed "$jf"); w=$(jq -r .width "$jf"); h=$(jq -r .height "$jf"); up=$(jq -r .upscale "$jf")
  if [ "$up" = true ]; then w=$((w * 2)); h=$((h * 2)); fi
  printf '{"event":"done","id":"%s","file":"%s","seed":%s,"width":%s,"height":%s,"seconds":1,"warm":true,"facts":{"seed":%s}}' "$id" "$1/out/$id.png" "$seed" "$w" "$h" "$seed" >"$1/done/$id.tmp"
  mv "$1/done/$id.tmp" "$1/done/$id.json"; rm "$1/running/$id.json"
done
W
export KILN_DIR="$d/data" KILN_HOME="$d/home" KILN_MODELS="$d/m"; k="$here/bin/kiln"
no() { if "$k" sheet "$@" >/dev/null 2>&1; then echo "accepted: $*"; exit 1; fi; }
no --prompt x; no 'a fox'; no 'a fox' --try missing.safetensors=1; no 'a fox' --try a.safetensors; no 'a fox' --try a.safetensors=1 --lora a.safetensors=1; no --show nothing
[ "$(ls "$d/data/queue" "$d/data/sheets" 2>/dev/null | grep -c json)" = 0 ]
"$k" sheet 'a fox' --seed 7 --steps 30 --try 'a.safetensors=0.2,0.4' --try 'a.safetensors=0.4+b%d.safetensors=0.3' >"$d/full" 2>"$d/said"
jq -e '.finished == 4 and .of == 4 and .pictures[0].label == "no LoRA" and .pictures[0].loras == [] and .pictures[3].loras[1].strength == 0.3 and .pictures[2].result.event == "done"
  and (.pictures[2].again | index("a.safetensors=0.4") != null and index("7") != null and index("30") != null) and (tostring | contains("a fox") | not)' "$d/full" >/dev/null
[ -s "$(jq -r .sheet "$d/full")" ]; grep -q 'about [0-9]* s' "$d/said"
echo 6 >"$d/data/halt"
"$k" sheet 'a fox' --seed 7 --try 'a.safetensors=0.1,0.2,0.3' >"$d/half" 2>/dev/null & p=$!
while [ "$(ls "$d"/data/sheets/*.json | wc -l)" -lt 2 ] || [ "$(ls "$d/data/done" | wc -l)" -lt 6 ]; do sleep 0.05; done
id=$(ls "$d/data/sheets" | grep json | tail -1); id=${id%.json}
for f in "$d/data/queue"/*.json; do
  [ -e "$f" ] || continue
  qid=$(basename "$f" .json); timeout 5 "$k" stop "$qid" >/dev/null
done
wait $p
jq -e '.finished == 2 and .of == 4 and .pictures[3].result.event == "failed" and .pictures[3].result.kind == "Stopped"' "$d/half" >/dev/null; [ "$("$k" sheet --show "$id" | jq .finished)" = 2 ]
echo "sheet: ok"
