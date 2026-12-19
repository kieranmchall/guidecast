package com.kieranmchall.guidecast;

import androidx.media3.common.PlaybackException;
import androidx.media3.common.Player;
import androidx.media3.common.util.UnstableApi;
import androidx.media3.exoplayer.ExoTimeoutException;
import java.util.function.Consumer;
import java.util.function.Predicate;

import static androidx.media3.common.PlaybackException.*;

/** An allowlisted terminal event. No raw throwable or native value leaves the listener. */
@UnstableApi
final class Media3Failure {
    enum Stage {
        PREPARING("TVP"), AFTER_READY("TVR");

        final String prefix;
        Stage(String prefix) { this.prefix = prefix; }
    }

    enum Cause {
        INVALID_STATE(ERROR_CODE_INVALID_STATE, "01"),
        BAD_VALUE(ERROR_CODE_BAD_VALUE, "02"),
        PERMISSION_DENIED(ERROR_CODE_PERMISSION_DENIED, "03"),
        NOT_SUPPORTED(ERROR_CODE_NOT_SUPPORTED, "04"),
        DISCONNECTED(ERROR_CODE_DISCONNECTED, "05"),
        AUTHENTICATION_EXPIRED(ERROR_CODE_AUTHENTICATION_EXPIRED, "06"),
        PREMIUM_ACCOUNT_REQUIRED(ERROR_CODE_PREMIUM_ACCOUNT_REQUIRED, "07"),
        CONCURRENT_STREAM_LIMIT(ERROR_CODE_CONCURRENT_STREAM_LIMIT, "08"),
        PARENTAL_CONTROL_RESTRICTED(ERROR_CODE_PARENTAL_CONTROL_RESTRICTED, "09"),
        NOT_AVAILABLE_IN_REGION(ERROR_CODE_NOT_AVAILABLE_IN_REGION, "10"),
        SKIP_LIMIT_REACHED(ERROR_CODE_SKIP_LIMIT_REACHED, "11"),
        SETUP_REQUIRED(ERROR_CODE_SETUP_REQUIRED, "12"),
        END_OF_PLAYLIST(ERROR_CODE_END_OF_PLAYLIST, "13"),
        CONTENT_ALREADY_PLAYING(ERROR_CODE_CONTENT_ALREADY_PLAYING, "14"),
        UNSPECIFIED(ERROR_CODE_UNSPECIFIED, "15"),
        REMOTE_ERROR(ERROR_CODE_REMOTE_ERROR, "16"),
        BEHIND_LIVE_WINDOW(ERROR_CODE_BEHIND_LIVE_WINDOW, "17"),
        TIMEOUT(ERROR_CODE_TIMEOUT, "18"),
        FAILED_RUNTIME_CHECK(ERROR_CODE_FAILED_RUNTIME_CHECK, "19"),
        IO_UNSPECIFIED(ERROR_CODE_IO_UNSPECIFIED, "20"),
        IO_NETWORK_CONNECTION_FAILED(ERROR_CODE_IO_NETWORK_CONNECTION_FAILED, "21"),
        IO_NETWORK_CONNECTION_TIMEOUT(ERROR_CODE_IO_NETWORK_CONNECTION_TIMEOUT, "22"),
        IO_INVALID_HTTP_CONTENT_TYPE(ERROR_CODE_IO_INVALID_HTTP_CONTENT_TYPE, "23"),
        IO_BAD_HTTP_STATUS(ERROR_CODE_IO_BAD_HTTP_STATUS, "24"),
        IO_FILE_NOT_FOUND(ERROR_CODE_IO_FILE_NOT_FOUND, "25"),
        IO_NO_PERMISSION(ERROR_CODE_IO_NO_PERMISSION, "26"),
        IO_CLEARTEXT_NOT_PERMITTED(ERROR_CODE_IO_CLEARTEXT_NOT_PERMITTED, "27"),
        IO_READ_POSITION_OUT_OF_RANGE(ERROR_CODE_IO_READ_POSITION_OUT_OF_RANGE, "28"),
        PARSING_CONTAINER_MALFORMED(ERROR_CODE_PARSING_CONTAINER_MALFORMED, "31"),
        PARSING_MANIFEST_MALFORMED(ERROR_CODE_PARSING_MANIFEST_MALFORMED, "32"),
        PARSING_CONTAINER_UNSUPPORTED(ERROR_CODE_PARSING_CONTAINER_UNSUPPORTED, "33"),
        PARSING_MANIFEST_UNSUPPORTED(ERROR_CODE_PARSING_MANIFEST_UNSUPPORTED, "34"),
        DECODER_INIT_FAILED(ERROR_CODE_DECODER_INIT_FAILED, "41"),
        DECODER_QUERY_FAILED(ERROR_CODE_DECODER_QUERY_FAILED, "42"),
        DECODING_FAILED(ERROR_CODE_DECODING_FAILED, "43"),
        DECODING_FORMAT_EXCEEDS_CAPABILITIES(ERROR_CODE_DECODING_FORMAT_EXCEEDS_CAPABILITIES, "44"),
        DECODING_FORMAT_UNSUPPORTED(ERROR_CODE_DECODING_FORMAT_UNSUPPORTED, "45"),
        DECODING_RESOURCES_RECLAIMED(ERROR_CODE_DECODING_RESOURCES_RECLAIMED, "46"),
        AUDIO_TRACK_INIT_FAILED(ERROR_CODE_AUDIO_TRACK_INIT_FAILED, "51"),
        AUDIO_TRACK_WRITE_FAILED(ERROR_CODE_AUDIO_TRACK_WRITE_FAILED, "52"),
        AUDIO_TRACK_OFFLOAD_WRITE_FAILED(ERROR_CODE_AUDIO_TRACK_OFFLOAD_WRITE_FAILED, "53"),
        AUDIO_TRACK_OFFLOAD_INIT_FAILED(ERROR_CODE_AUDIO_TRACK_OFFLOAD_INIT_FAILED, "54"),
        DRM_UNSPECIFIED(ERROR_CODE_DRM_UNSPECIFIED, "60"),
        DRM_SCHEME_UNSUPPORTED(ERROR_CODE_DRM_SCHEME_UNSUPPORTED, "61"),
        DRM_PROVISIONING_FAILED(ERROR_CODE_DRM_PROVISIONING_FAILED, "62"),
        DRM_CONTENT_ERROR(ERROR_CODE_DRM_CONTENT_ERROR, "63"),
        DRM_LICENSE_ACQUISITION_FAILED(ERROR_CODE_DRM_LICENSE_ACQUISITION_FAILED, "64"),
        DRM_DISALLOWED_OPERATION(ERROR_CODE_DRM_DISALLOWED_OPERATION, "65"),
        DRM_SYSTEM_ERROR(ERROR_CODE_DRM_SYSTEM_ERROR, "66"),
        DRM_DEVICE_REVOKED(ERROR_CODE_DRM_DEVICE_REVOKED, "67"),
        DRM_LICENSE_EXPIRED(ERROR_CODE_DRM_LICENSE_EXPIRED, "68"),
        VIDEO_FRAME_PROCESSOR_INIT_FAILED(ERROR_CODE_VIDEO_FRAME_PROCESSOR_INIT_FAILED, "71"),
        VIDEO_FRAME_PROCESSING_FAILED(ERROR_CODE_VIDEO_FRAME_PROCESSING_FAILED, "72"),
        DETACH_SURFACE_TIMEOUT(null, "73"),
        VIDEO_SIZE_INVALID(null, "74"),
        TEXTURE_RESIZE_FAILED(null, "75"),
        SURFACE_UNAVAILABLE(null, "76"),
        SURFACE_REBIND_FAILED(null, "77"),
        SURFACE_PAUSE_FAILED(null, "78"),
        SURFACE_DETACH_FAILED(null, "79"),
        UNKNOWN(null, "99");

