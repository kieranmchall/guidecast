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
import java.util.Base64;

/** Debug-only local stream. No input bytes, addresses or audio from the caller. */
final class VideoProbe implements VideoOutput.Renderer<Surface> {
    private static final int WIDTH = 160, HEIGHT = 96;
    private static final int PERIOD_MS = 100;
    // Two original solid-colour VP8 keyframes. Generate each with FFmpeg's
    // lavfi color at 160x96, libvpx, one thread and one frame; omit IVF headers.
    // RGB values in decimal: (36,84,100) and (119,96,150).
    private static final byte[][] FRAMES = {
        Base64.getDecoder().decode(
            "8AUAnQEqoABgAABHCIWFiIWEiAICAnWqA/gCBpoT4Iaqk13EOqpNdxDqqTXcQ6qk13EOqpNdxBgA/v3a0P/JTX+NuWr/6yv5lfzK/3dg"),
        Base64.getDecoder().decode(
            "sAUAnQEqoABgAABHCIWFiIWEiAICAnWqAgZ5lqTnr0ZeI569GXiOevRl4jnr0ZeI569GXiOUAP7yqX/9CT/4JP/gk/dP8ikWLwA=")
    };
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
                release = new ProbeClose(id);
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
        int frame, ticks;

        Binding(Surface surface, Runnable submitted) {
            ProbeClose session = release;
            MediaFormat format = MediaFormat.createVideoFormat(
                    MediaFormat.MIMETYPE_VIDEO_VP8, WIDTH, HEIGHT);
            decoder = new VideoDecode(new SurfaceCodec(surface, worker, format),
                    () -> platform.post(() -> {
                        if (current == this) submitted.run();
                    }),
                    stamp -> platform.post(() -> {
                        if (current == this) {
                            channel.invokeMethod("RENDERED", Arrays.asList(session.id, stamp));
                        }
                    }),
                    error -> platform.post(() -> {
                        // Preserve release failures even after unbind invalidates frame callbacks.
                        if (error == VideoDecode.Failure.CODEC_RELEASE) session.releaseFailed();
                        if (current != this) return;
                        channel.invokeMethod(error.name(), active);
                        close();
                    }));
        }

        @Override
        public void run() {
            if (current != this) return;
            if (decoder.step(FRAMES[(frame / 5) % 2], (frame + 1L) * PERIOD_MS * 1000)) frame++;
            if (++ticks < 120) {
                worker.postDelayed(this, PERIOD_MS);
            } else {
                decoder.close();
                platform.post(() -> {
                    if (current == this) {
                        channel.invokeMethod("ENDED", active);
                        close();
                    }
                });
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
            worker.removeCallbacks(previous);
            if (!worker.post(previous.decoder::close)) release.releaseFailed();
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
