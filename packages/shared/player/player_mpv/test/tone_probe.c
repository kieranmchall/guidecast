// Compiled only by the synthetic test, never by the native asset hook.
// Feed the same generated movie to the real byte stream, command and decoder.
// The probe has no network input, recording path or audio device.
#include "../src/bridge.c"
#include <time.h>
#include <unistd.h>

static double metric(Player *player, const char *key) {
    mpv_node tags;
    if (mpv_get_property(player->mpv, "af-metadata/measure", MPV_FORMAT_NODE, &tags) < 0)
        return NAN;
    double result = NAN;
    if (tags.format == MPV_FORMAT_NODE_MAP) {
        mpv_node_list *map = tags.u.list;
        for (int i = 0; i < map->num; ++i) {
            if (!strcmp(map->keys[i], key) && map->values[i].format == MPV_FORMAT_STRING)
                result = strtod(map->values[i].u.string, NULL);
        }
    }
    mpv_free_node_contents(&tags);
    return result;
}

static int64_t milliseconds(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec * 1000 + t.tv_nsec / 1000000;
}

static int verify(Player *p, FILE *input) {
    // astats observes the samples flowing through mpv's current audio filter
    // chain. A track property change without a waveform change cannot pass.
    if (mpv_set_property_string(p->mpv, "af",
        "@measure:lavfi=[astats=metadata=1:reset=10]") < 0) return 4;
    unsigned char buf[65536], pixels[384 * 216 * 4];
    const int tracks[] = {1, 2, 1};
    const double tones[] = {330, 660, 330};
    const int64_t deadline = milliseconds() + 15000;
    int step = 0, started = 0;
    int64_t changed = 0, first = -1, last = -1;
    while (milliseconds() < deadline) {
        int64_t offset = gc_want(p);
        if (offset >= 0) {
            if (fseek(input, offset, SEEK_SET)) return 5;
            size_t n = fread(buf, 1, sizeof(buf), input);
            if (ferror(input)) return 5;
            gc_feed(p, offset, buf, (int)n);
        }
        int event;
        while ((event = gc_event(p)) != 0) {
            if (event < 0 || event == 3) return 6;
            if (event == 2) started = 1;
        }
        if (started && gc_draw(p, 384, 216, pixels, 0) < 0) return 7;
        usleep(5000);
        int64_t t = gc_status(p, 0);
        if (!started || t < 0 || t == last) continue;
        if (t + 125 < last) return 8;
        last = t;
        // Exclude the transition and require sustained matching samples.
        if (t - changed < 350) continue;
        double rate = metric(p, "lavfi.astats.1.Zero_crossings_rate");
        double level = metric(p, "lavfi.astats.1.RMS_level");
        // Each full cycle of the mono sine crosses zero twice.
        double frequency = rate * number(p, "audio-params/samplerate") / 2;
        if (gc_status(p, 2) != tracks[step] || !isfinite(level) || level < -35 ||
            !isfinite(frequency) || fabs(frequency - tones[step]) > 20) {
            first = -1;
            continue;
        }
        if (first < 0) first = t;
        if (t - first < 400) continue;
        if (++step == 3) return 0;
        if (gc_command(p, 2, tracks[step]) < 0) return 9;
        first = -1;
        changed = t;
    }
    return 10 + step;
}

int main(void) {
    FILE *input = fopen("movie.mp4", "rb");
    if (!input) return 2;
    fseek(input, 0, SEEK_END);
    const long length = ftell(input);
    int failure = 0;
    Player *p = gc_create(1, length, 1, GC_NO_REGISTRY, &failure);
    int result = p ? verify(p, input) : 3;
    if (p) gc_destroy(p);
    fclose(input);
    return result;
}
