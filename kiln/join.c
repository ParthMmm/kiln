// Joins the LoRAs of one picture into one safetensors file. The header and the plan come from join.blood
// (which checked every tensor); this file reads the source weights once through mmap and fills the joined
// file in parallel: BF16 copies as it is, F32 and F16 are rounded to BF16, B rows are scaled.
#include <fcntl.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

enum { KIND_BF16, KIND_F16, KIND_F32 };

struct file {
    char *path;
    const uint8_t *data;
    size_t size;
};

struct source {
    struct file *file;
    size_t at, size;
    uint64_t rows, columns;
    int kind;
};

struct piece {
    struct source a, b;
    float scale;
    uint64_t first;
};

struct joined {
    uint64_t rows, columns, rank;
    size_t off_a, off_b;
    struct piece *pieces;
    size_t n;
};

struct plan {
    struct file **files;
    size_t nfiles;
    struct joined *joined;
    size_t njoined;
    int fd;
    size_t out_size;
};

static uint16_t bf16_of(float x) {
    uint32_t bits;
    memcpy(&bits, &x, 4);
    return (uint16_t)((bits + 0x7fffu + ((bits >> 16) & 1u)) >> 16);
}

/// The rounding above, by bits, for the test in join.blood.
uint32_t kiln_join_bf16(uint32_t bits) {
    float x;
    memcpy(&x, &bits, 4);
    return bf16_of(x);
}

static float float_of_half(uint16_t h) {
    uint32_t sign = (uint32_t)(h >> 15) << 31;
    uint32_t exp = (h >> 10) & 0x1f, man = h & 0x3ff;
    uint32_t bits;
    if (exp == 0) {
        if (man == 0) {
            bits = sign;
        } else {
            int e = 127 - 14;
            while (!(man & 0x400)) { man <<= 1; e--; }
            bits = sign | ((uint32_t)e << 23) | ((man & 0x3ffu) << 13);
        }
    } else if (exp == 31) {
        bits = sign | 0x7f800000u | (man << 13);
    } else {
        bits = sign | ((exp - 15 + 127) << 23) | (man << 13);
    }
    float f;
    memcpy(&f, &bits, 4);
    return f;
}

static inline float load_one(const struct source *s, size_t i) {
    const uint8_t *p = s->file->data + s->at;
    if (s->kind == KIND_BF16) {
        uint16_t raw;
        memcpy(&raw, p + i * 2, 2);
        uint32_t bits = (uint32_t)raw << 16;
        float f;
        memcpy(&f, &bits, 4);
        return f;
    }
    if (s->kind == KIND_F32) {
        float f;
        memcpy(&f, p + i * 4, 4);
        return f;
    }
    uint16_t raw;
    memcpy(&raw, p + i * 2, 2);
    return float_of_half(raw);
}

#if defined(__x86_64__)
#define HAVE_AVX2_CODE 1
#include <immintrin.h>
__attribute__((target("avx2"))) static void row_bf16_avx2(uint8_t *dst, const uint8_t *in, uint64_t width, float scale) {
    __m256 vs = _mm256_set1_ps(scale);
    uint64_t c = 0;
    for (; c + 8 <= width; c += 8) {
        __m128i raw = _mm_loadu_si128((const __m128i *)(in + c * 2));
        __m256i wide = _mm256_cvtepu16_epi32(raw);
        __m256i bits = _mm256_slli_epi32(wide, 16);
        __m256 f = _mm256_castsi256_ps(bits);
        f = _mm256_mul_ps(f, vs);
        __m256i ib = _mm256_castps_si256(f);
        __m256i lsb = _mm256_and_si256(_mm256_srli_epi32(ib, 16), _mm256_set1_epi32(1));
        __m256i rounded = _mm256_srli_epi32(_mm256_add_epi32(_mm256_add_epi32(ib, _mm256_set1_epi32(0x7fff)), lsb), 16);
        __m128i lo = _mm256_castsi256_si128(rounded);
        __m128i hi = _mm256_extracti128_si256(rounded, 1);
        __m128i packed = _mm_packus_epi32(lo, hi);
        _mm_storeu_si128((__m128i *)(dst + c * 2), packed);
    }
    for (; c < width; c++) {
        uint16_t raw;
        memcpy(&raw, in + c * 2, 2);
        uint32_t bits = (uint32_t)raw << 16;
        float f;
        memcpy(&f, &bits, 4);
        uint16_t v = bf16_of(f * scale);
        memcpy(dst + c * 2, &v, 2);
    }
}
#else
static void row_bf16_avx2(uint8_t *dst, const uint8_t *in, uint64_t width, float scale) {
    for (uint64_t c = 0; c < width; c++) {
        uint16_t raw;
        memcpy(&raw, in + c * 2, 2);
        uint32_t bits = (uint32_t)raw << 16;
        float f;
        memcpy(&f, &bits, 4);
        uint16_t v = bf16_of(f * scale);
        memcpy(dst + c * 2, &v, 2);
    }
}
#endif

