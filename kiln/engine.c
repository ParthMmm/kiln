// The bridge to stable-diffusion.cpp. The library loads with dlopen, so only the worker pays for it.
#include <arpa/inet.h>
#include <dirent.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <pthread.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/inotify.h>
#include <poll.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#include "png.h"
#include "stable-diffusion.h"

static sd_dgl_ctx_t *context;
static char *folder;
static typeof(&sd_dgl_run) run;
static typeof(&sd_dgl_result_free) result_free;
static typeof(&sd_get_last_error) last_error;
static typeof(&sd_dgl_ctx_set) set;
static typeof(&sd_dgl_result_tensor) result_tensor;
static typeof(&sd_dgl_ctx_set_file_access_callback) set_access;
static typeof(&sd_tensor_data) tensor_data;
static typeof(&sd_tensor_dim) tensor_dim;
static typeof(&sd_tensor_type) tensor_type;
static typeof(&sd_tensor_rank) tensor_rank;
static typeof(&sd_dgl_ctx_cancel) cancel;
static typeof(&sd_dgl_ctx_unload_models) unload_models;
static typeof(&sd_device_memory) device_memory;
static typeof(&sd_dgl_ctx_set_progress_callback) set_progress;
static char *cancel_file, *owner_lock;
static size_t card_peak;
static bool preview_wanted = true;
static double last_poll_time;
static char last_progress_line[96];

// Inotify watches for a folder: the folder itself and any listed subfolders. Only names that matter wake.
static int watch_fd = -1, watch_parent = -1;
static char watch_names[16][128];
static int watch_count;

void kiln_watch_start(const char *dir, size_t dir_n, const char *names, size_t names_n) {
    if (watch_fd >= 0) close(watch_fd);
    watch_fd = inotify_init1(IN_NONBLOCK | IN_CLOEXEC);
    watch_parent = -1;
    watch_count = 0;
    if (watch_fd < 0) return;
    char base[4096];
    if (dir_n >= sizeof base) { close(watch_fd); watch_fd = -1; return; }
    memcpy(base, dir, dir_n);
    base[dir_n] = 0;
    uint32_t mask = IN_CREATE | IN_MOVED_TO | IN_MOVED_FROM | IN_DELETE | IN_MODIFY | IN_CLOSE_WRITE | IN_ATTRIB;
    watch_parent = inotify_add_watch(watch_fd, base, mask);
    size_t i = 0;
    while (i < names_n && watch_count < 16) {
        size_t j = i;
        while (j < names_n && names[j] != ',') j++;
        size_t len = j - i;
        if (len > 0 && len < sizeof watch_names[0]) {
            char name[128];
            memcpy(name, names + i, len);
            name[len] = 0;
            memcpy(watch_names[watch_count], name, len + 1);
            watch_count++;
            char sub[4096 + 128];
            snprintf(sub, sizeof sub, "%s/%s", base, name);
            struct stat st;
            if (!stat(sub, &st) && S_ISDIR(st.st_mode)) inotify_add_watch(watch_fd, sub, mask);
        }
        i = j + 1;
    }
}

uint32_t kiln_watch_wait(uint32_t ms) {
    if (watch_fd < 0) {
        struct timespec ts = {.tv_sec = ms / 1000, .tv_nsec = (long)(ms % 1000) * 1000000};
        nanosleep(&ts, NULL);
        return 0;
    }
    struct timespec start;
    clock_gettime(CLOCK_MONOTONIC, &start);
    for (;;) {
        struct timespec now;
        clock_gettime(CLOCK_MONOTONIC, &now);
        long elapsed = (now.tv_sec - start.tv_sec) * 1000 + (now.tv_nsec - start.tv_nsec) / 1000000;
        long left = (long)ms - elapsed;
        if (left <= 0) return 0;
        struct pollfd p = {.fd = watch_fd, .events = POLLIN};
        int got = poll(&p, 1, (int)left);
        if (got <= 0) return 0;
        char buf[8192];
        bool wake = false;
        for (;;) {
            ssize_t n = read(watch_fd, buf, sizeof buf);
            if (n <= 0) break;
            for (char *q = buf; q < buf + n;) {
                struct inotify_event *ev = (struct inotify_event *)q;
                if (ev->mask & IN_Q_OVERFLOW) wake = true;
                else if (ev->wd != watch_parent) wake = true;
                else if (ev->len) {
                    for (int k = 0; k < watch_count; k++)
                        if (!strcmp(ev->name, watch_names[k])) { wake = true; break; }
                }
                q += sizeof *ev + ev->len;
            }
        }
        if (wake) return 1;
    }
}

static void on_progress(const sd_generation_progress_t *p, void *data);

void kiln_preview_want(uint32_t on) {
    bool want = on != 0;
    if (want == preview_wanted) return;
    preview_wanted = want;
    if (context && set_progress) {
        const sd_progress_options_t options = {.preview = {.mode = want ? "proj" : "none", .interval = 2, .denoised = true}};
        set_progress(context, on_progress, NULL, &options);
    }
}

static volatile sig_atomic_t asked_to_end;
static void on_term(int sig) {
    (void)sig;
    asked_to_end = 1;
}

// `kiln draw` ends its own picture on SIGTERM, SIGINT and SIGHUP.
void kiln_catch_end(void) {
    struct sigaction a = {.sa_handler = on_term, .sa_flags = SA_RESTART};
    sigaction(SIGTERM, &a, NULL);
    sigaction(SIGINT, &a, NULL);
    sigaction(SIGHUP, &a, NULL);
    signal(SIGPIPE, SIG_IGN);
}

uint32_t kiln_asked_to_end(void) {
    return asked_to_end != 0;
}

// Takes `path` as a sign of life that ends with this process, however it dies.
uint32_t kiln_live(const char *path, size_t n) {
    char p[4096];
    snprintf(p, sizeof p, "%.*s", (int)n, path);
    int fd = open(p, O_RDWR | O_CREAT | O_CLOEXEC, 0600);
    return fd >= 0 && !flock(fd, LOCK_EX | LOCK_NB) ? 0 : 1;
}

static bool lives(const char *path) {
    int fd = open(path, O_RDWR | O_CLOEXEC);
    if (fd < 0) return false;
    bool held = flock(fd, LOCK_EX | LOCK_NB) != 0;
    close(fd);
    return held;
}

