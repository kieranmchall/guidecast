package com.kieranmchall.guidecast;

import android.content.Context;
import android.view.Surface;
import androidx.media3.common.PlaybackException;
import androidx.media3.common.Player;
import androidx.media3.exoplayer.ExoPlayer;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import io.flutter.view.TextureRegistry;
import io.flutter.view.TextureRegistry.SurfaceProducer;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;

import static com.kieranmchall.guidecast.PlaybackFocus.Result.*;

public final class Media3HostTest extends MethodChannel implements PlaybackFocus.Platform {
    private final Context context = new Context();
    private final List<Object> events = new ArrayList<>();
    private final Media3Host host = Media3Host.playback(this, this, context, lifecycle -> {
        check(lifecycle == TextureRegistry.SurfaceLifecycle.resetInBackground);
        this.targets++;
        if (this.broken) throw new IllegalStateException("private-marker");
        return this.texture = new Texture(this.targets);
    });
    private Texture texture;
    private boolean configureFails, lookupFails, releaseFails, abandonFails;

    private final class Texture implements SurfaceProducer {
        final long id;
        Surface surface;
        Callback callback;
        boolean resizeFails, cycle, inside;
        int width, height, sizes, closed, gets;
        ExoPlayer engine;

        Texture(long id) { this.id = id; }
        public long id() { return id; }
        public void setSize(int width, int height) {
            check(closed == 0);
            if (configureFails || resizeFails) throw new IllegalStateException("private-marker");
            if (cycle) cleanup();
            sizes++;
            this.width = width;
            this.height = height;
            surface = new Surface();
            if (cycle) callback.onSurfaceAvailable();
        }
        public void setCallback(Callback callback) { this.callback = callback; }
        public Surface getSurface() {
            check(closed == 0);
            gets++;
            if (lookupFails) throw new IllegalStateException("private-marker");
            return surface;
        }
        void cleanup() {
            inside = true;
            callback.onSurfaceCleanup();
            inside = false;
        }
        public void release() {
            check(!inside && callback == null && closed++ == 0);
            if (engine != null) check(engine.calls.contains("release"));
            if (releaseFails) throw new IllegalStateException("private-marker");
        }
    }

    private Runnable interrupt;
    private boolean deny, broken;
    private int targets, releases;

    private static void check(boolean ok) {
        if (!ok) throw new AssertionError();
    }

    @Override public void invokeMethod(String name, Object arguments, Result result) {
        check(result == null && !arguments.toString().contains("private-marker"));
        events.add(List.of(name, arguments));
    }

    @Override public PlaybackFocus.Result acquire(Runnable loss) {
        interrupt = loss;
        return deny ? DENIED : GRANTED;
    }

    @Override public void abandon() {
        releases++;
        if (abandonFails) throw new IllegalStateException("private-marker");
    }

    private static Object send(Media3Host host, String method, Object args) {
        List<Object> replies = new ArrayList<>();
        host.onMethodCall(new MethodCall(method, args), new Result() {
            public void success(Object value) { replies.add(value); }
            public void notImplemented() { replies.add("unhandled"); }
            public void error(String code, String message, Object details) { throw new AssertionError(); }
        });
        check(replies.size() == 1 && !replies.toString().contains("private-marker"));
        return replies.get(0);
    }

    private void command(String expected, String method, Object... args) {
        check(send(host, method, Arrays.asList(args)).equals(Arrays.asList(expected, null, null)));
    }

    private void acquire(int id) {
        host.setForeground(true);
        check(send(host, "acquire", id).equals("GRANTED"));
    }

