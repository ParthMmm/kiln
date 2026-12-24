#!/usr/bin/env bash
# Checks build-engine.sh without compiling the engine: dry run, no toolkit,
# wrong commit, patch that does not apply, install by rename, second run idle.
set -euo pipefail
unset KILN_BIN KILN_DIR KILN_HOME KILN_MODELS

here=$(cd "$(dirname "$0")/.." && pwd)
build=$here/scripts/build-engine.sh
pinned=addada676a2a1f23b49c69ad416185b72b74084d
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

fail() {
    printf 'test-engine: %s\n' "$*" >&2
    exit 1
}
ok() {
    printf 'ok %s\n' "$*"
}

# A stand-in CUDA toolkit with real shared libraries for readelf.
cuda=$tmp/cuda
mkdir -p "$cuda/bin" "$cuda/include" "$cuda/lib"
printf '#!/bin/sh\necho "Cuda compilation tools, release 13.0, V13.0.88"\n' >"$cuda/bin/nvcc"
chmod +x "$cuda/bin/nvcc"
: >"$cuda/include/cuda_runtime.h"
cat >"$tmp/empty.c" <<'C'
int kiln_fake_cuda(void) { return 0; }
C
for lib in cudart cublas cublasLt; do
    gcc -shared -fPIC -Wl,"-soname,lib$lib.so.13" -o "$cuda/lib/lib$lib.so.13" "$tmp/empty.c"
    ln -s "lib$lib.so.13" "$cuda/lib/lib$lib.so"
done

# A stand-in engine library whose NEEDED entries are the CUDA runtime files.
cat >"$tmp/engine.c" <<'C'
int kiln_fake_engine(void) { return 0; }
C
gcc -shared -fPIC -o "$tmp/libstable-diffusion.so" "$tmp/engine.c" \
    -L"$cuda/lib" -Wl,--no-as-needed -lcudart -lcublas -lcublasLt

# A stand-in cmake that records calls and produces the stand-in library.
cat >"$cuda/bin/cmake" <<'C'
#!/bin/sh
printf '%s\n' "$*" >>"$FAKE_CMAKE_LOG"
case $1 in
    --build)
        [ "${FAKE_BUILD_FAIL:-0}" = 1 ] && exit 1
        mkdir -p "$2/bin"
        cp "$FAKE_LIB" "$2/bin/libstable-diffusion.so"
        exit 0
        ;;
    --install)
        b=$2
        shift 2
        prefix=
        while [ $# -gt 0 ]; do
            case $1 in
                --prefix)
                    prefix=$2
                    shift 2
                    ;;
                *) shift ;;
            esac
        done
        [ -n "$prefix" ] || exit 1
        [ -f "$b/bin/libstable-diffusion.so" ] || exit 1
        mkdir -p "$prefix/lib"
        cp "$FAKE_LIB" "$prefix/lib/libstable-diffusion.so"
        exit 0
        ;;
esac
b=
prev=
for arg in "$@"; do
    [ "$prev" = -B ] && b=$arg
    prev=$arg
done
[ -n "$b" ] || exit 1
mkdir -p "$b"
printf 'CMAKE_HOME_DIRECTORY:INTERNAL=%s\n' "$b" >"$b/CMakeCache.txt"
C
chmod +x "$cuda/bin/cmake"

# A local repository at an arbitrary commit, and a patch that fits it.
repo=$tmp/repo
mkdir -p "$repo"
git -C "$repo" init -q
git -C "$repo" config user.email test@example.com
git -C "$repo" config user.name test
printf 'before\n' >"$repo/hello.txt"
git -C "$repo" add hello.txt
git -C "$repo" commit -qm init
fake_commit=$(git -C "$repo" rev-parse HEAD)
cat >"$tmp/good.patch" <<'P'
diff --git a/hello.txt b/hello.txt
index 5b3f2a1..d00491f 100644
--- a/hello.txt
+++ b/hello.txt
@@ -1 +1 @@
-before
+after
P

export FAKE_LIB=$tmp/libstable-diffusion.so
export FAKE_CMAKE_LOG=$tmp/cmake.log

# 1. Dry run prints the plan and creates nothing. Picks the card in this machine.
mkdir -p "$tmp/bin"
cat >"$tmp/bin/nvidia-smi" <<'S'
#!/bin/sh
echo "12.0"
S
chmod +x "$tmp/bin/nvidia-smi"
out=$(PATH="$tmp/bin:$PATH" KILN_SDCPP_REPO="$repo" KILN_SDCPP_COMMIT="$fake_commit" \
    KILN_SDCPP_PATCH="$tmp/good.patch" "$build" --dir "$tmp/t1/kiln" --src "$tmp/t1/work" \
    --cuda "$cuda" --jobs 4 --dry-run)
