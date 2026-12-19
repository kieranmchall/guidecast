package com.kieranmchall.guidecast;

import java.io.IOException;
import java.util.Arrays;
import java.util.HashMap;
import java.util.Map;
import java.util.regex.Pattern;

/**
 * Closed set of synthetic resources owned by one playback attempt. No resolver,
 * filesystem or network fallback. The same scope covers nested HLS requests.
 */
final class ControlledMedia implements AutoCloseable {
    static final String ROOT = "guidecast://fixture/";
    private static final Pattern NAME = Pattern.compile("[A-Za-z0-9_-]{1,64}\\.[a-z0-9]{1,8}");
    private static final int MAX_BYTES = 2 * 1024 * 1024;

    enum Cause {
        CLOSED("TVM-CLOSED"), METHOD("TVM-METHOD"), HEADERS("TVM-HEADERS"),
        DESTINATION("TVM-SOURCE"), RANGE("TVM-RANGE"), READ("TVM-READ"),
        BUSY("TVM-BUSY"), INPUT("TVM-INPUT");
        final String code;
        Cause(String code) { this.code = code; }
    }

    static final class Refused extends IOException {
        final Cause cause;
        Refused(Cause cause) {
            super(cause.code);
            this.cause = cause;
        }
    }

    private final Map<String, byte[]> content = new HashMap<>();
    private boolean closed;

    ControlledMedia(Map<String, byte[]> resources) throws Refused {
        int available = MAX_BYTES;
        if (resources == null || resources.isEmpty() || resources.size() > 64) {
            throw new Refused(Cause.INPUT);
        }
        for (Map.Entry<String, byte[]> entry : resources.entrySet()) {
            String name = entry.getKey();
            byte[] bytes = entry.getValue();
            if (name == null || !NAME.matcher(name).matches() || bytes == null
                    || bytes.length == 0 || bytes.length > available) {
                close();
                throw new Refused(Cause.INPUT);
            }
            content.put(ROOT + name, bytes.clone());
            available -= bytes.length;
        }
    }

    synchronized Reader open(String target, boolean plainGet, boolean headers,
                             long position, long length) throws Refused {
        if (closed) throw new Refused(Cause.CLOSED);
        if (!plainGet) throw new Refused(Cause.METHOD);
        if (headers) throw new Refused(Cause.HEADERS);
        byte[] bytes = content.get(target);
        if (bytes == null) throw new Refused(Cause.DESTINATION);
        if (position < 0 || position > bytes.length || length < -1 || length == 0
                || length > bytes.length - position) throw new Refused(Cause.RANGE);
        int end = length < 0 ? bytes.length : (int) (position + length);
        return new Reader(bytes, (int) position, end);
    }

    final class Reader implements AutoCloseable {
        private byte[] bytes;
        private int position;
        private final int end;

        private Reader(byte[] bytes, int position, int end) {
            this.bytes = bytes;
            this.position = position;
            this.end = end;
        }

        int remaining() { return end - position; }

        int read(byte[] dest, int offset, int length) throws Refused {
            synchronized (ControlledMedia.this) {
                if (closed || bytes == null) throw new Refused(Cause.CLOSED);
                if (dest == null || offset < 0 || length < 0 || offset > dest.length - length) {
                    throw new Refused(Cause.READ);
                }
                if (length == 0) return 0;
                if (position == end) return -1;
                int count = Math.min(Math.min(remaining(), length), 65536);
                System.arraycopy(bytes, position, dest, offset, count);
                position += count;
                return count;
            }
        }

        @Override public void close() {
            synchronized (ControlledMedia.this) { bytes = null; }
        }
    }

    @Override public synchronized void close() {
        closed = true;
        for (byte[] bytes : content.values()) Arrays.fill(bytes, (byte) 0);
        content.clear();
    }
}
