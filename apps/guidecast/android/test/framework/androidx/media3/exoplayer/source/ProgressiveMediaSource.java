package androidx.media3.exoplayer.source;

import androidx.media3.datasource.BaseDataSource;
import java.util.function.Supplier;

public final class ProgressiveMediaSource {
    public static final class Factory extends MediaSource.Factory {
        public final Supplier<BaseDataSource> input;
        public Factory(Supplier<BaseDataSource> input) { this.input = input; }
    }
}
