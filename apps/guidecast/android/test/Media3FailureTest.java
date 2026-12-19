package com.kieranmchall.guidecast;

import androidx.media3.common.PlaybackException;
import androidx.media3.common.Player;
import androidx.media3.exoplayer.ExoTimeoutException;
import com.kieranmchall.guidecast.ControlledMedia.Role;
import com.kieranmchall.guidecast.ControlledMedia.Snapshot;
import java.io.IOException;
import java.lang.reflect.Field;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

import static com.kieranmchall.guidecast.Media3Failure.Stage.*;
import static com.kieranmchall.guidecast.PlaybackFocus.Result.*;

public final class Media3FailureTest {
    private static void check(boolean ok) {
        if (!ok) throw new AssertionError();
    }

    static final class Trial implements PlaybackFocus.Platform {
        final PlaybackFocus focus = new PlaybackFocus(this, id -> this.lost++);
        final List<Media3Failure> reports = new ArrayList<>();
        final ControlledMedia scope;
        final ControlledMedia.Reader input;
        final Media3Failure.Listener listener;
        Runnable loss, queued;
        int operation;
        boolean reject, denied;
        int abandoned, revoked, lost;
        boolean failPlayer, failFocus, reenter;

        Trial() throws Exception {
            scope = new ControlledMedia(Map.of("segment.ts",
                    new Snapshot(Role.SEGMENT, new byte[] {1, 2, 3})));
            input = scope.open(Role.SEGMENT, ControlledMedia.ROOT + "segment.ts", true, false, 0, -1);
            focus.setForeground(true);
            check(focus.acquire(7) == GRANTED);
            PlaybackFocus.Grant grant = focus.grant(7);
            listener = new Media3Failure.Listener(grant, scope::close, task -> {
                if (reject) return false;
                check(queued == null);
                queued = task;
                return true;
            }, report -> {
                check(focus.grant(7) == null && revoked == 1 && abandoned == 1);
                try {
                    input.read(new byte[1], 0, 1);
                    throw new AssertionError("Late read");
                } catch (ControlledMedia.Refused closed) {
                    check(closed.cause == ControlledMedia.Cause.CLOSED);
                }
                reports.add(report);
            }, cleanup -> { throw new AssertionError(); });
            check(grant.bind(this::release));
        }

        private void release() {
            revoked++;
            scope.close();
            listener.release(() -> {
                if (operation != 0) {
                    listener.onPlayerError(new PlaybackException(1003, new ExoTimeoutException(operation)));
                }
            });
            if (reenter) {
                check(focus.acquire(8) == CLEANUP_PENDING);
                listener.onPlayerError(new PlaybackException(1001, null));
                listener.onPlaybackStateChanged(Player.STATE_READY);
            }
            if (failPlayer) throw new IllegalStateException("private-marker");
        }

        @Override public PlaybackFocus.Result acquire(Runnable lost) {
            loss = lost;
            return GRANTED;
        }

        @Override public void abandon() {
            abandoned++;
            PlaybackFocus.checkAbandon(denied ? 0 : 1, 1);
            if (failFocus) throw new SecurityException("private-marker");
        }

        Media3Failure fail(int code, Throwable cause) {
            listener.onPlayerError(new PlaybackException(code, cause));
            listener.onPlayerError(new PlaybackException(1002, null));
            if (!reject) {
                check(reports.isEmpty() && revoked == 0 && focus.grant(7) == null);
                check(focus.acquire(7) == CLEANUP_PENDING);
                try {
                    input.read(new byte[1], 0, 1);
                    throw new AssertionError("Pending read");
                } catch (ControlledMedia.Refused closed) {
                    check(closed.cause == ControlledMedia.Cause.CLOSED);
                }
                queued.run();
            }
            check(reports.size() == 1 && lost == 0);
            return reports.get(0);
        }
    }

