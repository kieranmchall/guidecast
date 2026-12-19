package com.kieranmchall.guidecast;

import android.net.Uri;
import androidx.media3.common.util.UnstableApi;
import androidx.media3.datasource.BaseDataSource;
import androidx.media3.datasource.DataSpec;

import static com.kieranmchall.guidecast.ControlledMedia.*;

/** One reader per Media3 load. No DefaultDataSource or HTTP delegate. */
@UnstableApi
final class Media3Input extends BaseDataSource {
    private final ControlledMedia scope;
    private ControlledMedia.Reader reader;
    private Uri current;

    Media3Input(ControlledMedia scope) {
        super(false);
        this.scope = scope;
    }

    @Override public synchronized long open(DataSpec request) throws Refused {
        if (reader != null) throw new Refused(Cause.BUSY);
        ControlledMedia.Reader next = scope.open(request.uri.toString(),
                request.httpMethod == DataSpec.HTTP_METHOD_GET && request.httpBody == null,
                !request.httpRequestHeaders.isEmpty(), request.position, request.length);
        try {
            transferInitializing(request);
        } catch (RuntimeException error) {
            next.close();
            throw new Refused(Cause.INPUT);
        }
        current = request.uri;
        reader = next;
        transferStarted(request);
        return next.remaining();
    }

    @Override public synchronized Uri getUri() { return current; }

    @Override public int read(byte[] dest, int offset, int length) throws Refused {
        ControlledMedia.Reader active;
        synchronized (this) {
            active = reader;
            if (active == null) throw new Refused(Cause.CLOSED);
        }
        // Let close interrupt a blocked pull. A late read cannot be charged
        // to a new transfer on this same DataSource.
        int count = active.read(dest, offset, length);
        synchronized (this) {
            if (reader != active) throw new Refused(Cause.CLOSED);
            if (count > 0) bytesTransferred(count);
            return count;
        }
    }

    @Override public synchronized void close() {
        if (reader == null) return;
        reader.close();
        reader = null;
        current = null;
        transferEnded();
    }
}
