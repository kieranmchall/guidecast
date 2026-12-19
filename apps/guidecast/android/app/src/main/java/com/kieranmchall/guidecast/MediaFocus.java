package com.kieranmchall.guidecast;

import java.util.function.LongConsumer;

/** One active media request. All calls, including Android callbacks, run on the main thread. */
final class MediaFocus {
    enum Result { GRANTED, DENIED, UNAVAILABLE, NATIVE_FAILURE }

    interface Platform {
        Result acquire(Runnable lost);
        void abandon();
    }

    private final Platform platform;
    private final LongConsumer interrupted;
    private long active;

    MediaFocus(Platform platform, LongConsumer interrupted) {
        this.platform = platform;
        this.interrupted = interrupted;
    }

    Result acquire(long id) {
        if (id <= 0) return Result.NATIVE_FAILURE;
        abandon(active);
        active = id;
        Result result;
        try {
            result = platform.acquire(() -> lost(id));
        } catch (RuntimeException unavailable) {
            result = Result.NATIVE_FAILURE;
        }
        if (id != active) return Result.DENIED;
        if (result != Result.GRANTED) abandon(id);
        return result;
    }

    void abandon(long id) {
        if (id == 0 || active != id) return;
        active = 0;
        try {
            platform.abandon();
        } catch (RuntimeException unavailable) {
            // Still invalidate late callbacks and stop the engine on loss.
        }
    }

    private void lost(long id) {
        if (id == 0 || active != id) return;
        abandon(id);
        interrupted.accept(id);
    }

    void detach() {
        lost(active);
    }
}