// Whether the process that took `path` with kiln_live still runs.
uint32_t kiln_lives(const char *path, size_t n) {
    char p[4096];
    snprintf(p, sizeof p, "%.*s", (int)n, path);
    return lives(p);
}

// What the engine's log said about the picture that runs now. `load` is reading weights; it happens inside
// the other stages and is taken out of them.
// `sampled` is when the first pass ended, `refined` when the last one of the whole picture did, and `faces` when the search for faces began.
static struct { double load, before, encode, draw, decode, upscale, sampled, refined, faces; int skipped, kept; } spent;

// Seconds of each step of the picture that runs now, without loading. The engine times a step from its start until
// the result is back in RAM, so the card has finished it: this waits for nothing that was not waited for already.
static struct { double loaded; int count; float each[150]; } steps;

static double clock_now(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (double)t.tv_sec + (double)t.tv_nsec / 1e9;
}

static double seconds_after(const char *line, const char *mark) {
    const char *p = strstr(line, mark);
    if (!p) return -1;
    char unit[4] = "";
    double v = 0;
    if (sscanf(p + strlen(mark), "%lf %3[a-z]", &v, unit) < 1) return -1;
    return strcmp(unit, "ms") ? v : v / 1000;
}

static void stage(double *into, double v) {
    double own = v - (spent.load - spent.before);
    *into += own > 0 ? own : 0;
    spent.before = spent.load;
}

static void on_log(enum sd_log_level_t level, const char *line, void *data) {
    (void)data;
    double v;
    if ((v = seconds_after(line, "loading tensors completed, taking ")) >= 0) spent.load += v;
    else if ((v = seconds_after(line, "encode_prompt completed in ")) >= 0) stage(&spent.encode, v);
    else if ((v = seconds_after(line, "sample completed in ")) >= 0) {
        stage(&spent.draw, v);
        if (!spent.faces) spent.refined = clock_now();
        if (!spent.sampled) spent.sampled = spent.refined;
    }
    else if ((v = seconds_after(line, "vae_decode completed in ")) >= 0) stage(&spent.decode, v);
    else if ((v = seconds_after(line, "upscale completed in ")) >= 0) stage(&spent.upscale, v);
    else if (strstr(line, "conditioning cache hit")) spent.kept++;
    else if ((v = seconds_after(line, "detections::detect completed in ")) >= 0) spent.faces = clock_now() - v;
    const char *skip = strstr(line, "EasyCache skipped ");
    if (skip) spent.skipped = atoi(skip + strlen("EasyCache skipped "));
    if (level >= SD_LOG_WARN || getenv("KILN_LOG")) fprintf(stderr, "%s\n", line);
}

static void step_done(int64_t completed, double seconds) {
    double own = seconds - (spent.load - steps.loaded);
    steps.loaded = spent.load;
    if (completed > 0 && steps.count < (int)(sizeof steps.each / sizeof *steps.each)) steps.each[steps.count++] = own > 0 ? (float)own : 0;
}

// The engine counts the steps it took from the cache and does not name them. They compute nothing, so they are the shortest.
static bool from_cache(int step) {
    int shorter = 0;
    for (int i = 0; i < steps.count; i++) shorter += steps.each[i] < steps.each[step] || (steps.each[i] == steps.each[step] && i < step);
    return shorter < spent.skipped;
}

static char *text(const char *p, size_t n) {
    char *s = malloc(n + 1);
    if (!s) abort();
    if (n) memcpy(s, p, n);
    s[n] = 0;
    return s;
}

static void put(const char *name, const char *what) {
    char path[4096];
    snprintf(path, sizeof path, "%s/%s", folder, name);
    FILE *f = fopen(path, "w");
    if (!f) return;
    fputs(what, f);
    fclose(f);
}

// How far the picture is, for who watches. A second thread writes it, because on a busy disk one small file can
// take seconds and a step must not wait for that. It writes the newest and skips what came in between.
static struct {
    pthread_mutex_t lock;
    pthread_cond_t changed;
    char line[96];
    uint8_t *rgb;
    uint32_t width, height;
    bool waits, writes;
} shown = {.lock = PTHREAD_MUTEX_INITIALIZER, .changed = PTHREAD_COND_INITIALIZER};

static void show(const char *line, const uint8_t *rgb, uint32_t width, uint32_t height) {
    size_t n = (size_t)width * height * 3;
    uint8_t *copy = rgb ? malloc(n) : NULL;
    if (copy) memcpy(copy, rgb, n);
    pthread_mutex_lock(&shown.lock);
    snprintf(shown.line, sizeof shown.line, "%s", line);
    if (copy) {
        free(shown.rgb);
        shown.rgb = copy;
        shown.width = width;
        shown.height = height;
    }
    shown.waits = true;
    pthread_cond_broadcast(&shown.changed);
    pthread_mutex_unlock(&shown.lock);
}

static void *show_writer(void *arg) {
    (void)arg;
    char path[4096], line[sizeof shown.line];
    snprintf(path, sizeof path, "%s/preview.png", folder);
    pthread_mutex_lock(&shown.lock);
    for (;;) {
        while (!shown.waits) pthread_cond_wait(&shown.changed, &shown.lock);
        uint8_t *rgb = shown.rgb;
        uint32_t width = shown.width, height = shown.height;
        memcpy(line, shown.line, sizeof line);
        shown.rgb = NULL;
        shown.waits = false;
        shown.writes = true;
        pthread_mutex_unlock(&shown.lock);
        if (rgb) png_write(path, rgb, width, height, NULL);
        free(rgb);
        put("progress", line);
        pthread_mutex_lock(&shown.lock);
        shown.writes = false;
        pthread_cond_broadcast(&shown.changed);
    }
    return NULL;
}

// After this nothing of the picture that ended is written any more, so it cannot show in the next one.
static void show_ends(void) {
    pthread_mutex_lock(&shown.lock);
    shown.waits = false;
    free(shown.rgb);
    shown.rgb = NULL;
    while (shown.writes) pthread_cond_wait(&shown.changed, &shown.lock);
    pthread_mutex_unlock(&shown.lock);
}

