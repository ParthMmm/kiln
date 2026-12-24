// Writes an RGB picture as PNG with one thread for each strip. Each strip is a deflate stream of its own that
// ends on a byte, so the strips join into one valid zlib stream.
#include "png.h"
#include <fcntl.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include <zlib.h>
#if defined(__x86_64__)
#include <immintrin.h>
#endif

enum { STRIPS = 12, HEAD = 8 };

struct strip {
    const uint8_t *pixels;
    size_t stride;
    uint32_t first, rows;
    bool last;
    uint8_t *chunk;  // length, "IDAT", data, crc
    size_t size;     // of the data
    uLong adler;
    bool ok;
};

#if defined(__x86_64__)
__attribute__((target("avx2"))) static void up_row_avx2(uint8_t *out, const uint8_t *in, const uint8_t *above, size_t n) {
    size_t x = 0;
    for (; x + 32 <= n; x += 32) {
        __m256i a = _mm256_loadu_si256((const __m256i *)(in + x));
        __m256i b = _mm256_loadu_si256((const __m256i *)(above + x));
        _mm256_storeu_si256((__m256i *)(out + x), _mm256_sub_epi8(a, b));
    }
    for (; x < n; x++) out[x] = (uint8_t)(in[x] - above[x]);
}
#endif

static void up_row(uint8_t *out, const uint8_t *in, const uint8_t *above, size_t n) {
#if defined(__x86_64__)
    static int cached = -1;
    if (cached < 0) cached = __builtin_cpu_supports("avx2") ? 1 : 0;
    if (cached) { up_row_avx2(out, in, above, n); return; }
#endif
    for (size_t x = 0; x < n; x++) out[x] = (uint8_t)(in[x] - above[x]);
}

static void put32(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)(v >> 24);
    p[1] = (uint8_t)(v >> 16);
    p[2] = (uint8_t)(v >> 8);
    p[3] = (uint8_t)v;
}

static void *pack(void *arg) {
    struct strip *s = arg;
    size_t line = s->stride + 1, raw_size = line * s->rows;
    uint8_t *raw = malloc(raw_size);
    z_stream z = {0};
    if (!raw || deflateInit2(&z, 1, Z_DEFLATED, -15, 9, Z_FILTERED) != Z_OK) {
        free(raw);
        return NULL;
    }
    for (uint32_t y = 0; y < s->rows; y++) {
        const uint8_t *in = s->pixels + (size_t)(s->first + y) * s->stride;
        uint8_t *out = raw + y * line;
        if (s->first + y == 0) {
            out[0] = 0;
            memcpy(out + 1, in, s->stride);
        } else {
            // "Up": the difference to the pixel above. Strips may look at the row before their first.
            out[0] = 2;
            up_row(out + 1, in, in - s->stride, s->stride);
        }
    }
    s->adler = adler32(adler32(0, NULL, 0), raw, (uInt)raw_size);
    size_t room = deflateBound(&z, raw_size) + 64;
    s->chunk = malloc(room + 12);
    if (s->chunk) {
        z.next_in = raw;
        z.avail_in = (uInt)raw_size;
        z.next_out = s->chunk + HEAD;
        z.avail_out = (uInt)room;
        int got = deflate(&z, s->last ? Z_FINISH : Z_SYNC_FLUSH);
        s->ok = s->last ? got == Z_STREAM_END : got == Z_OK && z.avail_in == 0 && z.avail_out > 0;
        s->size = room - z.avail_out;
        put32(s->chunk, (uint32_t)s->size);
        memcpy(s->chunk + 4, "IDAT", 4);
        put32(s->chunk + HEAD + s->size, (uint32_t)crc32(0, s->chunk + 4, (uInt)(s->size + 4)));
    }
    deflateEnd(&z);
    free(raw);
    return NULL;
}

static bool put_all(int fd, const void *data, size_t n) {
    for (const uint8_t *p = data; n;) {
        ssize_t did = write(fd, p, n);
        if (did <= 0) return false;
        p += did;
        n -= (size_t)did;
    }
    return true;
}

static bool put_chunk(int fd, const char *type, const uint8_t *data, size_t n) {
    uint8_t *c = malloc(n + 12);
    if (!c) return false;
    put32(c, (uint32_t)n);
    memcpy(c + 4, type, 4);
    if (n) memcpy(c + 8, data, n);
    put32(c + 8 + n, (uint32_t)crc32(0, c + 4, (uInt)(n + 4)));
    bool ok = put_all(fd, c, n + 12);
    free(c);
    return ok;
}

