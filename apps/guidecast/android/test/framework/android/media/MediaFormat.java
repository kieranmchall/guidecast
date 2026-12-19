package android.media;

import java.util.HashMap;

public final class MediaFormat {
    public static final String KEY_CHANNEL_COUNT = "channel-count";
    public static final String KEY_MIME = "mime";
    public static final String KEY_PCM_ENCODING = "pcm-encoding";
    public static final String KEY_SAMPLE_RATE = "sample-rate";
    public static final String MIMETYPE_AUDIO_RAW = "audio/raw";

    private final HashMap<String, Object> values = new HashMap<>();
    public void setInteger(String key, int value) { values.put(key, value); }
    public void setString(String key, String value) { values.put(key, value); }
    public boolean containsKey(String key) { return values.containsKey(key); }
    public int getInteger(String key) { return (Integer) values.get(key); }
    public String getString(String key) { return (String) values.get(key); }
}
