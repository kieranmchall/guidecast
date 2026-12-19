package com.kieranmchall.guidecast;

import android.content.Context;
import android.os.Handler;
import android.view.Surface;
import androidx.media3.common.util.UnstableApi;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import java.util.Arrays;
import java.util.List;
import java.util.Objects;
import java.util.function.Function;

/** One platform-thread channel per engine. Only the host may supply a video target. */
@UnstableApi
final class Media3Host implements MethodChannel.MethodCallHandler {
    private final PlaybackFocus focus;
    private final MethodChannel channel;
    private final Context context;
    private final Function<PlaybackFocus.Grant, Surface> target;
    private Attempt current;
    private long lastRequest;
    private boolean detached;

    // No command from Flutter can upgrade a setup host to a playback host.
    static Media3Host setup(PlaybackFocus.Platform platform, MethodChannel channel) {
        return new Media3Host(platform, channel, null, null);
    }

    static Media3Host playback(PlaybackFocus.Platform platform, MethodChannel channel,
                               Context context, Function<PlaybackFocus.Grant, Surface> target) {
        return new Media3Host(platform, channel, Objects.requireNonNull(context),
                Objects.requireNonNull(target));
    }

    private Media3Host(PlaybackFocus.Platform platform, MethodChannel channel,
                       Context context, Function<PlaybackFocus.Grant, Surface> target) {
        this.context = context;
        this.channel = channel;
        this.target = target;
        focus = new PlaybackFocus(platform, id -> {
            current = null;
            notifyDart("lost", id);
        });
    }

    private void notifyDart(String method, Object value) {
        if (detached) return;
        try {
            channel.invokeMethod(method, value);
        } catch (RuntimeException unavailable) {
            // The grant and input are already revoked. Never log channel details.
        }
    }

    void setForeground(boolean visible) {
        if (detached) return;
        Attempt previous = current;
        // A terminal listener has already relinquished focus, so the focus
        // owner cannot send lost for that pending attempt on Home or detach.
        boolean pending = previous != null && previous.grant.activeId() <= 0;
        if (!visible) current = null;
        focus.setForeground(visible);
        if (!visible && pending) notifyDart("lost", previous.id);
    }

    void detach() {
        setForeground(false);
        detached = true;
    }

    private static boolean integer(Object value) {
        return value instanceof Integer || value instanceof Long;
    }

    @Override public void onMethodCall(MethodCall call, MethodChannel.Result result) {
        if (detached) {
            result.notImplemented();
            return;
        }
        if ("acquire".equals(call.method) || "abandon".equals(call.method)) {
            if (!integer(call.arguments)) {
                result.notImplemented();
                return;
            }
            long id = ((Number) call.arguments).longValue();
            if ("acquire".equals(call.method)) {
                // AudioFocusLease assigns increasing IDs across accounts. A
                // replayed start or stop must never target a recycled number.
                if (target != null && id <= lastRequest) {
                    result.success(PlaybackFocus.Result.NATIVE_FAILURE.name());
                    return;
                }
                lastRequest = id;
                PlaybackFocus.Result decision = focus.acquire(id);
                if (decision != PlaybackFocus.Result.CLEANUP_PENDING) current = null;
                result.success(decision.name());
            } else {
                if (current != null && current.id == id) current = null;
                focus.abandon(id);
                result.success(null);
            }
            return;
        }
        if (target == null) {
            result.notImplemented();
            return;
        }
        int size = switch (call.method) {
            case "start" -> 3;
            case "seek" -> 2;
            case "status", "pause", "play", "stop" -> 1;
            default -> 0;
        };
        if (size == 0) {
            result.notImplemented();
            return;
        }
        if (!(call.arguments instanceof List<?> args) || args.size() != size
                || !integer(args.get(0)) || (size == 2 && !integer(args.get(1)))) {
            result.success(response("TVM-INPUT", null, null));
            return;
        }
        long id = ((Number) args.get(0)).longValue();
        PlaybackFocus.Grant grant = focus.grant(id);
        if (grant == null) {
            // A listener revoked the grant but has not completed teardown.
            // Keep its terminal event authoritative over in-flight commands.
            result.success(response(current != null && current.id == id
                    ? "PENDING" : "TVM-CLOSED", null, null));
            return;
        }
        if ("start".equals(call.method)) {
            result.success(start(grant, args));
            return;
        }
        if (current == null || current.grant != grant) {
            result.success(response("TVM-NOTSTARTED", null, null));
            return;
        }
        Media3Session session = current.session;
        result.success(reply(switch (call.method) {
            case "play" -> session.play();
            case "pause" -> session.pause();
            case "seek" -> session.seek(((Number) args.get(1)).longValue());
            case "status" -> session.status();
            case "stop" -> session.stop();
            default -> throw new AssertionError();
        }));
    }

    private List<?> start(PlaybackFocus.Grant grant, List<?> args) {
        if (current != null) return response("TVM-STARTED", null, null);
        if (!(args.get(1) instanceof String name) || !integer(args.get(2))) {
            return response("TVM-INPUT", null, null);
        }
        Media3Session.Format format = switch (name) {
            case "ts" -> Media3Session.Format.TS;
            case "mp4" -> Media3Session.Format.MOVIE;
            case "mkv" -> Media3Session.Format.MKV;
            default -> null;
        };
        long length = ((Number) args.get(2)).longValue();
        if (format == null || length < -1 || length == 0
                || (format == Media3Session.Format.TS && length != -1)) {
            return response("TVM-INPUT", null, null);
        }
        Attempt attempt = new Attempt(grant);
        try {
            attempt.session = Media3Session.protectedInput(grant, format, length,
                    new Handler(context.getMainLooper()), channel,
                    error -> attempt.terminal(error, error.cleanup),
                    cleanup -> attempt.terminal(null, cleanup));
        } catch (ControlledMedia.Refused refusal) {
            return response(refusal.cause.code, null, null);
        }
        current = attempt;
        Surface surface;
        try {
            surface = target.apply(grant);
        } catch (RuntimeException failure) {
            if (current == attempt) current = null;
            return response("TVM-TARGET", grant.finish(), null);
        }
        return reply(attempt.session.start(context, surface));
    }

    private List<?> reply(Media3Session.Reply reply) {
        if (reply.cleanup() != null) current = null;
        if (reply.result() == Media3Session.Result.CLOSED && current != null) {
            return response("PENDING", null, null);
        }
        Media3Session.Status status = reply.status();
        return response(reply.result().code == null ? "ACCEPTED" : reply.result().code, reply.cleanup(),
                status == null ? null : Arrays.asList(status.buffering(), status.playing(),
                        status.paused(), status.seekable(), status.positionMs(),
                        status.durationMs() < 0 ? null : status.durationMs()));
    }

    private static List<?> response(String code, PlaybackFocus.Cleanup cleanup, List<?> status) {
        return Arrays.asList(code, cleanup == null ? null : cleanup.name(), status);
    }

    private final class Attempt {
        final PlaybackFocus.Grant grant;
        final long id;
        Media3Session session;

        Attempt(PlaybackFocus.Grant grant) {
            this.grant = grant;
            this.id = grant.activeId();
        }

        void terminal(Media3Failure error, PlaybackFocus.Cleanup cleanup) {
            if (current != this) return;
            current = null;
            notifyDart("terminal", Arrays.asList(id, error == null ? null : error.code(),
                    error == null || error.refusal == null ? null : error.refusal.code, cleanup.name()));
        }
    }
}
