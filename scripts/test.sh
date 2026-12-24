#!/bin/sh
# The whole check: builds kiln, then runs every scripts/test-*.sh at the same time. Needs no graphics card.
# Prints one line for each test and the output of those that failed. Exits 1 if any failed.
set -eu
here=$(cd "$(dirname "$0")" && pwd); d=$(mktemp -d); trap 'rm -rf "$d"' EXIT
"$here/blood.sh"
for t in "$here"/test-*.sh; do
  ( if sh "$t" >"$d/${t##*/}.log" 2>&1; then echo ok; else echo FAILED; fi >"$d/${t##*/}.result" ) &
done
wait
bad=0
for t in "$here"/test-*.sh; do
  n=${t##*/}; r=$(cat "$d/$n.result"); echo "$r $n"
  [ "$r" = ok ] || { bad=$((bad + 1)); sed 's/^/    /' "$d/$n.log"; }
done
[ "$bad" = 0 ] || { echo "$bad failed"; exit 1; }
echo "all passed"
