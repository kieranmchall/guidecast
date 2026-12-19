package com.kieranmchall.guidecast;

import android.net.Uri;
import androidx.media3.common.C;
import androidx.media3.common.util.UnstableApi;
import androidx.media3.datasource.BaseDataSource;
import androidx.media3.datasource.DataSpec;
import java.util.Collections;
import java.util.Map;

import static com.kieranmchall.guidecast.ControlledMedia.*;

/** One reader per Media3 load. No DefaultDataSource or HTTP delegate. */
@UnstableApi
final class Media3Input extends BaseDataSource {
    // ProgressiveMediaPeriod in Media3 1.6.1 adds this exact hint on every
    // load and seek. It is consumed here, never forwarded to the transport.
    private static final Map<String, String> ICY = Collections.singletonMap("Icy-MetaData", "1");
    private final ControlledMedia scope;
    private final Integer hlsType;
    private ControlledMedia.Reader reader;
    private Uri current;

    Media3Input(ControlledMedia scope) {
        this(scope, null);
    }

    Media3Input(ControlledMedia scope, Integer hlsType) {
        super(false);
        this.scope = scope;
        this.hlsType = hlsType;
    }

    // Media3 creates a key data source even for clear HLS. Refuse the
    // actual open, before allocating a reader or notifying any listeners.
    private Role role() throws Refused {
        if (hlsType == null) return Role.PROGRESSIVE;
        return switch (hlsType) {
            case C.DATA_TYPE_MANIFEST -> Role.PLAYLIST;
            case C.DATA_TYPE_MEDIA -> Role.SEGMENT;
            case C.DATA_TYPE_DRM -> throw new Refused(Cause.KEY_REQUEST);
            default -> throw new Refused(Cause.LOAD_TYPE);
        };
    }

    @Override public synchronized long open(DataSpec request) throws Refused {
        if (reader != null) throw new Refused(Cause.BUSY);
        Role requested = role();
        boolean headers = !request.httpRequestHeaders.isEmpty()
                && !(requested == Role.PROGRESSIVE && request.httpRequestHeaders.equals(ICY));
        ControlledMedia.Reader next = scope.open(requested, request.uri.toString(),
                request.httpMethod == DataSpec.HTTP_METHOD_GET && request.httpBody == null,
                headers, request.position, request.length);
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
