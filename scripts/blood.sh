#!/bin/sh
# Checks, tests and builds kiln. Builds take turns on this machine.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root/kiln"
if [ -n "${BLOOD:-}" ]; then
  blood=$BLOOD
elif command -v blood >/dev/null 2>&1; then
  blood=$(command -v blood)
elif [ -x "${HOME:-}/.blood/toolchains/v0.0.22/blood" ]; then
  blood="${HOME:-}/.blood/toolchains/v0.0.22/blood"
else
  blood=
fi
if [ -z "$blood" ] || [ ! -x "$blood" ]; then
  echo "blood.sh: no blood compiler. Install Blood 0.0.22 from https://github.com/anomalyco/blood or set BLOOD." >&2
  exit 1
fi
lock=${BUILD_LOCK:-$root/.blood/build.lock}
mkdir -p "$root/bin" "$root/.blood" "$(dirname "$lock")"
exec 9>"$lock"
flock 9
"$blood" check
"$blood" lint ./*.blood
"$blood" test
"$blood" build kiln.main -o ../bin/kiln
