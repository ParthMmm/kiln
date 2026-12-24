#!/bin/sh
# The PNG writer against ImageMagick: every pixel comes back, at several sizes, with and without a note.
set -eu
unset KILN_BIN KILN_DIR KILN_HOME KILN_MODELS
here=$(cd "$(dirname "$0")/.." && pwd); d=$(mktemp -d); trap 'rm -rf "$d"' EXIT
cat >"$d/t.c" <<'C'
#include "png.h"
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
int main(int n, char **v) { // t raw width height out [note]
    uint32_t w = (uint32_t)atoi(v[2]), h = (uint32_t)atoi(v[3]); size_t s = (size_t)w * h * 3; uint8_t *p = malloc(s); FILE *f = fopen(v[1], "rb");
    if (!f || fread(p, 1, s, f) != s) return 2;
    struct timespec a, b; clock_gettime(CLOCK_MONOTONIC, &a); bool ok = png_write(v[4], p, w, h, n > 5 ? v[5] : NULL); clock_gettime(CLOCK_MONOTONIC, &b);
    fprintf(stderr, "%ux%u in %.0f ms\n", w, h, (double)(b.tv_sec - a.tv_sec) * 1e3 + (double)(b.tv_nsec - a.tv_nsec) / 1e6); free(p); fclose(f); return ok ? 0 : 1; }
C
gcc -std=c2x -D_GNU_SOURCE -Wall -Wextra -O2 ${SAN:-} -I"$here/kiln" "$d/t.c" "$here/kiln/png.c" -lz -o "$d/t"
one() { magick "$@" -size "${w}x$h" -depth 8 "rgb:$d/raw"; "$d/t" "$d/raw" "$w" "$h" "$d/o.png" "${note:-}"; magick "$d/o.png" -depth 8 "rgb:$d/back"; cmp "$d/raw" "$d/back"; }
for size in 1x1 7x5 83x8 257x121 1664x2432; do w=${size%x*}; h=${size#*x}; note=; one -size "$size" plasma:fractal; note='a "note" ü'; one -size "$size" xc:'#102030'; done
[ "$(stat -c %a "$d/o.png")" = 600 ]; [ "$(magick identify -format '%[kiln]' "$d/o.png")" = 'a "note" ü' ]; [ ! -e "$d/o.png.part" ]
if [ "${1:-}" ]; then w=$(magick identify -format %w "$1"); h=$(magick identify -format %h "$1"); note=; one "$1"; ls -l "$1" "$d/o.png" | awk '{print $5}'; fi
if command -v pngcheck >/dev/null; then pngcheck -q "$d/o.png"; fi; echo "png: ok"