// Background PNG saver for consecutive pictures: when another job is already in `queue/`, picture N's
// PNG compression, disk write, `done/ID.json`, `running/ID.json` removal and ledger append run here
// while the worker starts picture N+1 on the card.
static struct {
    pthread_mutex_t lock;
    pthread_cond_t changed;
    bool active;        // save in progress (waiting for png_write and/or commit)
    bool has_image;     // png_write work ready
    bool has_commit;    // done/running/ledger metadata ready
    uint8_t *rgb;
    uint32_t width, height;
    char *target, *note;
    char *done_path, *done_json, *fail_json, *running_path, *ledger_path, *ledger_line;
} saver = {.lock = PTHREAD_MUTEX_INITIALIZER, .changed = PTHREAD_COND_INITIALIZER};

static bool write_atomic_fast(const char *path, const char *data) {
    char part[PATH_MAX];
    int n = snprintf(part, sizeof part, "%s.part", path);
    if (n <= 0 || (size_t)n >= sizeof part) return false;
    int fd = open(part, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0600);
    if (fd < 0) return false;
    size_t len = strlen(data), off = 0;
    bool ok = true;
    while (off < len) {
        ssize_t w = write(fd, data + off, len - off);
        if (w <= 0) { ok = false; break; }
        off += (size_t)w;
    }
    if (close(fd) != 0) ok = false;
    if (ok && rename(part, path) != 0) ok = false;
    if (!ok) unlink(part);
    return ok;
}

static void append_fast(const char *path, const char *line) {
    if (!path || !*path || !line || !*line) return;
    int fd = open(path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0600);
    if (fd < 0) return;
    size_t len = strlen(line), off = 0;
    while (off < len) {
        ssize_t w = write(fd, line + off, len - off);
        if (w <= 0) break;
        off += (size_t)w;
    }
    close(fd);
}

static void *save_worker(void *arg) {
    (void)arg;
    pthread_mutex_lock(&saver.lock);
    for (;;) {
        while (!saver.has_image) pthread_cond_wait(&saver.changed, &saver.lock);
        uint8_t *rgb = saver.rgb;
        uint32_t width = saver.width, height = saver.height;
        char *target = saver.target, *note = saver.note;
        saver.rgb = NULL;
        saver.target = NULL;
        saver.note = NULL;
        saver.has_image = false;
        pthread_mutex_unlock(&saver.lock);

        bool ok = (target && rgb) ? png_write(target, rgb, width, height, note) : false;
        free(rgb);
        free(target);
        free(note);

        pthread_mutex_lock(&saver.lock);
        while (!saver.has_commit) pthread_cond_wait(&saver.changed, &saver.lock);
        char *done_path = saver.done_path, *done_json = saver.done_json, *fail_json = saver.fail_json;
        char *running_path = saver.running_path, *ledger_path = saver.ledger_path, *ledger_line = saver.ledger_line;
        saver.done_path = saver.done_json = saver.fail_json = saver.running_path = saver.ledger_path = saver.ledger_line = NULL;
        saver.has_commit = false;
        pthread_mutex_unlock(&saver.lock);

        if (done_path && *done_path) {
            write_atomic_fast(done_path, ok ? done_json : fail_json);
            if (running_path && *running_path) {
                unlink(running_path);
                if (folder && *folder) {
                    const char *base = strrchr(running_path, '/');
                    base = base ? base + 1 : running_path;
                    size_t blen = strlen(base);
                    if (blen > 5 && !strcmp(base + blen - 5, ".json")) {
                        char cpath[PATH_MAX];
                        int cn = snprintf(cpath, sizeof cpath, "%s/live/%.*s.cancel", folder, (int)(blen - 5), base);
                        if (cn > 0 && (size_t)cn < sizeof cpath) unlink(cpath);
                    }
                }
            }
            if (ok && ledger_path && *ledger_path && ledger_line && *ledger_line) append_fast(ledger_path, ledger_line);
        }
        free(done_path);
        free(done_json);
        free(fail_json);
        free(running_path);
        free(ledger_path);
        free(ledger_line);

        pthread_mutex_lock(&saver.lock);
        saver.active = false;
        pthread_cond_broadcast(&saver.changed);
    }
    return NULL;
}

static void save_wait_internal(void) {
    pthread_mutex_lock(&saver.lock);
    while (saver.active) pthread_cond_wait(&saver.changed, &saver.lock);
    pthread_mutex_unlock(&saver.lock);
}

void kiln_save_wait(void) {
    save_wait_internal();
}

static bool async_save_in_flight;

uint32_t kiln_save_pending(void) {
    return async_save_in_flight ? 1 : 0;
}

void kiln_save_commit(const char *done_path, size_t done_path_n, const char *done_json, size_t done_json_n,
                      const char *fail_json, size_t fail_json_n, const char *running_path, size_t running_path_n,
                      const char *ledger_path, size_t ledger_path_n, const char *ledger_line, size_t ledger_line_n) {
    async_save_in_flight = false;
    pthread_mutex_lock(&saver.lock);
    saver.done_path = text(done_path, done_path_n);
    saver.done_json = text(done_json, done_json_n);
    saver.fail_json = text(fail_json, fail_json_n);
    saver.running_path = text(running_path, running_path_n);
    saver.ledger_path = text(ledger_path, ledger_path_n);
    saver.ledger_line = text(ledger_line, ledger_line_n);
    saver.has_commit = true;
    pthread_cond_broadcast(&saver.changed);
    pthread_mutex_unlock(&saver.lock);
}

static bool queue_has_next(void) {
    if (!folder || !*folder) return false;
    char qdir[PATH_MAX];
    int n = snprintf(qdir, sizeof qdir, "%s/queue", folder);
    if (n <= 0 || (size_t)n >= sizeof qdir) return false;
    DIR *d = opendir(qdir);
    if (!d) return false;
    bool found = false;
    struct dirent *e;
    while ((e = readdir(d)) != NULL) {
        size_t len = strlen(e->d_name);
        if (len > 5 && !strcmp(e->d_name + len - 5, ".json")) { found = true; break; }
    }
    closedir(d);
    return found;
}

