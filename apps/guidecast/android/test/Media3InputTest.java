package com.kieranmchall.guidecast;

import android.net.Uri;
import androidx.media3.common.C;
import androidx.media3.datasource.DataSpec;
import java.io.IOException;
import java.util.Arrays;
import java.util.HashMap;
import java.util.Map;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.function.Consumer;
import java.util.concurrent.FutureTask;
import java.util.concurrent.TimeUnit;

import static com.kieranmchall.guidecast.ControlledMedia.*;
import static com.kieranmchall.guidecast.ControlledMedia.Cause.*;
import static com.kieranmchall.guidecast.ControlledMediaTest.refused;

public final class Media3InputTest {
    private static final String KEY = "live.ts";
    private static final Map<String, String> ICY = Map.of("Icy-MetaData", "1");
    private static final Uri LIVE = Uri.parse(ROOT + KEY);

    private static void check(boolean ok) {
        if (!ok) throw new AssertionError();
    }

    private static void hls() throws Exception {
        check(ROLE.code.equals("TVM-ROLE") && KEY_REQUEST.code.equals("TVM-KEY")
                && LOAD_TYPE.code.equals("TVM-LOAD"));
        int[] calls = {0};
        Pull pull = (position, bytes, limit, stop) -> {
            calls[0]++;
            bytes[0] = (byte) position;
            return 1;
        };
        // Identical extensions ensure only the host registration decides the role.
        DataSpec index = new DataSpec(Uri.parse(ROOT + "index.bin"), 0, -1);
        DataSpec child = new DataSpec(Uri.parse(ROOT + "child.bin"), 0, -1);
        DataSpec part = new DataSpec(Uri.parse(ROOT + "part.bin"), 5, 1);
        DataSpec film = new DataSpec(Uri.parse(ROOT + "film.bin"), 5, 1);
        try (ControlledMedia scope = ControlledMedia.streaming(Map.of(
                "index.bin", new Resource(Role.PLAYLIST, 1, pull),
                "child.bin", new Resource(Role.PLAYLIST, 1, pull),
                "part.bin", new Resource(Role.SEGMENT, 6, pull),
                "film.bin", new Resource(Role.PROGRESSIVE, 6, pull)))) {
            Media3Input playlist = new Media3Input(scope, C.DATA_TYPE_MANIFEST);
            Media3Input segment = new Media3Input(scope, C.DATA_TYPE_MEDIA);
            Media3Input progressive = new Media3Input(scope);
            Media3Input key = new Media3Input(scope, C.DATA_TYPE_DRM);
            index.httpRequestHeaders = ICY;
            part.httpRequestHeaders = ICY;
            refused(HEADERS, () -> playlist.open(index));
            refused(HEADERS, () -> segment.open(part));
            index.httpRequestHeaders = Map.of();
            part.httpRequestHeaders = Map.of();
            refused(KEY_REQUEST, () -> key.open(part));
            refused(KEY_REQUEST, () -> key.open(index));
            for (int type : new int[] {-1, 0, 2, 5, 6, 7, 10000, Integer.MAX_VALUE}) {
                Media3Input unknown = new Media3Input(scope, type);
                refused(LOAD_TYPE, () -> unknown.open(part));
                check(unknown.starts == 0 && unknown.getUri() == null);
            }
            refused(ROLE, () -> playlist.open(part));
            refused(ROLE, () -> playlist.open(film));
            refused(ROLE, () -> segment.open(child));
            refused(ROLE, () -> segment.open(film));
            refused(ROLE, () -> progressive.open(index));
            refused(ROLE, () -> progressive.open(part));
            for (Media3Input input : new Media3Input[] {playlist, segment}) {
                refused(DESTINATION, () -> input.open(new DataSpec(
                        Uri.parse("https://private-marker.invalid/part.bin"), 0, -1)));
                refused(DESTINATION, () -> input.open(new DataSpec(
                        Uri.parse(ROOT + "part.bin?private-marker"), 0, -1)));
            }
            refused(RANGE, () -> segment.open(new DataSpec(part.uri, 5, 2)));
            for (Media3Input input : new Media3Input[] {key, playlist, segment, progressive}) {
                check(input.starts == 0 && input.getUri() == null && input.transferred == 0);
            }
            check(calls[0] == 0);
            byte[] out = new byte[1];
            for (DataSpec request : new DataSpec[] {index, child, child}) {
                check(playlist.open(request) == 1 && playlist.read(out, 0, 1) == 1);
                playlist.close();
            }
            check(segment.open(part) == 1 && segment.read(out, 0, 1) == 1 && out[0] == 5);
            segment.close();
            check(calls[0] == 4 && playlist.ends == 3 && segment.ends == 1);
        }
    }

