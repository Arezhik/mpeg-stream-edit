#include "mpv_shim.h"

#include <dlfcn.h>
#include <math.h>
#include <stdio.h>
#include <string.h>

// render.h enum values. Do not reorder.
enum {
    SHIM_RENDER_INVALID = 0,
    SHIM_RENDER_API_TYPE = 1,
    SHIM_RENDER_ADVANCED_CONTROL = 10,
    SHIM_RENDER_SW_SIZE = 17,
    SHIM_RENDER_SW_FORMAT = 18,
    SHIM_RENDER_SW_STRIDE = 19,
    SHIM_RENDER_SW_POINTER = 20
};

typedef struct mpv_render_param {
    int type;
    void *data;
} mpv_render_param;

typedef struct mpv_event {
    int event_id;
    int error;
    uint64_t reply_userdata;
    void *data;
} mpv_event;

typedef struct mpv_event_property {
    const char *name;
    int format;
    void *data;
} mpv_event_property;

enum {
    SHIM_FORMAT_STRING = 1,
    SHIM_FORMAT_FLAG = 3,
    SHIM_FORMAT_INT64 = 4,
    SHIM_FORMAT_DOUBLE = 5
};

/* client.h mpv_event_log_message. Only the leading pointers are read. */
typedef struct mpv_event_log_message {
    const char *prefix;
    const char *level;
    const char *text;
    int log_level;
} mpv_event_log_message;

static void *lib;
static char open_error[1024];

static void *(*p_create)(void);
static int (*p_initialize)(void *);
static void (*p_destroy)(void *);
static int (*p_set_option_string)(void *, const char *, const char *);
static int (*p_set_property)(void *, const char *, int, void *);
static int (*p_set_property_string)(void *, const char *, const char *);
static int (*p_get_property)(void *, const char *, int, void *);
static int (*p_command)(void *, const char **);
static mpv_event *(*p_wait_event)(void *, double);
static int (*p_render_create)(void **, void *, mpv_render_param *);
static void (*p_render_set_update)(void *, void (*)(void *), void *);
static uint64_t (*p_render_update)(void *);
static int (*p_render)(void *, mpv_render_param *);
static void (*p_render_report_swap)(void *);
static void (*p_render_free)(void *);
static int (*p_request_log_messages)(void *, const char *);
static void (*p_free)(void *);

static char last_log_prefix[128];
static char last_log_level[32];
static char last_log_text[2048];

static void copy_text(char *dst, int cap, const char *src) {
    int i = 0;
    if (cap <= 0) return;
    if (!src) src = "";
    for (; i < cap - 1 && src[i]; i++) dst[i] = src[i];
    dst[i] = 0;
}

static int need(void *sym, const char *name) {
    if (sym) return 0;
    snprintf(open_error, sizeof open_error, "libmpv is missing %s", name);
    return -1;
}

int mpv_shim_open(const char *path) {
    if (lib) return 0;
    open_error[0] = 0;
    /* Swift picks Contents/Frameworks first. An empty path still uses the
       default install name so dlopen can search rpath and the system. */
    const char *chosen = (path && path[0]) ? path : "libmpv.2.dylib";
    lib = dlopen(chosen, RTLD_NOW);
    if (!lib) {
        const char *err = dlerror();
        snprintf(open_error, sizeof open_error, "dlopen %s: %s", chosen, err ? err : "failed");
        return -1;
    }
#define LOAD(field, name) \
    field = dlsym(lib, name); \
    if (need(field, name)) return -1
    LOAD(p_create, "mpv_create");
    LOAD(p_initialize, "mpv_initialize");
    LOAD(p_destroy, "mpv_terminate_destroy");
    LOAD(p_set_option_string, "mpv_set_option_string");
    LOAD(p_set_property, "mpv_set_property");
    LOAD(p_set_property_string, "mpv_set_property_string");
    LOAD(p_get_property, "mpv_get_property");
    LOAD(p_command, "mpv_command");
    LOAD(p_wait_event, "mpv_wait_event");
    LOAD(p_render_create, "mpv_render_context_create");
    LOAD(p_render_set_update, "mpv_render_context_set_update_callback");
    LOAD(p_render_update, "mpv_render_context_update");
    LOAD(p_render, "mpv_render_context_render");
    LOAD(p_render_report_swap, "mpv_render_context_report_swap");
    LOAD(p_render_free, "mpv_render_context_free");
#undef LOAD
    /* Optional. Playback still works if a build has no log or free symbol. */
    p_request_log_messages = dlsym(lib, "mpv_request_log_messages");
    p_free = dlsym(lib, "mpv_free");
    return 0;
}