    private void denial() {
        Media3Host setup = Media3Host.setup(this, this);
        setup.setForeground(true);
        check(send(setup, "acquire", 7).equals("GRANTED"));
        for (String method : List.of("start", "seek", "status", "play", "pause", "stop")) {
            check(send(setup, method, List.of(7, "ts", -1)).equals("unhandled"));
        }
        setup.detach();
        check(send(host, "acquire", 1).equals("DENIED"));
        host.setForeground(true);
        deny = true;
        check(send(host, "acquire", 2L).equals("DENIED"));
        command("TVM-CLOSED", "start", 2, "ts", -1);
        deny = false;
        acquire(3);
        check(send(host, "acquire", 3).equals("NATIVE_FAILURE"));
        check(send(host, "abandon", 3.0).equals("unhandled"));
        check(send(host, "private-marker", 3).equals("unhandled"));
        command("TVM-INPUT", "start", 3.0, "ts", -1);
        command("TVM-INPUT", "start", 3, "ts", 100);
        command("TVM-INPUT", "start", 3, "mp4", 0);
        command("TVM-INPUT", "start", 3, "mp4", -2);
        command("TVM-INPUT", "start", 3, "mp4", 7.5);
        command("TVM-INPUT", "start", 3, "mkv", 7, "private-marker");
        command("TVM-INPUT", "start", 3, "private-marker", -1);
        command("TVM-INPUT", "start", 3, "hls", -1);
        command("TVM-NOTSTARTED", "play", 3);
        check(targets == 0);
        broken = true;
        check(send(host, "start", List.of(3, "mkv", 9)).equals(
                Arrays.asList("TVM-ALLOCATE", "CLEAN", null)));
        command("TVM-CLOSED", "play", 3);
        broken = false;
        lookupFails = true;
        acquire(4);
        check(send(host, "start", List.of(4, "mkv", 9)).equals(
                Arrays.asList("TVM-TARGET", "CLEAN", null)));
        check(texture.closed == 1);
    }

    private void controls() {
        acquire(7);
        command("ACCEPTED", "start", 7L, "mp4", 1L << 33);
        ExoPlayer player = ExoPlayer.current;
        command("TVM-STARTED", "start", 7, "mkv", 500);
        check(targets == 1 && player.item.uri().toString().equals("guidecast://fixture/movie.mp4"));
        player.transition(Player.STATE_READY);
        command("TVM-CLOSED", "stop", 6);
        command("TVM-INPUT", "stop", 7, 8);
        command("TVM-INPUT", "seek", 7, 0.5);
        command("TVM-POSITION", "seek", 7, -1);
        command("ACCEPTED", "pause", 7);
        command("ACCEPTED", "seek", 7, 3050L);
        check(send(host, "status", List.of(7)).equals(Arrays.asList("ACCEPTED", null,
                List.of(false, false, true, true, 3050L, 12000L))));
        command("ACCEPTED", "play", 7);
        check(player.intent);
        player.duration = androidx.media3.common.C.TIME_UNSET;
        check(send(host, "status", List.of(7)).equals(Arrays.asList("ACCEPTED", null,
                Arrays.asList(false, true, false, true, 3050L, null))));
        acquire(8);
        command("ACCEPTED", "start", 8, "ts", -1);
        player.transition(Player.STATE_ENDED);
        player.listener.onPlayerError(new PlaybackException(5002, null));
        command("TVM-CLOSED", "pause", 7);
        send(host, "abandon", 7);
        check(ExoPlayer.current.intent && events.isEmpty() && releases == 1);
        command("TVM-SEQUENTIAL", "seek", 8, 1);
        check(send(host, "stop", List.of(8)).equals(Arrays.asList("ACCEPTED", "CLEAN", null)));
        command("TVM-CLOSED", "stop", 8);
        check(releases == 2 && texture.closed == 1);
    }

    private void lifecycle(int action) {
        acquire(1);
        command("ACCEPTED", "start", 1, "mkv", 199L);
        ExoPlayer player = ExoPlayer.current;
        switch (action) {
            case 0 -> interrupt.run();
            case 1 -> host.setForeground(false);
            case 2 -> host.detach();
            case 3 -> send(host, "abandon", 1);
        }
        host.setForeground(true);
        player.transition(Player.STATE_ENDED);
        check(player.calls.contains("release") && releases == 1 && texture.closed == 1);
        check(context.getMainLooper().isEmpty());
        if (action == 2) check(send(host, "play", List.of(1)).equals("unhandled"));
        else command("TVM-CLOSED", "play", 1);
        if (action < 3) check(events.equals(List.of(List.of("lost", 1L))));
    }

