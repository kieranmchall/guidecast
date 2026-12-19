#pragma once
#include <mpv/render.h>
#include <stdint.h>

// Fixed codes shared with the private adapter diagnostics. No engine strings.
enum {
    GC_SOFTWARE = 0, GC_GPU = 1,
    GC_NO_REGISTRY = -1, GC_NO_GL = -2, GC_NO_TEXTURE = -3,
    GC_NO_RENDERER = -4, GC_NO_TARGET = -5, GC_RENDER_FAILED = -6
};

// A video output waiting for a draw can delay context destruction by
// hundreds of milliseconds. Only its owning thread can service the request.
static inline void gc_discard_update(mpv_render_context *render) {
    if (!(mpv_render_context_update(render) & MPV_RENDER_UPDATE_FRAME)) return;
    int skip = 1, block = 0;
    mpv_render_param params[] = {
        {MPV_RENDER_PARAM_SKIP_RENDERING, &skip},
        {MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME, &block}, {0}
    };
    mpv_render_context_render(render, params);
}

#ifdef __APPLE__
int gc_gpu_open(mpv_handle *mpv, void **state);
void gc_gpu_drain(void *state);
void gc_gpu_close(void *state);
int64_t gc_gpu_texture(void *state);
int64_t gc_gpu_consumed(void *state);
int gc_gpu_draw(void *state, int width, int height, int *fresh, int resized);
#endif