void mpv_shim_close(void) {
    if (lib) dlclose(lib);
    lib = NULL;
}

const char *mpv_shim_open_error(void) {
    return open_error[0] ? open_error : "libmpv failed to load";
}

void *mpv_shim_create(void) { return p_create ? p_create() : NULL; }
int mpv_shim_initialize(void *ctx) { return p_initialize ? p_initialize(ctx) : -1; }
void mpv_shim_destroy(void *ctx) { if (ctx && p_destroy) p_destroy(ctx); }

int mpv_shim_set_option_string(void *ctx, const char *name, const char *value) {
    return p_set_option_string(ctx, name, value);
}
int mpv_shim_set_string(void *ctx, const char *name, const char *value) {
    return p_set_property_string(ctx, name, value);
}
int mpv_shim_set_double(void *ctx, const char *name, double value) {
    return p_set_property(ctx, name, SHIM_FORMAT_DOUBLE, &value);
}
int mpv_shim_set_flag(void *ctx, const char *name, int value) {
    int flag = value ? 1 : 0;
    return p_set_property(ctx, name, SHIM_FORMAT_FLAG, &flag);
}
int mpv_shim_command(void *ctx, const char *a0, const char *a1, const char *a2, const char *a3) {
    const char *args[5];
    int n = 0;
    if (a0) args[n++] = a0;
    if (a1) args[n++] = a1;
    if (a2) args[n++] = a2;
    if (a3) args[n++] = a3;
    args[n] = NULL;
    return p_command(ctx, args);
}

int mpv_shim_set_property_string(void *ctx, const char *name, const char *value) {
    if (!ctx || !name || !p_set_property_string) return -1;
    return p_set_property_string(ctx, name, value ? value : "");
}

int mpv_shim_get_property_string(void *ctx, const char *name, char *out, int out_size) {
    if (out && out_size > 0) out[0] = 0;
    if (!ctx || !name || !out || out_size <= 0 || !p_get_property || !p_free) return -1;
    char *value = NULL;
    int rc = p_get_property(ctx, name, SHIM_FORMAT_STRING, &value);
    if (rc == 0 && value) copy_text(out, out_size, value);
    if (value) p_free(value);
    return rc;
}

int mpv_shim_request_log_messages(void *ctx, const char *min_level) {
    if (!ctx || !p_request_log_messages) return -1;
    return p_request_log_messages(ctx, min_level && min_level[0] ? min_level : "v");
}

const char *mpv_shim_last_log_prefix(void) { return last_log_prefix; }
const char *mpv_shim_last_log_level(void) { return last_log_level; }
const char *mpv_shim_last_log_text(void) { return last_log_text; }

static int get_double(void *ctx, const char *name, double *out) {
    return p_get_property(ctx, name, SHIM_FORMAT_DOUBLE, out);
}
static int get_flag(void *ctx, const char *name, int *out) {
    return p_get_property(ctx, name, SHIM_FORMAT_FLAG, out);
}
static int get_int(void *ctx, const char *name, int64_t *out) {
    return p_get_property(ctx, name, SHIM_FORMAT_INT64, out);
}