static int have_avx2(void) {
#if defined(HAVE_AVX2_CODE)
    static int cached = -1;
    if (cached < 0) cached = __builtin_cpu_supports("avx2") ? 1 : 0;
    return cached;
#else
    return 0;
#endif
}

static void fill_b_row(uint8_t *dst_row, const struct joined *j, uint64_t row) {
    int fast = have_avx2();
    size_t out_index = 0;
    for (size_t n = 0; n < j->n; n++) {
        const struct piece *p = &j->pieces[n];
        uint64_t width = p->b.columns;
        uint8_t *tmp = dst_row + out_index * 2;
        int inside = row >= p->first && row < p->first + p->b.rows;
        if (p->b.kind == KIND_BF16 && fast) {
            if (inside) row_bf16_avx2(tmp, p->b.file->data + p->b.at + (size_t)(row - p->first) * width * 2, width, p->scale);
            else memset(tmp, 0, width * 2);
        } else if (inside) {
            for (uint64_t c = 0; c < width; c++) {
                uint16_t v = bf16_of(load_one(&p->b, (row - p->first) * width + c) * p->scale);
                memcpy(tmp + c * 2, &v, 2);
            }
        } else {
            memset(tmp, 0, width * 2);
        }
        out_index += width;
    }
    if (out_index < j->rank) memset(dst_row + out_index * 2, 0, (j->rank - out_index) * 2);
}

static void fill_joined(const struct joined *j, uint8_t *dst) {
    uint8_t *dst_a = dst;
    size_t a_row = 0;
    for (size_t n = 0; n < j->n; n++) {
        const struct piece *p = &j->pieces[n];
        const struct source *a = &p->a;
        uint64_t rows = a->rows, cols = a->columns;
        const uint8_t *src = a->file->data + a->at;
        if (a->kind == KIND_BF16) {
            memcpy(dst_a + a_row * j->columns * 2, src, rows * cols * 2);
        } else {
            for (uint64_t i = 0; i < rows * cols; i++) {
                uint16_t v = bf16_of(load_one(a, i));
                memcpy(dst_a + (a_row * j->columns + i) * 2, &v, 2);
            }
        }
        a_row += rows;
    }
    if (a_row < j->rank) memset(dst_a + a_row * j->columns * 2, 0, (j->rank - a_row) * j->columns * 2);
    uint8_t *dst_b = dst + (j->off_b - j->off_a);
    for (uint64_t row = 0; row < j->rows; row++) fill_b_row(dst_b + row * j->rank * 2, j, row);
}

struct job {
    const struct plan *plan;
    atomic_size_t next;
    atomic_bool failed;
};

