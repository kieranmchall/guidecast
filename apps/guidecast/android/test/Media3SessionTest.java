package com.kieranmchall.guidecast;

import android.content.Context;
import android.os.Handler;
import android.view.Surface;
import androidx.media3.common.C;
import androidx.media3.common.PlaybackException;
import androidx.media3.common.Player;
import androidx.media3.datasource.BaseDataSource;
import androidx.media3.datasource.DataSpec;
import androidx.media3.exoplayer.ExoPlayer;
import androidx.media3.exoplayer.drm.DrmSessionManager;
import androidx.media3.exoplayer.source.MediaSource;
import androidx.media3.exoplayer.source.ProgressiveMediaSource;
import io.flutter.plugin.common.MethodChannel;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.FutureTask;
import java.util.concurrent.TimeUnit;

import static com.kieranmchall.guidecast.Media3Session.Format.*;
import static com.kieranmchall.guidecast.Media3Session.Result.*;
import static com.kieranmchall.guidecast.PlaybackFocus.Result.*;

public final class Media3SessionTest extends MethodChannel implements PlaybackFocus.Platform {
    private final Context context = new Context();
    private final Surface video = new Surface();
    private final PlaybackFocus focus = new PlaybackFocus(this, id -> this.lost++);
    private final List<Media3Failure> errors = new ArrayList<>();
    private final List<PlaybackFocus.Cleanup> ends = new ArrayList<>();
    private final Media3Session session;
    private Runnable interrupt;
    private boolean refuseAbandon;
    private int abandoned, lost, pulls;

    private static void check(boolean ok) {
        if (!ok) throw new AssertionError();
    }

    private Media3SessionTest(Media3Session.Format format, long length) throws Exception {
        focus.setForeground(true);
        check(focus.acquire(7) == GRANTED);
        session = create(format, length);
    }

    private Media3Session create(Media3Session.Format format, long length) throws Exception {
        return Media3Session.protectedInput(focus.grant(7), format, length,
                new Handler(context.getMainLooper()), this, errors::add, ends::add);
    }

    @Override public void invokeMethod(String name, Object arguments, Result result) {
        check(name.equals("read") && arguments.equals(List.of(7L, 3L, 2)));
        pulls++;
        result.success(new byte[] {11, 12});
    }

    @Override public PlaybackFocus.Result acquire(Runnable loss) {
        interrupt = loss;
        return GRANTED;
    }

    @Override public void abandon() {
        abandoned++;
        if (refuseAbandon) throw new SecurityException("private-marker");
    }

    private ExoPlayer start() {
        check(session.start(context, video).result() == ACCEPTED);
        ExoPlayer player = ExoPlayer.current;
        check(player.calls.equals(List.of("listen", "intent", "surface", "item", "prepare", "play")));
        check(player.surface == video && player.intent);
        check(player.source.drm.apply(player.item) == DrmSessionManager.DRM_UNSUPPORTED);
        check(player.source.policy.getRetryDelayMsFor(null) == C.TIME_UNSET);
        check(player.source.policy.getFallbackSelectionFor(null, null) == null);
        return player;
    }

    private void closed() {
        check(session.start(context, video).result() == CLOSED);
        check("TVM-CLOSED".equals(session.play().result().code) && session.pause().result() == CLOSED);
        check(session.seek(1).result() == CLOSED && session.status().result() == CLOSED);
        check(session.surface(video).result() == CLOSED && session.stop().result() == CLOSED);
    }

