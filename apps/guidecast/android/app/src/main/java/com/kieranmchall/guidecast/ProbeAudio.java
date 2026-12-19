package com.kieranmchall.guidecast;

import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.util.function.Consumer;
import java.util.function.LongSupplier;

/** A silent audio track paired with the generated VP8 pictures on the codec worker.
 * Only this fixed waveform is accepted. No PCM ever leaves the worker.
 */
final class ProbeAudio {
    interface Pcm {
        void accept(long stampUs, ByteBuffer bytes);
    }

    interface Codec {
        void open() throws IOException;
        boolean offer(byte[] data, long stampUs);
        boolean offerEnd();
        // Deliver at most one output buffer before returning the EOS flag.
        boolean drain(Pcm sink);
        void release();
    }

    static final class UnexpectedFormat extends RuntimeException {}

    enum Failure {
        AUDIO_UNAVAILABLE, AUDIO_OPEN, AUDIO_INPUT, AUDIO_INPUT_TIMEOUT, AUDIO_OUTPUT,
        AUDIO_TIME, AUDIO_PCM, AUDIO_FORMAT, AUDIO_END_INPUT, AUDIO_END_OUTPUT, AUDIO_DRAIN_TIMEOUT,
        AUDIO_RELEASE
    }

    static final int RATE = 8000;
    static final int SAMPLES = RATE * ProbeSource.Sequence.PERIOD_MS / 1000;
    private final byte[] packet = new byte[SAMPLES];
    private final Codec codec;
    private final Consumer<Failure> failure;
    private final LongSupplier now;
    private Failure stage;
    private int queued, decoded;
    private long since;
    private boolean opened, waiting, sentEnd, closed, complete;

    ProbeAudio(Codec codec, Consumer<Failure> failure, LongSupplier now) {
        this.codec = codec;
        this.failure = failure;
        this.now = now;
    }

    // 400 Hz G.711 mu-law square wave, with polarity reversed every
    // 100 ms. The two codewords expand to +924 and -924 in signed PCM16.
    private static boolean positive(int sample) {
        return (sample / 10 + sample / SAMPLES) % 2 == 0;
    }

    // One audio packet per picture. A busy video input can take several
    // turns for the same index. Never resubmit the audio on those turns.
    boolean pump(int picture) {
        if (closed) return false;
        boolean end = picture == ProbeSource.Sequence.FRAMES;
        stage = Failure.AUDIO_OPEN;
        try {
            if (!opened) {
                codec.open();
                opened = true;
            }
            if (waiting && now.getAsLong() - since >= VideoDecode.LIMIT_NS) {
                return reject(end ? Failure.AUDIO_DRAIN_TIMEOUT : Failure.AUDIO_INPUT_TIMEOUT);
            }
            if (end) {
                stage = Failure.AUDIO_END_INPUT;
                if (!sentEnd) sentEnd = codec.offerEnd();
            } else if (queued == picture) {
                stage = Failure.AUDIO_INPUT;
                // Bound unconsumed audio even if the platform accepts
                // every packet but never emits decoded samples.
                if (queued * SAMPLES - decoded <= (VideoDecode.CAPACITY - 1) * SAMPLES) {
                    for (int i = 0; i < SAMPLES; ++i) {
                        packet[i] = (byte) (positive(queued * SAMPLES + i) ? 0xcf : 0x4f);
                    }
                    if (codec.offer(packet, stamp(queued * SAMPLES))) queued++;
                }
            }
            if (!end && queued > picture) waiting = false;
            else if (!waiting) {
                waiting = true;
                since = now.getAsLong();
            }

            stage = end ? Failure.AUDIO_END_OUTPUT : Failure.AUDIO_OUTPUT;
            if (codec.drain(this::checkPcm)) {
                stage = Failure.AUDIO_END_OUTPUT;
                if (!sentEnd || decoded != ProbeSource.Sequence.FRAMES * SAMPLES) {
                    return reject(stage);
                }
                complete = release();
            }
            return end ? complete : queued > picture;
        } catch (UnexpectedFormat invalid) {
            return reject(Failure.AUDIO_FORMAT);
        } catch (IOException unavailable) {
            return reject(Failure.AUDIO_UNAVAILABLE);
        } catch (RuntimeException error) {
            return reject(stage);
        }
    }

    // Match the first video timestamp and every subsequent audio sample.
    // A decoder may split a packet across output buffers or combine packets.
    private static long stamp(int sample) {
        return ProbeSource.Sequence.PERIOD_MS * 1000L + sample * (1000000L / RATE);
    }

    private void checkPcm(long stampUs, ByteBuffer bytes) {
        Failure operation = stage;
        stage = Failure.AUDIO_TIME;
        if (stampUs != stamp(decoded)) throw new IllegalStateException();
        stage = Failure.AUDIO_PCM;
        bytes.order(ByteOrder.nativeOrder());
        if (!bytes.hasRemaining() || bytes.remaining() % 2 != 0
                || bytes.remaining() / 2 > queued * SAMPLES - decoded) {
            throw new IllegalStateException();
        }
        while (bytes.hasRemaining()) {
            if (bytes.getShort() != (positive(decoded) ? 924 : -924)) {
                throw new IllegalStateException();
            }
            decoded++;
        }
        stage = operation;
    }

    int samples() { return decoded; }
    boolean complete() { return complete; }
    boolean failed() { return closed && !complete; }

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
        try {
            codec.release();
            return true;
        } catch (RuntimeException error) {
            failure.accept(Failure.AUDIO_RELEASE);
            return false;
        }
    }
}