    private static void ranges() throws Exception {
        long start = 1L << 33;
        int[] calls = {0};
        Resource movie = new Resource(Role.PROGRESSIVE, Long.MAX_VALUE, (position, bytes, limit, stop) -> {
            check(!stop.cancelled() && bytes.length == 65536);
            check(position == start + calls[0] * 65536L);
            check(limit == (calls[0]++ == 0 ? 65536 : 1));
            Arrays.fill(bytes, 0, limit, (byte) calls[0]);
            return limit;
        });
        Map<String, Resource> handles = new HashMap<>();
        handles.put("movie.mp4", movie);
        try (ControlledMedia scope = ControlledMedia.streaming(handles)) {
            handles.clear();
            Media3Input input = new Media3Input(scope);
            Uri uri = Uri.parse(ROOT + "movie.mp4");
            refused(DESTINATION, () -> input.open(new DataSpec(
                    Uri.parse("https://private-marker.invalid/movie.mp4"), 0, -1)));
            refused(DESTINATION, () -> input.open(new DataSpec(LIVE, 0, -1)));
            refused(RANGE, () -> input.open(new DataSpec(uri, Long.MAX_VALUE - 1, 2)));
            DataSpec request = new DataSpec(uri, start, 65537);
            request.httpMethod = 2;
            refused(METHOD, () -> input.open(request));
            request.httpMethod = DataSpec.HTTP_METHOD_GET;
            request.httpBody = new byte[] {1};
            refused(METHOD, () -> input.open(request));
            request.httpBody = null;
            for (Map<String, String> headers : Arrays.asList(
                    Map.of("key", "private-marker"), Map.of("Icy-MetaData", "0"),
                    Map.of("icy-metadata", "1"), Map.of("Icy-MetaData", "1 "),
                    Map.of("Icy-MetaData", "1", "Range", "bytes=1-"),
                    Map.of("Icy-MetaData", "1", "Authorization", "private-marker"))) {
                request.httpRequestHeaders = headers;
                refused(HEADERS, () -> input.open(request));
            }
            check(input.starts == 0 && input.getUri() == null);
            request.httpRequestHeaders = ICY;
            check(input.open(request) == 65537 && input.getUri() == uri);
            refused(BUSY, () -> input.open(request));
            byte[] out = new byte[65540];
            check(input.read(out, 0, 0) == 0 && calls[0] == 0);
            check(input.read(out, 1, 65538) == 65536);
            check(input.read(out, 65537, 3) == 1);
            check(out[0] == 0 && out[1] == 1 && out[65536] == 1 && out[65537] == 2 && out[65538] == 0);
            check(input.read(out, 0, 1) == -1 && calls[0] == 2);
            input.close();
            input.close();
            check(input.starts == 1 && input.ends == 1 && input.transferred == 65537);
            check(input.getUri() == null && input.open(new DataSpec(uri, start, -1)) == Long.MAX_VALUE - start);
            input.close();
        }
    }

    private static void sequential() throws Exception {
        int[] pulls = {0};
        Resource live = new Resource(Role.PROGRESSIVE, -1, (position, bytes, limit, stop) -> {
            check(position == pulls[0] && limit == 4);
            if (++pulls[0] == 4) return -1;
            bytes[0] = (byte) pulls[0];
            return 1;
        });
        try (ControlledMedia scope = ControlledMedia.streaming(Map.of(KEY, live))) {
            Media3Input input = new Media3Input(scope);
            refused(RANGE, () -> input.open(new DataSpec(LIVE, 1, -1)));
            refused(RANGE, () -> input.open(new DataSpec(LIVE, 0, 5)));
            DataSpec initial = new DataSpec(LIVE, 0, -1);
            initial.httpRequestHeaders = ICY;
            check(input.open(initial) == -1);
            byte[] out = new byte[4];
            for (int i = 1; i <= 3; i++) {
                check(input.read(out, 0, 4) == 1 && out[0] == i);
            }
            check(input.read(out, 0, 4) == -1 && input.read(out, 0, 4) == -1);
            check(pulls[0] == 4 && input.transferred == 3);
            input.close();
        }
    }

