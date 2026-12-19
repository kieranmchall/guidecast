package com.kieranmchall.guidecast;

import java.io.IOException;
import java.util.Arrays;
import java.util.HashMap;
import java.util.HashSet;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.regex.Pattern;

/** One attempt's exact synthetic handles, including all nested HLS requests. */
final class ControlledMedia implements AutoCloseable {
    static final String ROOT = "guidecast://fixture/";
    private static final Pattern NAME = Pattern.compile("[A-Za-z0-9_-]{1,64}\\.[a-z0-9]{1,8}");
    private static final int MAX_BYTES = 2 * 1024 * 1024;
    private static final int MAX_READERS = 8;
    private static final int CHUNK = 64 * 1024;

    enum Role { PROGRESSIVE, PLAYLIST, SEGMENT }

    enum Cause {
        CLOSED("TVM-CLOSED"), METHOD("TVM-METHOD"), HEADERS("TVM-HEADERS"),
        ROLE("TVM-ROLE"), KEY_REQUEST("TVM-KEY"), LOAD_TYPE("TVM-LOAD"),
        DESTINATION("TVM-SOURCE"), RANGE("TVM-RANGE"), READ("TVM-READ"),
        BUSY("TVM-BUSY"), INPUT("TVM-INPUT"), PULL("TVM-PULL"),
        COUNT("TVM-COUNT"), TRUNCATED("TVM-SHORT"), INTERRUPTED("TVM-INTERRUPTED");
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

    // Return 1..limit bytes starting at buffer[0], or -1 at EOF. Multiple
    // readers may pull independently. Honour cancellation and interruption,
    // release per-call resources and never retain the temporary buffer.
    interface Pull {
        int read(long position, byte[] buffer, int limit, Cancellation stop)
                throws IOException, InterruptedException;
    }

    static final class Cancellation {
        private final CountDownLatch stopped = new CountDownLatch(1);
        boolean cancelled() { return stopped.getCount() == 0; }
        boolean await(long millis) throws InterruptedException {
            return stopped.await(millis, TimeUnit.MILLISECONDS);
        }
    }

    // The host assigns the role. A filename or a reference in a playlist
    // cannot give an existing handle a different purpose.
    static final class Snapshot {
        final Role role;
        final byte[] bytes;

        Snapshot(Role role, byte[] bytes) {
            this.role = role;
            this.bytes = bytes;
        }
    }

    static final class Resource {
        final Role role;
        final long size;
        final Pull pull;

        // -1 denotes an unbounded, sequential input.
        Resource(Role role, long size, Pull pull) {
            this.role = role;
            this.size = size;
            this.pull = pull;
        }
    }

    private final Map<String, Resource> content = new HashMap<>();
    private final Set<Reader> readers = new HashSet<>();
    private final Set<byte[]> snapshots = new HashSet<>();
    private boolean closed;

    private ControlledMedia() {}

    static ControlledMedia streaming(Map<String, Resource> resources) throws Refused {
        checkTable(resources);
        ControlledMedia scope = new ControlledMedia();
        for (Map.Entry<String, Resource> entry : resources.entrySet()) {
            scope.register(entry.getKey(), entry.getValue());
        }
        return scope;
    }

    private static void checkTable(Map<String, ?> resources) throws Refused {
        if (resources == null || resources.isEmpty() || resources.size() > 64) {
            throw new Refused(Cause.INPUT);
        }
    }

    private void register(String name, Resource resource) throws Refused {
        if (name == null || !NAME.matcher(name).matches() || resource == null
                || resource.role == null || resource.pull == null
                || resource.size == 0 || resource.size < -1) {
            throw new Refused(Cause.INPUT);
        }
        content.put(ROOT + name, resource);
    }

    ControlledMedia(Map<String, Snapshot> resources) throws Refused {
        checkTable(resources);
        int available = MAX_BYTES;
        try {
            for (Map.Entry<String, Snapshot> entry : resources.entrySet()) {
                Snapshot input = entry.getValue();
                if (input == null) throw new Refused(Cause.INPUT);
                byte[] bytes = input.bytes;
                if (bytes == null || bytes.length > available) throw new Refused(Cause.INPUT);
                byte[] snapshot = bytes.clone();
                snapshots.add(snapshot);
                available -= snapshot.length;
                Pull copy = (position, buffer, limit, stop) -> {
                    synchronized (ControlledMedia.this) {
                        if (stop.cancelled()) throw new Refused(Cause.CLOSED);
                        System.arraycopy(snapshot, (int) position, buffer, 0, limit);
                        return limit;
                    }
                };
                register(entry.getKey(), new Resource(input.role, snapshot.length, copy));
            }
        } catch (Refused error) {
            close();
            throw error;
        }
    }

