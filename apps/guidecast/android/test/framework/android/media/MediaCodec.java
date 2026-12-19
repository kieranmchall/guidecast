package android.media;

import java.nio.ByteBuffer;

// Synchronous decoder output only. The JVM fixture implements this subset.
public abstract class MediaCodec {
    public static final int BUFFER_FLAG_CODEC_CONFIG = 2;
    public static final int BUFFER_FLAG_END_OF_STREAM = 4;
    public static final int INFO_TRY_AGAIN_LATER = -1;
    public static final int INFO_OUTPUT_FORMAT_CHANGED = -2;

    public static final class CodecException extends IllegalStateException {
        public static final int ERROR_INSUFFICIENT_RESOURCE = 1100;
        public static final int ERROR_RECLAIMED = 1101;
        private final int code;
        private final boolean temporary, recoverable;

        public CodecException(int code, boolean temporary, boolean recoverable) {
            super("private marker");
            this.code = code;
            this.temporary = temporary;
            this.recoverable = recoverable;
        }

        public int getErrorCode() { return code; }
        public boolean isTransient() { return temporary; }
        public boolean isRecoverable() { return recoverable; }
    }

    public static final class BufferInfo {
        public int offset, size, flags;
    }

    public abstract int dequeueOutputBuffer(BufferInfo info, long timeoutUs);
    public abstract MediaFormat getOutputFormat(int index);
    public abstract ByteBuffer getOutputBuffer(int index);
    public abstract void releaseOutputBuffer(int index, boolean render);
    public abstract void release();
}
