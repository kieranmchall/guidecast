// One libmpv instance per tune. Only this private stream may supply bytes.
// libmpv never receives a provider location or a provider playlist.
// Request the nanosleep declaration when compiling in strict C11 mode.
#if defined(__STRICT_ANSI__) && !defined(_POSIX_C_SOURCE)
#define _POSIX_C_SOURCE 200809L
#endif
#include <mpv/client.h>
#include "presentation.h"
#include <mpv/stream_cb.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#define API __attribute__((visibility("default")))
#define CAPACITY (512 * 1024)
#define SEEK_REPLY 1u
#define STOP_REPLY 2u
#define SWITCHED_TO_SOFTWARE 2

typedef struct {
    mpv_handle *mpv;
    mpv_render_context *render;
    void *gpu;
    int presentation;
    atomic_bool redraw;
    pthread_mutex_t lock;
    pthread_cond_t ready;
    int closed, eof, opened, fresh_frame, active_file;
    int64_t length, offset;
    size_t start, count;
    uint8_t bytes[CAPACITY];
} Player;

static void cancel(void *cookie) {
    Player *p = cookie;
    pthread_mutex_lock(&p->lock);
    p->closed = 1;
    pthread_cond_broadcast(&p->ready);
    pthread_mutex_unlock(&p->lock);
}

static int64_t read_bytes(void *cookie, char *out, uint64_t length) {
    Player *p = cookie;
    pthread_mutex_lock(&p->lock);
    while (!p->closed && !p->eof && !p->count)
        pthread_cond_wait(&p->ready, &p->lock);
    if (p->closed) {
        pthread_mutex_unlock(&p->lock);
        return -1;
    }
    size_t n = CAPACITY - p->start;
    if (n > p->count) n = p->count;
    if (n > length) n = length;
    memcpy(out, p->bytes + p->start, n);
    p->start = (p->start + n) % CAPACITY;
    p->count -= n;
    p->offset += n;
    pthread_mutex_unlock(&p->lock);
    return n;
}

static int64_t size_bytes(void *cookie) { return ((Player *)cookie)->length; }

static int64_t seek_bytes(void *cookie, int64_t offset) {
    Player *p = cookie;
    if (offset < 0 || offset > p->length) return MPV_ERROR_UNSUPPORTED;
    pthread_mutex_lock(&p->lock);
    if (p->offset != offset) {
        p->start = p->count = p->eof = 0;
        p->offset = offset;
    }
    pthread_mutex_unlock(&p->lock);
    return offset;
}

static int open_stream(void *cookie, char *uri, mpv_stream_cb_info *info) {
    Player *p = cookie;
    if (strcmp(uri, "guidecast://input") || p->opened) return MPV_ERROR_LOADING_FAILED;
    p->opened = 1;
    info->cookie = p;
    info->read_fn = read_bytes;
    info->close_fn = cancel;
    info->cancel_fn = cancel;
    if (p->length > 0) {
        info->seek_fn = seek_bytes;
        info->size_fn = size_bytes;
    }
    return 0;
}

// A seek can race a network read. Never accept bytes at the wrong offset.
API int64_t gc_want(Player *p) {
    pthread_mutex_lock(&p->lock);
    int64_t offset = p->closed || p->eof || p->count == CAPACITY
                         ? -1 : p->offset + (int64_t)p->count;
    pthread_mutex_unlock(&p->lock);
    return offset;
}

API int gc_feed(Player *p, int64_t offset, uint8_t *data, int length) {
    pthread_mutex_lock(&p->lock);
    int n = 0;
    if (!p->closed && p->offset + (int64_t)p->count == offset) {
        size_t pos = (p->start + p->count) % CAPACITY;
        n = CAPACITY - p->count;
        if (n > CAPACITY - pos) n = CAPACITY - pos;
        if (n > length) n = length;
        if (n) memcpy(p->bytes + pos, data, n);
        if (!length) p->eof = 1;
        p->count += n;
        pthread_cond_signal(&p->ready);
    }
    pthread_mutex_unlock(&p->lock);
    return n;
}

