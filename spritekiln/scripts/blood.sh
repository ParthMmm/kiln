#!/bin/sh
# Checks, tests and builds the pure-Blood spritekiln engine with Blood 0.0.26.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root/native/spritekiln"
blood="${BLOOD:-$HOME/.blood/toolchains/v0.0.26/blood}"
if [ ! -x "$blood" ]; then
  echo "blood.sh: Blood 0.0.26 is not at $blood; install it with 'blood toolchain install 0.0.26'" >&2
  exit 1
fi
mkdir -p "$root/bin" "$root/.blood"
lock=${BUILD_LOCK:-$root/.blood/build.lock}
exec 9>"$lock"
flock 9
"$blood" check
"$blood" lint ./*.blood
"$blood" test
"$blood" build spritekiln.main -o ../../bin/spritekiln
