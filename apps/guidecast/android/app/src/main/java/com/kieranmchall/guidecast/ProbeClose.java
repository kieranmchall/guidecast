package com.kieranmchall.guidecast;

import java.util.concurrent.atomic.AtomicReference;
import java.util.function.BiConsumer;
import java.util.function.Consumer;

/** One probe session. Close and replies belong to the platform thread.
 * A worker must latch a release failure before the next queued binding runs.
 */
final class ProbeClose {
    final long id;
    private final AtomicReference<String> failure = new AtomicReference<>();
    private final BiConsumer<ProbeClose, String> notifyFailure;
    private boolean closing;
    private String outcome;
    private Consumer<String> waiter;

    ProbeClose(long id, BiConsumer<ProbeClose, String> notifyFailure) {
        this.id = id;
        this.notifyFailure = notifyFailure;
    }

    boolean healthy() {
        return failure.get() == null;
    }

    // Called on the serial codec worker, after earlier unbinds have returned.
    // The platform thread may still be waiting to receive their errors.
    void runBinding(Runnable work) {
        if (healthy()) work.run();
    }

    boolean reusable() {
        return healthy() && "RELEASED".equals(outcome);
    }

    void await(Consumer<String> reply) {
        if (outcome != null) reply.accept(outcome);
        else if (waiter == null) waiter = reply;
        else reply.accept("CLOSE_PENDING");
    }

    void releaseFailed() {
        fail("CODEC_RELEASE");
    }

    void audioReleaseFailed() {
        fail("AUDIO_RELEASE");
    }

    void extractReleaseFailed() {
        fail("EXTRACT_RELEASE");
    }

    private void fail(String reason) {
        if (failure.compareAndSet(null, reason)) notifyFailure.accept(this, reason);
    }

    // Queue a barrier after every codec release, including any earlier unbind
    // during surface replacement. Its callback returns to the platform queue.
    void begin(Consumer<Runnable> enqueueBarrier, Consumer<Runnable> deadline) {
        if (closing) return;
        closing = true;
        enqueueBarrier.accept(() -> {
            String reason = failure.get();
            finish(reason == null ? "RELEASED" : reason);
        });
        if (outcome == null) deadline.accept(() -> finish("CODEC_RELEASE_TIMEOUT"));
    }

    void detach() {
        finish("CODEC_DETACHED");
    }

    private void finish(String result) {
        if (outcome != null) return;
        outcome = result;
        Consumer<String> reply = waiter;
        waiter = null;
        if (reply != null) reply.accept(result);
    }
}
