#!/usr/bin/env bash
# Builds stable-diffusion.cpp with kiln's patch and installs it into DIR/engine.
# Usage: scripts/build-engine.sh [--dir DIR] [--src DIR] [--arch LIST|all]
#                                 [--jobs N] [--cuda DIR] [--dry-run]
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
patch=${KILN_SDCPP_PATCH:-$here/../engine/sdcpp.patch}
repo=${KILN_SDCPP_REPO:-https://github.com/leejet/stable-diffusion.cpp.git}
commit=${KILN_SDCPP_COMMIT:-addada676a2a1f23b49c69ad416185b72b74084d}
dir=${KILN_DIR:-$HOME/.local/share/kiln}
src_root=${XDG_CACHE_HOME:-$HOME/.cache}/kiln-engine
arch_arg=
jobs=
cuda_opt=
dry_run=0

usage() {
    cat <<'EOF'
Build stable-diffusion.cpp with kiln's patch and install it into DIR/engine.

  --dir DIR      kiln folder whose engine/ is replaced (default $KILN_DIR or ~/.local/share/kiln)
  --src DIR      folder for the source checkout and build (default ~/.cache/kiln-engine)
  --arch LIST    compute capabilities or cards, for example 8.9,12.0, rtx50, or all
                 (default: the card in this machine; all = RTX 20, 30, 40 and 50)
  --jobs N       parallel build jobs (default: all processors)
  --cuda DIR     CUDA toolkit to use instead of searching CUDA_HOME, /opt/cuda,
                 /usr/local/cuda and conda environments
  --dry-run      print the plan and change nothing
  -h, --help     show this help
EOF
}

die() {
    printf 'build-engine: %s\n' "$*" >&2
    exit 1
}

no_toolkit() {
    cat >&2 <<EOF
build-engine: $1
Install a CUDA toolkit 12.8 or newer:
  - the NVIDIA CUDA Toolkit from https://developer.nvidia.com/cuda-downloads
    (for example the .run installer into /usr/local/cuda, or your distribution's package),
  - or a conda environment with the compiler and libraries:
    conda create -n cuda -c conda-forge cuda-version=13.0 cuda-nvcc cuda-cudart-dev libcublas-dev cmake ninja gxx
    conda activate cuda
Install git, cmake and ninja (or make) as well if they are missing.
Then set CUDA_HOME=/path/to/cuda, activate the conda environment, or pass --cuda /path/to/cuda.
EOF
    exit 1
}

while [ $# -gt 0 ]; do
    case $1 in
        --dir)
            [ $# -ge 2 ] || die "--dir needs a folder"
            dir=$2
            shift 2
            ;;
        --src)
            [ $# -ge 2 ] || die "--src needs a folder"
            src_root=$2
            shift 2
            ;;
        --arch)
            [ $# -ge 2 ] || die "--arch needs a value"
            arch_arg=$2
            shift 2
            ;;
        --jobs)
            [ $# -ge 2 ] || die "--jobs needs a number"
            jobs=$2
            shift 2
            ;;
        --cuda)
            [ $# -ge 2 ] || die "--cuda needs a folder"
            cuda_opt=$2
            shift 2
            ;;
        --dry-run)
            dry_run=1
            shift
            ;;
        -h | --help)
            usage
            exit 0
            ;;
        *)
            die "unknown option $1 (try --help)"
            ;;
    esac
done

if [ -n "$jobs" ]; then
    case $jobs in
        '' | *[!0-9]*) die "--jobs needs a positive number" ;;
    esac
    [ "$jobs" -gt 0 ] || die "--jobs needs a positive number"
fi

[ -f "$patch" ] || die "patch not found: $patch"
command -v git >/dev/null 2>&1 || die "git is required; install git"
command -v sha256sum >/dev/null 2>&1 || die "sha256sum is required; install coreutils"
command -v readelf >/dev/null 2>&1 || die "readelf is required; install binutils"

