package com.kieranmchall.guidecast;

import android.content.Context;
import android.os.Handler;
import android.view.Surface;
import androidx.media3.common.C;
import androidx.media3.common.MediaItem;
import androidx.media3.common.util.UnstableApi;
import androidx.media3.exoplayer.ExoPlayer;
import androidx.media3.exoplayer.drm.DrmSessionManager;
import androidx.media3.exoplayer.hls.HlsMediaSource;
import androidx.media3.exoplayer.source.MediaSource;
import androidx.media3.exoplayer.source.ProgressiveMediaSource;
import androidx.media3.exoplayer.upstream.DefaultLoadErrorHandlingPolicy;
import io.flutter.plugin.common.MethodChannel;
import java.util.Arrays;
import java.util.Objects;
import java.util.function.Consumer;

/**
 * Preparation only. No start command registered by the setup host.
 * The caller owns the texture, the foreground grant owns this session.
 */
@UnstableApi
final class Media3Session {
    enum Format {
        HLS("index.m3u8"), TS("live.ts"), MOVIE("movie.mp4"), MKV("movie.mkv"), WEBM("probe.webm");
        final String key;
        Format(String key) { this.key = key; }
    }

    private static final class NoRetry extends DefaultLoadErrorHandlingPolicy {
        NoRetry() { super(0); }
        @Override public long getRetryDelayMsFor(LoadErrorInfo error) { return C.TIME_UNSET; }
        @Override public FallbackSelection getFallbackSelectionFor(
                FallbackOptions options, LoadErrorInfo error) { return null; }
    }

    enum Start {
        PREPARING, BUSY, CLOSED, NO_GRANT, SOURCE_FAILED, ENGINE_FAILED,
        SURFACE_FAILED, PREPARE_FAILED, RELEASE_FAILED
    }

    private final ControlledMedia scope;
    private PlaybackFocus.Grant inputOwner;
    private ExoPlayer player;
    private Media3Failure.Listener listener;
    private boolean closed, releaseFailed;

    private final Consumer<Media3Failure> failure;

    Media3Session(ControlledMedia scope, Consumer<Media3Failure> failure) {
        this.scope = Objects.requireNonNull(scope);
        this.failure = Objects.requireNonNull(failure);
    }

    // The Dart reader consumes supported HLS manifests and emits TS bytes.
    // Keep synthetic HLS and probe handles outside this progressive path.
    static Media3Session protectedInput(PlaybackFocus.Grant grant, Format format, long length,
                                        Handler main, MethodChannel focus,
                                        Consumer<Media3Failure> failure) throws ControlledMedia.Refused {
        if (format != Format.TS && format != Format.MOVIE && format != Format.MKV) {
            throw new ControlledMedia.Refused(ControlledMedia.Cause.INPUT);
        }
        ControlledMedia input = ControlledMedia.forGrant(grant, format.key, length, main::post,
                (id, position, limit, reply) -> focus.invokeMethod("read",
                        Arrays.asList(id, position, limit), new MethodChannel.Result() {
                            @Override public void success(Object value) { reply.accept(value); }
                            @Override public void error(String code, String message, Object details) {
                                reply.accept(ControlledMedia.Cause.CHANNEL_ERROR);
                            }
                            @Override public void notImplemented() { reply.accept(ControlledMedia.Cause.NO_HANDLER); }
                        }));
        Media3Session session = new Media3Session(input, failure);
        session.inputOwner = grant;
        return session;
    }

    // Platform thread. The session never accepts a URL, caller-created
    // MediaItem, sidecar, DRM configuration or alternate player factory.
    Start prepare(Context context, PlaybackFocus.Grant grant, Format format, Surface surface) {
        if (closed) return Start.CLOSED;
        if (player != null) return Start.BUSY;
        if (grant == null || (inputOwner != null && inputOwner != grant) || !grant.bind(this::release)) {
            release();
            return Start.NO_GRANT;
        }
        Start stage = Start.SOURCE_FAILED;
        try {
            MediaSource.Factory source = format == Format.HLS
                    ? new HlsMediaSource.Factory(type -> new Media3Input(scope, type))
                    : new ProgressiveMediaSource.Factory(() -> new Media3Input(scope));
            source.setDrmSessionManagerProvider(item -> DrmSessionManager.DRM_UNSUPPORTED);
            source.setLoadErrorHandlingPolicy(new NoRetry());
            stage = Start.ENGINE_FAILED;
            Handler handler = new Handler(context.getMainLooper());
            listener = new Media3Failure.Listener(grant, scope::close, handler::post, failure);
            player = new ExoPlayer.Builder(context, source).setLooper(handler.getLooper()).build();
            player.addListener(listener);
            player.setVolume(0f);
            player.setPlayWhenReady(false);
            stage = Start.SURFACE_FAILED;
            player.setVideoSurface(surface);
            stage = Start.PREPARE_FAILED;
            player.setMediaItem(MediaItem.fromUri(ControlledMedia.ROOT + format.key));
            player.prepare();
            return Start.PREPARING;
        } catch (RuntimeException failure) {
            PlaybackFocus.Cleanup cleanup = grant.finish();
            if (cleanup == null) return Start.CLOSED;
            return cleanup == PlaybackFocus.Cleanup.CLEAN ? stage : Start.RELEASE_FAILED;
        }
    }

    // A texture replacement must not rebuild or reopen the media source.
    void surface(Surface surface) {
        if (player != null) player.setVideoSurface(surface);
    }

    private void release() {
        // Keep a failed release visible to the focus owner, even if
        // preparation already tried to release this session.
        if (releaseFailed) throw new IllegalStateException("TVM-RELEASE");
        if (closed) return;
        closed = true;
        scope.close();
        ExoPlayer previous = player;
        player = null;
        if (previous != null) {
            try {
                listener.release(previous::release);
            } catch (RuntimeException error) {
                releaseFailed = true;
                throw new IllegalStateException("TVM-RELEASE");
            }
        }
    }
}
