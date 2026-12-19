package com.kieranmchall.guidecast;

import java.util.function.Consumer;
import java.util.function.LongConsumer;
import java.util.function.Predicate;

/** Single owner on the platform thread. Losing focus invalidates input before release. */
final class PlaybackFocus {
    enum Result { GRANTED, DENIED, UNAVAILABLE, NATIVE_FAILURE, CLEANUP_PENDING, CLEANUP_FAILED }

    interface Platform {
        Result acquire(Runnable lost);
        void abandon();
    }

    static void checkAbandon(int result, int granted) {
        if (result != granted) throw new IllegalStateException("TVM-ABANDON");
    }

    enum Cleanup {
        CLEAN, PLAYER, PLATFORM, BOTH, TEXTURE, PLAYER_TEXTURE, PLATFORM_TEXTURE, ALL;

        boolean playerFailed() {
            return this == PLAYER || this == BOTH || this == PLAYER_TEXTURE || this == ALL;
        }
        boolean platformFailed() {
            return this == PLATFORM || this == BOTH || this == PLATFORM_TEXTURE || this == ALL;
        }
        boolean textureFailed() {
            return this == TEXTURE || this == PLAYER_TEXTURE || this == PLATFORM_TEXTURE || this == ALL;
        }
    }

    final class Grant {
        private final long id;
        private Runnable release, releaseOutput;
        private boolean active;

        private Grant(long id) { this.id = id; }

        // Platform-thread dispatch must check object identity, even when
        // an earlier attempt used the same wire id.
        long activeId() { return active && current == this && foreground ? id : -1; }

        boolean bind(Runnable action) { return bind(action, null); }

        boolean bind(Runnable action, Runnable output) {
            if (!active || release != null || action == null) return false;
            release = action;
            releaseOutput = output;
            return true;
        }

        // Only this object can finish the current attempt. A callback from a
        // replaced player cannot retire another grant with the same numeric id.
        Cleanup finish() {
            if (!active || current != this) return null;
            return releaseCurrent();
        }

        // Media3 queues nested listener events. Close the input immediately
        // but wait until the event dispatch finishes to release the engine.
        void finishLater(Runnable cancel, Predicate<Runnable> post, Consumer<Cleanup> done) {
            if (!active || current != this) return;
            current = null;
            active = false;
            releasing = true;
            cancel.run();
            if (!post.test(() -> done.accept(cleanup(this, false)))) {
                // A stopped looper cannot prove successful player shutdown.
                done.accept(cleanup(this, true));
            }
        }

        private void revoke() {
            active = false;
            if (release != null) release.run();
        }
    }

    private final Platform platform;
    private final LongConsumer interrupted;
    private Grant current;
    private boolean foreground, releasing;
    private Cleanup blocked = Cleanup.CLEAN;

    Cleanup blockedCleanup() { return blocked; }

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
        if (blocked != Cleanup.CLEAN) return Result.CLEANUP_FAILED;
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
        return cleanup(old, false);
    }

    private Cleanup cleanup(Grant old, boolean player) {
        boolean audio = false;
        try {
            old.revoke();
        } catch (RuntimeException error) {
            player = true;
        }
        // The producer must outlive the player's use of its surface. Still
        // release it and abandon focus after a player shutdown failure.
        boolean texture = false;
        try {
            if (old.releaseOutput != null) old.releaseOutput.run();
        } catch (RuntimeException error) {
            texture = true;
        }
        try {
            platform.abandon();
        } catch (RuntimeException error) {
            audio = true;
        }
        // A silent cancellation may have no command or terminal reply.
        // Retain every failed release for the next foreground acquisition.
        if (texture) {
            if (player) blocked = audio ? Cleanup.ALL : Cleanup.PLAYER_TEXTURE;
            else blocked = audio ? Cleanup.PLATFORM_TEXTURE : Cleanup.TEXTURE;
        } else if (player) {
            blocked = audio ? Cleanup.BOTH : Cleanup.PLAYER;
        } else if (audio) {
            blocked = Cleanup.PLATFORM;
        }
        releasing = false;
        return blocked;
    }

    private void lost(Grant grant) {
        if (grant == null || current != grant) return;
        abandon(grant.id);
        interrupted.accept(grant.id);
    }

    void detach() { setForeground(false); }
}