# Reverse a compute capability or card name to the CMake architecture string.
normalize_arch() {
    local a=$1 suffix=''
    case $a in
        rtx20 | turing) a=75 ;;
        rtx30 | ampere) a=86 ;;
        rtx40 | ada) a=89 ;;
        rtx50 | blackwell) a=120a ;;
    esac
    case $a in
        *-real)
            suffix=-real
            a=${a%-real}
            ;;
        *-virtual)
            suffix=-virtual
            a=${a%-virtual}
            ;;
    esac
    a=${a//./}
    case $a in
        12[0-9]) a=${a}a ;;
    esac
    case $a in
        [0-9][0-9] | [0-9][0-9][0-9] | [0-9][0-9][0-9]a) ;;
        *) die "unknown --arch value $1 (use a compute capability such as 8.9 or 12.0, or all)" ;;
    esac
    printf '%s%s\n' "$a" "${suffix:--real}"
}

arches=()
add_arch() {
    local s=$1 existing
    if [ ${#arches[@]} -gt 0 ]; then
        for existing in "${arches[@]}"; do
            [ "$existing" = "$s" ] && return 0
        done
    fi
    arches+=("$s")
}

if [ -z "$arch_arg" ]; then
    command -v nvidia-smi >/dev/null 2>&1 || die "no card found to choose --arch; pass --arch 12.0 or --arch all"
    caps=$(nvidia-smi --query-gpu=compute_cap --format=csv,noheader 2>/dev/null || true)
    [ -n "$caps" ] || die "no card found to choose --arch; pass --arch 12.0 or --arch all"
    arch_arg=${caps//,/ }
fi
arch_arg=${arch_arg//,/ }
for token in $arch_arg; do
    case $token in
        all | ALL)
            add_arch 75-real
            add_arch 86-real
            add_arch 89-real
            add_arch 120a-real
            ;;
        *)
            add_arch "$(normalize_arch "$token")"
            ;;
    esac
done
[ ${#arches[@]} -gt 0 ] || die "--arch did not name any card generation"
cmake_archs=$(IFS=';'; printf '%s' "${arches[*]}")

is_cuda() {
    local headers=0 h
    [ -d "$1" ] && [ -x "$1/bin/nvcc" ] || return 1
    for h in "$1/include/cuda_runtime.h" "$1/include/cuda.h" "$1"/targets/*/include/cuda_runtime.h "$1"/targets/*/include/cuda.h; do
        if [ -f "$h" ]; then
            headers=1
            break
        fi
    done
    [ "$headers" = 1 ] && { [ -d "$1/lib" ] || [ -d "$1/lib64" ]; }
}

find_cuda() {
    local candidate root env
    if [ -n "$cuda_opt" ]; then
        if is_cuda "$cuda_opt"; then
            printf '%s\n' "$cuda_opt"
            return 0
        fi
        return 1
    fi
    local candidates=()
    if [ "${KILN_CUDA_SEARCH+x}" = x ]; then
        local IFS=:
        for candidate in $KILN_CUDA_SEARCH; do
            [ -n "$candidate" ] && candidates+=("$candidate")
        done
    else
        [ -n "${CUDA_HOME:-}" ] && candidates+=("$CUDA_HOME")
        [ -n "${CUDA_PATH:-}" ] && candidates+=("$CUDA_PATH")
        [ -n "${CONDA_PREFIX:-}" ] && candidates+=("$CONDA_PREFIX")
        [ -n "${MAMBA_PREFIX:-}" ] && candidates+=("$MAMBA_PREFIX")
        candidates+=(/opt/cuda /usr/local/cuda)
        for root in "$HOME/miniconda3" "$HOME/miniforge3" "$HOME/mambaforge" "$HOME/anaconda3" /opt/conda; do
            [ -d "$root" ] || continue
            candidates+=("$root")
            if [ -d "$root/envs" ]; then
                for env in "$root"/envs/*; do
                    [ -d "$env" ] && candidates+=("$env")
                done
            fi
        done
    fi
    for candidate in "${candidates[@]}"; do
        if is_cuda "$candidate"; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    return 1
}

if ! cuda=$(find_cuda); then
    if [ -n "$cuda_opt" ]; then
        no_toolkit "no CUDA toolkit at $cuda_opt"
    fi
    no_toolkit "no CUDA toolkit found"
fi
cuda=${cuda%/}
cuda_lib=$cuda/lib
[ -d "$cuda_lib" ] || cuda_lib=$cuda/lib64
export PATH="$cuda/bin:$PATH"

cmake_bin=$(command -v cmake || true)
[ -n "$cmake_bin" ] || die "cmake not found; install cmake (or use a conda environment that has cmake and ninja)"
if command -v ninja >/dev/null 2>&1; then
    generator=Ninja
else
    generator="Unix Makefiles"
fi
if [ -x "$cuda/bin/x86_64-conda-linux-gnu-gcc" ] && [ -x "$cuda/bin/x86_64-conda-linux-gnu-g++" ]; then
    export CC="$cuda/bin/x86_64-conda-linux-gnu-gcc"
    export CXX="$cuda/bin/x86_64-conda-linux-gnu-g++"
    export CUDAHOSTCXX="$CXX"
fi
if [ -z "$jobs" ]; then
    jobs=$(getconf _NPROCESSORS_ONLN 2>/dev/null || printf '1')
    case $jobs in '' | *[!0-9]*) jobs=1 ;; esac
    [ "$jobs" -gt 0 ] || jobs=1
fi

nvcc_version=$("$cuda/bin/nvcc" --version 2>/dev/null | tail -n 1 || printf 'unknown')
patch_full=$(sha256sum "$patch" | awk '{print $1}')
patch_short=${patch_full:0:12}
src_dir=$src_root/src
build_dir=$src_root/build
to=$dir/engine

# Check the checkout at src_dir, cloning the pinned commit when it is absent.
ensure_source() {
    local head subs
    if [ -e "$src_dir" ]; then
        [ -e "$src_dir/.git" ] || die "source folder $src_dir exists but is not a git checkout"
        head=$(git -C "$src_dir" rev-parse HEAD 2>/dev/null || true)
        if [ "$head" != "$commit" ]; then
            die "wrong commit in $src_dir: have ${head:-unknown}, want pinned $commit; remove it or choose another --src"
        fi
    else
        [ "$dry_run" = 1 ] && return 0
        mkdir -p "$src_root"
        git init -q "$src_dir"
        git -C "$src_dir" remote add origin "$repo"
        if GIT_TERMINAL_PROMPT=0 git -C "$src_dir" fetch --depth 1 origin "$commit" >/dev/null 2>&1; then
            git -C "$src_dir" checkout -q --detach FETCH_HEAD
        elif GIT_TERMINAL_PROMPT=0 git -C "$src_dir" fetch origin "$commit" >/dev/null 2>&1; then
            git -C "$src_dir" checkout -q --detach FETCH_HEAD
        else
            GIT_TERMINAL_PROMPT=0 git -C "$src_dir" fetch origin
            git -C "$src_dir" checkout -q --detach "$commit"
        fi
        head=$(git -C "$src_dir" rev-parse HEAD 2>/dev/null || true)
        [ "$head" = "$commit" ] || die "cloned commit ${head:-unknown}, want pinned $commit"
    fi
    [ -e "$src_dir/.git" ] || return 0
    subs=$(git -C "$src_dir" submodule status --recursive 2>/dev/null | grep -E '^[-+]' || true)
    if [ -n "$subs" ] && [ "$dry_run" = 0 ]; then
        GIT_TERMINAL_PROMPT=0 git -C "$src_dir" submodule update --init --recursive --jobs "$jobs"
    fi
}

# Apply the patch only when it is not already applied; refuse a patch that does not fit.
check_or_apply_patch() {
    if [ ! -e "$src_dir/.git" ]; then
        patch_state=clone
        return 0
    fi
    if git -C "$src_dir" apply --reverse --check "$patch" >/dev/null 2>&1; then
        patch_state=applied
    elif git -C "$src_dir" apply --check "$patch" >/dev/null 2>&1; then
        patch_state=apply
        if [ "$dry_run" = 0 ]; then
            git -C "$src_dir" apply "$patch"
            patch_state=applied
        fi
    else
        die "engine patch does not apply to $src_dir at commit $commit; refresh engine/sdcpp.patch"
    fi
}

ensure_source
check_or_apply_patch

source_present=1
[ -e "$src_dir/.git" ] || source_present=0
if [ "$source_present" = 1 ]; then
    commit_short=$(git -C "$src_dir" rev-parse --short HEAD 2>/dev/null || printf '%s' "${commit:0:7}")
else
    commit_short=${commit:0:7}
fi
version="stable-diffusion.cpp $commit_short + kiln patch $patch_short"

cmake_args=(
    -S "$src_dir"
    -B "$build_dir"
    -G "$generator"
    -DCMAKE_BUILD_TYPE=Release
    -DSD_CUDA=ON
    -DSD_BUILD_SHARED_LIBS=ON
    -DSD_BUILD_EXAMPLES=OFF
    -DSD_WEBP=OFF
    -DSD_WEBM=OFF
    -DSD_OPENSSL=OFF
    "-DCMAKE_CUDA_ARCHITECTURES=$cmake_archs"
    "-DCMAKE_PREFIX_PATH=$cuda"
    "-DCUDAToolkit_ROOT=$cuda"
    "-DCMAKE_BUILD_RPATH=$cuda_lib"
)
stamp="commit=$commit
patch=$patch_full
arch=$cmake_archs
cuda=$cuda
nvcc=$nvcc_version
generator=$generator
cmake=${cmake_args[*]}"

need_configure=1
need_build=1
if [ -f "$build_dir/.kiln-stamp" ] && [ -f "$build_dir/CMakeCache.txt" ] &&
    [ "$(cat "$build_dir/.kiln-stamp")" = "$stamp" ]; then
    need_configure=0
    if [ -f "$build_dir/bin/libstable-diffusion.so" ]; then
        need_build=0
    fi
fi

if [ "$dry_run" = 1 ]; then
    printf 'build-engine plan:\n'
    if [ "$source_present" = 1 ]; then
        printf '  source: reuse %s at %s\n' "$src_dir" "$commit_short"
    else
        printf '  source: clone %s at %s into %s with submodules\n' "$repo" "$commit" "$src_dir"
    fi
    case $patch_state in
        applied) printf '  patch: already applied, %s\n' "$patch" ;;
        apply) printf '  patch: apply %s\n' "$patch" ;;
        clone) printf '  patch: apply %s after clone\n' "$patch" ;;
    esac
    printf '  cuda: %s (%s)\n' "$cuda" "$nvcc_version"
    printf '  arch: %s\n' "$cmake_archs"
    if [ "$need_configure" = 1 ]; then
        printf '  configure: %s\n' "$cmake_bin ${cmake_args[*]}"
    else
        printf '  configure: reuse %s\n' "$build_dir"
    fi
    if [ "$need_build" = 1 ]; then
        printf '  build: %s\n' "$cmake_bin --build $build_dir --parallel $jobs"
    else
        printf '  build: up to date in %s\n' "$build_dir"
    fi
    printf '  install: %s from a new folder and a rename (%s)\n' "$to" "$version"
    exit 0
fi

if [ "$need_configure" = 1 ]; then
    if [ -e "$build_dir" ] && [ ! -e "$build_dir/.kiln-build" ] && [ ! -e "$build_dir/.kiln-stamp" ]; then
        die "$build_dir was not made by this script and would be deleted; choose another --src"
    fi
    rm -rf "$build_dir"
    mkdir -p "$build_dir"
    : >"$build_dir/.kiln-build"
    "$cmake_bin" "${cmake_args[@]}"
    printf '%s\n' "$stamp" >"$build_dir/.kiln-stamp"
fi
if [ "$need_build" = 1 ]; then
    "$cmake_bin" --build "$build_dir" --parallel "$jobs"
fi

build_lib=$build_dir/bin/libstable-diffusion.so
[ -f "$build_lib" ] || die "the build did not produce $build_lib"

needed_cuda() {
    readelf -d "$1" | sed -n 's/.*(NEEDED).*Shared library: \[\(.*\)\].*/\1/p' |
        grep -E '^lib(cudart|cublas|cublasLt)\.so' || true
}

find_cuda_lib() {
    local name=$1 candidate
    for candidate in "$cuda/lib/$name" "$cuda/lib64/$name" "$cuda"/targets/*/lib/"$name"; do
        if [ -e "$candidate" ]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    return 1
}

cuda_names=$(needed_cuda "$build_lib")
[ -n "$cuda_names" ] || die "the engine library names no CUDA runtime library; check the build"

identity=$(printf 'version=%s\nbuild=%s' "$version" "$(sha256sum "$build_lib" | awk '{print $1}')")
while IFS= read -r name; do
    [ -n "$name" ] || continue
    src_lib=$(find_cuda_lib "$name" || true)
    [ -n "$src_lib" ] || die "the engine library needs $name, but it is not in $cuda/lib"
    identity="$identity"$'\n'"cuda=$name:$(sha256sum "$src_lib" | awk '{print $1}')"
done <<<"$cuda_names"

engine_current() {
    local name
    [ -f "$to/libstable-diffusion.so" ] && [ -f "$to/version" ] && [ -f "$dir/engine.stamp" ] || return 1
    [ "$(cat "$dir/engine.stamp")" = "$identity" ] || return 1
    [ "$(cat "$to/version")" = "$version" ] || return 1
    while IFS= read -r name; do
        [ -n "$name" ] || continue
        [ -f "$to/$name" ] || return 1
    done <<<"$cuda_names"
    return 0
}

if engine_current; then
    printf 'engine is up to date: %s (%s)\n' "$to" "$version"
    exit 0
fi

new_dir=
old_dir=
cleanup() {
    [ -n "$new_dir" ] && rm -rf "$new_dir"
    [ -n "$old_dir" ] && rm -rf "$old_dir"
}
trap cleanup EXIT

mkdir -p "$dir"
new_dir=$dir/.engine.new.$$
old_dir=$dir/.engine.old.$$
rm -rf "$new_dir" "$old_dir"
mkdir -p "$new_dir"

prefix=$new_dir/prefix
"$cmake_bin" --install "$build_dir" --prefix "$prefix" >/dev/null
installed_lib=
for installed_lib in "$prefix/lib/libstable-diffusion.so" "$prefix/lib64/libstable-diffusion.so"; do
    [ -f "$installed_lib" ] && break
    installed_lib=
done
if [ -n "$installed_lib" ]; then
    cp "$installed_lib" "$new_dir/libstable-diffusion.so"
else
    cp "$build_lib" "$new_dir/libstable-diffusion.so"
fi
chmod 0755 "$new_dir/libstable-diffusion.so"
rm -rf "$prefix"

while IFS= read -r name; do
    [ -n "$name" ] || continue
    src_lib=$(find_cuda_lib "$name" || true)
    [ -n "$src_lib" ] || die "the engine library needs $name, but it is not in $cuda/lib"
    cp -L "$src_lib" "$new_dir/$name"
    chmod 0755 "$new_dir/$name"
done <<<"$cuda_names"
printf '%s\n' "$version" >"$new_dir/version"
chmod 0644 "$new_dir/version"

# What is not a library or the version, such as a tokenizer, was not made here and stays.
for kept in "$to"/*; do
    case ${kept##*/} in *.so | *.so.* | version | '*') continue ;; esac
    cp -a "$kept" "$new_dir/"
done

if [ -e "$to" ] || [ -L "$to" ]; then
    mv -T "$to" "$old_dir"
fi
if ! mv -T "$new_dir" "$to"; then
    if [ -e "$old_dir" ]; then
        mv -T "$old_dir" "$to" || true
    fi
    die "cannot install engine into $to"
fi
new_dir=
rm -rf "$old_dir"
old_dir=
trap - EXIT
printf '%s\n' "$identity" >"$dir/engine.stamp"
chmod 0644 "$dir/engine.stamp"
printf 'installed %s into %s\n' "$version" "$to"
