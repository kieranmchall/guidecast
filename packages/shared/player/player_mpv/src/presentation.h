#pragma once
#include <mpv/render.h>
#include <stdint.h>

// Fixed codes shared with the private adapter diagnostics. No engine strings.
enum {
    GC_SOFTWARE = 0, GC_GPU = 1,
    GC_NO_REGISTRY = -1, GC_NO_GL = -2, GC_NO_TEXTURE = -3,
    GC_NO_RENDERER = -4, GC_NO_TARGET = -5, GC_RENDER_FAILED = -6
};
#ifdef __APPLE__
int gc_gpu_open(mpv_handle *mpv, void **state);
void gc_gpu_close(void *state);
int64_t gc_gpu_texture(void *state);
int64_t gc_gpu_consumed(void *state);
int gc_gpu_draw(void *state, int width, int height, int *fresh, int resized);
#endif