    // Pin every public suffix independently of the production enum order.
    private static final Map<Integer, String> EXPECTED = Map.ofEntries(
            Map.entry(-2, "01"), Map.entry(-3, "02"), Map.entry(-4, "03"),
            Map.entry(-6, "04"), Map.entry(-100, "05"), Map.entry(-102, "06"),
            Map.entry(-103, "07"), Map.entry(-104, "08"), Map.entry(-105, "09"),
            Map.entry(-106, "10"), Map.entry(-107, "11"), Map.entry(-108, "12"),
            Map.entry(-109, "13"), Map.entry(-110, "14"),
            Map.entry(1000, "15"), Map.entry(1001, "16"), Map.entry(1002, "17"),
            Map.entry(1003, "18"), Map.entry(1004, "19"),
            Map.entry(2000, "20"), Map.entry(2001, "21"), Map.entry(2002, "22"),
            Map.entry(2003, "23"), Map.entry(2004, "24"), Map.entry(2005, "25"),
            Map.entry(2006, "26"), Map.entry(2007, "27"), Map.entry(2008, "28"),
            Map.entry(3001, "31"), Map.entry(3002, "32"), Map.entry(3003, "33"),
            Map.entry(3004, "34"), Map.entry(4001, "41"), Map.entry(4002, "42"),
            Map.entry(4003, "43"), Map.entry(4004, "44"), Map.entry(4005, "45"),
            Map.entry(4006, "46"), Map.entry(5001, "51"), Map.entry(5002, "52"),
            Map.entry(5003, "53"), Map.entry(5004, "54"), Map.entry(6000, "60"),
            Map.entry(6001, "61"), Map.entry(6002, "62"), Map.entry(6003, "63"),
            Map.entry(6004, "64"), Map.entry(6005, "65"), Map.entry(6006, "66"),
            Map.entry(6007, "67"), Map.entry(6008, "68"),
            Map.entry(7000, "71"), Map.entry(7001, "72"));

    private static void mappings() throws Exception {
        Set<String> seen = new HashSet<>();
        for (Field field : PlaybackException.class.getFields()) {
            String name = field.getName();
            if (!name.startsWith("ERROR_CODE_")) continue;
            int value = field.getInt(null);
            for (boolean ready : new boolean[] {false, true}) {
                Trial trial = new Trial();
                if (ready) trial.listener.onPlaybackStateChanged(Player.STATE_READY);
                trial.listener.onPlaybackStateChanged(Player.STATE_BUFFERING);
                Media3Failure report = trial.fail(value, new IOException("private-marker"));
                check(report.stage == (ready ? AFTER_READY : PREPARING));
                check(name.equals("ERROR_CODE_" + report.cause.name()));
                check(report.code().equals((ready ? "TVR" : "TVP") + EXPECTED.get(value)));
                check(report.refusal == null && seen.add(report.code()));
                check(report.cleanup == PlaybackFocus.Cleanup.CLEAN);
                check(!report.toString().contains("private-marker"));
                check(trial.focus.acquire(7) == GRANTED);
                trial.listener.onPlayerError(new PlaybackException(value, null));
                check(trial.focus.grant(7) != null && trial.reports.size() == 1);
            }
        }
        check(seen.size() == EXPECTED.size() * 2);
        for (boolean ready : new boolean[] {false, true}) {
            Trial trial = new Trial();
            if (ready) trial.listener.onPlaybackStateChanged(Player.STATE_READY);
            Media3Failure detach = trial.fail(PlaybackException.ERROR_CODE_TIMEOUT,
                    new ExoTimeoutException(ExoTimeoutException.TIMEOUT_OPERATION_DETACH_SURFACE));
            check(detach.cause == Media3Failure.Cause.DETACH_SURFACE_TIMEOUT);
            check(detach.code().equals(ready ? "TVR73" : "TVP73") && seen.add(detach.code()));
            Trial unknownOperation = new Trial();
            if (ready) unknownOperation.listener.onPlaybackStateChanged(Player.STATE_READY);
            Media3Failure generic = unknownOperation.fail(PlaybackException.ERROR_CODE_TIMEOUT,
                    new ExoTimeoutException(945789));
            check(generic.cause == Media3Failure.Cause.TIMEOUT);
            check(generic.code().equals(ready ? "TVR18" : "TVP18"));
        }
        check(new Trial().fail(4001, new ExoTimeoutException(
                ExoTimeoutException.TIMEOUT_OPERATION_DETACH_SURFACE)).code().equals("TVP41"));
        Map<Media3Failure.Cause, String> output = Map.of(
                Media3Failure.Cause.VIDEO_SIZE_INVALID, "74",
                Media3Failure.Cause.TEXTURE_RESIZE_FAILED, "75",
                Media3Failure.Cause.SURFACE_UNAVAILABLE, "76",
                Media3Failure.Cause.SURFACE_REBIND_FAILED, "77",
                Media3Failure.Cause.SURFACE_PAUSE_FAILED, "78",
                Media3Failure.Cause.SURFACE_DETACH_FAILED, "79");
        for (var item : output.entrySet()) {
            for (boolean ready : new boolean[] {false, true}) {
                Trial trial = new Trial();
                if (ready) trial.listener.onPlaybackStateChanged(Player.STATE_READY);
                trial.listener.fail(item.getKey(), null);
                trial.queued.run();
                Media3Failure failure = trial.reports.get(0);
                check(failure.code().equals((ready ? "TVR" : "TVP") + item.getValue()));
                check(seen.add(failure.code()));
            }
        }
        check(seen.size() == (Media3Failure.Cause.values().length - 1) * 2);
        check(new Trial().fail(3002, null).code().equals("TVP32"));
        check(new Trial().fail(4001, null).code().equals("TVP41"));
        check(new Trial().fail(5002, null).code().equals("TVP52"));
        Trial unknown = new Trial();
        unknown.listener.onPlaybackStateChanged(Player.STATE_READY);
        Throwable cycle = new IOException("private-marker") {
            @Override public Throwable getCause() { return this; }
        };
        check(unknown.fail(945789, cycle).code().equals("TVR99"));
        Throwable broken = new IOException("private-marker") {
            @Override public Throwable getCause() { throw new IllegalStateException(); }
        };
        check(new Trial().fail(945789, broken).code().equals("TVP99"));
        for (Field field : Media3Failure.class.getDeclaredFields()) {
            check(field.getType().isEnum());
        }
        System.out.println("Distinct pre-ready and playback codes checked: " + seen.size());
    }

