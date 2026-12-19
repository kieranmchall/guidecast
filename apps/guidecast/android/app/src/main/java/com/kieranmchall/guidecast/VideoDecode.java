package com.kieranmchall.guidecast;

import java.io.IOException;
import java.util.ArrayDeque;
import java.util.function.Consumer;
import java.util.function.LongConsumer;
import java.util.function.LongSupplier;

/** One codec worker, ordered non-negative presentation timestamps.
 * Input, output submission and rendered pictures are distinct observations.
 */
final class VideoDecode {
    interface Codec {
        void open(LongConsumer rendered) throws IOException;
        boolean offer(byte[] data, long timeUs);
        boolean offerEnd();
        Output draw();
        void release();
    }

    // A decoder may flag the last picture itself or return a separate empty
    // end buffer. Zero is a valid picture timestamp.
    static final class Output {
        static final Output PENDING = new Output(-1, false);
        final long stamp;
        final boolean end;

        Output(long stamp, boolean end) {
            this.stamp = stamp;
            this.end = end;
        }
    }

    enum Failure {
        CODEC_UNAVAILABLE, CODEC_OPEN, CODEC_INPUT, CODEC_INPUT_TIMEOUT,
        CODEC_OUTPUT, CODEC_END_INPUT, CODEC_END_OUTPUT, CODEC_DRAIN_TIMEOUT, CODEC_RELEASE
    }

    static final int CAPACITY = 16;
    static final long LIMIT_NS = 2_000_000_000L;
    private final Codec codec;
    private final Runnable first;
    private final LongConsumer progress;
    private final Consumer<Failure> failure;
    private final LongSupplier now;
    private final ArrayDeque<Long> queued = new ArrayDeque<>(), pending = new ArrayDeque<>();
    private boolean opened, closed, submitted, blocked, finishing, sentEnd, sawEnd;
    private long input = -1, rendered = -1, since;

    VideoDecode(Codec codec, Runnable first, LongConsumer progress, Consumer<Failure> failure) {
        this(codec, first, progress, failure, System::nanoTime);
    }

    VideoDecode(Codec codec, Runnable first, LongConsumer progress,
                Consumer<Failure> failure, LongSupplier now) {
        this.codec = codec;
        this.first = first;
        this.progress = progress;
        this.failure = failure;
        this.now = now;
    }

    boolean closed() { return closed; }

    // The caller advances only on acceptance. Continue polling output under
    // backpressure, but never accumulate an unbounded timestamp history.
    boolean step(byte[] data, long timeUs) {
        if (closed || finishing) return false;
        Failure stage = Failure.CODEC_OPEN;
        try {
            if (!opened) {
                codec.open(this::onRendered);
                opened = true;
            }
            stage = Failure.CODEC_INPUT;
            if (timeUs <= input || data.length == 0) throw new IllegalArgumentException();
            if (blocked && now.getAsLong() - since >= LIMIT_NS) {
                return reject(Failure.CODEC_INPUT_TIMEOUT);
            }
            boolean accepted = queued.size() + pending.size() < CAPACITY && codec.offer(data, timeUs);
            if (accepted) {
                input = timeUs;
                queued.addLast(timeUs);
                blocked = false;
            } else if (!blocked) {
                blocked = true;
                since = now.getAsLong();
            }
            stage = Failure.CODEC_OUTPUT;
            drain();
            return accepted;
        } catch (IOException unavailable) {
            return reject(Failure.CODEC_UNAVAILABLE);
        } catch (RuntimeException error) {
            return reject(stage);
        }
    }

    // Pump without blocking the worker's rendered callbacks. Natural end
    // requires output EOS, a rendered final picture and successful release.
    boolean finish() {
        if (closed) return false;
        if (!finishing) {
            if (input < 0 || blocked) return reject(Failure.CODEC_END_INPUT);
            finishing = true;
            since = now.getAsLong();
        }
        if (now.getAsLong() - since >= LIMIT_NS) return reject(Failure.CODEC_DRAIN_TIMEOUT);
        Failure stage = Failure.CODEC_END_INPUT;
        try {
            if (!sentEnd) sentEnd = codec.offerEnd();
            stage = Failure.CODEC_END_OUTPUT;
            if (!sawEnd) drain();
        } catch (RuntimeException error) {
            return reject(stage);
        }
        if (!sawEnd || rendered != input) return false;
        return release();
    }

    private void drain() {
        Output output = codec.draw();
        if (output.stamp != -1) {
            if (queued.isEmpty() || output.stamp != queued.removeFirst()) {
                throw new IllegalStateException();
            }
            pending.addLast(output.stamp);
            if (!submitted) {
                submitted = true;
                first.run();
            }
        }
        if (output.end) {
            if (!sentEnd || !queued.isEmpty()) throw new IllegalStateException();
            sawEnd = true;
        }
    }

    private void onRendered(long timeUs) {
        if (!closed && timeUs > rendered && pending.contains(timeUs)) {
            while (!pending.isEmpty() && pending.peekFirst() <= timeUs) pending.removeFirst();
            rendered = timeUs;
            progress.accept(timeUs);
        }
    }

    private boolean reject(Failure reason) {
        failure.accept(reason);
        close();
        return false;
    }

    void close() {
        if (!closed) release();
    }

    private boolean release() {
        closed = true;
        queued.clear();
        pending.clear();
        try {
            codec.release();
            return true;
        } catch (RuntimeException error) {
            failure.accept(Failure.CODEC_RELEASE);
            return false;
        }
    }
}