static void redraw(void *cookie) {
    atomic_store(&((Player *)cookie)->redraw, 1);
}

// Stop is synchronous from the host's perspective. Request it before
// detaching the renderer so the video thread can finish queued draws.
// The deadline limits only waiting for the idle event. Never abandon the join,
// free a live callback cookie or overlap this player with the next one.
static void drain_output(Player *p) {
    if (!p->active_file || (!p->render && !p->gpu)) return;
    const char *stop[] = {"stop", NULL};
    if (mpv_observe_property(p->mpv, STOP_REPLY, "idle-active", MPV_FORMAT_FLAG) < 0 ||
        mpv_command_async(p->mpv, STOP_REPLY, stop) < 0) return;
#ifdef __APPLE__
    if (p->gpu) gc_gpu_drain(p->gpu);
#endif
    int64_t start = mpv_get_time_us(p->mpv);
    while (mpv_get_time_us(p->mpv) - start < 50000) {
        if (p->render) gc_discard_update(p->render);
        // Render threads may only poll libmpv with a zero timeout.
        // Yield independently on an empty queue, without holding any lock.
        mpv_event *event = mpv_wait_event(p->mpv, 0);
        if (event->event_id == MPV_EVENT_NONE) {
            const struct timespec delay = {0, 1000000};
            nanosleep(&delay, NULL);
            continue;
        }
        if (event->event_id == MPV_EVENT_SHUTDOWN ||
            event->event_id == MPV_EVENT_QUEUE_OVERFLOW) return;
        if (event->event_id != MPV_EVENT_PROPERTY_CHANGE &&
            event->event_id != MPV_EVENT_COMMAND_REPLY) continue;
        if (event->reply_userdata != STOP_REPLY) continue;
        if (event->error < 0) return;
        if (event->event_id == MPV_EVENT_PROPERTY_CHANGE) {
            mpv_event_property *property = event->data;
            if (property->format == MPV_FORMAT_FLAG && property->data &&
                *(int *)property->data) return;
        }
    }
}

API void gc_destroy(Player *p) {
    cancel(p);
    drain_output(p);
#ifdef __APPLE__
    if (p->gpu) gc_gpu_close(p->gpu);
#endif
    if (p->render) mpv_render_context_free(p->render);
    if (p->mpv) mpv_terminate_destroy(p->mpv);
    pthread_cond_destroy(&p->ready);
    pthread_mutex_destroy(&p->lock);
    free(p);
}

static int software_output(Player *p) {
    mpv_render_param params[] = {
        {MPV_RENDER_PARAM_API_TYPE, MPV_RENDER_API_TYPE_SW}, {0}
    };
    if (mpv_render_context_create(&p->render, p->mpv, params) < 0) return 0;
    mpv_render_context_set_update_callback(p->render, redraw, p);
    return 1;
}