printf '%s\n' "$out" | grep -q 'clone' || fail "dry run did not plan the clone"
printf '%s\n' "$out" | grep -q "$fake_commit" || fail "dry run did not name the pinned commit"
printf '%s\n' "$out" | grep -q 'arch: 120a-real' || fail "dry run did not pick the card architecture"
printf '%s\n' "$out" | grep -q 'apply' || fail "dry run did not plan the patch"
if [ -e "$tmp/t1/kiln" ] || [ -e "$tmp/t1/work" ]; then
    fail "dry run changed the filesystem"
fi
out=$(KILN_SDCPP_REPO="$repo" KILN_SDCPP_COMMIT="$fake_commit" KILN_SDCPP_PATCH="$tmp/good.patch" \
    "$build" --dir "$tmp/t1/kiln" --src "$tmp/t1/work" --cuda "$cuda" --arch all --dry-run)
printf '%s\n' "$out" | grep -q 'arch: 75-real;86-real;89-real;120a-real' || fail "--arch all did not cover RTX 20 to 50"
out=$(PATH="$tmp/bin:$PATH" KILN_SDCPP_REPO="$repo" KILN_SDCPP_COMMIT="$fake_commit" \
    KILN_SDCPP_PATCH="$tmp/good.patch" CONDA_PREFIX="$cuda" "$build" --dir "$tmp/t1/kiln" \
    --src "$tmp/t1/work" --arch 8.9,12.0 --dry-run)
printf '%s\n' "$out" | grep -q 'arch: 89-real;120a-real' || fail "--arch 8.9,12.0 did not map to 89-real;120a-real"
printf '%s\n' "$out" | grep -q "cuda: $cuda" || fail "conda environment was not found as a toolkit"
ok "dry run"

# 2. No toolkit: fails with what to install.
if KILN_CUDA_SEARCH='' "$build" --dir "$tmp/t2/kiln" --src "$tmp/t2/work" --arch 12.0 \
    >"$tmp/out" 2>"$tmp/err"; then
    fail "no toolkit should fail"
fi
grep -q 'no CUDA toolkit found' "$tmp/err" || fail "no toolkit message missing"
grep -q 'conda create' "$tmp/err" || fail "no toolkit message does not name the conda packages"
grep -q 'developer.nvidia.com/cuda-downloads' "$tmp/err" || fail "no toolkit message does not name the download page"
if "$build" --dir "$tmp/t2/kiln" --src "$tmp/t2/work" --arch 12.0 --cuda "$tmp/missing" \
    >"$tmp/out" 2>"$tmp/err"; then
    fail "a wrong --cuda should fail"
fi
grep -q "no CUDA toolkit at $tmp/missing" "$tmp/err" || fail "wrong --cuda message missing"
if [ -e "$tmp/t2/kiln" ] || [ -e "$tmp/t2/work" ]; then
    fail "failed toolkit check changed the filesystem"
fi
ok "no toolkit"

# 3. Wrong commit: an existing checkout must match the pin.
git clone -q "$repo" "$tmp/t3-work/src"
if KILN_SDCPP_COMMIT="$pinned" "$build" --dir "$tmp/t3/kiln" --src "$tmp/t3-work" \
    --arch 12.0 --cuda "$cuda" >"$tmp/out" 2>"$tmp/err"; then
    fail "wrong commit should fail"
fi
grep -q 'wrong commit' "$tmp/err" || fail "wrong commit message missing"
[ "$(git -C "$tmp/t3-work/src" rev-parse HEAD)" = "$fake_commit" ] || fail "wrong commit checkout changed"
ok "wrong commit"

# 4. Patch that does not apply: fails before configure or build.
git clone -q "$repo" "$tmp/t4-work/src"
if KILN_SDCPP_COMMIT="$fake_commit" KILN_SDCPP_PATCH="$here/engine/sdcpp.patch" \
    "$build" --dir "$tmp/t4/kiln" --src "$tmp/t4-work" --arch 12.0 --cuda "$cuda" \
    >"$tmp/out" 2>"$tmp/err"; then
    fail "a patch that does not apply should fail"
fi
grep -q 'patch does not apply' "$tmp/err" || fail "patch failure message missing"
[ ! -e "$tmp/t4-work/build" ] || fail "patch failure started a build"
[ ! -e "$tmp/t4/kiln" ] || fail "patch failure touched the install folder"
ok "patch that does not apply"

