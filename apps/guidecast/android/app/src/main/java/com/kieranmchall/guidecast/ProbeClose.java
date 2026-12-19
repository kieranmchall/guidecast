package com.kieranmchall.guidecast;

import java.util.function.Consumer;

/** One probe session. All methods are platform-thread only. Keep the result
 * for a close request arriving after backgrounding or automatic shutdown.
 */
final class ProbeClose {
    final long id;
    private boolean failed, extractFailed, closing;
    private String outcome;
    private Consumer<String> waiter;

    ProbeClose(long id) {
        this.id = id;
    }

    boolean reusable() {
        return "RELEASED".equals(outcome);
    }

    void await(Consumer<String> reply) {
        if (outcome != null) reply.accept(outcome);
        else if (waiter == null) waiter = reply;
        else reply.accept("CLOSE_PENDING");
    }

    void releaseFailed() {
        failed = true;
    }

    void extractReleaseFailed() {
        extractFailed = true;
    }

    // Queue a barrier after every codec release, including any earlier unbind
    // during surface replacement. Its callback returns to the platform queue.
    void begin(Consumer<Runnable> enqueueBarrier, Consumer<Runnable> deadline) {
        if (closing) return;
        closing = true;
        enqueueBarrier.accept(() -> finish(extractFailed ? "EXTRACT_RELEASE"
                : failed ? "CODEC_RELEASE" : "RELEASED"));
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