    private static void cleanup() throws Exception {
        for (ControlledMedia.Cause reason : ControlledMedia.Cause.values()) {
            for (int mask = 0; mask < 4; mask++) {
                Trial trial = new Trial();
                trial.failPlayer = (mask & 1) != 0;
                trial.failFocus = (mask & 2) != 0;
                trial.reenter = true;
                Throwable inner = new ControlledMedia.Refused(reason);
                Media3Failure result = trial.fail(2000, new IOException("private-marker", inner));
                check(result.code().equals("TVP20") && result.refusal == reason);
                check(trial.failPlayer == "TVM-RELEASE".equals(result.playerCleanupCode()));
                check(trial.failFocus == "TVM-ABANDON".equals(result.focusCleanupCode()));
                check(trial.focus.acquire(7) == (mask == 0 ? GRANTED : CLEANUP_FAILED));
            }
        }
    }

    private static void cancellations() throws Exception {
        for (int action = 0; action < 5; action++) {
            Trial trial = new Trial();
            switch (action) {
                case 0 -> trial.focus.abandon(7);
                case 1 -> trial.focus.setForeground(false);
                case 2 -> trial.focus.detach();
                case 3 -> trial.loss.run();
                case 4 -> check(trial.focus.acquire(7) == GRANTED);
            }
            trial.listener.onPlayerError(new PlaybackException(5002, null));
            check(trial.reports.isEmpty() && trial.revoked == 1 && trial.abandoned == 1);
            check((trial.focus.grant(7) != null) == (action == 4));
        }
    }

    public static void main(String[] args) throws Exception {
        Trial failed = new Trial();
        failed.operation = ExoTimeoutException.TIMEOUT_OPERATION_RELEASE;
        failed.denied = true;
        Media3Failure result = failed.fail(4001, null);
        check("TVM-RELEASE".equals(result.playerCleanupCode()));
        check("TVM-ABANDON".equals(result.focusCleanupCode()));
        check(failed.focus.acquire(7) == CLEANUP_FAILED);
        Trial surface = new Trial();
        surface.operation = ExoTimeoutException.TIMEOUT_OPERATION_DETACH_SURFACE;
        check(surface.fail(1003, null).cleanup == PlaybackFocus.Cleanup.CLEAN);
        Trial stopped = new Trial();
        stopped.operation = ExoTimeoutException.TIMEOUT_OPERATION_RELEASE;
        stopped.focus.abandon(7);
        check(stopped.reports.isEmpty() && stopped.focus.acquire(7) == CLEANUP_FAILED);
        Trial rejected = new Trial();
        rejected.reject = true;
        check(rejected.fail(4001, null).cleanup == PlaybackFocus.Cleanup.PLAYER);
        check(rejected.focus.acquire(8) == CLEANUP_FAILED);
        mappings();
        cleanup();
        cancellations();
        System.out.println("Media3 terminal, redaction and cancellation checks passed.");
    }
}
