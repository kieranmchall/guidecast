package com.kieranmchall.guidecast;

import java.util.function.LongConsumer;
import java.util.function.Supplier;

/** One active media request. All calls, including Android callbacks, run on the main thread. */
final class MediaFocus {
    enum Result { GRANTED, DENIED, UNAVAILABLE, NATIVE_FAILURE, CLEANUP_PENDING, CLEANUP_FAILED }

    interface Platform {
        Result acquire(Runnable lost);
        void abandon();
    }

    private final Platform platform;
    private final LongConsumer interrupted;
    private final Supplier<PcmOutput.Track> tracks;
    private long active;
    private boolean foreground, granted;
    private PcmOutput output;
    private AndroidAudioDecode decoder;

    MediaFocus(Platform platform, LongConsumer interrupted, Supplier<PcmOutput.Track> tracks) {
        this.tracks = tracks;
        this.platform = platform;
        this.interrupted = interrupted;
    }

    void setForeground(boolean visible) {
        foreground = visible;
        if (!visible) lost(active);
    }

    // Native player handoff on the platform thread. Pass the grant
    // itself to the decoder, never look up the current output on a retry.
    PcmOutput output(long id) {
        return granted && active == id ? output : null;
    }

    // Only the original grant authorises the handoff, even after ID reuse.
    // On rejection the caller still owns the codec.
    AndroidAudioDecode.Binding bind(PcmOutput grant, AndroidAudioDecode request) {
        if (!granted || output != grant || grant.stopped()) {
            return AndroidAudioDecode.Binding.STALE_GRANT;
        }
        if (decoder != null) return AndroidAudioDecode.Binding.ALREADY_BOUND;
        AndroidAudioDecode.Binding result = request.start(grant);
        if (result == AndroidAudioDecode.Binding.STARTED) decoder = request;
        return result;
    }

    Result acquire(long id) {
        if (id <= 0) return Result.NATIVE_FAILURE;
        if (!foreground) return Result.DENIED;
        abandon(active);
        if ((output != null && output.failures().contains(PcmOutput.Failure.PCM_RELEASE))
                || (decoder != null && decoder.releaseFailed())) return Result.CLEANUP_FAILED;
        if ((output != null && !output.released())
                || (decoder != null && !decoder.released())) return Result.CLEANUP_PENDING;
        decoder = null;
        PcmOutput request = new PcmOutput(tracks.get(), System::nanoTime);
        output = request;
        active = id;
        Result result;
        try {
            result = platform.acquire(() -> {
                if (request == output) lost(id);
            });
        } catch (RuntimeException unavailable) {
            result = Result.NATIVE_FAILURE;
        }
        if (id != active || output != request) return Result.DENIED;
        granted = result == Result.GRANTED;
        if (!granted) abandon(id);
        return result;
    }

    void abandon(long id) {
        if (id == 0 || active != id) return;
        granted = false;
        active = 0;
        if (decoder != null) decoder.cancel();
        output.stop();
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
        setForeground(false);
    }
}
