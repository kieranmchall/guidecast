// Link the production bridge to a controlled renderer for teardown only.
// The live decoder and moving-frame cases run in the neighbouring suites.
#include <assert.h>
#include <mpv/client.h>
#include <mpv/render.h>
#include <string.h>
#include <time.h>

enum Scenario { OPENING, ENDED, PLAYING, STALLED, REJECTED };
static enum Scenario scenario;
static int stops, waits, sleeps, draws, detached, destroyed;
static int64_t now;
static mpv_event event;

static int observe(mpv_handle *m, uint64_t id, const char *name, mpv_format format) {
    assert(!strcmp(name, "idle-active") && format == MPV_FORMAT_FLAG);
    event.reply_userdata = id;
    return 0;
}

static int fake_command(mpv_handle *m, uint64_t id, const char **args) {
    assert(!strcmp(args[0], "stop") && !args[1] && !detached);
    assert(++stops == 1);
    return scenario == REJECTED ? MPV_ERROR_COMMAND : 0;
}

static int64_t clock_us(mpv_handle *m) { return now; }

static int fake_sleep(const struct timespec *duration, struct timespec *remaining) {
    assert(!detached && sleeps < waits);
    assert(duration->tv_sec == 0 && duration->tv_nsec == 1000000);
    sleeps++;
    now += 1000;
    return 0;
}

static mpv_event *next_event(mpv_handle *m, double timeout) {
    assert(timeout == 0);
    if (!stops) return &event;
    assert(!detached && ++waits <= 51);
    static int idle;
    static mpv_event_property property = {
        .name = "idle-active", .format = MPV_FORMAT_FLAG, .data = &idle
    };
    // The core only becomes idle after the second requested frame.
    idle = scenario == PLAYING && draws == 2;
    event.event_id = scenario == PLAYING ? MPV_EVENT_PROPERTY_CHANGE : MPV_EVENT_NONE;
    event.data = &property;
    return &event;
}

static uint64_t update(mpv_render_context *ctx) {
    return draws < 2 ? MPV_RENDER_UPDATE_FRAME : 0;
}

static int fake_render(mpv_render_context *ctx, mpv_render_param *params) {
    int skip = 0, block = 1;
    for (; params->type; ++params) {
        if (params->type == MPV_RENDER_PARAM_SKIP_RENDERING) skip = *(int *)params->data;
        else if (params->type == MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME)
            block = *(int *)params->data;
        else assert(0);
    }
    assert(skip && !block && !detached && ++draws <= 2);
    return 0;
}

static void detach(mpv_render_context *ctx) { assert(++detached == 1); }
static void destroy(mpv_handle *m) { assert(detached && ++destroyed == 1); }

#define nanosleep fake_sleep
#define mpv_observe_property observe
#define mpv_command_async fake_command
#define mpv_get_time_us clock_us
#define mpv_wait_event next_event
#define mpv_render_context_update update
#define mpv_render_context_render fake_render
#define mpv_render_context_free detach
#define mpv_terminate_destroy destroy
#include "../src/bridge.c"

int main(void) {
    for (scenario = OPENING; scenario <= REJECTED; scenario++) {
        stops = waits = sleeps = draws = detached = destroyed = now = 0;
        Player *p = calloc(1, sizeof(*p));
        assert(p);
        p->mpv = (mpv_handle *)p;
        p->render = (mpv_render_context *)p;
        pthread_mutex_init(&p->lock, NULL);
        pthread_cond_init(&p->ready, NULL);
        if (scenario != OPENING) {
            event = (mpv_event){.event_id = MPV_EVENT_START_FILE};
            assert(gc_event(p) == 1);
        }
        if (scenario == ENDED) {
            mpv_event_end_file end = {.reason = MPV_END_FILE_REASON_EOF};
            event = (mpv_event){.event_id = MPV_EVENT_END_FILE, .data = &end};
            assert(gc_event(p) == 3);
        }
        gc_destroy(p);
        assert(detached && destroyed);
        assert(stops == (scenario != OPENING && scenario != ENDED));
        if (scenario == PLAYING) assert(draws == 2 && waits == 2 && !sleeps);
        else if (scenario == STALLED) assert(draws == 2 && sleeps == 50 && now == 50000);
        else assert(!draws && !waits && !sleeps);
    }
    return 0;
}
