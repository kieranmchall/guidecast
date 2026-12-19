package com.kieranmchall.guidecast;

import java.nio.ByteBuffer;
import java.util.EnumSet;
import java.util.function.LongSupplier;

/** One focus grant and one streaming PCM16 track. A serial decoder owns
 * open/write/finish. Focus loss can stop the output from the platform thread.
 */
final class PcmOutput {
    enum Failure {
        PCM_FORMAT, PCM_MINIMUM, PCM_MINIMUM_UNSUPPORTED, PCM_MINIMUM_QUERY,
        PCM_CAPACITY, PCM_OPEN, PCM_UNINITIALIZED,
        PCM_ALIGNMENT, PCM_WRITE, PCM_BAD_VALUE, PCM_INVALID_OPERATION, PCM_DEVICE_LOST,
        PCM_WRITE_TIMEOUT, PCM_PLAY, PCM_END, PCM_HEAD, PCM_DRAIN_TIMEOUT,
        PCM_PAUSE, PCM_FLUSH, PCM_RELEASE
    }

    static final class TrackFailure extends RuntimeException {
        final Failure code;

        TrackFailure(Failure code) {
            this.code = code;
        }
    }

    interface Track {
        int minimumBytes(int rate, int channels);
        boolean open(int rate, int channels, int bytes);
        // Consume and advance the supplied view by whole frames, without waiting.
        int write(ByteBuffer pcm);
        void play();
        int playedFrames();
        void pause();
        void flush();
        void release();
    }

    static final long LIMIT_NS = 2_000_000_000L;
    private final Track track;
    private final LongSupplier now;
    private final EnumSet<Failure> failures = EnumSet.noneOf(Failure.class);
    private boolean opening, ready, playing, stopped, pending, blocked, draining;
    private int frameBytes, chunkBytes, submitted;
    private long since;

    PcmOutput(Track track, LongSupplier now) {
        this.track = track;
        this.now = now;
    }

    // Do not hold the focus lock across device allocation. A cancelled
    // open can only release its track, never write to it or call play.
    boolean open(int rate, int channels) {
        synchronized (this) {
            if (opening || ready || stopped) return false;
            if (rate < 8000 || rate > 48000 || (channels != 1 && channels != 2)) {
                return fail(Failure.PCM_FORMAT);
            }
            opening = true;
            frameBytes = channels * 2;
            chunkBytes = rate / 50 * frameBytes;
        }
        Failure stage = Failure.PCM_MINIMUM;
        boolean attempted = false;
        try {
            int minimum = track.minimumBytes(rate, channels);
            if (minimum > rate / 4 * frameBytes) {
                stage = Failure.PCM_CAPACITY;
            } else if (minimum > 0) {
                int frames = Math.max(rate / 10, (minimum + frameBytes - 1) / frameBytes);
                stage = Failure.PCM_OPEN;
                attempted = true;
                stage = track.open(rate, channels, frames * frameBytes)
                        ? null : Failure.PCM_UNINITIALIZED;
            }
        } catch (TrackFailure rejected) {
            stage = rejected.code;
        } catch (RuntimeException ignored) {
            // Retain only the fixed operation code.
        }
        synchronized (this) {
            opening = false;
            ready = attempted;
            if (stage != null) failures.add(stage);
            if (stopped || stage != null) {
                stop();
                return false;
            }
            return true;
        }
    }

    // One nonblocking attempt per turn, at most 20 ms. The decoder keeps
    // ownership of the unwritten suffix. No media buffer is retained here.
    // True means the entire buffer was accepted. On false, stop on
    // failure or retirement, otherwise retry with the same decoder buffer.
    synchronized boolean write(ByteBuffer pcm) {
        if (!ready || draining || stopped) return false;
        if (pcm == null || !pcm.isDirect() || !pcm.hasRemaining()
                || pcm.remaining() % frameBytes != 0) return fail(Failure.PCM_ALIGNMENT);
        if (blocked && now.getAsLong() - since >= LIMIT_NS) return fail(Failure.PCM_WRITE_TIMEOUT);
        Failure stage = Failure.PCM_WRITE;
        try {
            ByteBuffer view = pcm.slice();
            int limit = Math.min(chunkBytes, view.remaining());
            view.limit(limit);
            int count = track.write(view);
            if (count < 0 || count > limit || count != view.position() || count % frameBytes != 0) {
                return fail(stage);
            }
            if (count == 0) {
                if (!blocked) since = now.getAsLong();
                blocked = pending = true;
                return false;
            }
            blocked = false;
            pcm.position(pcm.position() + count);
            submitted += count / frameBytes;
            if (!playing) {
                stage = Failure.PCM_PLAY;
                playing = true;
                track.play();
            }
            pending = pcm.hasRemaining();
            return !pending;
        } catch (TrackFailure rejected) {
            return fail(rejected.code);
        } catch (RuntimeException ignored) {
            return fail(stage);
        }
    }

    // The playback head is an unsigned wrapping 32-bit frame count.
    // Compare modulo 2^32. The bounded queue holds far less than one wrap.
    synchronized boolean finish() {
        if (stopped) return false;
        if (!playing || pending) return fail(Failure.PCM_END);
        if (!draining) {
            draining = true;
            since = now.getAsLong();
        }
        if (now.getAsLong() - since >= LIMIT_NS) return fail(Failure.PCM_DRAIN_TIMEOUT);
        try {
            if (track.playedFrames() != submitted) return false;
        } catch (RuntimeException ignored) {
            return fail(Failure.PCM_HEAD);
        }
        stop();
        return failures.isEmpty();
    }

    private boolean fail(Failure failure) {
        failures.add(failure);
        stop();
        return false;
    }

    synchronized EnumSet<Failure> failures() {
        return failures.clone();
    }

    synchronized boolean stopped() {
        return stopped;
    }

    synchronized boolean released() {
        return stopped && !opening && !failures.contains(Failure.PCM_RELEASE);
    }

    // AudioTrack.stop() drains queued sound. Pause and discard instead.
    synchronized void stop() {
        stopped = true;
        if (!ready) return;
        ready = false;
        if (playing) {
            try { track.pause(); }
            catch (RuntimeException ignored) { failures.add(Failure.PCM_PAUSE); }
            try { track.flush(); }
            catch (RuntimeException ignored) { failures.add(Failure.PCM_FLUSH); }
        }
        try { track.release(); }
        catch (RuntimeException ignored) { failures.add(Failure.PCM_RELEASE); }
    }
}