    private static void failure(Cause cause, String code, Pull pull) throws Exception {
        check(cause.code.equals(code));
        Resource resource = new Resource(Role.PROGRESSIVE, 10, (position, buffer, limit, stop) -> {
            buffer[0] = 1;
            return pull.read(position, buffer, limit, stop);
        });
        try (ControlledMedia scope = ControlledMedia.streaming(Map.of(KEY, resource))) {
            Media3Input input = new Media3Input(scope);
            input.open(new DataSpec(LIVE, 0, -1));
            byte[] out = {7};
            refused(cause, () -> input.read(out, 0, 1));
            check(Thread.interrupted() == (cause == INTERRUPTED));
            refused(CLOSED, () -> input.read(out, 0, 1));
            check(out[0] == 7 && input.transferred == 0);
            input.close();
        }
    }

    private static void cancellation(boolean revokeGrant) throws Exception {
        CountDownLatch started = new CountDownLatch(1);
        CountDownLatch finish = new CountDownLatch(1);
        Resource blocked = new Resource(Role.PROGRESSIVE, -1, (position, buffer, limit, stop) -> {
            started.countDown();
            check(stop.await(2000) && finish.await(2, TimeUnit.SECONDS));
            buffer[0] = 42;
            return 1;
        });
        Resource other = new Resource(Role.PROGRESSIVE, 1, (position, buffer, limit, stop) -> {
            buffer[0] = 9;
            return 1;
        });
        try (ControlledMedia scope = ControlledMedia.streaming(Map.of(KEY, blocked, "part.ts", other))) {
            PlaybackFocus focus = new PlaybackFocus(new ControlledMediaTest.Platform(), id -> {});
            focus.setForeground(true);
            check(focus.acquire(1) == PlaybackFocus.Result.GRANTED && focus.grant(1).bind(scope::close));
            Media3Input input = new Media3Input(scope);
            Media3Input sibling = new Media3Input(scope);
            DataSpec part = new DataSpec(Uri.parse(ROOT + "part.ts"), 0, -1);
            input.open(new DataSpec(LIVE, 0, -1));
            byte[] out = {7};
            FutureTask<Void> waiting = new FutureTask<>(() -> {
                refused(CLOSED, () -> input.read(out, 0, 1));
                return null;
            });
            new Thread(waiting).start();
            check(started.await(2, TimeUnit.SECONDS));
            refused(BUSY, () -> input.read(out, 0, 1));
            check(sibling.open(part) == 1);
            if (revokeGrant) {
                focus.setForeground(false);
                refused(CLOSED, () -> sibling.read(out, 0, 1));
                refused(CLOSED, () -> new Media3Input(scope).open(part));
            } else {
                input.close();
                check(input.open(part) == 1);
                check(sibling.read(out, 0, 1) == 1 && out[0] == 9);
                // The old pull still holds a slot alongside the two current loads.
                for (int i = 3; i < 8; i++) scope.open(Role.PROGRESSIVE, ROOT + KEY, true, false, 0, -1);
                refused(BUSY, () -> scope.open(Role.PROGRESSIVE, ROOT + KEY, true, false, 0, -1));
            }
            finish.countDown();
            waiting.get(2, TimeUnit.SECONDS);
            check(out[0] == (revokeGrant ? 7 : 9) && input.transferred == 0);
            if (!revokeGrant) {
                scope.open(Role.PROGRESSIVE, ROOT + KEY, true, false, 0, -1).close();
                check(input.read(out, 0, 1) == 1 && input.transferred == 1);
            }
            sibling.close();
            input.close();
            check(input.starts == input.ends && sibling.starts == sibling.ends);
            focus.detach();
        }
    }

    private static void grantedPull(boolean dispatch) throws Exception {
        PlaybackFocus focus = new PlaybackFocus(new ControlledMediaTest.Platform(), id -> {});
        focus.setForeground(true);
        check(focus.acquire(7) == PlaybackFocus.Result.GRANTED);
        PlaybackFocus.Grant grant = focus.grant(7);
        LinkedBlockingQueue<Runnable> platform = new LinkedBlockingQueue<>();
        LinkedBlockingQueue<Consumer<Object>> replies = new LinkedBlockingQueue<>();
        ControlledMedia scope = ControlledMedia.forGrant(grant, KEY, -1, platform::add,
                (id, position, limit, reply) -> {
                    check(id == 7 && position == 0 && limit == 1);
                    replies.add(reply);
                });
        check(grant.bind(scope::close));
        Media3Input input = new Media3Input(scope);
        DataSpec spec = new DataSpec(LIVE, 0, -1);
        check(input.open(spec) == -1);
        refused(BUSY, () -> new Media3Input(scope).open(spec));
        byte[] out = {8};
        FutureTask<Void> blocked = new FutureTask<>(() -> {
            refused(CLOSED, () -> input.read(out, 0, 1));
            return null;
        });
        new Thread(blocked).start();
        Runnable posted = platform.poll(2, TimeUnit.SECONDS);
        check(posted != null);
        if (dispatch) posted.run();
        check(focus.acquire(7) == PlaybackFocus.Result.GRANTED);
        check(grant.activeId() == -1 && focus.grant(7).activeId() == 7);
        blocked.get(2, TimeUnit.SECONDS);
        if (dispatch) {
            byte[] late = {4};
            replies.remove().accept(late);
            check(late[0] == 0);
        } else posted.run();
        check(replies.isEmpty() && out[0] == 8 && input.transferred == 0);
        refused(CLOSED, () -> ControlledMedia.forGrant(grant, KEY, -1, platform::add, null));
        input.close();
        focus.detach();
    }

