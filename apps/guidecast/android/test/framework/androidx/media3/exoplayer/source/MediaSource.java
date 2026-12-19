package androidx.media3.exoplayer.source;

import androidx.media3.common.MediaItem;
import androidx.media3.exoplayer.drm.DrmSessionManager;
import androidx.media3.exoplayer.upstream.DefaultLoadErrorHandlingPolicy;
import java.util.function.Function;

public interface MediaSource {
    class Factory {
        public static boolean fail;
        public Function<MediaItem, DrmSessionManager> drm;
        public DefaultLoadErrorHandlingPolicy policy;
        public void setDrmSessionManagerProvider(Function<MediaItem, DrmSessionManager> provider) {
            if (fail) throw new IllegalStateException("private-marker");
            drm = provider;
        }
        public void setLoadErrorHandlingPolicy(DefaultLoadErrorHandlingPolicy value) { policy = value; }
    }
}
