#!/bin/sh
# `approved` with a stand-in worker: the first picture, one that holds, planted faults, and what cannot be checked.
set -eu
unset KILN_BIN KILN_DIR KILN_HOME KILN_MODELS
here=$(cd "$(dirname "$0")/.." && pwd); d=$(mktemp -d); trap 'rm -rf "$d"' EXIT
mkdir -p "$d/m/diffusion_models" "$d/m/text_encoders" "$d/m/vae" "$d/data/engine" "$d/home/kiln" "$d/home/recipes"
cp "$here/recipes/moss.json" "$here/recipes/z-image-turbo.json" "$d/home/recipes/"
name() { sed -n "s/^pub const $1: str = \"\(.*\)\"/\1/p" "$here/kiln/recipe.blood"; }
base="$d/m/diffusion_models/$(name BASE)"; echo base >"$base"; echo te >"$d/m/text_encoders/$(name TEXT_ENCODER)"; echo vae >"$d/m/vae/$(name VAE)"
echo up >"$d/data/engine/$(name UPSCALER)"; echo tok >"$d/data/engine/tokenizer.json"; echo v1 >"$d/data/engine/version"
# Draws the picture that $1/draw makes, and keeps the ledger as the worker does.
cat >"$d/home/kiln/start.sh" <<'W'
exec 9>"$1/worker.lock"; flock -n 9 || exit 0
while j=$(ls "$1"/queue/*.json 2>/dev/null | head -1); [ -n "$j" ]; do
  id=$(basename "$j" .json); mv "$j" "$1/running/"; r="$1/running/$id.json"; b=$(jq -r .base "$r")
  sh "$1/draw" "$1/out/$id.png"
  e=$(printf '{"event":"done","id":"%s","file":"%s","seed":41,"width":160,"height":240,"seconds":1,"warm":true,"facts":{"kiln":"%s","engine":"%s","files":[{"role":"base","name":"%s","sha256":"%s"}],"loraMode":"merge","shift":5.0}' "$id" "$1/out/$id.png" "$(cat "$1/kiln-was")" "$(cat "$1/engine/version")" "$b" "$(sha256sum "$KILN_MODELS/diffusion_models/$b" | cut -c1-64)")
  printf '%s,"job":%s,"created":"%s"}\n' "$e" "$(cat "$r")" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >>"$1/ledger.jsonl"
  printf '%s}' "$e" >"$1/done/$id.tmp"; mv "$1/done/$id.tmp" "$1/done/$id.json"; rm "$r"
done
W
export KILN_DIR="$d/data" KILN_HOME="$d/home" KILN_MODELS="$d/m"; k="$here/bin/kiln"; D="$d/data"; "$k" --version >"$D/kiln-was"
draws() { echo "magick -size 160x240 gradient:gray20-gray70 $1 \"\$1\"" >"$D/draw"; }
run() { want=$1; shift; e=0; "$k" approved "$@" >"$d/o" 2>"$d/e" || e=$?; [ $e = "$want" ] || { echo "code $e, not $want: approved $*"; cat "$d/o" "$d/e"; exit 1; }; }
said() { cat "$d/o" "$d/e" | grep -qF -- "$1" || { echo "not said: $1"; cat "$d/o" "$d/e"; exit 1; }; }
draws ''
# Nothing is approved until a person accepts a picture, and only one that this command drew.
run 1 moss; said 'nothing is approved yet'; [ ! -e "$d/home/approved/moss.json" ]
id=$(sed -n 's/.*--accept //p' "$d/o"); "$k" draw 'a fox' --id fox >/dev/null
run 2 --accept fox; said 'was not drawn by kiln approved'; run 2 --accept nothing; run 2 moss --accept "$id"; run 0 --accept "$id"
jq -e '.facts.engine == "v1" and .job.seed == 41 and .job.id == "" and (.facts.files | length) == 1' "$d/home/approved/moss.json" >/dev/null
if grep -q "$d" "$d/home/approved/moss.json"; then echo "a path of this machine is in the record"; exit 1; fi
run 0 moss; said 'pixel for pixel'; [ ! -s "$d/e" ]
# Another engine with nearly the same pixels holds, and is named.
echo v2 >"$D/engine/version"; draws '-evaluate add 0.1%'; run 0 moss; said 'the engine: it was v1, now it is v2'; said 'holds; other pixels'
# Planted faults: a small spot that the mean hides, another size, a flat picture.
draws '-fill gray45 -draw "rectangle 40,40 52,52"'; run 1 moss; said 'look at it; the worst spot'
draws '-resize 50%'; run 1 moss; said 'could not be compared'; draws '-evaluate set 0'; run 1 moss; said 'look at it'
# A changed recipe and model are named.
draws ''; echo other >"$base"; sed -i 's/"steps": 25/"steps": 24/' "$d/home/recipes/moss.json"
run 0 moss; said 'the settings of the recipe'; said 'the file has other contents now'
# A recipe without its models is skipped, but skipping alone is not a pass. A lost or replaced approved picture is none either.
run 0; said 'z-image-turbo: skipped, not installed'; said 'moss: holds'; run 1 z-image-turbo; said 'skipped, not installed'
echo x >"$D/approved/moss.png"; run 1 moss; said 'not on this machine'; rm "$D/approved/moss.png"; run 1 moss; said 'not on this machine'
run 2 nothing; said 'there is no recipe "nothing"'
echo "approved: ok"