API Player *gc_create(int format, int64_t length, int silent, int prior_failure, int *failure) {
    *failure = 0;
    static const char *const formats[] = {"mpegts", "mov", "matroska"};
    if (format < 0 || format > 2) return NULL;
    Player *p = calloc(1, sizeof(Player));
    if (!p) return NULL;
    pthread_mutex_init(&p->lock, NULL);
    pthread_cond_init(&p->ready, NULL);
    atomic_init(&p->redraw, 0);
    p->length = length;
    mpv_handle *m = p->mpv = mpv_create();
    if (!m) goto error;
    const char *options[][2] = {
        {"config", "no"}, {"load-scripts", "no"}, {"ytdl", "no"},
        {"terminal", "no"}, {"msg-level", "all=no"}, {"osc", "no"},
        {"input-default-bindings", "no"}, {"input-vo-keyboard", "no"},
        {"sub-auto", "no"}, {"audio-file-auto", "no"}, {"sid", "no"},
        {"autoload-files", "no"}, {"cache-on-disk", "no"},
        {"ordered-chapters", "no"}, {"access-references", "no"},
        {"demuxer", "lavf"}, {"demuxer-lavf-format", formats[format]},
        {"demuxer-lavf-o", "protocol_whitelist=guidecast"},
        // The drawing target already has the selected display aspect. Fit
        // the complete picture first, then compose subtitles at square pixels.
        {"vo", "libmpv"}, {"hwdec", "auto-copy"}, {"keepaspect", "no"},
#ifdef __APPLE__
        // The focused host owns both idle requests. Decode can continue
        // behind another app and must not independently keep the Mac awake.
        {"stop-screensaver", "no"},
#endif
        {"keep-open", "no"}, {"idle", "yes"}
    };
    for (size_t i = 0; i < sizeof(options)/sizeof(options[0]); i++)
        if (mpv_set_option_string(m, options[i][0], options[i][1]) < 0) goto error;
    if (silent && mpv_set_option_string(m, "ao", "null") < 0) goto error;
    if (mpv_initialize(m) < 0 ||
        mpv_stream_cb_add_ro(m, "guidecast", p, open_stream) < 0) goto error;
#ifdef __APPLE__
    // If context loss disabled the only track, the last tune ended before
    // software presentation could start. Allow a single user-initiated retry.
    p->presentation = prior_failure < 0 ? prior_failure : gc_gpu_open(m, &p->gpu);
#endif
    if (!p->gpu && !software_output(p)) {
        *failure = p->presentation < 0 ? p->presentation : GC_NO_RENDERER;
        goto error;
    }
    const char *command[] = {"loadfile", "guidecast://input", NULL};
    if (mpv_command_async(m, 0, command) < 0) goto error;
    return p;
error:
    gc_destroy(p);
    return NULL;
}

// Only numeric status and track IDs cross this boundary.
API int gc_event(Player *p) {
    while (1) {
        mpv_event *event = mpv_wait_event(p->mpv, 0);
        if (event->event_id == MPV_EVENT_END_FILE || event->event_id == MPV_EVENT_SHUTDOWN)
            p->active_file = 0;
        // Queueing a seek does not prove that the player accepted it.
        if (event->event_id == MPV_EVENT_COMMAND_REPLY &&
            event->reply_userdata == SEEK_REPLY)
            return event->error < 0 ? -2 : 4;
        if (event->error < 0) return -1;
        switch (event->event_id) {
        case MPV_EVENT_NONE: return 0;
        case MPV_EVENT_START_FILE: p->active_file = 1; return 1;
        case MPV_EVENT_PLAYBACK_RESTART: return 2;
        case MPV_EVENT_END_FILE:
            return ((mpv_event_end_file *)event->data)->reason == MPV_END_FILE_REASON_EOF ? 3 : -1;
        case MPV_EVENT_SHUTDOWN:
        case MPV_EVENT_QUEUE_OVERFLOW: return -1;
        default: break;
        }
    }
}

static int64_t number(Player *p, const char *name) {
    int64_t value;
    return mpv_get_property(p->mpv, name, MPV_FORMAT_INT64, &value) < 0 ? -1 : value;
}

static int flag(Player *p, const char *name) {
    int value = 0;
    return mpv_get_property(p->mpv, name, MPV_FORMAT_FLAG, &value) >= 0 && value;
}

// Return a fixed ID only. Never expose raw decoder strings to Dart.
static int video_codec(Player *p) {
    static const char *const known[] = {
        "h264", "hevc", "av1", "vp9", "vp8", "mpeg2video", "mpeg4",
        "mpeg1video", "vc1", "theora"
    };
    char *s = mpv_get_property_string(p->mpv, "video-format");
    if (!s) return 0;
    int result = 0;
    for (size_t i = 0; i < sizeof(known) / sizeof(*known); ++i) {
        if (strcmp(s, known[i]) == 0) {
            result = (int)i + 1;
            break;
        }
    }
    mpv_free(s);
    return result;
}

