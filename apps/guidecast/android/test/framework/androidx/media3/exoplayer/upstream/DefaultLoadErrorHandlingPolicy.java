package androidx.media3.exoplayer.upstream;

public abstract class DefaultLoadErrorHandlingPolicy {
    public static class LoadErrorInfo {}
    public static class FallbackSelection {}
    public static class FallbackOptions {}
    protected DefaultLoadErrorHandlingPolicy(int retries) {
        if (retries != 0) throw new AssertionError();
    }
    public abstract long getRetryDelayMsFor(LoadErrorInfo error);
    public abstract FallbackSelection getFallbackSelectionFor(FallbackOptions options, LoadErrorInfo error);
}