    private void terminal(int action) {
        acquire(9);
        command("ACCEPTED", "start", 9, "ts", -1);
        ExoPlayer player = ExoPlayer.current;
        if (action != 0) {
            player.transition(Player.STATE_READY);
            player.releaseTimeout = true;
            player.listener.onPlayerError(new PlaybackException(2000,
                    new ControlledMedia.Refused(ControlledMedia.Cause.PULL)));
        }
        player.transition(Player.STATE_ENDED);
        check(events.isEmpty() && releases == 0);
        command("PENDING", "status", 9);
        if (action == 2) send(host, "abandon", 9);
        if (action == 3) host.setForeground(false);
        if (action == 4) host.detach();
        context.getMainLooper().remove().run();
        check(releases == 1 && texture.closed == 1 && context.getMainLooper().isEmpty());
        if (action == 0) check(events.equals(List.of(List.of("terminal",
                Arrays.asList(9L, null, null, "CLEAN")))));
        else if (action == 1) check(events.equals(List.of(List.of("terminal",
                List.of(9L, "TVR20", "TVM-PULL", "PLAYER")))));
        else if (action == 2) check(events.isEmpty());
        else check(events.equals(List.of(List.of("lost", 9L))));
    }

    private ExoPlayer openTexture() {
        acquire(1);
        command("ACCEPTED", "start", 1, "mp4", 65536);
        ExoPlayer player = texture.engine = ExoPlayer.current;
        check(player.surface == texture.surface && texture.gets == 1);
        check(texture.width == 1 && texture.height == 1 && targets == 1);
        return player;
    }

    private void continuity() {
        ExoPlayer player = openTexture();
        Texture original = texture;
        SurfaceProducer.Callback callbacks = texture.callback;
        player.transition(Player.STATE_READY);
        player.resize(0, 0);
        check(texture.sizes == 1);
        for (int[] size : new int[][] {{720, 576}, {1280, 720}, {1920, 1080}, {3840, 2160}}) {
            Surface old = player.surface;
            player.resize(size[0], size[1]);
            check(texture.width == size[0] && texture.height == size[1]);
            check(player.surface != old && player.surface == texture.surface);
            check(player.intent && ExoPlayer.current == player && targets == 1);
            int sizes = texture.sizes;
            player.resize(size[0], size[1]);
            check(texture.sizes == sizes);
        }
        int sizes = texture.sizes;
        texture.cleanup();
        texture.surface = new Surface();
        callbacks.onSurfaceAvailable();
        check(player.surface == texture.surface && !player.intent && sizes == texture.sizes);
        command("ACCEPTED", "play", 1);
        command("ACCEPTED", "seek", 1, 3500);
        texture.cleanup();
        check(!player.intent && player.surface == null);
        command("TVM-NOSURFACE", "play", 1);
        int gets = texture.gets;
        player.resize(1080, 1920);
        check(texture.gets == gets && texture.width == 3840);
        callbacks.onSurfaceAvailable();
        check(player.surface == original.surface && texture.width == 1080 && !player.intent);
        command("ACCEPTED", "play", 1);
        texture.cycle = true;
        player.resize(4096, 2160);
        check(!player.intent && player.surface == texture.surface && player.position == 3500);
        check(original == texture && targets == 1 && java.util.Collections.frequency(player.calls, "prepare") == 1);
        acquire(2);
        check(original.closed == 1);
        command("ACCEPTED", "start", 2, "ts", -1);
        callbacks.onSurfaceCleanup();
        callbacks.onSurfaceAvailable();
        player.resize(1280, 720);
        check(ExoPlayer.current.intent && ExoPlayer.current.surface == texture.surface);
        check(events.isEmpty() && original.closed == 1 && texture.closed == 0);
        host.detach();
        check(texture.closed == 1 && releases == 2);
    }

