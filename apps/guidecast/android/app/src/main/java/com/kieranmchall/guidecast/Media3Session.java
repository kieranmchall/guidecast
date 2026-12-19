package com.kieranmchall.guidecast;

import android.content.Context;
import android.os.Handler;
import android.view.Surface;
import androidx.media3.common.C;
import androidx.media3.common.MediaItem;
import androidx.media3.common.Player;
import androidx.media3.common.VideoSize;
import androidx.media3.common.util.UnstableApi;
import androidx.media3.exoplayer.ExoPlayer;
import androidx.media3.exoplayer.drm.DrmSessionManager;
import androidx.media3.exoplayer.hls.HlsMediaSource;
import androidx.media3.exoplayer.source.MediaSource;
import androidx.media3.exoplayer.source.ProgressiveMediaSource;
import androidx.media3.exoplayer.upstream.DefaultLoadErrorHandlingPolicy;
import io.flutter.plugin.common.MethodChannel;
import io.flutter.view.TextureRegistry;
import java.util.Arrays;
import java.util.Objects;
import java.util.function.Consumer;

/**
 * One platform-thread session. The setup host registers no start command.
 * One foreground grant owns the player and its optional Flutter texture.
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

    enum Result {
        ACCEPTED(null), CLOSED("TVM-CLOSED"), ALREADY_STARTED("TVM-STARTED"),
        SOURCE_FAILED("TVM-FACTORY"), ENGINE_FAILED("TVM-ENGINE"),
        SURFACE_FAILED("TVM-SURFACE"), PREPARE_FAILED("TVM-PREPARE"),
        PLAY_FAILED("TVM-PLAY"), PAUSE_FAILED("TVM-PAUSE"), SEEK_FAILED("TVM-SEEK"),
        INVALID_POSITION("TVM-POSITION"), NOT_SEEKABLE("TVM-UNSEEKABLE"),
        SEQUENTIAL("TVM-SEQUENTIAL"), NOT_STARTED("TVM-NOTSTARTED"),
        NO_SURFACE("TVM-NOSURFACE"), INVALID_SURFACE("TVM-INVALIDSURFACE"),
        ALLOCATION_FAILED("TVM-ALLOCATE"), TARGET_FAILED("TVM-TARGET"),
        CONFIGURE_FAILED("TVM-TEXTURE"),
        STATUS_FAILED("TVM-STATUS");

        final String code;
        Result(String code) { this.code = code; }
    }

    // A successful command only means accepted. The driver must check
    // actual playback and presentation separately before completing open.
    record Reply(Result result, PlaybackFocus.Cleanup cleanup, Status status) {}
    record Status(boolean buffering, boolean playing, boolean paused, boolean seekable,
                  long positionMs, long durationMs) {}

    private final ControlledMedia scope;
    private final PlaybackFocus.Grant grant;
    private final Format format;
    private final boolean bounded;
    private final Consumer<Media3Failure> failure;
    private final Consumer<PlaybackFocus.Cleanup> ended;
    private ExoPlayer player;
    private Media3Failure.Listener listener;
    private boolean closed, attached;
    private Output output;

    Media3Session(ControlledMedia scope, PlaybackFocus.Grant grant, Format format, long length,
                  Consumer<Media3Failure> failure, Consumer<PlaybackFocus.Cleanup> ended)
            throws ControlledMedia.Refused {
        this.scope = Objects.requireNonNull(scope);
        this.grant = grant;
        this.format = Objects.requireNonNull(format);
        this.bounded = length > 0;
        this.failure = Objects.requireNonNull(failure);
        this.ended = Objects.requireNonNull(ended);
        boolean missing = grant == null || grant.activeId() <= 0;
        if (missing || !grant.bind(this::release, this::releaseOutput)) {
            scope.close();
            throw new ControlledMedia.Refused(missing ? ControlledMedia.Cause.CLOSED : ControlledMedia.Cause.BUSY);
        }
    }

    // The Dart reader consumes supported HLS manifests and emits TS bytes.
    // Keep synthetic HLS and probe handles outside this progressive path.
    static Media3Session protectedInput(PlaybackFocus.Grant grant, Format format, long length,
                                        Handler main, MethodChannel focus,
                                        Consumer<Media3Failure> failure,
                                        Consumer<PlaybackFocus.Cleanup> ended) throws ControlledMedia.Refused {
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
        return new Media3Session(input, grant, format, length, failure, ended);
    }

    private boolean active() { return !closed && grant.activeId() > 0; }

    private Reply reply(Result result) {
        return new Reply(active() ? result : Result.CLOSED, null, null);
    }

    private Reply finish(Result result) {
        PlaybackFocus.Cleanup cleanup = grant.finish();
        return new Reply(cleanup == null ? Result.CLOSED : result, cleanup, null);
    }

    Reply startTexture(Context context, TextureRegistry registry) {
        if (!active()) return reply(Result.CLOSED);
        if (player != null || output != null) return reply(Result.ALREADY_STARTED);
        Result stage = Result.ALLOCATION_FAILED;
        try {
            FlutterVideoTexture texture = new FlutterVideoTexture(registry);
            if (!active()) {
                texture.release();
                return reply(Result.CLOSED);
            }
            output = new Output(texture);
            stage = Result.CONFIGURE_FAILED;
            // A decoder needs a surface before it can report video dimensions.
            // Allocate only a placeholder buffer until that first size event.
            texture.configure(1, 1, output::available, output::cleanup);
            if (!active()) return reply(Result.CLOSED);
            stage = Result.TARGET_FAILED;
            return start(context, output.available ? output.texture.surface() : null);
        } catch (RuntimeException failure) {
            return finish(stage);
        }
    }

    private void releaseOutput() {
        Output old = output;
        output = null;
        if (old != null) old.texture.release();
    }

    // Never accept a URL, caller-created MediaItem, sidecar, DRM configuration
    // or alternate player factory. Set play intent only after binding video.
    Reply start(Context context, Surface surface) {
        if (!active()) return reply(Result.CLOSED);
        if (player != null) return reply(Result.ALREADY_STARTED);
        Result stage = Result.SURFACE_FAILED;
        try {
            if (surface == null || !surface.isValid()) return finish(Result.INVALID_SURFACE);
            stage = Result.SOURCE_FAILED;
            MediaSource.Factory source = format == Format.HLS
                    ? new HlsMediaSource.Factory(type -> new Media3Input(scope, type))
                    : new ProgressiveMediaSource.Factory(() -> new Media3Input(scope));
            source.setDrmSessionManagerProvider(item -> DrmSessionManager.DRM_UNSUPPORTED);
            source.setLoadErrorHandlingPolicy(new NoRetry());
            stage = Result.ENGINE_FAILED;
            Handler handler = new Handler(context.getMainLooper());
            listener = new Media3Failure.Listener(grant, scope::close, handler::post, failure, ended);
            player = new ExoPlayer.Builder(context, source).setLooper(handler.getLooper()).build();
            player.addListener(listener);
            if (output != null) player.addListener(output);
            player.setPlayWhenReady(false);
            if (!active()) return reply(Result.CLOSED);
            stage = Result.SURFACE_FAILED;
            player.setVideoSurface(surface);
            if (!active()) return reply(Result.CLOSED);
            attached = true;
            stage = Result.PREPARE_FAILED;
            player.setMediaItem(MediaItem.fromUri(ControlledMedia.ROOT + format.key));
            if (!active()) return reply(Result.CLOSED);
            player.prepare();
            return play();
        } catch (RuntimeException failure) {
            return finish(stage);
        }
    }

    Reply play() {
        if (!active() || player == null) return reply(Result.NOT_STARTED);
        if (!attached) return reply(Result.NO_SURFACE);
        try {
            player.play();
            return reply(Result.ACCEPTED);
        } catch (RuntimeException failure) {
            return finish(Result.PLAY_FAILED);
        }
    }

    Reply pause() {
        if (!active() || player == null) return reply(Result.NOT_STARTED);
        try {
            player.pause();
            return reply(Result.ACCEPTED);
        } catch (RuntimeException failure) {
            return finish(Result.PAUSE_FAILED);
        }
    }

    private boolean sequential() {
        return !bounded || format == Format.TS || format == Format.HLS;
    }

    private boolean seekable() {
        return !sequential() && player.isCommandAvailable(Player.COMMAND_SEEK_IN_CURRENT_MEDIA_ITEM)
                && player.isCurrentMediaItemSeekable();
    }

    Reply seek(long positionMs) {
        if (!active() || player == null) return reply(Result.NOT_STARTED);
        if (positionMs < 0 || positionMs > Long.MAX_VALUE / 1000) return reply(Result.INVALID_POSITION);
        try {
            if (sequential()) return reply(Result.SEQUENTIAL);
            if (!seekable()) return reply(Result.NOT_SEEKABLE);
            long duration = player.getDuration();
            if (duration >= 0 && positionMs > duration) return reply(Result.INVALID_POSITION);
            player.seekTo(positionMs);
            return reply(Result.ACCEPTED);
        } catch (RuntimeException failure) {
            return finish(Result.SEEK_FAILED);
        }
    }

    Reply status() {
        if (!active() || player == null) return reply(Result.NOT_STARTED);
        Status status;
        try {
            long duration = player.getDuration();
            status = new Status(player.getPlaybackState() == Player.STATE_BUFFERING,
                    player.isPlaying(), !player.getPlayWhenReady(), seekable(),
                    player.getCurrentPosition(), duration < 0 ? -1 : duration);
        } catch (RuntimeException failure) {
            return finish(Result.STATUS_FAILED);
        }
        return active() ? new Reply(Result.ACCEPTED, null, status) : reply(Result.CLOSED);
    }

    // A temporary loss of the texture pauses audio too. Reattaching never
    // overrides a user's pause or implicitly resumes a background session.
    Reply surface(Surface surface) {
        if (!active() || player == null) return reply(Result.NOT_STARTED);
        try {
            if (surface != null && !surface.isValid()) return finish(Result.INVALID_SURFACE);
            if (surface == null) {
                Reply paused = pause();
                if (paused.result() != Result.ACCEPTED) return paused;
            }
            player.setVideoSurface(surface);
            // A reentrant terminal callback owns the failure and cleanup.
            if (!active()) return reply(Result.CLOSED);
            attached = surface != null;
            return reply(Result.ACCEPTED);
        } catch (RuntimeException failure) {
            return finish(Result.SURFACE_FAILED);
        }
    }

    // The producer owns every Surface. Re-fetch it after setSize and on
    // restoration, including when a replacement has the same dimensions.
    private final class Output implements Player.Listener {
        final FlutterVideoTexture texture;
        private int width, height;
        private boolean available = true, resizing, sizeChanged;

        Output(FlutterVideoTexture texture) { this.texture = texture; }

        @Override public void onVideoSizeChanged(VideoSize size) {
            if (!active() || (size.width == 0 && size.height == 0)) return;
            // Bound allocations even for malformed stream metadata. Include
            // landscape and portrait cinema 4K as well as UHD.
            if (size.width <= 0 || size.height <= 0 || size.width > 4096 || size.height > 4096
                    || (long) size.width * size.height > 4096L * 2160) {
                listener.fail(Media3Failure.Cause.VIDEO_SIZE_INVALID, null);
                return;
            }
            if (width == size.width && height == size.height) return;
            width = size.width;
            height = size.height;
            sizeChanged = true;
            if (available) bind();
        }

        void available() {
            if (!active()) return;
            available = true;
            if (player != null && !resizing) bind();
        }

        private void bind() {
            Media3Failure.Cause stage = Media3Failure.Cause.TEXTURE_RESIZE_FAILED;
            try {
                if (sizeChanged) {
                    sizeChanged = false;
                    resizing = true;
                    try {
                        texture.resize(width, height);
                    } finally {
                        resizing = false;
                    }
                }
                if (!active() || !available) return;
                stage = Media3Failure.Cause.SURFACE_UNAVAILABLE;
                Surface target = texture.surface();
                if (!active() || !available) return;
                if (target == null) {
                    listener.fail(stage, null);
                    return;
                }
                stage = Media3Failure.Cause.SURFACE_REBIND_FAILED;
                player.setVideoSurface(target);
                if (active()) attached = true;
            } catch (RuntimeException failure) {
                listener.fail(stage, null);
            }
        }

        void cleanup() {
            if (!active()) return;
            available = false;
            if (!attached) return;
            attached = false;
            Media3Failure.Cause stage = Media3Failure.Cause.SURFACE_PAUSE_FAILED;
            try {
                player.pause();
                stage = Media3Failure.Cause.SURFACE_DETACH_FAILED;
                if (active()) player.setVideoSurface(null);
            } catch (RuntimeException failure) {
                listener.fail(stage, null);
            }
        }
    }

    Reply stop() { return finish(Result.ACCEPTED); }

    private void release() {
        if (closed) return;
        closed = true;
        scope.close();
        ExoPlayer previous = player;
        player = null;
        if (previous != null) {
            try {
                listener.release(previous::release);
            } catch (RuntimeException error) {
                throw new IllegalStateException("TVM-RELEASE");
            }
        }
    }
}
