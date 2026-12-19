package com.kieranmchall.guidecast;

import java.io.IOException;
import java.util.ArrayDeque;
import java.util.function.Consumer;
import java.util.function.LongConsumer;

/** Drives a bounded, silent sequence of elementary frames on a single codec thread.
 * Submission and rendering to the output surface are separate observations.
 */
final class VideoDecode {
    interface Codec {
        void open(LongConsumer rendered) throws IOException;
        boolean offer(byte[] data, long timeUs);
        // Return the timestamp of a buffer released to the surface, or zero if pending.
        long draw();
        void release();
    }

    enum Failure { CODEC_UNAVAILABLE, CODEC_OPEN, CODEC_INPUT, CODEC_OUTPUT, CODEC_RELEASE }

    private final Codec codec;
    private final Runnable first;
    private final LongConsumer progress;
    private final Consumer<Failure> failure;
    // Only acknowledge timestamps actually released to this surface. The
    // bounded probe can receive delayed or batched render notifications.
    private final ArrayDeque<Long> pending = new ArrayDeque<>();
    private boolean opened, closed;
    private long input, submitted, rendered;

    VideoDecode(Codec codec, Runnable first, LongConsumer progress, Consumer<Failure> failure) {
        this.codec = codec;
        this.first = first;
        this.progress = progress;
        this.failure = failure;
    }

    // All timestamps must be positive and strictly increasing. Retry the same
    // access unit if the decoder is busy, draining output on every turn.
    boolean step(byte[] data, long timeUs) {
        if (closed) return false;
        Failure stage = Failure.CODEC_OPEN;
        try {
            if (!opened) {
                codec.open(this::onRendered);
                opened = true;
            }
            stage = Failure.CODEC_INPUT;
            if (timeUs <= input) throw new IllegalArgumentException();
            boolean accepted = codec.offer(data, timeUs);
            if (accepted) input = timeUs;
            stage = Failure.CODEC_OUTPUT;
            long stamp = codec.draw();
            if (stamp != 0) {
                if (stamp <= submitted || stamp > input) throw new IllegalStateException();
                boolean initial = submitted == 0;
                submitted = stamp;
                pending.addLast(stamp);
                if (initial) first.run();
            }
            return accepted;
        } catch (IOException unavailable) {
            failure.accept(Failure.CODEC_UNAVAILABLE);
        } catch (RuntimeException error) {
            failure.accept(stage);
        }
        close();
        return false;
    }

    private void onRendered(long timeUs) {
        if (!closed && timeUs > rendered && pending.contains(timeUs)) {
            while (!pending.isEmpty() && pending.peekFirst() <= timeUs) pending.removeFirst();
            rendered = timeUs;
            progress.accept(timeUs);
        }
    }

    void close() {
        if (closed) return;
        closed = true;
        pending.clear();
        try {
            codec.release();
        } catch (RuntimeException error) {
            failure.accept(Failure.CODEC_RELEASE);
        }
    }
}