API double gc_frame_rate(Player *p) {
    double fps;
    return mpv_get_property(p->mpv, "container-fps", MPV_FORMAT_DOUBLE, &fps) < 0
           ? 0 : fps;
}

API int64_t gc_status(Player *p, int key) {
    switch (key) {
    case 0: {
        double t;
        return mpv_get_property(p->mpv, "time-pos", MPV_FORMAT_DOUBLE, &t) < 0
                   ? -1 : (int64_t)(t * 1000);
    }
    case 1: return flag(p, "pause") ? 1 : flag(p, "paused-for-cache") ? 2 : 0;
    case 2: return number(p, "aid");
    case 3: return number(p, "sid");
    case 4: return flag(p, "seekable");
    case 5: {
        char *s = mpv_get_property_string(p->mpv, "hwdec-current");
        int enabled = s && s[0] && strcmp(s, "no");
        mpv_free(s);
        return enabled;
    }
    case 6: return number(p, "dwidth");
    case 7: return number(p, "dheight");
    case 8: return number(p, "track-list/count");
    case 9: return number(p, "width");
    case 10: return number(p, "height");
    case 11: return video_codec(p);
    case 12: return p->fresh_frame;
    case 20: return p->presentation;
#ifdef __APPLE__
    case 21: return p->gpu ? gc_gpu_texture(p->gpu) : 0;
    case 22: return p->gpu ? gc_gpu_consumed(p->gpu) : 0;
#endif
    case 13: {
        double duration;
        if (mpv_get_property(p->mpv, "duration", MPV_FORMAT_DOUBLE, &duration) < 0 ||
            !isfinite(duration) || duration <= 0 || duration >= (double)INT64_MAX / 1000.0)
            return -1;
        return (int64_t)(duration * 1000);
    }
    default: return -1;
    }
}

API int gc_track(Player *p, int index) {
    char name[64];
    snprintf(name, sizeof(name), "track-list/%d/type", index);
    char *type = mpv_get_property_string(p->mpv, name);
    if (!type) return 0;
    int sign = !strcmp(type, "audio") ? 1 : !strcmp(type, "sub") ? -1 : 0;
    mpv_free(type);
    snprintf(name, sizeof(name), "track-list/%d/id", index);
    int64_t id = number(p, name);
    return id > 0 ? sign * id : 0;
}

// Do not expose arbitrary tags, titles or paths to the presentation layer.
// The table indices correspond to the fixed labels in the Dart adapter.
API int gc_language(Player *p, int index) {
    static const char *const codes[][3] = {
        {"en", "eng"}, {"fr", "fra", "fre"}, {"es", "spa"},
        {"de", "deu", "ger"}, {"it", "ita"}, {"pt", "por"},
        {"ja", "jpn"}, {"ko", "kor"}, {"zh", "zho", "chi"},
        {"hi", "hin"}, {"ar", "ara"}, {"nl", "nld", "dut"},
        {"pl", "pol"}, {"ru", "rus"}, {"cy", "cym", "wel"},
        {"ga", "gle"}, {"gd", "gla"}, {"tr", "tur"}
    };
    char name[64];
    snprintf(name, sizeof(name), "track-list/%d/lang", index);
    char *lang = mpv_get_property_string(p->mpv, name);
    if (!lang) return 0;
    int result = 0;
    for (size_t i = 0; i < sizeof(codes) / sizeof(codes[0]); i++) {
        for (size_t j = 0; j < 3 && codes[i][j]; j++) {
            if (!strcmp(lang, codes[i][j])) result = (int)i + 1;
        }
    }
    mpv_free(lang);
    return result;
}

