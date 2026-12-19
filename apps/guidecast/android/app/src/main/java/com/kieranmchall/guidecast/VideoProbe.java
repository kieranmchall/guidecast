package com.kieranmchall.guidecast;

import android.graphics.Canvas;
import android.graphics.Color;
import android.os.Handler;
import android.os.Looper;
import android.view.Surface;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodChannel;
import io.flutter.view.TextureRegistry;
import java.util.Arrays;

/** Debug harness only. One fixed local frame on each bind. No media or source input. */
final class VideoProbe implements VideoOutput.Renderer<Surface> {
    private static final int WIDTH = 640, HEIGHT = 360;
    private final Handler platform = new Handler(Looper.getMainLooper());
    private final MethodChannel channel;
    private VideoOutput<Surface> output;
    private long active;

    VideoProbe(TextureRegistry registry, BinaryMessenger messenger) {
        channel = new MethodChannel(messenger, "guidecast.android/video-probe");
        channel.setMethodCallHandler((call, result) -> {
            if (!(call.arguments instanceof Integer || call.arguments instanceof Long)) {
                result.notImplemented();
                return;
            }
            long id = ((Number) call.arguments).longValue();
            if ("start".equals(call.method) && id > 0 && output == null) {
                active = id;
                output = new VideoOutput<>(this, state -> report(id, state));
                output.start(() -> new FlutterVideoTexture(registry), WIDTH, HEIGHT);
                result.success(true);
            } else if ("close".equals(call.method)) {
                if (id == active) close();
                result.success(true);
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

    @Override
    public void bind(Surface surface, Runnable submitted) {
        Canvas canvas = surface.lockHardwareCanvas();
        try {
            canvas.drawColor(Color.BLUE);
            canvas.drawRect(0, 0, WIDTH / 2, HEIGHT, new android.graphics.Paint());
        } finally {
            surface.unlockCanvasAndPost(canvas);
        }
        submitted.run();
    }

    @Override
    public void unbind() {
        // The probe has no outstanding work and retains no surface.
    }

    private void close() {
        active = 0;
        if (output != null) output.close();
        output = null;
    }

    void detach() {
        channel.setMethodCallHandler(null);
        close();
    }
}
