package androidx.media3.common;

// Test-only callback surface for the pinned Media3 listener.
public interface Player {
    int STATE_IDLE = 1, STATE_BUFFERING = 2, STATE_READY = 3, STATE_ENDED = 4;
    int COMMAND_SEEK_IN_CURRENT_MEDIA_ITEM = 5;
    interface Listener {
        default void onPlaybackStateChanged(int state) {}
        default void onPlayerError(PlaybackException error) {}
        default void onVideoSizeChanged(VideoSize size) {}
    }
}
