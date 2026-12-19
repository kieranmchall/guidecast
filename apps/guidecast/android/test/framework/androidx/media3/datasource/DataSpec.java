package androidx.media3.datasource;

import android.net.Uri;
import java.util.Map;

// Fields consumed by Media3Input. Tests can also construct invalid requests.
public final class DataSpec {
    public static final int HTTP_METHOD_GET = 1;
    public final Uri uri;
    public final long position, length;
    public int httpMethod = HTTP_METHOD_GET;
    public byte[] httpBody;
    public Map<String, String> httpRequestHeaders = Map.of();

    public DataSpec(Uri uri, long position, long length) {
        this.uri = uri;
        this.position = position;
        this.length = length;
    }
}