int mpv_shim_snapshot_get(void *ctx, mpv_shim_snapshot *out) {
    memset(out, 0, sizeof *out);
    out->has_time = get_double(ctx, "time-pos", &out->time_pos) == 0;
    out->has_duration = get_double(ctx, "duration", &out->duration) == 0;
    out->has_fps = get_double(ctx, "container-fps", &out->fps) == 0;
    out->has_pause = get_flag(ctx, "pause", &out->paused) == 0;
    out->has_eof = get_flag(ctx, "eof-reached", &out->eof) == 0;
    out->has_size = get_int(ctx, "dwidth", &out->dwidth) == 0
        && get_int(ctx, "dheight", &out->dheight) == 0;
    out->has_audio = get_double(ctx, "audio-pts", &out->audio_pts) == 0;
    {
        double start = 0;
        if (get_double(ctx, "demuxer-start-time", &start) == 0 && isfinite(start)) {
            out->demuxer_start_time = start;
            out->has_demuxer_start = 1;
        }
    }
    return 0;
}

int mpv_shim_poll(void *ctx, double timeout, mpv_shim_event *out) {
    /* timeout 0 returns immediately. 0 means the queue is empty so the caller
       can stop draining. 1 is one event. Negative means the core is missing. */
    if (!ctx || !out || !p_wait_event) return -1;
    mpv_event *ev = p_wait_event(ctx, timeout);
    memset(out, 0, sizeof *out);
    out->end_reason = -1;
    last_log_prefix[0] = 0;
    last_log_level[0] = 0;
    last_log_text[0] = 0;
    if (!ev || ev->event_id == 0) return 0;
    out->event_id = ev->event_id;
    out->error = ev->error;
    /* MPV_EVENT_LOG_MESSAGE = 2. Copy out before the next wait_event. */
    if (ev->event_id == 2 && ev->data) {
        mpv_event_log_message *msg = ev->data;
        copy_text(last_log_prefix, (int)sizeof last_log_prefix, msg->prefix);
        copy_text(last_log_level, (int)sizeof last_log_level, msg->level);
        copy_text(last_log_text, (int)sizeof last_log_text, msg->text);
    }
    if (ev->event_id == 22 && ev->data) {
        mpv_event_property *prop = ev->data;
        copy_text(out->name, (int)sizeof out->name, prop->name);
    }
    if (ev->event_id == 7 && ev->data) {
        int *fields = ev->data;
        out->end_reason = fields[0];
        out->error = fields[1];
    }
    /* MPV_EVENT_SEEK = 20 and MPV_EVENT_PLAYBACK_RESTART = 21 pass through event_id. */
    return 1;
}

void *mpv_shim_render_create(void *ctx) {
    int advanced = 1;
    char api[] = "sw";
    mpv_render_param params[3];
    void *rctx = NULL;
    params[0].type = SHIM_RENDER_API_TYPE;
    params[0].data = api;
    params[1].type = SHIM_RENDER_ADVANCED_CONTROL;
    params[1].data = &advanced;
    params[2].type = SHIM_RENDER_INVALID;
    params[2].data = NULL;
    if (p_render_create(&rctx, ctx, params) < 0) return NULL;
    return rctx;
}

void mpv_shim_render_set_wakeup(void *rctx, void (*cb)(void *), void *user) {
    if (rctx) p_render_set_update(rctx, cb, user);
}
uint64_t mpv_shim_render_update(void *rctx) {
    return rctx && p_render_update ? p_render_update(rctx) : 0;
}
int mpv_shim_render_sw(void *rctx, int w, int h, int stride, void *pixels) {
    int size[2];
    int stride_local = stride;
    char format[] = "bgr0";
    mpv_render_param params[5];
    size[0] = w;
    size[1] = h;
    params[0].type = SHIM_RENDER_SW_SIZE;
    params[0].data = size;
    params[1].type = SHIM_RENDER_SW_FORMAT;
    params[1].data = format;
    params[2].type = SHIM_RENDER_SW_STRIDE;
    params[2].data = &stride_local;
    params[3].type = SHIM_RENDER_SW_POINTER;
    params[3].data = pixels;
    params[4].type = SHIM_RENDER_INVALID;
    params[4].data = NULL;
    return p_render(rctx, params);
}
void mpv_shim_render_report_swap(void *rctx) {
    if (rctx) p_render_report_swap(rctx);
}
void mpv_shim_render_free(void *rctx) {
    if (rctx) p_render_free(rctx);
}