bool png_write(const char *path, const uint8_t *rgb, uint32_t width, uint32_t height, const char *note) {
    struct strip strips[STRIPS] = {0};
    pthread_t threads[STRIPS];
    uint32_t count = height < 256 ? 1 : STRIPS;
    bool ok = width && height;
    for (uint32_t i = 0; i < count; i++) {
        uint32_t from = (uint32_t)((uint64_t)height * i / count), to = (uint32_t)((uint64_t)height * (i + 1) / count);
        strips[i] = (struct strip){.pixels = rgb, .stride = (size_t)width * 3, .first = from, .rows = to - from, .last = i + 1 == count};
        // Without a thread the strip is packed here.
        if (pthread_create(&threads[i], NULL, pack, &strips[i])) {
            threads[i] = 0;
            pack(&strips[i]);
        }
    }
    uLong adler = adler32(0, NULL, 0);
    for (uint32_t i = 0; i < count; i++) {
        if (threads[i]) pthread_join(threads[i], NULL);
        ok = ok && strips[i].ok;
        adler = adler32_combine(adler, strips[i].adler, (z_off_t)((size_t)width * 3 + 1) * strips[i].rows);
    }
    char part[4096];
    snprintf(part, sizeof part, "%s.part", path);
    int fd = ok ? open(part, O_WRONLY | O_CREAT | O_TRUNC, 0600) : -1;
    ok = fd >= 0;
    if (ok) {
        uint8_t head[13] = {0}, zlib_head[2] = {0x78, 0x01}, tail[4];
        put32(head, width);
        put32(head + 4, height);
        head[8] = 8;  // bits
        head[9] = 2;  // RGB
        put32(tail, (uint32_t)adler);
        ok = put_all(fd, "\x89PNG\r\n\x1a\n", 8) && put_chunk(fd, "IHDR", head, 13);
        if (ok && note && *note) {
            // iTXt: keyword, no compression, no language, no translated keyword, UTF-8 text.
            size_t n = strlen(note);
            uint8_t *t = malloc(n + 9);
            ok = t != NULL;
            if (ok) {
                memcpy(t, "kiln\0\0\0\0\0", 9);
                memcpy(t + 9, note, n);
                ok = put_chunk(fd, "iTXt", t, n + 9);
            }
            free(t);
        }
        ok = ok && put_chunk(fd, "IDAT", zlib_head, 2);
        for (uint32_t i = 0; ok && i < count; i++) ok = put_all(fd, strips[i].chunk, strips[i].size + 12);
        ok = ok && put_chunk(fd, "IDAT", tail, 4) && put_chunk(fd, "IEND", NULL, 0);
        ok = close(fd) == 0 && ok;
        // A reader never sees half a picture.
        ok = ok && rename(part, path) == 0;
        if (!ok) unlink(part);
    }
    for (uint32_t i = 0; i < count; i++) free(strips[i].chunk);
    return ok;
}

static uint16_t image_be16(const unsigned char *p) {
    return (uint16_t)((p[0] << 8) | p[1]);
}

static uint32_t image_be32(const unsigned char *p) {
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | p[3];
}

static uint64_t image_packed(uint32_t w, uint32_t h) {
    if (!w || !h) return 0;
    return ((uint64_t)w << 32) | h;
}

// Width and height of a PNG or JPEG file, packed as (width << 32) | height; 0 when it is neither or cannot be read.
uint64_t kiln_image_size(const char *path, size_t n) {
    if (!path || n == 0 || n >= 4096) return 0;
    char p[4096];
    memcpy(p, path, n);
    p[n] = 0;
    FILE *f = fopen(p, "rb");
    if (!f) return 0;
    unsigned char head[24];
    size_t got = fread(head, 1, sizeof head, f);
    if (got >= 24 && !memcmp(head, "\x89PNG\r\n\x1a\n", 8)) {
        if (memcmp(head + 12, "IHDR", 4)) { fclose(f); return 0; }
        uint32_t w = image_be32(head + 16), h = image_be32(head + 20);
        fclose(f);
        return image_packed(w, h);
    }
    if (got >= 2 && head[0] == 0xff && head[1] == 0xd8) {
        fseek(f, 2, SEEK_SET);
        int c;
        while ((c = fgetc(f)) != EOF) {
            if (c != 0xff) continue;
            do { c = fgetc(f); } while (c == 0xff);
            if (c == EOF) break;
            if (c == 0xd9 || c == 0xda) break;
            if (c == 0x01 || (c >= 0xd0 && c <= 0xd7)) continue;
            int hi = fgetc(f), lo = fgetc(f);
            if (hi == EOF || lo == EOF) break;
            size_t len = (size_t)((hi << 8) | lo);
            if (len < 2) break;
            bool sof = (c >= 0xc0 && c <= 0xc3) || (c >= 0xc5 && c <= 0xc7) ||
                       (c >= 0xc9 && c <= 0xcb) || (c >= 0xcd && c <= 0xcf);
            if (sof) {
                if (len < 7) break;
                unsigned char body[5];
                if (fread(body, 1, sizeof body, f) != sizeof body) break;
                uint32_t h = image_be16(body + 1), w = image_be16(body + 3);
                fclose(f);
                return image_packed(w, h);
            }
            if (fseek(f, (long)(len - 2), SEEK_CUR) != 0) break;
        }
    }
    fclose(f);
    return 0;
}