    private static void grantedBytes() throws Exception {
        PlaybackFocus focus = new PlaybackFocus(new ControlledMediaTest.Platform(), id -> {});
        focus.setForeground(true);
        check(focus.acquire(12) == PlaybackFocus.Result.GRANTED);
        PlaybackFocus.Grant grant = focus.grant(12);
        byte[] bytes = {4, 5};
        long offset = 1L << 34;
        ControlledMedia scope = ControlledMedia.forGrant(grant, KEY, offset + 4,
                command -> { command.run(); return true; },
                (id, position, limit, reply) -> {
                    check(id == 12);
                    if (position == offset) {
                        check(limit == 4);
                        reply.accept(bytes);
                    } else if (position == offset + 2) reply.accept("PULL");
                    else if (position == 1) reply.accept(new byte[5]);
                    else if (position == 4) reply.accept(CHANNEL_ERROR);
                    else if (position == 5) reply.accept(NO_HANDLER);
                    else if (position == 6) reply.accept(null);
                    else if (position == 2) reply.accept("private-marker");
                    else throw new IllegalStateException("private-marker");
                });
        check(grant.bind(scope::close));
        Media3Input input = new Media3Input(scope);
        byte[] out = new byte[4];
        Cause[] expected = {COUNT, PROTOCOL, SEND, CHANNEL_ERROR, NO_HANDLER, PROTOCOL};
        for (int i = 0; i < expected.length; i++) {
            input.open(new DataSpec(LIVE, i + 1, 4));
            Cause reason = expected[i];
            refused(reason, () -> input.read(out, 0, 4));
            input.close();
        }
        check(input.open(new DataSpec(LIVE, offset, -1)) == 4);
        check(input.read(out, 0, 4) == 2 && Arrays.equals(out, new byte[] {4, 5, 0, 0}));
        check(Arrays.equals(bytes, new byte[2]));
        refused(PULL, () -> input.read(out, 0, 4));
        input.close();
        focus.setForeground(false);
        refused(CLOSED, () -> input.open(new DataSpec(LIVE, 0, -1)));
    }

    private static void postFailure(boolean rejected) throws Exception {
        PlaybackFocus focus = new PlaybackFocus(new ControlledMediaTest.Platform(), id -> {});
        focus.setForeground(true);
        check(focus.acquire(5) == PlaybackFocus.Result.GRANTED);
        PlaybackFocus.Grant grant = focus.grant(5);
        ControlledMedia scope = ControlledMedia.forGrant(grant, KEY, -1, command -> {
            if (rejected) return false;
            throw new IllegalStateException("private-marker");
        }, (id, position, limit, reply) -> { throw new AssertionError(); });
        check(grant.bind(scope::close));
        Media3Input input = new Media3Input(scope);
        input.open(new DataSpec(LIVE, 0, -1));
        refused(rejected ? POST_REJECTED : POST_FAILED, () -> input.read(new byte[1], 0, 1));
        input.close();
        focus.detach();
    }

