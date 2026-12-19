package androidx.media3.common;

import android.net.Uri;

public record MediaItem(Uri uri) {
    public static MediaItem fromUri(String uri) { return new MediaItem(Uri.parse(uri)); }
}
