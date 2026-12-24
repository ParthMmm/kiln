#!/bin/sh
# Races start.sh with stand-ins for the worker and gpu-cell, then without gpu-cell and systemd: every job runs once, one worker at a time.
set -eu
unset KILN_BIN KILN_DIR KILN_HOME KILN_MODELS
[ $# = 1 ] || { sh "$0" gpu-cell; exec sh "$0" alone; }
here=$(cd "$(dirname "$0")/.." && pwd); d=$(mktemp -d); trap 'rm -rf "$d"' EXIT; mkdir "$d/queue" "$d/bin"
cat >"$d/bin/gpu" <<'G'
#!/bin/sh
while [ "$1" != -- ]; do shift; done; shift
while [ "$1" != env ]; do shift; done; exec "$@"
G
cat >"$d/worker" <<'W'
#!/bin/sh
d=${0%/worker}; [ "$KILN_DIR" = "$d" ] || echo "$1 serves another folder" >>"$d/bad"; [ "$1" = ready ] && { ls "$d"/queue/*.json >/dev/null 2>&1 && echo agent; exit; }; mkdir "$d/busy" || { echo two workers >>"$d/bad"; exit 1; }
for j in "$d"/queue/*.json; do [ -e "$j" ] && mv "$j" "$d/" && echo "$j" >>"$d/ran"; done
sleep 0.02; rmdir "$d/busy"
W
chmod +x "$d/bin/gpu" "$d/worker"; export PATH="$d/bin:/usr/bin:/bin"
if [ "$1" = alone ]; then
  rm "$d/bin/gpu"; ln -s /bin/false "$d/bin/systemd-run"
  if command -v gpu; then echo "cannot test without gpu-cell: gpu is in a system folder"; exit 1; fi
fi
# The caller may name a folder with --dir while its environment names another, or none.
export KILN_DIR="$d/other"
# The successor must not keep a lock that its parent holds, whatever its number.
: >"$d/card.lock"; : >"$d/queue/0.json"
for n in 5 17; do ( eval "exec $n>\"$d/card.lock\""; flock -s $n; exec 7>"$d/worker.lock"; flock 7; setsid --fork sh "$here/kiln/start.sh" "$d" "$d/worker" </dev/null; sleep 0.2 ); done
flock -n "$d/card.lock" true && echo "inherits nothing" || { echo "the successor holds its parent's lock"; exit 1; }
flock "$d/next.lock" flock "$d/worker.lock" true; rm -f "$d/ran"
for n in $(seq 200); do : >"$d/queue/$n.json"; setsid --fork sh "$here/kiln/start.sh" "$d" "$d/worker" </dev/null; [ $((n % 7)) = 0 ] && sleep 0.03; done
flock "$d/next.lock" flock "$d/worker.lock" true; sleep 0.2; flock "$d/worker.lock" true
left=$(ls "$d/queue" | wc -l); ran=$(wc -l <"$d/ran"); echo "$1: ran $ran of 200, left $left, $(cat "$d/bad" 2>/dev/null || echo never two workers)"
[ "$left" = 0 ] && [ "$ran" = 200 ] && [ ! -e "$d/bad" ]
