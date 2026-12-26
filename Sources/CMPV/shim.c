#include "mpv_shim.h"

#include <dlfcn.h>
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
    SHIM_FORMAT_FLAG = 3,
    SHIM_FORMAT_INT64 = 4,
    SHIM_FORMAT_DOUBLE = 5
};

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
    return 0;
}

int mpv_shim_poll(void *ctx, double timeout, mpv_shim_event *out) {
    mpv_event *ev = p_wait_event(ctx, timeout);
    memset(out, 0, sizeof *out);
    out->end_reason = -1;
    if (!ev || ev->event_id == 0) return 0;
    out->event_id = ev->event_id;
    out->error = ev->error;
    if (ev->event_id == 22 && ev->data) {
        mpv_event_property *prop = ev->data;
        copy_text(out->name, (int)sizeof out->name, prop->name);
    }
    if (ev->event_id == 7 && ev->data) {
        int *fields = ev->data;
        out->end_reason = fields[0];
        out->error = fields[1];
    }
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
