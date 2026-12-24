# Starts one worker, behind gpu-cell where there is one: start.sh <folder> <kiln>.
# One starter may wait in line behind the worker that runs now, so a job that arrives while that
# worker leaves still finds somebody, and a worker that gave the card back returns. More starters are
# not needed: the one in line looks at the queue only after it has the worker's lock.
# A worker that leaves starts its successor from here, and the successor would inherit the worker's hold on the
# graphics card and keep everybody out. So every inherited file is closed first; 255 is this script itself.
umask 077
for f in /proc/$$/fd/*; do
  n=${f##*/}
  if [ "$n" -gt 2 ] && [ "$n" != 255 ]; then eval "exec $n>&-"; fi
done

# A bad limit is an error before anything starts.
bad_memory() { echo "kiln: KILN_MEMORY is a size such as 14G" >&2; exit 1; }
memory=${KILN_MEMORY:-14G}
num=${memory%[KMGTP]}
suffix=${memory#"$num"}
case $num in '' | *[!0-9]*) bad_memory ;; esac
case $suffix in '' | [KMGTP]) ;; *) bad_memory ;; esac
[ "$num" -gt 0 ] 2>/dev/null || bad_memory
seconds=${KILN_PICTURE_SECONDS:-240}
case $seconds in '' | *[!0-9]*) echo "kiln: KILN_PICTURE_SECONDS is a positive number of seconds" >&2; exit 1 ;; esac
[ "$seconds" -gt 0 ] 2>/dev/null || { echo "kiln: KILN_PICTURE_SECONDS is a positive number of seconds" >&2; exit 1; }

exec 8>"$1/next.lock"
flock -n 8 || exit 0
exec 9>"$1/worker.lock"
flock 9
exec 8>&-
# Without gpu-cell, one worker per user holds the card, whichever folder asks. The folder is private to this user.
if ! command -v gpu >/dev/null 2>&1; then
  uid=$(id -u)
  if [ -n "${XDG_RUNTIME_DIR:-}" ]; then lockdir="$XDG_RUNTIME_DIR/kiln"; else lockdir="/tmp/kiln-$uid"; fi
  if [ -L "$lockdir" ] || { [ -e "$lockdir" ] && { [ ! -d "$lockdir" ] || [ "$(stat -c %u "$lockdir" 2>/dev/null)" != "$uid" ]; }; }; then
    echo "kiln: $lockdir is not a private folder of this user" >&2
    exit 1
  fi
  (umask 077; mkdir -p "$lockdir") || exit 1
  [ -d "$lockdir" ] && [ "$(stat -c %u "$lockdir" 2>/dev/null)" = "$uid" ] || { echo "kiln: $lockdir is not a private folder of this user" >&2; exit 1; }
  chmod 700 "$lockdir" || exit 1
  exec 7>"$lockdir/card.lock"
  flock 7
fi
# Both commands below serve this folder, whatever the caller's environment names.
export KILN_DIR="$1"
# The engine keeps its parsed tokenizer in a folder that only this user can write.
[ -n "${KILN_TOKENIZER_CACHE:-}" ] || export KILN_TOKENIZER_CACHE="${XDG_RUNTIME_DIR:-$1}/kiln-tokenizer"
mkdir -p -m 700 "$KILN_TOKENIZER_CACHE"
class=$("$2" ready) || exit 0
# The limit ends a worker that hangs; its lock and its memory go with it. One picture has a limit of its own.
label=$(cat "$1/label" 2>/dev/null || echo kiln)
set -- env LD_LIBRARY_PATH="$1/engine" "$2" work
# The memory limit needs a systemd user session, which a container does not have.
if systemd-run --user --scope -q true 2>/dev/null; then
  set -- systemd-run --user --scope -q -p "MemoryMax=$memory" -p MemorySwapMax=0 "$@"
fi
set -- timeout -k 10 "${KILN_LIMIT:-14400}" "$@"
# With gpu-cell the card is its guard; without it the per-user lock above keeps one worker on the card.
if command -v gpu >/dev/null; then set -- gpu run --label "$label" --class "$class" -- "$@"; fi
"$@"
code=$?
# A worker whose engine opens removes `failed`. 75 is a lost turn: the next starter asks again.
[ $code = 0 ] || [ $code = 75 ] || echo $code >>"$KILN_DIR/failed"