static bool save_start_async(const sd_dgl_result_t *result, const char *path, const char *note) {
    const sd_tensor_t *t = result_tensor(result, "image");
    if (!t || tensor_type(t) != SD_TENSOR_U8 || tensor_rank(t) < 3 || tensor_dim(t, 0) != 3) return false;
    uint32_t w = (uint32_t)tensor_dim(t, 1), h = (uint32_t)tensor_dim(t, 2);
    size_t nbytes = (size_t)w * h * 3;
    uint8_t *copy = malloc(nbytes);
    if (!copy) return false;
    memcpy(copy, tensor_data(t), nbytes);
    char *target_copy = strdup(path);
    if (!target_copy) { free(copy); return false; }
    char *note_copy = note && *note ? strdup(note) : NULL;
    if (note && *note && !note_copy) { free(copy); free(target_copy); return false; }
    save_wait_internal();
    pthread_mutex_lock(&saver.lock);
    saver.rgb = copy;
    saver.width = w;
    saver.height = h;
    saver.target = target_copy;
    saver.note = note_copy;
    saver.active = true;
    saver.has_image = true;
    saver.has_commit = false;
    async_save_in_flight = true;
    pthread_cond_broadcast(&saver.changed);
    pthread_mutex_unlock(&saver.lock);
    return true;
}

static void on_progress(const sd_generation_progress_t *p, void *data) {
    (void)data;
    char line[sizeof shown.line];
    const uint8_t *rgb = NULL;
    uint32_t width = 0, height = 0;
    const char *stage = p->stage ? p->stage : "work";
    bool is_sampling = p->stage_data && !strcmp(stage, "sampling");
    snprintf(line, sizeof line, "%s %lld/%lld", stage, (long long)p->completed, (long long)p->total);
    if (is_sampling) {
        // The picture as the model sees it now, one pixel for each 8 or 16 of the real one.
        const sd_sampling_progress_t *s = p->stage_data;
        snprintf(line, sizeof line, "%s %lld/%lld %d", stage, (long long)p->completed, (long long)p->total, s->sample_pass);
        step_done(p->completed, s->step_seconds);
        const sd_tensor_t *t = s->denoised.frame_count > 0 ? s->denoised.frames[0] : NULL;
        if (preview_wanted && t && tensor_type(t) == SD_TENSOR_U8 && tensor_rank(t) >= 3 && tensor_dim(t, 0) == 3) {
            rgb = tensor_data(t);
            width = (uint32_t)tensor_dim(t, 1);
            height = (uint32_t)tensor_dim(t, 2);
        }
    }
    double now = clock_now();
    bool due = is_sampling || (now - last_poll_time >= 0.1);
    if (rgb || (due && strcmp(line, last_progress_line))) {
        snprintf(last_progress_line, sizeof last_progress_line, "%s", line);
        show(line, rgb, width, height);
    }
    if (due) {
        last_poll_time = now;
        // `kiln stop ID` leaves this file. The engine then ends the run between two steps.
        if ((cancel_file && *cancel_file && !access(cancel_file, F_OK)) || (owner_lock && *owner_lock && !lives(owner_lock))) cancel(context);
        size_t free_bytes = 0, all_bytes = 0;
        if (device_memory("CUDA0", &free_bytes, &all_bytes) && all_bytes - free_bytes > card_peak) card_peak = all_bytes - free_bytes;
    }
}

static uint32_t failed(const char *why) {
    put("error", why ? why : "no reason given");
    return 1;
}

// Everything kiln writes is for its owner alone: prompts, pictures, results.
void kiln_private(void) {
    umask(077);
}

// The picture that runs now belongs to nobody at the screen, and gives way to somebody who is.
static atomic_bool gives_way, gave_way;

// Asks gpu-cell on this machine whether a task of class screen waits.
static bool screen_waits(uint16_t port) {
    static char answer[262144];
    struct sockaddr_in to = {.sin_family = AF_INET, .sin_port = htons(port), .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
    struct timeval limit = {.tv_sec = 1};
    const char ask[] = "GET /v1/status HTTP/1.1\r\nhost: 127.0.0.1\r\nconnection: close\r\n\r\n";
    int fd = socket(AF_INET, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (fd < 0) return false;
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, sizeof limit);
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &limit, sizeof limit);
    size_t n = 0;
    if (!connect(fd, (struct sockaddr *)&to, sizeof to) && write(fd, ask, sizeof ask - 1) == (ssize_t)(sizeof ask - 1))
        for (ssize_t got; n < sizeof answer - 1 && (got = read(fd, answer + n, sizeof answer - 1 - n)) > 0;) n += (size_t)got;
    close(fd);
    answer[n] = 0;
    const char *waiting = strstr(answer, "\"waiting\":");
    return waiting && strstr(waiting, "\"class\":\"screen\"");
}

static void *guard(void *arg) {
    uint16_t port = (uint16_t)(uintptr_t)arg;
    for (;;) {
        usleep(300000);
        if (!atomic_load(&gives_way) || !screen_waits(port)) continue;
        // The run may have ended while we asked; the engine ignores a request between runs.
        if (atomic_load(&gives_way)) {
            atomic_store(&gave_way, true);
            cancel(context);
        }
    }
    return NULL;
}

void kiln_guard(uint32_t port) {
    pthread_t t;
    if (!pthread_create(&t, NULL, guard, (void *)(uintptr_t)port)) pthread_detach(t);
}