    private void controls() throws Exception {
        check("TVM-NOTSTARTED".equals(session.play().result().code));
        try {
            create(MOVIE, 100);
            throw new AssertionError();
        } catch (ControlledMedia.Refused busy) {
            check(busy.cause == ControlledMedia.Cause.BUSY);
        }
        ExoPlayer player = start();
        check("TVM-STARTED".equals(session.start(context, video).result().code));
        check(player.item.uri().toString().equals("guidecast://fixture/movie.mp4"));
        check(session.status().status().buffering() && !session.status().status().playing());
        player.transition(Player.STATE_READY);
        check(session.status().status().playing());
        check(session.pause().result() == ACCEPTED && session.status().status().paused());
        check(!session.status().status().playing() && session.status().status().seekable());
        check(session.seek(6000).result() == ACCEPTED);
        check(session.status().status().positionMs() == 6000 && !player.intent);
        for (long value : new long[] {-1, 12001, Long.MAX_VALUE}) {
            check("TVM-POSITION".equals(session.seek(value).result().code));
        }
        player.command = false;
        check("TVM-UNSEEKABLE".equals(session.seek(10).result().code));
        player.command = true;
        player.seekable = false;
        check(!session.status().status().seekable() && session.seek(10).result() == NOT_SEEKABLE);
        check(player.position == 6000);
        player.duration = C.TIME_UNSET;
        check(session.status().status().durationMs() == -1);
        check(session.play().result() == ACCEPTED && player.intent);
        check(session.surface(null).result() == ACCEPTED && !player.intent && player.surface == null);
        check("TVM-NOSURFACE".equals(session.play().result().code) && !player.intent);
        Surface replacement = new Surface();
        check(session.surface(replacement).result() == ACCEPTED && player.surface == replacement);
        check(!player.intent && session.play().result() == ACCEPTED);
        check(ExoPlayer.current == player && player.position == 6000);

        BaseDataSource input = ((ProgressiveMediaSource.Factory) player.source).input.get();
        check(input.open(new DataSpec(player.item.uri(), 3, 2)) == 2);
        byte[] bytes = new byte[2];
        FutureTask<Integer> read = new FutureTask<>(() -> input.read(bytes, 0, 2));
        new Thread(read).start();
        context.getMainLooper().pollFirst(1, TimeUnit.SECONDS).run();
        check(read.get(1, TimeUnit.SECONDS) == 2 && bytes[0] == 11 && bytes[1] == 12 && pulls == 1);
        check(session.stop().cleanup() == PlaybackFocus.Cleanup.CLEAN);
        try {
            input.read(bytes, 0, 1);
            throw new AssertionError();
        } catch (ControlledMedia.Refused refused) {
            check(refused.cause == ControlledMedia.Cause.CLOSED);
        }
        closed();
        check(abandoned == 1 && lost == 0 && errors.isEmpty() && ends.isEmpty());
    }

    private static void lifecycle() throws Exception {
        for (int action = 0; action < 5; action++) {
            Media3SessionTest trial = new Media3SessionTest(TS, -1);
            ExoPlayer player = trial.start();
            check(!trial.session.status().status().seekable());
            check("TVM-SEQUENTIAL".equals(trial.session.seek(0).result().code));
            switch (action) {
                case 0 -> trial.focus.setForeground(false);
                case 1 -> trial.focus.detach();
                case 2 -> trial.interrupt.run();
                case 3 -> check(trial.focus.acquire(7) == GRANTED);
                case 4 -> trial.focus.abandon(7);
            }
            trial.focus.setForeground(true);
            trial.closed();
            player.transition(Player.STATE_ENDED);
            player.listener.onPlayerError(new PlaybackException(4001, null));
            check(trial.lost == (action < 3 ? 1 : 0));
            check(trial.abandoned == 1 && player.calls.contains("release"));
            check(trial.errors.isEmpty() && trial.ends.isEmpty() && trial.context.getMainLooper().isEmpty());
            check((trial.focus.grant(7) != null) == (action == 3));
        }
    }

    private static void surfaceTimeout(boolean ready, boolean replace) throws Exception {
        Media3SessionTest trial = new Media3SessionTest(MOVIE, 100);
        ExoPlayer player = trial.start();
        if (ready) player.transition(Player.STATE_READY);
        player.detachTimeout = true;
        player.releaseTimeout = replace;
        Media3Session.Reply reply = trial.session.surface(replace ? new Surface() : null);
        check(reply.result() == CLOSED && reply.cleanup() == null);
        check(!player.calls.contains("release") && trial.focus.acquire(7) == CLEANUP_PENDING);
        check(trial.errors.isEmpty() && trial.abandoned == 0);
        player.transition(Player.STATE_ENDED);
        player.listener.onPlayerError(new PlaybackException(4001, null));
        trial.closed();
        trial.context.getMainLooper().remove().run();
        check(trial.context.getMainLooper().isEmpty() && trial.abandoned == 1);
        check(player.calls.contains("release") && trial.errors.size() == 1 && trial.ends.isEmpty());
        Media3Failure failure = trial.errors.get(0);
        check(failure.cause == Media3Failure.Cause.DETACH_SURFACE_TIMEOUT);
        check(failure.code().equals(ready ? "TVR73" : "TVP73"));
        check(!failure.toString().contains("private-marker") && !reply.toString().contains("private-marker"));
        check(failure.cleanup == (replace ? PlaybackFocus.Cleanup.PLAYER : PlaybackFocus.Cleanup.CLEAN));
        check(replace == "TVM-RELEASE".equals(failure.playerCleanupCode()));
        check(trial.focus.acquire(7) == (replace ? CLEANUP_FAILED : GRANTED));
    }

