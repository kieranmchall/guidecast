package androidx.media3.common;

// Test-only callback surface for the pinned Media3 listener.
public interface Player {
    int STATE_IDLE = 1, STATE_BUFFERING = 2, STATE_READY = 3, STATE_ENDED = 4;
    interface Listener {
        void onPlaybackStateChanged(int state);
        void onPlayerError(PlaybackException error);
    }
}