# 5. Install by rename, with a clone of the pinned commit and the CUDA files beside it.
home=$tmp/t5/kiln
mkdir -p "$home/engine"
printf 'old\n' >"$home/engine/tokenizer.json"
printf 'old\n' >"$home/engine/libcudart.so.12"
printf 'old\n' >"$home/engine/version"
inode_before=$(stat -c %i "$home/engine")
: >"$FAKE_CMAKE_LOG"
out=$(KILN_SDCPP_REPO="$repo" KILN_SDCPP_COMMIT="$fake_commit" KILN_SDCPP_PATCH="$tmp/good.patch" \
    "$build" --dir "$home" --src "$tmp/t5-work" --arch 8.9,12.0 --jobs 4 --cuda "$cuda")
[ "$(git -C "$tmp/t5-work/src" rev-parse HEAD)" = "$fake_commit" ] || fail "clone is not at the pinned commit"
cmp -s "$FAKE_LIB" "$home/engine/libstable-diffusion.so" || fail "engine library not installed"
for lib in cudart cublas cublasLt; do
    cmp -s "$cuda/lib/lib$lib.so.13" "$home/engine/lib$lib.so.13" || fail "lib$lib.so.13 not installed"
done
grep -q '^stable-diffusion.cpp ' "$home/engine/version" || fail "version file has no commit"
grep -q 'kiln patch' "$home/engine/version" || fail "version file has no patch"
[ ! -e "$home/engine/libcudart.so.12" ] || fail "an old library survived the rename"
[ "$(cat "$home/engine/tokenizer.json")" = old ] || fail "a file that the build did not make was lost"
inode_after=$(stat -c %i "$home/engine")
[ "$inode_after" != "$inode_before" ] || fail "engine folder was not replaced by rename"
if find "$home" -maxdepth 1 -name '.engine.*' | grep -q .; then
    fail "temporary engine folders were left behind"
fi
grep -q -- '--build' "$FAKE_CMAKE_LOG" || fail "build was not run"
grep -q -- '--install' "$FAKE_CMAKE_LOG" || fail "install was not run"
printf '%s\n' "$out" | grep -q 'installed ' || fail "install output missing"
ok "install by rename"

# 6. Second run with nothing changed does nothing.
calls=$(wc -l <"$FAKE_CMAKE_LOG")
out=$(KILN_SDCPP_REPO="$repo" KILN_SDCPP_COMMIT="$fake_commit" KILN_SDCPP_PATCH="$tmp/good.patch" \
    "$build" --dir "$home" --src "$tmp/t5-work" --arch 8.9,12.0 --jobs 4 --cuda "$cuda")
[ "$(wc -l <"$FAKE_CMAKE_LOG")" = "$calls" ] || fail "second run called cmake"
[ "$(stat -c %i "$home/engine")" = "$inode_after" ] || fail "second run replaced the engine folder"
printf '%s\n' "$out" | grep -q 'up to date' || fail "second run did not say it was up to date"
ok "second run does nothing"

# 7. A failed build leaves the running engine untouched.
if KILN_SDCPP_REPO="$repo" KILN_SDCPP_COMMIT="$fake_commit" KILN_SDCPP_PATCH="$tmp/good.patch" \
    FAKE_BUILD_FAIL=1 "$build" --dir "$home" --src "$tmp/t5-work" --arch 12.0 --jobs 4 --cuda "$cuda" \
    >"$tmp/out" 2>"$tmp/err"; then
    fail "a failed build should fail"
fi
cmp -s "$FAKE_LIB" "$home/engine/libstable-diffusion.so" || fail "failed build damaged the engine"
if find "$home" -maxdepth 1 -name '.engine.*' | grep -q .; then
    fail "failed build left temporary engine folders"
fi
ok "failed build keeps the old engine"

# 8. A folder named build that somebody else made is not deleted.
mkdir -p "$tmp/t8-work/build"
printf 'mine\n' >"$tmp/t8-work/build/work.txt"
if KILN_SDCPP_REPO="$repo" KILN_SDCPP_COMMIT="$fake_commit" KILN_SDCPP_PATCH="$tmp/good.patch" \
    "$build" --dir "$tmp/t8/kiln" --src "$tmp/t8-work" --arch 12.0 --cuda "$cuda" >"$tmp/out" 2>"$tmp/err"; then
    fail "a foreign build folder should be refused"
fi
grep -q 'not made by this script' "$tmp/err" || fail "foreign build folder message missing"
[ "$(cat "$tmp/t8-work/build/work.txt")" = mine ] || fail "a foreign build folder was deleted"
ok "foreign build folder"

printf 'engine: ok\n'