// Loads the library and makes a context. 0 is success; otherwise the reason is in <dir>/error.
uint32_t kiln_open(const char *lib, size_t lib_n, const char *dir, size_t dir_n) {
    char *raw_folder = text(dir, dir_n);
    char abs_folder[PATH_MAX];
    if (realpath(raw_folder, abs_folder)) { free(raw_folder); folder = strdup(abs_folder); }
    else { folder = raw_folder; }
    char *path = text(lib, lib_n);
    void *h = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    free(path);
    if (!h) return failed(dlerror());
#define GET(name) typeof(&name) p_##name = (typeof(&name))dlsym(h, #name); if (!p_##name) return failed("the engine has no " #name)
    GET(sd_dgl_ctx_create);
    GET(sd_dgl_ctx_set);
    GET(sd_dgl_ctx_set_progress_callback);
    GET(sd_dgl_run);
    GET(sd_dgl_result_free);
    GET(sd_get_last_error);
    GET(sd_dgl_result_tensor);
    GET(sd_tensor_data);
    GET(sd_tensor_dim);
    GET(sd_tensor_type);
    GET(sd_dgl_ctx_cancel);
    GET(sd_device_memory);
    GET(sd_tensor_rank);
    GET(sd_set_log_callback);
#undef GET
    set_access = (typeof(&sd_dgl_ctx_set_file_access_callback))dlsym(h, "sd_dgl_ctx_set_file_access_callback");
    run = p_sd_dgl_run;
    result_free = p_sd_dgl_result_free;
    last_error = p_sd_get_last_error;
    set = p_sd_dgl_ctx_set;
    result_tensor = p_sd_dgl_result_tensor;
    tensor_data = p_sd_tensor_data;
    tensor_dim = p_sd_tensor_dim;
    tensor_type = p_sd_tensor_type;
    cancel = p_sd_dgl_ctx_cancel;
    unload_models = (typeof(unload_models))dlsym(h, "sd_dgl_ctx_unload_models");
    device_memory = p_sd_device_memory;
    set_progress = p_sd_dgl_ctx_set_progress_callback;
    tensor_rank = p_sd_tensor_rank;
    p_sd_set_log_callback(on_log, NULL, false);
    context = p_sd_dgl_ctx_create();
    if (!context) return failed(last_error());
    // Models live in VRAM and stay there between pictures. What does not fit moves to at most 2 GiB of
    // RAM, then to the file cache (mmap), which the kernel can take back. Never give a model
    // params_backend = "disk": the engine then drops it after every use and reads it again.
    if (!p_sd_dgl_ctx_set(context, "enable_mmap", "on") || !p_sd_dgl_ctx_set(context, "max_ram", "2") ||
        !p_sd_dgl_ctx_set(context, "conditioning_cache_size", "64"))
        return failed(last_error());
    // More engine settings for an experiment: KILN_SET="key=value key=value".
    char *more = getenv("KILN_SET") ? strdup(getenv("KILN_SET")) : NULL;
    for (char *save = NULL, *pair = more ? strtok_r(more, " ", &save) : NULL; pair; pair = strtok_r(NULL, " ", &save)) {
        char *value = strchr(pair, '=');
        if (!value) return failed("KILN_SET is key=value pairs");
        *value++ = 0;
        if (!p_sd_dgl_ctx_set(context, pair, value)) return failed(last_error());
    }
    free(more);
    const sd_progress_options_t options = {.preview = {.mode = "proj", .interval = 2, .denoised = true}};
    if (p_sd_dgl_ctx_set_progress_callback(context, on_progress, NULL, &options) != SD_STATUS_OK) return failed(last_error());
    pthread_t writer;
    if (pthread_create(&writer, NULL, show_writer, NULL)) return failed("cannot start a thread");
    pthread_detach(writer);
    pthread_t saver_t;
    if (pthread_create(&saver_t, NULL, save_worker, NULL)) return failed("cannot start a thread");
    pthread_detach(saver_t);
    atexit(save_wait_internal);
    return 0;
}

// Drops the models cached in the context, so another recipe can load its own.
uint32_t kiln_unload(void) {
    if (!context || !unload_models) return 0;
    return unload_models(context) == SD_STATUS_OK ? 0 : failed(last_error());
}

// The most VRAM, in GiB, that the models and their work may take; 0 is all that is free. A change drops the loaded models.
uint32_t kiln_vram(const char *gib, size_t n) {
    char *value = text(gib, n);
    bool ok = context && set(context, "max_vram", value);
    free(value);
    return ok ? 0 : failed(context ? last_error() : "the engine is not open");
}

// Saves the script's `image`. With `note` the script goes into the file, so the picture tells how it was made.
static bool save(const sd_dgl_result_t *result, const char *path, const char *note) {
    const sd_tensor_t *t = result_tensor(result, "image");
    if (!t || tensor_type(t) != SD_TENSOR_U8 || tensor_rank(t) < 3 || tensor_dim(t, 0) != 3) return false;
    return png_write(path, tensor_data(t), (uint32_t)tensor_dim(t, 1), (uint32_t)tensor_dim(t, 2), note);
}

// Checks and runs one DGL script inside a run folder. The callback is the only file access the script gets.
typedef struct {
    char *run_root;
    char **models;
    size_t n_models;
    char **named;
    size_t n_named;
    char **saved;
    size_t n_saved, cap_saved;
} RunPolicy;

static bool under(const char *root, const char *path) {
    size_t n = strlen(root);
    if (!n) return false;
    if (n == 1 && root[0] == '/') return path[0] == '/';
    return !strncmp(path, root, n) && (path[n] == '\0' || path[n] == '/');
}

static bool readable(const char *path) {
    struct stat st;
    return stat(path, &st) == 0 && (S_ISREG(st.st_mode) || S_ISDIR(st.st_mode));
}

static bool named_has(const RunPolicy *p, const char *real) {
    for (size_t i = 0; i < p->n_named; i++) if (!strcmp(p->named[i], real)) return true;
    return false;
}

static bool model_has(const RunPolicy *p, const char *path) {
    for (size_t i = 0; i < p->n_models; i++) if (under(p->models[i], path)) return true;
    return false;
}

// A model file may be a link to elsewhere when its parent folder is inside a model folder.
static bool model_allowed(const RunPolicy *p, const char *abs, const char *real) {
    if (model_has(p, real) && readable(real)) return true;
    char parent[PATH_MAX];
    if (strlen(abs) >= sizeof parent) return false;
    strcpy(parent, abs);
    char *slash = strrchr(parent, '/');
    if (!slash) return false;
    if (slash == parent) slash[1] = 0;
    else *slash = 0;
    char preal[PATH_MAX];
    if (!realpath(parent, preal) || !model_has(p, preal)) return false;
    struct stat st;
    if (stat(abs, &st) != 0 || !(S_ISREG(st.st_mode) || S_ISDIR(st.st_mode))) return false;
    struct stat lst;
    if (lstat(abs, &lst) != 0) return false;
    return S_ISREG(lst.st_mode) || S_ISLNK(lst.st_mode) || S_ISDIR(lst.st_mode);
}

static bool join_abs(const RunPolicy *p, const char *path, char *out, size_t size) {
    if (!path || !*path) return false;
    if (path[0] == '/') {
        if (strlen(path) >= size) return false;
        strcpy(out, path);
        return true;
    }
    int n = snprintf(out, size, "%s/%s", p->run_root, path);
    return n > 0 && (size_t)n < size;
}

