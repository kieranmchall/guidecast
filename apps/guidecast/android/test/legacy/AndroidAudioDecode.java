package com.kieranmchall.guidecast;

import android.media.AudioFormat;
import android.media.MediaCodec;
import android.media.MediaFormat;
import android.os.Handler;
import java.nio.ByteBuffer;
import java.util.EnumMap;
import java.util.EnumSet;
import java.util.function.Consumer;
import java.util.function.LongSupplier;

/** Output half of a started synchronous audio decoder. The native input
 * owner uses the same serial worker and keeps it alive through completion.
 * No caller-supplied bytes, source addresses or Flutter messages here.
 */
final class AndroidAudioDecode implements Runnable {
    enum Binding { STARTED, STALE_GRANT, ALREADY_BOUND, WORKER_UNAVAILABLE }
    enum Failure {
        AUDIO_DEQUEUE, AUDIO_OUTPUT_TIMEOUT, AUDIO_FORMAT, AUDIO_MIME, AUDIO_ENCODING,
        AUDIO_RATE_CHANGE, AUDIO_CHANNEL_CHANGE, AUDIO_SIZE, AUDIO_BUFFER,
        AUDIO_BUFFER_RELEASE, AUDIO_WORKER, AUDIO_CODEC_RELEASE
    }
    enum Cause { RECLAIMED, INSUFFICIENT_RESOURCE, UNKNOWN, TRANSIENT, RECOVERABLE }
    enum State { ENDED, CANCELLED, FAILED }

    static final class Result {
        final State state;
        final EnumSet<Failure> decoder;
        final EnumSet<PcmOutput.Failure> device;
        final EnumMap<Failure, EnumSet<Cause>> causes;

        Result(boolean ended, EnumSet<Failure> decoder, EnumSet<PcmOutput.Failure> device,
                EnumMap<Failure, EnumSet<Cause>> causes) {
            this.decoder = decoder.clone();
            this.causes = new EnumMap<>(causes);
            this.device = device;
            state = !decoder.isEmpty() || !device.isEmpty() ? State.FAILED
                    : ended ? State.ENDED : State.CANCELLED;
        }
    }

    private static final int POLL_MS = 5;
    // A quarter second at the highest supported stereo PCM16 rate.
    private static final int MAX_PACKET_BYTES = 48000 * 2 * 2 / 4;
    private final MediaCodec codec;
    private final MediaCodec.BufferInfo info = new MediaCodec.BufferInfo();
    private final Handler worker;
    private final LongSupplier now;
    private final Consumer<Result> done;
    private final EnumSet<Failure> failures = EnumSet.noneOf(Failure.class);
    private final EnumMap<Failure, EnumSet<Cause>> causes = new EnumMap<>(Failure.class);
    private PcmOutput output;
    private int index = -1, rate, channels;
    private ByteBuffer pending;
    private long since;
    private boolean draining, closed;
    private volatile boolean cancelled, released, releaseFailed;

    AndroidAudioDecode(MediaCodec codec, Handler worker, Consumer<Result> done) {
        this(codec, worker, done, System::nanoTime);
    }

    AndroidAudioDecode(MediaCodec codec, Handler worker, Consumer<Result> done, LongSupplier now) {
        this.codec = codec;
        this.worker = worker;
        this.done = done;
        this.now = now;
    }

    // Platform thread. Ownership transfers only when the first post succeeds.
    Binding start(PcmOutput grant) {
        if (output != null) return Binding.ALREADY_BOUND;
        output = grant;
        since = now.getAsLong();
        if (post(0)) return Binding.STARTED;
        output = null;
        return Binding.WORKER_UNAVAILABLE;
    }

    void cancel() { cancelled = true; }
    boolean released() { return released; }
    boolean releaseFailed() { return releaseFailed; }

    private boolean post(long delayMs) {
        try {
            return worker.postDelayed(this, delayMs);
        } catch (RuntimeException ignored) {
            return false;
        }
    }

    private boolean interrupted() {
        return cancelled || Thread.currentThread().isInterrupted();
    }

