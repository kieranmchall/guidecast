package com.kieranmchall.guidecast;

import java.util.function.LongConsumer;

/** Single owner on the platform thread. Losing focus invalidates input before release. */
final class PlaybackFocus {
    enum Result { GRANTED, DENIED, UNAVAILABLE, NATIVE_FAILURE, CLEANUP_PENDING, CLEANUP_FAILED }

    interface Platform {
        Result acquire(Runnable lost);
        void abandon();
    }

    enum Cleanup {
        CLEAN, PLAYER, PLATFORM, BOTH;

        boolean playerFailed() { return this == PLAYER || this == BOTH; }
        boolean platformFailed() { return this == PLATFORM || this == BOTH; }
    }

    final class Grant {
        private final long id;
        private Runnable release;
        private boolean active;

        private Grant(long id) { this.id = id; }

        boolean bind(Runnable action) {
            if (!active || release != null || action == null) return false;
            release = action;
            return true;
        }

        // Only this object can finish the current attempt. A callback from a
        // replaced player cannot retire another grant with the same numeric id.
        Cleanup finish() {
            if (!active || current != this) return null;
            return releaseCurrent();
        }

        private void revoke() {
            active = false;
            if (release != null) release.run();
        }
    }

    private final Platform platform;
    private final LongConsumer interrupted;
    private Grant current;
    private boolean foreground, failed, releasing;

    PlaybackFocus(Platform platform, LongConsumer interrupted) {
        this.platform = platform;
        this.interrupted = interrupted;
    }

    Grant grant(long id) {
        return current != null && current.active && current.id == id ? current : null;
    }

    void setForeground(boolean visible) {
        foreground = visible;
        if (!visible) lost(current);
    }

    Result acquire(long id) {
        if (id <= 0) return Result.NATIVE_FAILURE;
        if (!foreground) return Result.DENIED;
        if (releasing) return Result.CLEANUP_PENDING;
        if (current != null) abandon(current.id);
        if (failed) return Result.CLEANUP_FAILED;
        Grant next = new Grant(id);
        current = next;
        Result result;
        try {
            result = platform.acquire(() -> lost(next));
        } catch (RuntimeException error) {
            result = Result.NATIVE_FAILURE;
        }
        if (current != next) return Result.DENIED;
        next.active = result == Result.GRANTED;
        if (!next.active) abandon(id);
        return result;
    }

    void abandon(long id) {
        Grant old = current;
        if (old == null || old.id != id) return;
        releaseCurrent();
    }

    private Cleanup releaseCurrent() {
        Grant old = current;
        current = null;
        releasing = true;
        boolean player = false, audio = false;
        try {
            old.revoke();
        } catch (RuntimeException error) {
            player = true;
        }
        try {
            platform.abandon();
        } catch (RuntimeException error) {
            audio = true;
        }
        failed |= player || audio;
        releasing = false;
        if (player) return audio ? Cleanup.BOTH : Cleanup.PLAYER;
        return audio ? Cleanup.PLATFORM : Cleanup.CLEAN;
    }

    private void lost(Grant grant) {
        if (grant == null || current != grant) return;
        abandon(grant.id);
        interrupted.accept(grant.id);
    }

    void detach() { setForeground(false); }
}