    private static void sameGrantSeek(boolean interrupt, boolean terminal, boolean revoke) throws Exception {
        PlaybackFocus focus = new PlaybackFocus(new ControlledMediaTest.Platform(), id -> {});
        focus.setForeground(true);
        check(focus.acquire(9) == PlaybackFocus.Result.GRANTED);
        PlaybackFocus.Grant grant = focus.grant(9);
        String key = interrupt ? "movie.mp4" : "movie.mkv";
        Uri address = Uri.parse(ROOT + key);
        LinkedBlockingQueue<Consumer<Object>> replies = new LinkedBlockingQueue<>();
        LinkedBlockingQueue<Long> positions = new LinkedBlockingQueue<>();
        ControlledMedia scope = ControlledMedia.forGrant(grant, key, 100,
                command -> { command.run(); return true; },
                (id, position, limit, reply) -> {
                    check(id == 9 && limit == 1);
                    positions.add(position);
                    replies.add(reply);
                });
        check(grant.bind(scope::close));
        Media3Input input = new Media3Input(scope);
        DataSpec first = new DataSpec(address, 0, -1);
        DataSpec seek = new DataSpec(address, 80, -1);
        first.httpRequestHeaders = seek.httpRequestHeaders = ICY;
        byte[] out = {8};
        check(input.open(first) == 100);
        FutureTask<Void> old = new FutureTask<>(() -> {
            refused(interrupt ? INTERRUPTED : CLOSED, () -> input.read(out, 0, 1));
            return null;
        });
        Thread loader = new Thread(old);
        loader.start();
        Consumer<Object> previous = replies.poll(2, TimeUnit.SECONDS);
        check(previous != null && positions.remove() == 0);
        if (interrupt) {
            loader.interrupt();
            old.get(2, TimeUnit.SECONDS);
        }
        input.close();
        check(input.open(seek) == 20);
        old.get(2, TimeUnit.SECONDS);
        CountDownLatch reading = new CountDownLatch(1);
        FutureTask<Void> next = new FutureTask<>(() -> {
            reading.countDown();
            if (revoke) refused(CLOSED, () -> input.read(out, 0, 1));
            else if (terminal) refused(PULL, () -> input.read(out, 0, 1));
            else check(input.read(out, 0, 1) == 1);
            return null;
        });
        new Thread(next).start();
        check(reading.await(2, TimeUnit.SECONDS));
        check(replies.poll(50, TimeUnit.MILLISECONDS) == null && out[0] == 8);
        if (revoke) {
            focus.setForeground(false);
            next.get(2, TimeUnit.SECONDS);
        }
        byte[] late = {3};
        previous.accept(terminal ? "PULL" : late);
        if (revoke) check(late[0] == 0);
        else if (!terminal) {
            Consumer<Object> current = replies.poll(2, TimeUnit.SECONDS);
            check(current != null && positions.remove() == 80 && late[0] == 0);
            previous.accept("PULL"); // A duplicate reply cannot retire the current request.
            current.accept(new byte[] {5});
        }
        next.get(2, TimeUnit.SECONDS);
        check(out[0] == (terminal || revoke ? 8 : 5) && replies.isEmpty() && positions.isEmpty());
        input.close();
        focus.detach();
    }

    public static void main(String[] args) throws Exception {
        check(POST_REJECTED.code.equals("TVM-POST") && POST_FAILED.code.equals("TVM-DISPATCH")
                && SEND.code.equals("TVM-SEND") && CHANNEL_ERROR.code.equals("TVM-CHANNEL")
                && NO_HANDLER.code.equals("TVM-HANDLER") && PROTOCOL.code.equals("TVM-REPLY")
                && DRAIN_TIMEOUT.code.equals("TVM-DRAIN"));
        for (boolean interrupt : new boolean[] {true, false}) {
            postFailure(interrupt);
            sameGrantSeek(interrupt, false, false);
            sameGrantSeek(interrupt, false, true);
            sameGrantSeek(interrupt, true, false);
        }
        grantedPull(false);
        grantedPull(true);
        grantedBytes();
        Pull eof = (p, b, n, s) -> -1;
        refused(INPUT, () -> ControlledMedia.streaming(Map.of("../bad.ts", new Resource(Role.PROGRESSIVE, 1, eof))));
        refused(INPUT, () -> ControlledMedia.streaming(Map.of(KEY, new Resource(Role.PROGRESSIVE, -2, eof))));
        refused(INPUT, () -> ControlledMedia.streaming(Map.of(KEY, new Resource(Role.PROGRESSIVE, 1, null))));
        refused(INPUT, () -> ControlledMedia.streaming(Map.of(KEY, new Resource(null, 1, eof))));
        hls();
        ranges();
        sequential();
        failure(TRUNCATED, "TVM-SHORT", eof);
        for (int invalid : new int[] {-2, 0, 2}) {
            failure(COUNT, "TVM-COUNT", (p, b, n, s) -> invalid);
        }
        failure(PULL, "TVM-PULL", (p, b, n, s) -> { throw new IOException("private-marker"); });
        failure(PULL, "TVM-PULL", (p, b, n, s) -> { throw new IllegalStateException("private-marker"); });
        failure(RANGE, "TVM-RANGE", (p, b, n, s) -> {
            Refused error = new Refused(RANGE);
            error.initCause(new IOException("private-marker"));
            throw error;
        });
        failure(INTERRUPTED, "TVM-INTERRUPTED", (p, b, n, s) -> { throw new InterruptedException(); });
        cancellation(false);
        cancellation(true);
        System.out.println("Media3 request roles, bounded pulls, ranges, revocation and redaction passed.");
    }
}
