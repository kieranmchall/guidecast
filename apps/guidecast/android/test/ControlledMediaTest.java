package com.kieranmchall.guidecast;

import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.Map;
import static com.kieranmchall.guidecast.ControlledMedia.*;
import static com.kieranmchall.guidecast.ControlledMedia.Cause.*;
import static com.kieranmchall.guidecast.PlaybackFocus.Result.*;

public final class ControlledMediaTest {
    private static void check(boolean ok) {
        if (!ok) throw new AssertionError();
    }

    interface Operation { void run() throws Exception; }

    static void refused(Cause cause, Operation op) throws Exception {
        try {
            op.run();
            throw new AssertionError("Expected refusal");
        } catch (Refused error) {
            check(error.cause == cause && error.getMessage().equals(cause.code));
            check(error.getCause() == null && error.getSuppressed().length == 0);
            check(!error.toString().contains("private-marker"));
        }
    }

    static final class Platform implements PlaybackFocus.Platform {
        Runnable lost;
        PlaybackFocus.Result reply = GRANTED;
        int grants, abandoned;
        boolean failed;
        public PlaybackFocus.Result acquire(Runnable callback) {
            grants++;
            lost = callback;
            if (failed) throw new IllegalStateException("private-marker");
            return reply;
        }
        public void abandon() { abandoned++; }
    }

    public static void main(String[] args) throws Exception {
        byte[] source = {1, 2, 3, 4, 5};
        String manifest = "#EXTM3U\n#EXTINF:1,\nsegment.ts\n#EXT-X-ENDLIST\n";
        byte[] listing = manifest.getBytes(StandardCharsets.US_ASCII);
        ControlledMedia media = new ControlledMedia(Map.of(
                "index.m3u8", new Snapshot(Role.PLAYLIST, listing),
                "segment.ts", new Snapshot(Role.SEGMENT, source)));
        Arrays.fill(source, (byte) 0);
        refused(ROLE, () -> media.open(Role.SEGMENT, ROOT + "index.m3u8", true, false, 0, -1));
        String segment = ROOT + "segment.ts";
        ControlledMedia.Reader playlist = media.open(Role.PLAYLIST, ROOT + "index.m3u8", true, false, 0, -1);
        byte[] out = new byte[listing.length];
        check(playlist.read(out, 0, out.length) == listing.length && Arrays.equals(out, listing));
        check(playlist.read(out, 0, 1) == -1);
        playlist.close();
        refused(CLOSED, () -> playlist.read(out, 0, 1));
        for (String target : List.of("https://private-marker.invalid/segment.ts",
                "http://private-marker.invalid", "file:///private-marker", "content://private-marker",
                "data:private-marker", ROOT + "../segment.ts", ROOT + "other.ts",
                segment + "?private-marker", segment + "#private-marker",
                ROOT + "private-marker%2fsegment.ts")) {
            refused(DESTINATION, () -> media.open(Role.SEGMENT, target, true, false, 0, -1));
        }
        refused(METHOD, () -> media.open(Role.SEGMENT, segment, false, false, 0, -1));
        refused(HEADERS, () -> media.open(Role.SEGMENT, segment, true, true, 0, -1));
        refused(INPUT, () -> new ControlledMedia(Map.of(
                "a.ts", new Snapshot(Role.SEGMENT, new byte[2097153]))));
        refused(INPUT, () -> new ControlledMedia(Map.of(
                "../file", new Snapshot(Role.SEGMENT, new byte[1]))));
        refused(INPUT, () -> new ControlledMedia(Map.of("a.ts", new Snapshot(null, new byte[1]))));
        for (long[] range : new long[][] {{-1, 1}, {0, 0}, {0, -2}, {2, 4},
                {6, -1}, {Long.MAX_VALUE, 2}, {2, Long.MAX_VALUE}}) {
            refused(RANGE, () -> media.open(Role.SEGMENT, segment, true, false, range[0], range[1]));
        }
        ControlledMedia.Reader reader = media.open(Role.SEGMENT, segment, true, false, 1, 3);
        check(reader.remaining() == 3 && reader.read(out, 0, 0) == 0);
        refused(READ, () -> reader.read(out, 1, Integer.MAX_VALUE));
        check(reader.read(out, 0, 2) == 2 && out[0] == 2 && out[1] == 3);
        check(reader.read(out, 2, 8) == 1 && out[2] == 4);
        check(reader.read(out, 0, 1) == -1);
        ControlledMedia.Reader active = media.open(Role.SEGMENT, segment, true, false, 0, -1);
        Platform platform = new Platform();
        List<Long> lost = new ArrayList<>();
        PlaybackFocus focus = new PlaybackFocus(platform, lost::add);
        check(focus.acquire(1) == DENIED && platform.grants == 0);
        focus.setForeground(true);
        check(focus.acquire(1) == GRANTED);
        Runnable stale = platform.lost;
        PlaybackFocus.Grant first = focus.grant(1);
        check(first.bind(media::close) && !first.bind(() -> {}));
        check(focus.acquire(1) == GRANTED);
        check(first != focus.grant(1) && !first.bind(() -> {}));
        refused(CLOSED, () -> active.read(out, 0, 1));
        refused(CLOSED, () -> media.open(Role.SEGMENT, segment, true, false, 0, -1));
        stale.run();
        check(lost.isEmpty() && focus.grant(1) != null);
        platform.lost.run();
        platform.lost.run();
        check(lost.equals(List.of(1L)) && focus.grant(1) == null);
        platform.reply = DENIED;
        check(focus.acquire(2) == DENIED && focus.grant(2) == null);
        platform.failed = true;
        check(focus.acquire(3) == NATIVE_FAILURE);
        platform.failed = false;
        platform.reply = GRANTED;
        check(focus.acquire(4) == GRANTED);
        PlaybackFocus.Grant sleeping = focus.grant(4);
        focus.setForeground(false);
        focus.setForeground(true);
        check(!sleeping.bind(() -> {}) && focus.grant(4) == null);
        check(focus.acquire(5) == GRANTED);
        check(focus.grant(5).bind(() -> { throw new SecurityException("private-marker"); }));
        focus.detach();
        focus.setForeground(true);
        check(focus.acquire(6) == CLEANUP_FAILED);
        check(lost.equals(List.of(1L, 4L, 5L)) && platform.grants == platform.abandoned);
        System.out.println("Controlled media ranges, refusal, cancellation and focus passed.");
    }
}
