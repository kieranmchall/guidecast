package androidx.media3.datasource;

import android.net.Uri;
import java.io.IOException;

// JVM simulation of the Media3 1.6.1 transfer lifecycle.
public abstract class BaseDataSource {
    public int starts, ends;
    public long transferred;
    private DataSpec initializing;

    protected BaseDataSource(boolean network) {
        if (network) throw new AssertionError();
    }

    public abstract long open(DataSpec request) throws IOException;
    public abstract Uri getUri();
    public abstract int read(byte[] dest, int offset, int length) throws IOException;
    public abstract void close() throws IOException;

    protected final void transferInitializing(DataSpec request) {
        if (initializing != null || starts != ends) throw new AssertionError();
        initializing = request;
    }

    protected final void transferStarted(DataSpec request) {
        if (initializing != request) throw new AssertionError();
        initializing = null;
        starts++;
    }

    protected final void bytesTransferred(int count) {
        if (starts != ends + 1 || count <= 0) throw new AssertionError();
        transferred += count;
    }

    protected final void transferEnded() {
        if (starts != ends + 1) throw new AssertionError();
        ends++;
    }
}