    synchronized Reader open(Role role, String target, boolean plainGet, boolean headers,
                             long position, long length) throws Refused {
        if (closed) throw new Refused(Cause.CLOSED);
        if (!plainGet) throw new Refused(Cause.METHOD);
        if (headers) throw new Refused(Cause.HEADERS);
        Resource resource = content.get(target);
        if (resource == null) throw new Refused(Cause.DESTINATION);
        if (role != resource.role) throw new Refused(Cause.ROLE);
        if (resource.size == -1) {
            if (position != 0 || length != -1) throw new Refused(Cause.RANGE);
        } else if (position < 0 || position > resource.size || length < -1 || length == 0
                || length > resource.size - position) {
            throw new Refused(Cause.RANGE);
        }
        if (readers.size() >= MAX_READERS) throw new Refused(Cause.BUSY);
        Reader reader = new Reader(resource.pull, position, length < 0 ? resource.size : position + length);
        readers.add(reader);
        return reader;
    }

    final class Reader implements AutoCloseable {
        private final Cancellation stop = new Cancellation();
        private final byte[] buffer = new byte[CHUNK];
        private Pull pull;
        private long position, end;
        private boolean reading;

        private Reader(Pull pull, long position, long end) {
            this.pull = pull;
            this.position = position;
            this.end = end;
        }

        long remaining() { return end == -1 ? -1 : end - position; }

        int read(byte[] dest, int offset, int length) throws Refused {
            Pull source;
            int limit;
            synchronized (ControlledMedia.this) {
                if (stop.cancelled()) throw new Refused(Cause.CLOSED);
                if (reading) throw new Refused(Cause.BUSY);
                if (dest == null || offset < 0 || length < 0 || offset > dest.length - length) {
                    throw new Refused(Cause.READ);
                }
                if (length == 0) return 0;
                if (position == end) return -1;
                long available = end == -1 ? Long.MAX_VALUE - position : remaining();
                if (available == 0) throw new Refused(Cause.RANGE);
                limit = (int) Math.min(available, Math.min(length, CHUNK));
                source = pull;
                reading = true;
            }

            // Never wait for delivery under the scope lock. Only publish bytes
            // after checking the grant again while holding that same lock.
            try {
                int count = fetch(source, limit);
                synchronized (ControlledMedia.this) {
                    if (stop.cancelled()) throw new Refused(Cause.CLOSED);
                    if (Thread.currentThread().isInterrupted()) throw new Refused(Cause.INTERRUPTED);
                    if (count == -1) {
                        if (end != -1) throw new Refused(Cause.TRUNCATED);
                        end = position;
                        return -1;
                    }
                    if (count <= 0 || count > limit) throw new Refused(Cause.COUNT);
                    System.arraycopy(buffer, 0, dest, offset, count);
                    position += count;
                    return count;
                }
            } catch (Refused error) {
                synchronized (ControlledMedia.this) {
                    if (stop.cancelled()) throw new Refused(Cause.CLOSED);
                    close();
                    throw error;
                }
            } finally {
                Arrays.fill(buffer, (byte) 0);
                synchronized (ControlledMedia.this) {
                    reading = false;
                    if (stop.cancelled()) readers.remove(this);
                }
            }
        }

        private int fetch(Pull source, int limit) throws Refused {
            try {
                if (Thread.currentThread().isInterrupted()) throw new InterruptedException();
                return source.read(position, buffer, limit, stop);
            } catch (InterruptedException error) {
                Thread.currentThread().interrupt();
                throw new Refused(Cause.INTERRUPTED);
            } catch (Refused error) {
                // Discard any nested exception details supplied by the source.
                throw new Refused(error.cause);
            } catch (IOException | RuntimeException error) {
                throw new Refused(Cause.PULL);
            }
        }

        @Override public void close() {
            synchronized (ControlledMedia.this) {
                stop.stopped.countDown();
                pull = null;
                // A slow cancelled pull still occupies its bounded slot.
                if (!reading) readers.remove(this);
            }
        }
    }

    @Override public synchronized void close() {
        closed = true;
        for (Reader reader : readers.toArray(new Reader[0])) reader.close();
        for (byte[] bytes : snapshots) Arrays.fill(bytes, (byte) 0);
        snapshots.clear();
        content.clear();
    }
}
