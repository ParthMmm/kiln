#!/bin/sh
# The stay logic of `ready`, with a stand-in for gpu-cell's status: who gets the card back, and when.
set -eu
unset KILN_BIN KILN_DIR KILN_HOME KILN_MODELS
here=$(cd "$(dirname "$0")/.." && pwd); d=$(mktemp -d); trap 'rm -rf "$d"' EXIT; mkdir "$d/queue"
export KILN_DIR="$d"; k="$here/bin/kiln"; now=$(date +%s%3N)
stay() { printf '{"until":%s,"priority":"%s","vram":"0","now":%s}' "$1" "$2" "$3" >"$d/stay.json"; }
[ -z "$("$k" ready || true)" ] || { echo "nobody asked, yet it starts"; exit 1; }
stay $((now - 1000)) interactive true;   [ -z "$("$k" ready || true)" ] || { echo "too late, yet it starts"; exit 1; }
stay $((now + 60000)) interactive true;  [ "$("$k" ready)" = screen ]
stay $((now + 60000)) interactive false; echo '{"id":"1","priority":"batch"}' >"$d/queue/1.json"; echo '{"id":"2","priority":"normal"}' >"$d/queue/2.json"; [ "$("$k" ready)" = agent ]
rm "$d"/queue/*; stay $((now + 60000)) normal false
"$k" ready >"$d/got" & p=$!; sleep 1.5; [ ! -s "$d/got" ]; echo '{"id":"3","priority":"interactive"}' >"$d/queue/3.json"; wait $p; [ "$(cat "$d/got")" = screen ]
echo "stay: ok"
