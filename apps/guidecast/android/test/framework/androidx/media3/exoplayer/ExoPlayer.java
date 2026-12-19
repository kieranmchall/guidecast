package androidx.media3.exoplayer;

import android.content.Context;
import android.view.Surface;
import androidx.media3.common.MediaItem;
import androidx.media3.common.PlaybackException;
import androidx.media3.common.Player;
import androidx.media3.common.VideoSize;
import androidx.media3.exoplayer.source.MediaSource;
import java.util.concurrent.LinkedBlockingDeque;
import java.util.ArrayList;
import java.util.List;

// Scripted platform-thread calls. No Android runtime, decoder or clock.
public final class ExoPlayer implements Player {
    public static ExoPlayer current;
    public static String fail;
    public static final class Builder {
        private final Context app;
        private final MediaSource.Factory source;
        public Builder(Context app, MediaSource.Factory source) {
            this.app = app;
            this.source = source;
        }
        public Builder setLooper(LinkedBlockingDeque<Runnable> queue) {
            if (queue != app.getMainLooper()) throw new AssertionError();
            return this;
        }
        public ExoPlayer build() {
            if ("build".equals(fail)) throw new IllegalStateException("private-marker");
            return current = new ExoPlayer(source);
        }
    }

    public final MediaSource.Factory source;
    public final List<String> calls = new ArrayList<>();
    public Listener listener, video;
    public boolean intent, seekable = true, command = true, releaseFails;
    public long duration = 12000, position;
    public int state = STATE_IDLE;
    public Surface surface;
    public boolean detachTimeout, releaseTimeout;
    public MediaItem item;

    private ExoPlayer(MediaSource.Factory source) { this.source = source; }

    private void call(String step) {
        if (calls.contains("release")) throw new AssertionError();
        calls.add(step);
        if (step.equals(fail)) throw new IllegalStateException("private-marker");
    }
    public void addListener(Listener value) {
        call("listen");
        if (listener == null) listener = value;
        else video = value;
    }
    public void resize(int width, int height) {
        video.onVideoSizeChanged(new VideoSize(width, height));
    }
    public void setPlayWhenReady(boolean value) { call("intent"); intent = value; }
    public void setVideoSurface(Surface value) {
        call("surface");
        if (detachTimeout && surface != null && surface != value) {
            listener.onPlayerError(new PlaybackException(PlaybackException.ERROR_CODE_TIMEOUT,
                    new ExoTimeoutException(ExoTimeoutException.TIMEOUT_OPERATION_DETACH_SURFACE)));
        }
        surface = value;
    }
    public void setMediaItem(MediaItem value) { call("item"); item = value; }
    public void prepare() { call("prepare"); transition(STATE_BUFFERING); }
    public void play() { call("play"); intent = true; }
    public void pause() { call("pause"); intent = false; }
    public void seekTo(long position) { call("seek"); this.position = position; }
    public long getDuration() { call("duration"); return duration; }
    public boolean isCommandAvailable(int action) {
        if (action != COMMAND_SEEK_IN_CURRENT_MEDIA_ITEM) throw new AssertionError();
        return command;
    }
    public boolean isCurrentMediaItemSeekable() { return seekable; }
    public int getPlaybackState() { return state; }
    public boolean isPlaying() { return state == STATE_READY && intent; }
    public boolean getPlayWhenReady() { return intent; }
    public long getCurrentPosition() { return position; }
    public void transition(int value) { state = value; listener.onPlaybackStateChanged(state); }

    public void release() {
        call("release");
        if (releaseTimeout) {
            listener.onPlayerError(new PlaybackException(PlaybackException.ERROR_CODE_TIMEOUT,
                    new ExoTimeoutException(ExoTimeoutException.TIMEOUT_OPERATION_RELEASE)));
        }
        if (listener != null) transition(STATE_ENDED);
        if (releaseFails) throw new IllegalStateException("private-marker");
    }
}
