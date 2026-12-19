package com.kieranmchall.guidecast;

import java.util.function.LongConsumer;

/** One active media request. All calls, including Android callbacks, run on the main thread. */
final class MediaFocus {
    interface Platform {
        boolean acquire(Runnable lost);
        void abandon();
    }

    private final Platform platform;
    private final LongConsumer interrupted;
    private long active;

    MediaFocus(Platform platform, LongConsumer interrupted) {
        this.platform = platform;
        this.interrupted = interrupted;
    }

    boolean acquire(long id) {
        if (id <= 0) return false;
        abandon(active);
        active = id;
        try {
            if (platform.acquire(() -> lost(id)) && id == active) return true;
        } catch (RuntimeException unavailable) {
            // Return only the grant decision across the boundary.
        }
        abandon(id);
        return false;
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
