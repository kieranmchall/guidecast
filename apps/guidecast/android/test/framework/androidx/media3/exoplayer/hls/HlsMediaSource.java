package androidx.media3.exoplayer.hls;

import androidx.media3.datasource.BaseDataSource;
import androidx.media3.exoplayer.source.MediaSource;
import java.util.function.IntFunction;

public final class HlsMediaSource {
    public static final class Factory extends MediaSource.Factory {
        public Factory(IntFunction<BaseDataSource> input) { throw new AssertionError(); }
    }
}
