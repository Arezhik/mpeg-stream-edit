#ifndef MPV_SHIM_H
#define MPV_SHIM_H

#include <stdint.h>

// Stable libmpv client + software-render ABI. Enum integers match
// include/mpv/render.h since the SW render API (render API 1.109).

typedef struct mpv_shim_event {
    int event_id;
    int error;
    int end_reason;
    char name[128];
} mpv_shim_event;

typedef struct mpv_shim_snapshot {
    double time_pos;
    double duration;
    double fps;
    int paused;
    int eof;
    int64_t dwidth;
    int64_t dheight;
    int has_time;
    int has_duration;
    int has_fps;
    int has_pause;
    int has_eof;
    int has_size;
    double audio_pts;
    int has_audio;
    /* mpv demuxer-start-time. has_demuxer_start is 1 only when the read
       succeeds and the value is finite. Existing fields stay in place. */
    double demuxer_start_time;
    int has_demuxer_start;
} mpv_shim_snapshot;

int mpv_shim_open(const char *path);
void mpv_shim_close(void);
const char *mpv_shim_open_error(void);

void *mpv_shim_create(void);
int mpv_shim_initialize(void *ctx);
void mpv_shim_destroy(void *ctx);

int mpv_shim_set_string(void *ctx, const char *name, const char *value);
int mpv_shim_set_option_string(void *ctx, const char *name, const char *value);
int mpv_shim_set_double(void *ctx, const char *name, double value);
int mpv_shim_set_flag(void *ctx, const char *name, int value);
int mpv_shim_command(void *ctx, const char *a0, const char *a1, const char *a2, const char *a3);

/* Diagnostic reads. Do not change playback. MPV_FORMAT_STRING is format 1.
   Writes "" on failure. Returns the mpv code, or a negative value if the
   symbol or arguments are missing. */
int mpv_shim_get_property_string(void *ctx, const char *name, char *out, int out_size);
int mpv_shim_set_property_string(void *ctx, const char *name, const char *value);

/* Wraps mpv_request_log_messages. Negative if the symbol is missing. */
int mpv_shim_request_log_messages(void *ctx, const char *min_level);

/* Filled when mpv_shim_poll sees MPV_EVENT_LOG_MESSAGE (event id 2).
   Valid until the next poll. Never NULL. */
const char *mpv_shim_last_log_prefix(void);
const char *mpv_shim_last_log_level(void);
const char *mpv_shim_last_log_text(void);

int mpv_shim_snapshot_get(void *ctx, mpv_shim_snapshot *out);
int mpv_shim_poll(void *ctx, double timeout, mpv_shim_event *out);

void *mpv_shim_render_create(void *ctx);
void mpv_shim_render_set_wakeup(void *rctx, void (*cb)(void *), void *user);
uint64_t mpv_shim_render_update(void *rctx);
int mpv_shim_render_sw(void *rctx, int w, int h, int stride, void *pixels);
void mpv_shim_render_report_swap(void *rctx);
void mpv_shim_render_free(void *rctx);

#endif