static bool allow_read(const RunPolicy *p, const char *abs, bool model_only) {
    char real[PATH_MAX];
    if (!realpath(abs, real)) return false;
    if (model_only) {
        if (named_has(p, real)) return readable(real);
        return model_allowed(p, abs, real);
    }
    if (under(p->run_root, real) && readable(real)) return true;
    if (model_allowed(p, abs, real)) return true;
    if (named_has(p, real) && readable(real)) return true;
    return false;
}

static bool record_saved(RunPolicy *p, const char *path) {
    for (size_t i = 0; i < p->n_saved; i++) if (!strcmp(p->saved[i], path)) return true;
    if (p->n_saved == p->cap_saved) {
        size_t cap = p->cap_saved ? p->cap_saved * 2 : 8;
        char **more = realloc(p->saved, cap * sizeof *more);
        if (!more) return false;
        p->saved = more;
        p->cap_saved = cap;
    }
    char *copy = strdup(path);
    if (!copy) return false;
    p->saved[p->n_saved++] = copy;
    return true;
}

// Resolves one write path component by component. Links, .., existing non-files and hard links are refused.
static bool allow_write(RunPolicy *p, const char *abs) {
    char cur[PATH_MAX];
    cur[0] = '/';
    cur[1] = 0;
    size_t cur_len = 1;
    const char *s = abs;
    while (*s) {
        while (*s == '/') s++;
        if (!*s) break;
        const char *e = s;
        while (*e && *e != '/') e++;
        size_t len = (size_t)(e - s);
        if (len == 1 && s[0] == '.') { s = e; continue; }
        if (len == 2 && s[0] == '.' && s[1] == '.') {
            if (cur_len <= 1) return false;
            while (cur_len > 1 && cur[cur_len - 1] != '/') cur_len--;
            if (cur_len > 1) cur_len--;
            cur[cur_len] = 0;
            s = e;
            continue;
        }
        size_t add = cur_len == 1 ? 0 : 1;
        if (cur_len + add + len + 1 >= sizeof cur) return false;
        if (add) cur[cur_len++] = '/';
        memcpy(cur + cur_len, s, len);
        cur_len += len;
        cur[cur_len] = 0;
        const char *n = e;
        while (*n == '/') n++;
        bool final = !*n;
        struct stat st;
        if (lstat(cur, &st) == 0) {
            if (S_ISLNK(st.st_mode)) return false;
            if (final) {
                if (!S_ISREG(st.st_mode) || st.st_nlink != 1) return false;
            } else if (!S_ISDIR(st.st_mode)) {
                return false;
            }
        } else if (errno == ENOENT) {
            if (!final) return false;
        } else {
            return false;
        }
        s = e;
    }
    if (!under(p->run_root, cur) || !strcmp(cur, p->run_root)) return false;
    return record_saved(p, cur);
}

static bool run_file_access(const char *path, sd_dgl_file_access_t access, void *userdata) {
    RunPolicy *p = userdata;
    if (!p || !p->run_root || !path || !*path) return false;
    char abs[PATH_MAX];
    if (!join_abs(p, path, abs, sizeof abs)) return false;
    if (access == SD_DGL_FILE_WRITE) return allow_write(p, abs);
    if (access == SD_DGL_FILE_READ_MODEL) return allow_read(p, abs, true);
    if (access == SD_DGL_FILE_READ) return allow_read(p, abs, false);
    return false;
}

static void free_policy(RunPolicy *p) {
    for (size_t i = 0; i < p->n_models; i++) free(p->models[i]);
    for (size_t i = 0; i < p->n_named; i++) free(p->named[i]);
    for (size_t i = 0; i < p->n_saved; i++) free(p->saved[i]);
    free(p->models);
    free(p->named);
    free(p->saved);
    free(p->run_root);
    memset(p, 0, sizeof *p);
}

static void add_policy_path(char ***list, size_t *count, const char *path) {
    char real[PATH_MAX];
    if (!path || !*path || !realpath(path, real)) return;
    for (size_t i = 0; i < *count; i++) if (!strcmp((*list)[i], real)) return;
    char **more = realloc(*list, (*count + 1) * sizeof **list);
    if (!more) return;
    *list = more;
    (*list)[*count] = strdup(real);
    if ((*list)[*count]) (*count)++;
}

static bool write_saved(const RunPolicy *p) {
    char path[PATH_MAX];
    snprintf(path, sizeof path, "%s/files", folder);
    FILE *f = fopen(path, "w");
    if (!f) return false;
    fputc('[', f);
    size_t wrote = 0;
    for (size_t i = 0; i < p->n_saved; i++) {
        struct stat st;
        if (stat(p->saved[i], &st) != 0 || !S_ISREG(st.st_mode)) continue;
        if (wrote++) fputc(',', f);
        fputc('"', f);
        for (const unsigned char *c = (const unsigned char *)p->saved[i]; *c; c++) {
            if (*c == '"' || *c == '\\') { fputc('\\', f); fputc(*c, f); }
            else if (*c == '\n') fputs("\\n", f);
            else if (*c == '\r') fputs("\\r", f);
            else if (*c == '\t') fputs("\\t", f);
            else if (*c < 0x20) fprintf(f, "\\u%04x", *c);
            else fputc(*c, f);
        }
        fputc('"', f);
    }
    fputs("]", f);
    fclose(f);
    return true;
}

