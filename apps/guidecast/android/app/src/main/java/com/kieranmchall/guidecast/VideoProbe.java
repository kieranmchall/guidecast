package com.kieranmchall.guidecast;

import android.media.MediaFormat;
import android.os.Handler;
import android.os.HandlerThread;
import android.os.Looper;
import android.view.Surface;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodChannel;
import io.flutter.view.TextureRegistry;
import java.util.Arrays;

/** Debug-only local stream. No input bytes, addresses or audio from the caller. */
final class VideoProbe implements VideoOutput.Renderer<Surface> {
    private static final int WIDTH = 160, HEIGHT = 96;
    private final Handler platform = new Handler(Looper.getMainLooper());
    private final MethodChannel channel;
    private VideoOutput<Surface> output;
    private HandlerThread thread;
    private Handler worker;
    private volatile Binding current;
    private ProbeClose release;
    private long active;

    VideoProbe(TextureRegistry registry, BinaryMessenger messenger) {
        channel = new MethodChannel(messenger, "guidecast.android/video-probe");
        channel.setMethodCallHandler((call, result) -> {
            if (!(call.arguments instanceof Integer || call.arguments instanceof Long)) {
                result.notImplemented();
                return;
            }
            long id = ((Number) call.arguments).longValue();
            if ("start".equals(call.method) && id > 0 && output == null
                    && (release == null || release.reusable())) {
                release = new ProbeClose(id, (failed, reason) -> platform.post(() -> {
                    // A replaced surface still belongs to this lease. Never fail a
                    // distinct lease, even if a caller reuses its numeric ID.
                    if (release != failed || active != failed.id) return;
                    channel.invokeMethod(reason, failed.id);
                    close();
                }));
                active = id;
                output = new VideoOutput<>(this, state -> report(id, state));
                output.start(() -> new FlutterVideoTexture(registry), WIDTH, HEIGHT);
                result.success(true);
            } else if ("close".equals(call.method) && release != null && id == release.id) {
                release.await(result::success);
                close();
            } else {
                result.success(false);
            }
        });
    }

    private void report(long id, VideoOutput.State state) {
        if (id != active) return;
        if (state == VideoOutput.State.SUBMITTED) {
            channel.invokeMethod(state.name(), Arrays.asList(id, output.texture(), WIDTH, HEIGHT));
        } else {
            if (state != VideoOutput.State.CLEARED) {
                platform.post(() -> {
                    if (active == id) close();
                });
            }
            channel.invokeMethod(state.name(), id);
        }
    }

    private final class Binding implements Runnable {
        final VideoDecode decoder;
        final ProbeAudio audio;
        final ProbeSource source = new ProbeSource();
        final ProbeClose session;
        ProbeSource.Sequence sequence;

        Binding(Surface surface, Runnable submitted) {
            session = release;
            audio = new ProbeAudio(new PcmCodec(), error -> {
                if (error == ProbeAudio.Failure.AUDIO_RELEASE) session.audioReleaseFailed();
                else reportFailure(error.name());
            }, System::nanoTime);
            MediaFormat format = MediaFormat.createVideoFormat(
                    MediaFormat.MIMETYPE_VIDEO_VP8, WIDTH, HEIGHT);
            decoder = new VideoDecode(new SurfaceCodec(surface, worker, format),
                    () -> platform.post(() -> {
                        if (current == this && session.healthy()) submitted.run();
                    }),
                    stamp -> platform.post(() -> {
                        if (current == this && session.healthy()) {
                            channel.invokeMethod("RENDERED", Arrays.asList(session.id, stamp));
                        }
                    }),
                    error -> {
                        if (error == VideoDecode.Failure.CODEC_RELEASE) session.releaseFailed();
                        else reportFailure(error.name());
                    });
        }

        private void closeDecoders() {
            decoder.close();
            audio.close();
        }

        private void reportFailure(String reason) {
            platform.post(() -> {
                if (current != this || !session.healthy()) return;
                channel.invokeMethod(reason, session.id);
                close();
            });
        }

        @Override
        public void run() {
            if (current == this) session.runBinding(this::pump);
        }

        private void pump() {
            if (current != this) return;
            if (sequence == null) {
                byte[][] pictures = source.extract(new ProbeExtractor());
                if (pictures == null) {
                    if (source.failure == ProbeSource.Failure.EXTRACT_RELEASE) {
                        session.extractReleaseFailed();
                    } else {
                        reportFailure(source.failure.name());
                    }
                    return;
                }
                if (current != this) return;
                sequence = new ProbeSource.Sequence(pictures);
            }
            if (sequence.pump(decoder, audio)) {
                platform.post(() -> {
                    if (current == this && session.healthy()) {
                        channel.invokeMethod("AUDIO_DECODED", Arrays.asList(session.id, audio.samples()));
                        channel.invokeMethod("ENDED", active);
                        close();
                    }
                });
                return;
            }
            if (current == this && sequence.running(decoder, audio)) {
                worker.postDelayed(this, ProbeSource.Sequence.PERIOD_MS);
            }
        }
    }

    @Override
    public void bind(Surface surface, Runnable submitted) {
        // Serialize release before configuring a replacement surface. Never
        // wait on the platform thread for native codec I/O or a rendered frame.
        if (worker == null) {
            thread = new HandlerThread("Guidecast synthetic video");
            thread.start();
            worker = new Handler(thread.getLooper());
        }
        current = new Binding(surface, submitted);
        worker.post(current);
    }

    @Override
    public void unbind() {
        Binding previous = current;
        current = null;
        if (previous != null) {
            previous.source.close();
            worker.removeCallbacks(previous);
            if (!worker.post(previous::closeDecoders)) previous.session.releaseFailed();
        }
    }

    void close() {
        if (output == null) return;
        active = 0;
        output.close();
        output = null;
        ProbeClose session = release;
        session.begin(done -> {
            if (worker == null) {
                done.run();
            } else if (!worker.post(() -> platform.post(done))) {
                session.releaseFailed();
                done.run();
            }
        }, timeout -> platform.postDelayed(timeout, 2000));
    }

    void detach() {
        close();
        if (release != null) release.detach();
        channel.setMethodCallHandler(null);
        if (thread != null) thread.quitSafely();
    }
}
