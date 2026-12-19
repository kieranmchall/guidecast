package androidx.media3.exoplayer;

// Test-only subset of the pinned Media3 1.6.1 timeout contract.
public final class ExoTimeoutException extends RuntimeException {
    public static final int TIMEOUT_OPERATION_RELEASE = 1;
    public static final int TIMEOUT_OPERATION_DETACH_SURFACE = 3;
    public final int timeoutOperation;

    public ExoTimeoutException(int operation) {
        timeoutOperation = operation;
    }
}
