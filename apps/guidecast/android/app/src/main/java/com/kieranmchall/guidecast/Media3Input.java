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

    @Override public long open(DataSpec request) throws Refused {
        if (reader != null) throw new Refused(Cause.BUSY);
        ControlledMedia.Reader next = scope.open(request.uri.toString(),
                request.httpMethod == DataSpec.HTTP_METHOD_GET && request.httpBody == null,
                !request.httpRequestHeaders.isEmpty(), request.position, request.length);
        transferInitializing(request);
        current = request.uri;
        reader = next;
        transferStarted(request);
        return next.remaining();
    }

    @Override public Uri getUri() { return current; }

    @Override public int read(byte[] dest, int offset, int length) throws Refused {
        if (reader == null) throw new Refused(Cause.CLOSED);
        int count = reader.read(dest, offset, length);
        if (count > 0) bytesTransferred(count);
        return count;
    }

    @Override public void close() {
        if (reader == null) return;
        reader.close();
        reader = null;
        current = null;
        transferEnded();
    }
}
