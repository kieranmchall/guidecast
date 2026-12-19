package com.kieranmchall.guidecast;

import android.view.Surface;
import io.flutter.view.TextureRegistry;
import io.flutter.view.TextureRegistry.SurfaceProducer;

/** No cached Surface. Low-memory cleanup can replace it without changing the texture ID. */
final class FlutterVideoTexture implements VideoOutput.Producer<Surface> {
    private final SurfaceProducer producer;

    FlutterVideoTexture(TextureRegistry registry) {
        producer = registry.createSurfaceProducer(TextureRegistry.SurfaceLifecycle.resetInBackground);
    }

    public long id() {
        return producer.id();
    }

    public void configure(int width, int height, Runnable available, Runnable cleanup) {
        producer.setSize(width, height);
        producer.setCallback(new SurfaceProducer.Callback() {
            public void onSurfaceAvailable() {
                available.run();
            }

            public void onSurfaceCleanup() {
                cleanup.run();
            }
        });
    }

    void resize(int width, int height) {
        producer.setSize(width, height);
    }

    public Surface surface() {
        Surface current = producer.getSurface();
        return current != null && current.isValid() ? current : null;
    }

    public void release() {
        try {
            producer.setCallback(null);
        } finally {
            producer.release();
        }
    }
}