    private static void terminal(boolean error) throws Exception {
        Media3SessionTest trial = new Media3SessionTest(MKV, 200);
        ExoPlayer player = trial.start();
        check(player.item.uri().toString().endsWith("/movie.mkv"));
        player.transition(Player.STATE_READY);
        player.releaseFails = trial.refuseAbandon = true;
        if (error) player.listener.onPlayerError(new PlaybackException(4001, null));
        player.transition(Player.STATE_ENDED);
        player.listener.onPlayerError(new PlaybackException(5002, null));
        trial.closed();
        check(trial.focus.acquire(7) == CLEANUP_PENDING && trial.abandoned == 0);
        check(trial.errors.isEmpty() && trial.ends.isEmpty());
        trial.context.getMainLooper().remove().run();
        check(trial.context.getMainLooper().isEmpty() && trial.abandoned == 1);
        check(trial.focus.acquire(7) == CLEANUP_FAILED);
        if (error) {
            check(trial.ends.isEmpty() && trial.errors.size() == 1);
            check(trial.errors.get(0).code().equals("TVR41"));
            check(trial.errors.get(0).cleanup == PlaybackFocus.Cleanup.BOTH);
        } else {
            check(trial.errors.isEmpty() && trial.ends.equals(List.of(PlaybackFocus.Cleanup.BOTH)));
        }
    }

    private static void failed(String step, String code) throws Exception {
        Media3SessionTest trial = new Media3SessionTest(MOVIE, 200);
        boolean controls = List.of("pause", "seek", "duration", "stop").contains(step);
        if (controls) trial.start().releaseFails = true;
        MediaSource.Factory.fail = step.equals("factory");
        ExoPlayer.fail = step;
        trial.refuseAbandon = true;
        Media3Session.Reply reply = switch (step) {
            case "pause" -> trial.session.pause();
            case "seek" -> trial.session.seek(0);
            case "duration" -> trial.session.status();
            case "stop" -> trial.session.stop();
            default -> trial.session.start(trial.context, trial.video);
        };
        MediaSource.Factory.fail = false;
        ExoPlayer.fail = null;
        check(step.equals("stop") ? reply.result() == ACCEPTED : code.equals(reply.result().code));
        check(reply.cleanup() == (controls ? PlaybackFocus.Cleanup.BOTH : PlaybackFocus.Cleanup.PLATFORM));
        check(!reply.toString().contains("private-marker") && trial.abandoned == 1);
        check(trial.focus.acquire(7) == CLEANUP_FAILED);
        trial.closed();
    }

    public static void main(String[] args) throws Exception {
        new Media3SessionTest(MOVIE, 100).controls();
        Media3SessionTest bad = new Media3SessionTest(MKV, -1);
        bad.video.valid = false;
        check("TVM-INVALIDSURFACE".equals(bad.session.start(bad.context, bad.video).result().code));
        check(bad.abandoned == 1);
        bad.closed();
        Media3SessionTest early = new Media3SessionTest(MOVIE, 100);
        early.focus.setForeground(false);
        early.closed();
        check(early.abandoned == 1);
        Media3SessionTest ended = new Media3SessionTest(MKV, -1);
        ExoPlayer player = ended.start();
        check(!ended.session.status().status().seekable() && ended.session.seek(0).result() == SEQUENTIAL);
        player.transition(Player.STATE_READY);
        player.transition(Player.STATE_ENDED);
        ended.context.getMainLooper().remove().run();
        check(ended.ends.equals(List.of(PlaybackFocus.Cleanup.CLEAN)));
        check(ended.focus.acquire(7) == GRANTED);
        ended.closed();
        check(ended.focus.grant(7) != null);
        lifecycle();
        for (boolean ready : new boolean[] {false, true}) {
            surfaceTimeout(ready, false);
            surfaceTimeout(ready, true);
        }
        terminal(true);
        terminal(false);
        failed("factory", "TVM-FACTORY");
        failed("build", "TVM-ENGINE");
        failed("surface", "TVM-SURFACE");
        failed("prepare", "TVM-PREPARE");
        failed("play", "TVM-PLAY");
        failed("pause", "TVM-PAUSE");
        failed("seek", "TVM-SEEK");
        failed("duration", "TVM-STATUS");
        failed("stop", null);
        System.out.println("Media3 grant, startup, controls, surfaces and terminal checks passed.");
    }
}