    // Worker only. Retain at most one native buffer and attempt at most
    // one nonblocking AudioTrack write per turn, including on a final packet.
    @Override
    public void run() {
        if (closed) return;
        if (interrupted()) {
            close(false);
            return;
        }
        if (draining) {
            finish();
            return;
        }
        if (index < 0) {
            if (now.getAsLong() - since >= PcmOutput.LIMIT_NS) {
                fail(Failure.AUDIO_OUTPUT_TIMEOUT);
                return;
            }
            try {
                index = codec.dequeueOutputBuffer(info, 0);
            } catch (RuntimeException error) {
                record(Failure.AUDIO_DEQUEUE, error);
                fail(Failure.AUDIO_DEQUEUE);
                return;
            }
            if (index < 0) {
                retry(POLL_MS);
                return;
            }
            if (interrupted()) {
                close(false);
                return;
            }
            if (info.size < 0 || info.size > MAX_PACKET_BYTES) {
                fail(Failure.AUDIO_SIZE);
                return;
            }
            if (info.size > 0 && (info.flags & MediaCodec.BUFFER_FLAG_CODEC_CONFIG) == 0) {
                boolean first = rate == 0;
                Failure problem = prepare();
                if (problem != null) {
                    fail(problem);
                    return;
                }
                if (first && (interrupted() || !output.open(rate, channels))) {
                    close(false);
                    return;
                }
            }
        }
        if (pending != null) {
            int before = pending.position();
            if (interrupted()) {
                close(false);
                return;
            }
            if (!output.write(pending)) {
                if (output.stopped()) close(false);
                else retry(before == pending.position() ? POLL_MS : 0);
                return;
            }
            since = now.getAsLong();
        }
        boolean end = (info.flags & MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0;
        boolean empty = pending == null;
        if (!releaseBuffer() || interrupted()) close(false);
        else if (end) finish();
        else retry(empty ? POLL_MS : 0);
    }

    private Failure prepare() {
        Failure stage = Failure.AUDIO_FORMAT;
        try {
            MediaFormat format = codec.getOutputFormat(index);
            if (!MediaFormat.MIMETYPE_AUDIO_RAW.equals(format.getString(MediaFormat.KEY_MIME))) {
                return Failure.AUDIO_MIME;
            }
            if (format.containsKey(MediaFormat.KEY_PCM_ENCODING)
                    && format.getInteger(MediaFormat.KEY_PCM_ENCODING) != AudioFormat.ENCODING_PCM_16BIT) {
                return Failure.AUDIO_ENCODING;
            }
            int hz = format.getInteger(MediaFormat.KEY_SAMPLE_RATE);
            int count = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT);
            if (rate != 0 && hz != rate) return Failure.AUDIO_RATE_CHANGE;
            if (channels != 0 && count != channels) return Failure.AUDIO_CHANNEL_CHANGE;
            rate = hz;
            channels = count;
            stage = Failure.AUDIO_BUFFER;
            pending = codec.getOutputBuffer(index);
            if (pending == null || !pending.isDirect()) return stage;
            // MediaCodec already positions and limits its view.
            return pending.remaining() == info.size ? null : Failure.AUDIO_SIZE;
        } catch (RuntimeException error) {
            record(stage, error);
            return stage;
        }
    }

    // Keep the cause attached to its operation through independent release
    // failures. Platform flags are diagnostic only and never trigger retries.
    private void record(Failure stage, RuntimeException error) {
        EnumSet<Cause> detail = EnumSet.of(Cause.UNKNOWN);
        if (error instanceof MediaCodec.CodecException problem) {
            detail = EnumSet.of(switch (problem.getErrorCode()) {
                case MediaCodec.CodecException.ERROR_RECLAIMED -> Cause.RECLAIMED;
                case MediaCodec.CodecException.ERROR_INSUFFICIENT_RESOURCE -> Cause.INSUFFICIENT_RESOURCE;
                default -> Cause.UNKNOWN;
            });
            if (problem.isTransient()) detail.add(Cause.TRANSIENT);
            if (problem.isRecoverable()) detail.add(Cause.RECOVERABLE);
        }
        causes.put(stage, detail);
    }

    private void finish() {
        draining = true;
        if (output.finish()) close(true);
        else if (interrupted() || output.stopped()) close(false);
        else retry(POLL_MS);
    }

    private void retry(int delayMs) {
        if (interrupted()) close(false);
        else if (!post(delayMs)) fail(Failure.AUDIO_WORKER);
    }

    private void fail(Failure stage) {
        failures.add(stage);
        close(false);
    }

    private boolean releaseBuffer() {
        int held = index;
        index = -1;
        pending = null;
        if (held < 0) return true;
        try {
            codec.releaseOutputBuffer(held, false);
            return true;
        } catch (RuntimeException error) {
            record(Failure.AUDIO_BUFFER_RELEASE, error);
            failures.add(Failure.AUDIO_BUFFER_RELEASE);
            return false;
        }
    }

    private void close(boolean ended) {
        if (closed) return;
        closed = true;
        output.stop();
        releaseBuffer();
        try {
            codec.release();
            released = true;
        } catch (RuntimeException error) {
            record(Failure.AUDIO_CODEC_RELEASE, error);
            failures.add(Failure.AUDIO_CODEC_RELEASE);
            releaseFailed = true;
        }
        done.accept(new Result(ended && !interrupted(), failures, output.failures(), causes));
    }
}