        private final Integer nativeCode;
        private final String suffix;

        Cause(Integer nativeCode, String suffix) {
            this.nativeCode = nativeCode;
            this.suffix = suffix;
        }

        static Cause from(PlaybackException error) {
            // Media3 reports a timed-out surface switch via onPlayerError
            // inside setVideoSurface. The method itself can return normally.
            if (error.errorCode == ERROR_CODE_TIMEOUT
                    && error.getCause() instanceof ExoTimeoutException timeout
                    && timeout.timeoutOperation == ExoTimeoutException.TIMEOUT_OPERATION_DETACH_SURFACE) {
                return DETACH_SURFACE_TIMEOUT;
            }
            for (Cause cause : values()) {
                if (cause.nativeCode != null && cause.nativeCode == error.errorCode) return cause;
            }
            return UNKNOWN;
        }
    }

    final Stage stage;
    final Cause cause;
    final ControlledMedia.Cause refusal;
    final PlaybackFocus.Cleanup cleanup;

    private Media3Failure(Stage stage, Cause cause, ControlledMedia.Cause refusal,
                          PlaybackFocus.Cleanup cleanup) {
        this.stage = stage;
        this.cause = cause;
        this.refusal = refusal;
        this.cleanup = cleanup;
    }

    String code() { return stage.prefix + cause.suffix; }