// A stable, non-security FNV-1a fingerprint of embedded stream metadata.
// Never return untrusted text. Exclude mutable selection/default flags,
// player IDs and stream order. Bound each tag and separate adjacent fields.
API int64_t gc_track_identity(Player *p, int index) {
    static const char *const fields[] = {
        "lang", "title", "codec", "demux-channel-count", "demux-samplerate",
        "forced", "hearing-impaired", "visual-impaired"
    };
    uint64_t hash = UINT64_C(14695981039346656037);
    const uint64_t prime = UINT64_C(1099511628211);
    for (size_t i = 0; i < sizeof(fields) / sizeof(fields[0]); ++i) {
        char name[64];
        snprintf(name, sizeof(name), "track-list/%d/%s", index, fields[i]);
        char *value = mpv_get_property_string(p->mpv, name);
        for (size_t j = 0; value && j < 1024 && value[j]; ++j)
            hash = (hash ^ (unsigned char)value[j]) * prime;
        hash *= prime;
        mpv_free(value);
    }
    return (int64_t)(hash & INT64_MAX);
}

API int gc_command(Player *p, int op, int64_t value) {
    char arg[48];
    if (op == 0) return mpv_set_property_string(p->mpv, "pause", value ? "yes" : "no");
    if (op == 1) {
        snprintf(arg, sizeof(arg), "%.3f", value / 1000.0);
        const char *cmd[] = {"seek", arg, "absolute+exact", NULL};
        return mpv_command_async(p->mpv, SEEK_REPLY, cmd);
    }
    snprintf(arg, sizeof(arg), "%lld", (long long)value);
    if (op == 4) return mpv_set_property_string(p->mpv, "sub-pos", arg);
    return mpv_set_property_string(p->mpv, op == 2 ? "aid" : "sid", value ? arg : "no");
}

API int gc_draw(Player *p, int w, int h, uint8_t *pixels, int resized) {
#ifdef __APPLE__
    if (p->gpu) {
        int result = gc_gpu_draw(p->gpu, w, h, &p->fresh_frame, resized);
        if (result >= 0) return result;
        // Removing the libmpv renderer disables video. Re-select the track
        // once on the same input, with no second provider request.
        int64_t track = number(p, "vid");
        p->presentation = result;
        gc_gpu_close(p->gpu);
        p->gpu = NULL;
        if (track <= 0 || !software_output(p) ||
            mpv_set_property_async(p->mpv, 0, "vid", MPV_FORMAT_INT64, &track) < 0)
            return -1;
        return SWITCHED_TO_SOFTWARE;
    }
#endif
    if (!pixels) return -1;
    // A paused frame has no next update. Redraw it at the new aspect.
    int pending = atomic_exchange(&p->redraw, 0);
    if (!pending && !resized) return 0;
    if (!(mpv_render_context_update(p->render) & MPV_RENDER_UPDATE_FRAME) && !resized) return 0;
    mpv_render_frame_info frame = {0};
    mpv_render_param info = {MPV_RENDER_PARAM_NEXT_FRAME_INFO, &frame};
    p->fresh_frame = mpv_render_context_get_info(p->render, info) >= 0 &&
        (frame.flags & MPV_RENDER_FRAME_INFO_PRESENT) &&
        !(frame.flags & (MPV_RENDER_FRAME_INFO_REDRAW | MPV_RENDER_FRAME_INFO_REPEAT));
    size_t stride = (size_t)w * 4;
    int size[] = {w, h}, block = 0;
    mpv_render_param params[] = {
        {MPV_RENDER_PARAM_SW_SIZE, size}, {MPV_RENDER_PARAM_SW_FORMAT, "rgb0"},
        {MPV_RENDER_PARAM_SW_STRIDE, &stride}, {MPV_RENDER_PARAM_SW_POINTER, pixels},
        {MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME, &block}, {0}
    };
    if (mpv_render_context_render(p->render, params) < 0) return -1;
    for (size_t i = 3; i < stride * h; i += 4) pixels[i] = 255;
    return 1;
}
