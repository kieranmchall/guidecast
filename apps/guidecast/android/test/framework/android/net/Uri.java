package android.net;

// JVM input fixture. Keep the exact serialized value for the policy check.
public final class Uri {
    private final String value;
    private Uri(String value) { this.value = value; }
    public static Uri parse(String value) { return new Uri(value); }
    @Override public String toString() { return value; }
}