    String playerCleanupCode() { return cleanup.playerFailed() ? "TVM-RELEASE" : null; }
    String textureCleanupCode() { return cleanup.textureFailed() ? "TVM-TEXTURE-RELEASE" : null; }
    String focusCleanupCode() { return cleanup.platformFailed() ? "TVM-ABANDON" : null; }

    // Preserve the specific policy decision alongside a generic Media3 IO
    // failure. Never parse message text or walk an unbounded exception chain.
    private static ControlledMedia.Cause sourceCause(Throwable error) {
        for (int depth = 0; depth < 12 && error != null; depth++) {
            if (error instanceof ControlledMedia.Refused refused) return refused.cause;
            try {
                error = error.getCause();
            } catch (RuntimeException brokenChain) {
                return null;
            }
        }
        return null;
    }

    static final class Listener implements Player.Listener {
        private final PlaybackFocus.Grant grant;
        private final Consumer<Media3Failure> report;
        private final Consumer<PlaybackFocus.Cleanup> ended;
        private Stage stage = Stage.PREPARING;
        private final Runnable cancel;
        private final Predicate<Runnable> post;
        private boolean terminal, releasing, timeout;

        Listener(PlaybackFocus.Grant grant, Runnable cancel, Predicate<Runnable> post,
                 Consumer<Media3Failure> report, Consumer<PlaybackFocus.Cleanup> ended) {
            this.ended = ended;
            this.cancel = cancel;
            this.post = post;
            this.grant = grant;
            this.report = report;
        }

        @Override public void onPlaybackStateChanged(int state) {
            if (terminal) return;
            if (state == Player.STATE_READY) stage = Stage.AFTER_READY;
            if (state == Player.STATE_ENDED) {
                terminal = true;
                grant.finishLater(cancel, post, ended);
            }
        }

        void release(Runnable action) {
            terminal = releasing = true;
            try {
                action.run();
                if (timeout) throw new IllegalStateException("TVM-RELEASE");
            } finally {
                releasing = false;
            }
        }

        @Override public void onPlayerError(PlaybackException error) {
            if (releasing && error.errorCode == ERROR_CODE_TIMEOUT
                    && error.getCause() instanceof ExoTimeoutException reason
                    && reason.timeoutOperation == ExoTimeoutException.TIMEOUT_OPERATION_RELEASE) {
                timeout = true;
            }
            if (!terminal) fail(Cause.from(error), sourceCause(error));
        }

        // SurfaceProducer callbacks can run during a registry iteration.
        // Revoke now and defer teardown as for a nested Media3 error.
        void fail(Cause cause, ControlledMedia.Cause refusal) {
            if (terminal) return;
            terminal = true;
            grant.finishLater(cancel, post, cleanup ->
                    report.accept(new Media3Failure(stage, cause, refusal, cleanup)));
        }
    }
}
