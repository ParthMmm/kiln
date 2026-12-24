#!/bin/sh
# `draw` with tiny stand-in models and no worker: refusals, takes, and hashes that are kept.
set -eu
unset KILN_BIN KILN_DIR KILN_HOME KILN_MODELS
here=$(cd "$(dirname "$0")/.." && pwd); d=$(mktemp -d); trap 'rm -rf "$d"' EXIT
mkdir -p "$d/m/diffusion_models" "$d/m/text_encoders" "$d/m/vae" "$d/m/loras" "$d/data/engine" "$d/home/kiln"
echo 'exit 0' >"$d/home/kiln/start.sh"
name() { sed -n "s/^pub const $1: str = \"\(.*\)\"/\1/p" "$here/kiln/recipe.blood"; }
echo base >"$d/m/diffusion_models/$(name BASE)"; echo te >"$d/m/text_encoders/$(name TEXT_ENCODER)"; echo vae >"$d/m/vae/$(name VAE)"
echo up >"$d/data/engine/$(name UPSCALER)"; echo tok >"$d/data/engine/tokenizer.json"; echo lora >"$d/m/loras/a.safetensors"
export KILN_DIR="$d/data" KILN_HOME="$d/home" KILN_MODELS="$d/m"; k="$here/bin/kiln"
no() { if "$k" draw "$@" >/dev/null 2>&1; then echo "accepted: $*"; exit 1; fi; }
no; no x --width 833; no x --lora missing.safetensors=1; no x --lora ../a.safetensors=1; no x --max-vram 2; no x --steps 151; no x --cache no
[ "$("$k" draw x --takes 3 --lora a.safetensors=0.5 --detach | wc -l)" = 3 ]
[ "$(ls "$d/data/queue" | wc -l)" = 3 ]
[ "$(cat "$d/data/sha/$(name BASE)"-*)" = "$(sha256sum <"$d/m/diffusion_models/$(name BASE)" | cut -d' ' -f1)" ]
[ "$(ls "$d/data/sha" | wc -l)" = 6 ]
# As JSON on standard input: defaults fill in, bad fields are refused, and only the owner can read the job.
"$k" stop --all >/dev/null; rm -f "$d"/data/done/*
id=$(printf '{"prompt":"a \\"red\\" fox","loras":[{"file":"a.safetensors","strength":0.4}],"priority":"interactive","steps":30}' | "$k" draw --json --detach)
jq -e '.prompt == "a \"red\" fox" and .steps == 30 and .width == 832 and .seed > 0 and .warm == "15m" and .priority == "interactive" and .loras[0].strength == 0.4 and .loras[0].file == "a.safetensors"' "$d/data/queue/$id.json" >/dev/null
[ "$(stat -c %a "$d/data/queue/$id.json" "$d/data/queue" | paste -sd' ')" = "600 700" ]
for bad in '{"steps":30}' 'nonsense' '{"prompt":"x","steps":151}' '{"prompt":"x","shift":3}'; do if printf %s "$bad" | "$k" draw --json --detach >/dev/null 2>&1; then echo "accepted: $bad"; exit 1; fi; done
"$k" stop "$id" >/dev/null; jq -e '.event == "failed" and .kind == "Stopped"' "$d/data/done/$id.json" >/dev/null; rm -f "$d"/data/done/*; "$k" draw x --takes 3 --detach >/dev/null
"$k" stop --all >/dev/null; [ "$(ls "$d/data/done" | wc -l)" = 3 ]; echo "make: ok"
