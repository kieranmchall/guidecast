package android.util;

public final class Base64 {
    public static final int NO_WRAP = 2;
    public static byte[] decode(String input, int flags) {
        if (flags != NO_WRAP) throw new AssertionError();
        return java.util.Base64.getDecoder().decode(input);
    }
}