static void *worker(void *arg) {
    struct job *jb = arg;
    size_t cap = 0;
    uint8_t *buf = NULL;
    for (;;) {
        size_t i = atomic_fetch_add(&jb->next, 1);
        if (i >= jb->plan->njoined) break;
        const struct joined *j = &jb->plan->joined[i];
        size_t need = (j->off_b - j->off_a) + (size_t)j->rows * j->rank * 2;
        if (need > cap) {
            uint8_t *grown = realloc(buf, need);
            if (!grown) { atomic_store(&jb->failed, true); break; }
            buf = grown;
            cap = need;
        }
        fill_joined(j, buf);
        size_t done = 0;
        while (done < need) {
            ssize_t did = pwrite(jb->plan->fd, buf + done, need - done, (off_t)(j->off_a + done));
            if (did <= 0) { atomic_store(&jb->failed, true); break; }
            done += (size_t)did;
        }
    }
    free(buf);
    return NULL;
}

static int parse_kind(const char *s) {
    if (!strcmp(s, "BF16")) return KIND_BF16;
    if (!strcmp(s, "F16")) return KIND_F16;
    if (!strcmp(s, "F32")) return KIND_F32;
    return -1;
}

// Splits on tabs in place; returns the number of fields.
static int split_fields(char *s, char **out, int max) {
    int n = 0;
    while (n < max) {
        out[n++] = s;
        char *tab = strchr(s, '\t');
        if (!tab) break;
        *tab = 0;
        s = tab + 1;
    }
    return n;
}

static struct file *get_file(struct plan *pl, const char *path) {
    for (size_t i = 0; i < pl->nfiles; i++)
        if (!strcmp(pl->files[i]->path, path)) return pl->files[i];
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return NULL;
    struct stat st;
    if (fstat(fd, &st) || st.st_size < 0) { close(fd); return NULL; }
    void *m = mmap(NULL, (size_t)st.st_size, PROT_READ, MAP_PRIVATE, fd, 0);
    close(fd);
    if (m == MAP_FAILED) return NULL;
    struct file *f = malloc(sizeof *f);
    struct file **grown = realloc(pl->files, (pl->nfiles + 1) * sizeof *pl->files);
    if (!f || !grown) {
        free(f);
        if (grown) pl->files = grown;
        munmap(m, (size_t)st.st_size);
        return NULL;
    }
    pl->files = grown;
    f->path = strdup(path);
    f->data = m;
    f->size = (size_t)st.st_size;
    pl->files[pl->nfiles++] = f;
    return f;
}

static int read_source(struct plan *pl, char **f, struct source *out) {
    // path kind at size rows columns
    int k = parse_kind(f[1]);
    if (k < 0) return 1;
    struct file *file = get_file(pl, f[0]);
    if (!file) return 1;
    out->file = file;
    out->kind = k;
    out->at = (size_t)strtoull(f[2], NULL, 10);
    out->size = (size_t)strtoull(f[3], NULL, 10);
    out->rows = strtoull(f[4], NULL, 10);
    out->columns = strtoull(f[5], NULL, 10);
    if (out->at + out->size > file->size) return 1;
    return 0;
}

static void plan_free(struct plan *pl) {
    for (size_t i = 0; i < pl->njoined; i++) free(pl->joined[i].pieces);
    free(pl->joined);
    for (size_t i = 0; i < pl->nfiles; i++) {
        munmap((void *)pl->files[i]->data, pl->files[i]->size);
        free(pl->files[i]->path);
        free(pl->files[i]);
    }
    free(pl->files);
}