    private void surfaceFailure(int code) {
        ExoPlayer player = openTexture();
        player.transition(Player.STATE_READY);
        SurfaceProducer.Callback callbacks = texture.callback;
        switch (code) {
            case 73 -> {
                player.detachTimeout = true;
                texture.cleanup();
            }
            case 74 -> player.resize(Integer.MAX_VALUE, Integer.MAX_VALUE);
            case 75 -> {
                texture.resizeFails = true;
                player.resize(1280, 720);
            }
            case 76 -> {
                texture.cleanup();
                texture.surface.valid = false;
                callbacks.onSurfaceAvailable();
            }
            case 77 -> {
                texture.cleanup();
                ExoPlayer.fail = "surface";
                callbacks.onSurfaceAvailable();
            }
            case 78, 79 -> {
                ExoPlayer.fail = code == 78 ? "pause" : "surface";
                texture.cleanup();
            }
        }
        ExoPlayer.fail = null;
        command("PENDING", "status", 1);
        check(releases == 0 && texture.closed == 0 && events.isEmpty());
        callbacks.onSurfaceAvailable();
        player.transition(Player.STATE_ENDED);
        context.getMainLooper().remove().run();
        check(texture.closed == 1 && releases == 1 && context.getMainLooper().isEmpty());
        check(events.equals(List.of(List.of("terminal", Arrays.asList(1L, "TVR" + code, null, "CLEAN")))));
    }

    private void cleanupFailure(boolean playerFails, boolean focusFails, String expected) {
        ExoPlayer player = openTexture();
        releaseFails = true;
        player.releaseFails = playerFails;
        abandonFails = focusFails;
        player.resize(4096, 4096);
        context.getMainLooper().remove().run();
        check(events.equals(List.of(List.of("terminal", Arrays.asList(1L, "TVP74", null, expected)))));
        check(texture.closed == 1 && releases == 1);
        check(send(host, "acquire", 2).equals(List.of("CLEANUP_FAILED", expected)));
    }

    private void blockedAfterCancellation(int action, int mask, String expected) {
        ExoPlayer player = openTexture();
        player.releaseFails = (mask & 1) != 0;
        abandonFails = (mask & 2) != 0;
        releaseFails = (mask & 4) != 0;
        switch (action) {
            case 0 -> interrupt.run();
            case 1 -> {
                host.setForeground(false);
                host.setForeground(true);
            }
            case 2 -> send(host, "abandon", 1);
            case 3 -> { /* acquisition replaces the current tune */ }
        }
        for (int id : new int[] {2, 3}) {
            check(send(host, "acquire", id).equals(List.of("CLEANUP_FAILED", expected)));
            command("TVM-CLOSED", "start", id, "ts", -1);
        }
        check(releases == 1 && texture.closed == 1 && targets == 1);
        check(events.equals(action < 2 ? List.of(List.of("lost", 1L)) : List.of()));
    }

    private void startupFailure() {
        acquire(1);
        configureFails = true;
        check(send(host, "start", List.of(1, "mkv", 9)).equals(
                Arrays.asList("TVM-TEXTURE", "CLEAN", null)));
        check(texture.closed == 1 && releases == 1);
        configureFails = false;
        acquire(2);
        ExoPlayer.fail = "prepare";
        check(send(host, "start", List.of(2, "mkv", 9)).equals(
                Arrays.asList("TVM-PREPARE", "CLEAN", null)));
        ExoPlayer.fail = null;
        check(texture.closed == 1 && releases == 2 && ExoPlayer.current.calls.contains("release"));
    }

    public static void main(String[] args) {
        new Media3HostTest().denial();
        new Media3HostTest().controls();
        new Media3HostTest().continuity();
        new Media3HostTest().startupFailure();
        for (int code = 73; code <= 79; code++) new Media3HostTest().surfaceFailure(code);
        new Media3HostTest().cleanupFailure(false, false, "TEXTURE");
        new Media3HostTest().cleanupFailure(true, false, "PLAYER_TEXTURE");
        new Media3HostTest().cleanupFailure(false, true, "PLATFORM_TEXTURE");
        new Media3HostTest().cleanupFailure(true, true, "ALL");
        List<String> failures = List.of("PLAYER", "PLATFORM", "BOTH", "TEXTURE",
                "PLAYER_TEXTURE", "PLATFORM_TEXTURE", "ALL");
        for (int i = 0; i < 4; i++) {
            new Media3HostTest().lifecycle(i);
            for (int mask = 1; mask <= failures.size(); mask++) {
                new Media3HostTest().blockedAfterCancellation(i, mask, failures.get(mask - 1));
            }
        }
        for (int i = 0; i < 5; i++) new Media3HostTest().terminal(i);
        System.out.println("Media3 command gating, cleanup and redacted channel events passed.");
    }
}