// Runs a DGL script with its relative paths in `run_dir` and only the run folder, the model folder and
// the named files readable or writable. Saved writes are listed in <folder>/files as a JSON array.
uint32_t kiln_run_script(
    const char *script, size_t n, const char *run_dir, size_t run_n, const char *models, size_t models_n,
    const char *named, size_t named_n, uint32_t limit, uint32_t embed, uint32_t yield) {
    if (!context) return failed("the engine is not open");
    if (!set_access) return failed("the engine has no file access callback");
    char *run_given = text(run_dir, run_n);
    char run_real[PATH_MAX];
    if (!realpath(run_given, run_real)) { free(run_given); return failed("the run folder is not there"); }
    free(run_given);
    RunPolicy policy;
    memset(&policy, 0, sizeof policy);
    policy.run_root = strdup(run_real);
    char *mods = text(models, models_n);
    add_policy_path(&policy.models, &policy.n_models, mods);
    free(mods);
    char *names = text(named, named_n);
    for (char *line = names; line && *line;) {
        char *end = strchr(line, '\n');
        if (end) *end = 0;
        add_policy_path(&policy.named, &policy.n_named, line);
        line = end ? end + 1 : NULL;
    }
    free(names);
    char *source = text(script, n);
    char cwd[PATH_MAX];
    bool had_cwd = getcwd(cwd, sizeof cwd) != NULL;
    if (!had_cwd || chdir(policy.run_root) != 0) {
        free(source);
        free_policy(&policy);
        return failed("cannot enter the run folder");
    }
    if (set_access(context, run_file_access, &policy) != SD_STATUS_OK) {
        chdir(cwd);
        free(source);
        free_policy(&policy);
        return failed(last_error());
    }
    if (!set(context, "embed_metadata", embed ? "on" : "off")) {
        const char *why = last_error();
        char *copy = why ? strdup(why) : NULL;
        set_access(context, NULL, NULL);
        chdir(cwd);
        free(source);
        free_policy(&policy);
        uint32_t code = failed(copy ? copy : "cannot set embed_metadata");
        free(copy);
        return code;
    }
    sd_dgl_result_t *result = NULL;
    memset(&spent, 0, sizeof spent);
    memset(&steps, 0, sizeof steps);
    last_poll_time = 0;
    last_progress_line[0] = 0;
    card_peak = 0;
    alarm(limit);
    atomic_store(&gave_way, false);
    atomic_store(&gives_way, yield != 0);
    sd_status_t status = run(context, source, NULL, 0, &result);
    atomic_store(&gives_way, false);
    alarm(0);
    char *err_copy = NULL;
    if (status != SD_STATUS_OK) {
        const char *err = last_error();
        err_copy = err ? strdup(err) : NULL;
    }
    set_access(context, NULL, NULL);
    if (had_cwd) chdir(cwd);
    show_ends();
    free(source);
    bool gave = status == SD_STATUS_CANCELLED && atomic_load(&gave_way);
    uint32_t code = 0;
    if (gave) code = 2;
    else if (status == SD_STATUS_CANCELLED) code = failed("stopped on request");
    else if (status != SD_STATUS_OK) code = failed(err_copy ? err_copy : "the script failed");
    else if (!write_saved(&policy)) code = failed("cannot record the saved files");
    free(err_copy);
    if (result) result_free(result);
    free_policy(&policy);
    return code;
}

// Checks a DGL script without loading models. 0 ok, 1 syntax or type error in errpath, 2 no checker.
uint32_t kiln_check(const char *lib, size_t lib_n, const char *script, size_t n, const char *errpath, size_t err_n) {
    char *lp = text(lib, lib_n);
    void *pre[3] = {NULL, NULL, NULL};
    bool loaded_pre = false;
    void *h = dlopen(lp, RTLD_NOW | RTLD_LOCAL);
    if (!h) {
        // The engine shares its folder with the CUDA run libraries; make them known first.
        char *slash = strrchr(lp, '/');
        if (slash) {
            *slash = 0;
            const char *siblings[] = {"libcudart.so.13", "libcublas.so.13", "libcublasLt.so.13"};
            for (int i = 0; i < 3; i++) {
                char path[PATH_MAX];
                snprintf(path, sizeof path, "%s/%s", lp, siblings[i]);
                pre[i] = dlopen(path, RTLD_NOW | RTLD_GLOBAL);
            }
            *slash = '/';
            h = dlopen(lp, RTLD_NOW | RTLD_LOCAL);
            if (!h) {
                for (int i = 2; i >= 0; i--) if (pre[i]) dlclose(pre[i]);
                free(lp);
                return 2;
            }
            loaded_pre = true;
        } else {
            free(lp);
            return 2;
        }
    }
    free(lp);
    typeof(&sd_dgl_check) check = (typeof(&sd_dgl_check))dlsym(h, "sd_dgl_check");
    typeof(&sd_get_last_error) errfn = (typeof(&sd_get_last_error))dlsym(h, "sd_get_last_error");
    if (!check) { dlclose(h); if (loaded_pre) for (int i = 2; i >= 0; i--) if (pre[i]) dlclose(pre[i]); return 2; }
    char *source = text(script, n);
    sd_status_t status = check(source, false);
    char *why = NULL;
    if (status != SD_STATUS_OK) why = strdup(errfn ? errfn() : "the script does not parse");
    free(source);
    dlclose(h);
    if (loaded_pre) for (int i = 2; i >= 0; i--) if (pre[i]) dlclose(pre[i]);
    if (status == SD_STATUS_OK) return 0;
    if (errpath && err_n) {
        char *path = text(errpath, err_n);
        if (*path) {
            FILE *f = fopen(path, "w");
            if (f) { fputs(why ? why : "the script does not parse", f); fclose(f); }
        }
        free(path);
    }
    free(why);
    return 1;
}

int32_t kiln_symlink(const char *target, size_t target_n, const char *link, size_t link_n) {
    char *t = text(target, target_n);
    char *l = text(link, link_n);
    int32_t ok = symlink(t, l) == 0 ? 0 : 1;
    free(t);
    free(l);
    return ok;
}

// The next run ends when `file` appears, or when nobody holds `owner` any more. Empty means neither.
void kiln_watch(const char *file, size_t file_n, const char *owner, size_t owner_n) {
    free(cancel_file);
    free(owner_lock);
    cancel_file = text(file, file_n);
    owner_lock = text(owner, owner_n);
}

// Draw scripts may read only the model folder and the files a job names; they write nothing.
static bool draw_file_access(const char *path, sd_dgl_file_access_t access, void *userdata) {
    RunPolicy *p = userdata;
    if (!p || !path || !*path || access == SD_DGL_FILE_WRITE || path[0] != '/') return false;
    char abs[PATH_MAX];
    if (strlen(path) >= sizeof abs) return false;
    strcpy(abs, path);
    return allow_read(p, abs, access == SD_DGL_FILE_READ_MODEL);
}