// path: joined file, head: safetensors header padded to 8, plan_text: lines from join.blood.
// Returns 0 when the joined file is whole and renamed in place.
int kiln_join_plan(const char *path, size_t path_n, const char *head, size_t head_n, const char *plan_text, size_t plan_n) {
    struct plan pl = {0};
    int ok = 1;
    char *head_copy = NULL, *text = NULL;
    char real_path[4096], part[4096];
    int fd = -1;
    int part_created = 0;
    head_copy = malloc(head_n + 1);
    text = malloc(plan_n + 1);
    if (!head_copy || !text) { ok = 0; goto done; }
    memcpy(head_copy, head, head_n);
    head_copy[head_n] = 0;
    memcpy(text, plan_text, plan_n);
    text[plan_n] = 0;

    size_t at = head_n;
    char *cursor = text;
    struct joined *cur = NULL;
    size_t piece_i = 0;
    while (ok && cursor && *cursor) {
        char *line = cursor;
        char *nl = strchr(line, '\n');
        if (nl) { *nl = 0; cursor = nl + 1; } else cursor = NULL;
        char *f[20];
        int nf = split_fields(line, f, 20);
        if (nf >= 1 && !strcmp(f[0], "J")) {
            if (nf != 5) { ok = 0; break; }
            struct joined *grown = realloc(pl.joined, (pl.njoined + 1) * sizeof *pl.joined);
            if (!grown) { ok = 0; break; }
            pl.joined = grown;
            cur = &pl.joined[pl.njoined++];
            memset(cur, 0, sizeof *cur);
            cur->rows = strtoull(f[1], NULL, 10);
            cur->columns = strtoull(f[2], NULL, 10);
            cur->rank = strtoull(f[3], NULL, 10);
            cur->n = (size_t)strtoull(f[4], NULL, 10);
            cur->off_a = at;
            at += cur->rank * cur->columns * 2;
            cur->off_b = at;
            at += cur->rows * cur->rank * 2;
            cur->pieces = calloc(cur->n ? cur->n : 1, sizeof *cur->pieces);
            if (!cur->pieces) { ok = 0; break; }
            piece_i = 0;
        } else if (nf >= 1 && !strcmp(f[0], "P")) {
            if (!cur || piece_i >= cur->n || nf != 15) { ok = 0; break; }
            struct piece *p = &cur->pieces[piece_i++];
            if (read_source(&pl, f + 1, &p->a) || read_source(&pl, f + 7, &p->b)) { ok = 0; break; }
            uint32_t sb = (uint32_t)strtoul(f[13], NULL, 10);
            memcpy(&p->scale, &sb, 4);
            p->first = strtoull(f[14], NULL, 10);
        } else {
            ok = 0;
            break;
        }
    }
    if (ok) {
        for (size_t i = 0; i < pl.njoined; i++)
            if (pl.joined[i].n == 0) { ok = 0; break; }
    }
    if (!ok) goto done;
    pl.out_size = at;
    if (path_n + 6 > sizeof part) { ok = 0; goto done; }
    memcpy(real_path, path, path_n);
    real_path[path_n] = 0;
    memcpy(part, path, path_n);
    memcpy(part + path_n, ".part", 6);
    fd = open(part, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0600);
    part_created = fd >= 0;
    if (fd < 0) { ok = 0; goto done; }
    size_t hw = 0;
    while (hw < head_n) {
        ssize_t did = write(fd, head_copy + hw, head_n - hw);
        if (did <= 0) { ok = 0; goto done; }
        hw += (size_t)did;
    }
    pl.fd = fd;
    struct job jb = {.plan = &pl, .next = 0, .failed = false};
    long cpus = sysconf(_SC_NPROCESSORS_ONLN);
    unsigned nthreads = cpus > 1 ? (unsigned)(cpus < 8 ? cpus : 8) : 1;
    if (pl.njoined < nthreads) nthreads = (unsigned)(pl.njoined ? pl.njoined : 1);
    pthread_t ts[8];
    unsigned made = 0;
    for (unsigned t = 1; t < nthreads; t++)
        if (!pthread_create(&ts[made], NULL, worker, &jb)) made++;
    worker(&jb);
    for (unsigned t = 0; t < made; t++) pthread_join(ts[t], NULL);
    if (atomic_load(&jb.failed)) ok = 0;
    if (close(fd)) ok = 0;
    fd = -1;
    if (ok && rename(part, real_path)) ok = 0;
    if (ok) part_created = 0;
done:
    if (part_created) unlink(part);
    if (fd >= 0) close(fd);
    plan_free(&pl);
    free(head_copy);
    free(text);
    return ok ? 0 : 1;
}
