package io.flutter.view;

import android.view.Surface;

// Subset used by the production FlutterVideoTexture adapter.
public interface TextureRegistry {
    enum SurfaceLifecycle { resetInBackground, manual }
    SurfaceProducer createSurfaceProducer(SurfaceLifecycle lifecycle);

    interface SurfaceProducer {
        interface Callback {
            void onSurfaceAvailable();
            void onSurfaceCleanup();
        }

        long id();
        void setSize(int width, int height);
        void setCallback(Callback callback);
        Surface getSurface();
        void release();
    }
}