// The face boxes that a script returns, 4 numbers for each, as JSON.
static size_t write_boxes(char *to, size_t room, const sd_dgl_result_t *result, const char *name) {
    const sd_tensor_t *boxes = result_tensor(result, name);
    int64_t count = boxes && tensor_type(boxes) == SD_TENSOR_I64 ? tensor_dim(boxes, 1) : 0;
    size_t at = (size_t)snprintf(to, room, "\"%s\":[", name);
    for (int64_t i = 0; i < count && at + 64 < room; i++) {
        const int64_t *b = (const int64_t *)tensor_data(boxes) + i * 4;
        at += (size_t)snprintf(to + at, room - at, "%s[%d,%d,%d,%d]", i ? "," : "", (int)b[0], (int)b[1], (int)b[2], (int)b[3]);
    }
    return at + (size_t)snprintf(to + at, room - at, "],");
}

static uint32_t run_picture(const char *script, size_t n, bool limited, const char *models, size_t models_n,
                            const char *named, size_t named_n, uint32_t limit, const char *path, size_t path_n,
                            uint32_t embed, uint32_t yield) {
    if (!context) return failed("the engine is not open");
    RunPolicy policy;
    bool policy_on = false;
    memset(&policy, 0, sizeof policy);
    if (limited && set_access) {
        policy.run_root = strdup("");
        char *mods = text(models, models_n);
        add_policy_path(&policy.models, &policy.n_models, mods);
        free(mods);
        char *names = text(named, named_n);
        for (char *line = names; line && *line;) {
            char *end = strchr(line, '\n');
            if (end) *end = 0;
            add_policy_path(&policy.named, &policy.n_named, line);
            line = end ? end + 1 : NULL;
        }
        free(names);
        if (set_access(context, draw_file_access, &policy) != SD_STATUS_OK) {
            uint32_t code = failed(last_error());
            free_policy(&policy);
            return code;
        }
        policy_on = true;
    }
    char *source = text(script, n);
    sd_dgl_result_t *result = NULL;
    memset(&spent, 0, sizeof spent);
    memset(&steps, 0, sizeof steps);
    last_poll_time = 0;
    last_progress_line[0] = 0;
    card_peak = 0;
    double began = clock_now();
    alarm(limit);
    atomic_store(&gave_way, false);
    atomic_store(&gives_way, yield != 0);
    sd_status_t status = run(context, source, NULL, 0, &result);
    atomic_store(&gives_way, false);
    alarm(0);
    double face_seconds = spent.faces ? clock_now() - spent.faces : 0;
    if (policy_on) {
        set_access(context, NULL, NULL);
        free_policy(&policy);
    }
    async_save_in_flight = false;
    char *target = text(path, path_n);
    bool saved = true;
    if (status == SD_STATUS_OK && *target) {
        if (queue_has_next()) saved = save_start_async(result, target, embed ? source : NULL);
        else saved = save(result, target, embed ? source : NULL);
    }
    free(target);
    show_ends();
    double rest = clock_now() - began - spent.load - spent.encode - spent.draw - spent.decode - spent.upscale;
    free(source);
    if (status == SD_STATUS_CANCELLED && atomic_load(&gave_way)) return 2;
    if (status == SD_STATUS_CANCELLED) return failed("stopped on request");
    if (status != SD_STATUS_OK) return failed(last_error());
    if (!saved) {
        result_free(result);
        return failed("cannot save the picture");
    }

    static char json[8192];
    size_t at = (size_t)snprintf(json, sizeof json,
        "{\"seconds\":{\"load\":%.2f,\"encode\":%.2f,\"draw\":%.2f,\"decode\":%.2f,\"upscale\":%.2f,\"save\":%.2f},\"refineSeconds\":%.2f,\"faceSeconds\":%.2f,\"cardPeakMiB\":%zu,\"cachedSteps\":%d,\"reusedPrompts\":%d,",
        spent.load, spent.encode, spent.draw, spent.decode, spent.upscale, rest > 0 ? rest : 0, spent.refined - spent.sampled, face_seconds, card_peak >> 20, spent.skipped, spent.kept);
    if (spent.faces) {
        at += write_boxes(json + at, 2048, result, "facesDrawn");
        at += write_boxes(json + at, 2048, result, "facesFound");
    }
    at += (size_t)snprintf(json + at, sizeof json - at, "\"stepSeconds\":[");
    for (int i = 0; i < steps.count; i++) at += (size_t)snprintf(json + at, sizeof json - at, "%s%.3f", i ? "," : "", steps.each[i]);
    at += (size_t)snprintf(json + at, sizeof json - at, "],\"stepCached\":[");
    for (int i = 0; i < steps.count; i++) at += (size_t)snprintf(json + at, sizeof json - at, "%s%d", i ? "," : "", from_cache(i));
    at += (size_t)snprintf(json + at, sizeof json - at, "],\"sigmas\":[");
    const sd_tensor_t *sigmas = result_tensor(result, "sigmas");
    int64_t count = sigmas ? tensor_dim(sigmas, 0) : 0;
    for (int64_t i = 0; i < count && at < sizeof json - 32; i++)
        at += (size_t)snprintf(json + at, sizeof json - at, "%s%.4f", i ? "," : "", ((const float *)tensor_data(sigmas))[i]);
    snprintf(json + at, sizeof json - at, "]}");
    put("ran", json);
    result_free(result);
    return 0;
}

// Runs one script, saves its picture to `path` when that is not empty, and leaves the times and noise levels as
// JSON in <dir>/ran. SIGALRM ends the whole worker when a picture takes longer than `limit` seconds.
// With `yield` the run ends with 2 when a screen task waits for the card.
uint32_t kiln_run(const char *script, size_t n, uint32_t limit, const char *path, size_t path_n, uint32_t embed, uint32_t yield) {
    return run_picture(script, n, false, NULL, 0, NULL, 0, limit, path, path_n, embed, yield);
}

// Runs a drawing script with the file check of `kiln run`: only the model folder and the named files are readable.
uint32_t kiln_run_named(const char *script, size_t n, const char *models, size_t models_n, const char *named, size_t named_n,
                        uint32_t limit, const char *path, size_t path_n, uint32_t embed, uint32_t yield) {
    return run_picture(script, n, true, models, models_n, named, named_n, limit, path, path_n, embed, yield);
}
