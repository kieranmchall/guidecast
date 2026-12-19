package com.kieranmchall.guidecast;

import java.io.IOException;
import java.nio.Buffer;
import java.nio.ByteBuffer;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.Arrays;
import android.util.Base64;

/** One binding, one private in-memory input. No file, URL or caller bytes. */
final class ProbeSource {
    // Original VP8 pictures at 160x96, RGB (36,84,100) and (119,96,150).
    // Mux the two IVF keyframes at 2 fps with FFmpeg, stream copy, bitexact,
    // no metadata, WebM on stdout. Only this fixed 478-byte clip is readable.
    private byte[] bytes = Base64.decode(
            "GkXfo59ChoEBQveBAULygQRC84EIQoKEd2VibUKHgQJChYECGFOAZwH/////////EU2bdJxNu4tTq4QVSalmU6yB" +
            "oU27i1OrhBZUrmtTrIG77AEAAAAAAAB3AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA" +
            "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA" +
            "AAAAAAAAAAAAAAAVSalmlSrXsYMPQkBNgIRMYXZmV0GETGF2ZhZUrmvBrgEAAAAAAAA414EBc8WIAAAAAAAAAAGc" +
            "gQAitZyDdW5kiIEAhoVWX1ZQOIOBASPjg4QdzWUA4ImwgaC6gWCagQIfQ7Z1QKfngQCj0oEAAIDwBQCdASqgAGAA" +
            "AEcIhYWIhYSIAgICdaoD+AIGmhPghqqTXcQ6qk13EOqpNdxDqqTXcQ6qk13EGAD+/drQ/8lNf425av/rK/mV/Mr/" +
            "d2CjzoEB9ICwBQCdASqgAGAAAEcIhYWIhYSIAgICdaoCBnmWpOevRl4jnr0ZeI569GXiOevRl4jnr0ZeI5QA/vKp" +
            "f/0JP/gk/+CT90/yKRYvAA==", Base64.NO_WRAP);

    // The decoder may only receive the two original generated keyframes.
    private static final String[] PICTURES = {
        "D/u8LPMH0HLndTsSms9EYSSsEYmxakPaVAf8djWQ4sI=",
        "nF+aXJEiPPfMbE0JfUrN2tNY9HPR5HcKS3++IkBiST8="
    };

    // Android can call readAt from another thread. Never hold this lock
    // across an extractor operation. Cancellation waits for at most one copy.
    private synchronized void checkOpen() throws IOException {
        if (bytes == null) throw new IOException();
    }

    synchronized long size() throws IOException {
        checkOpen();
        return bytes.length;
    }

    synchronized int readAt(long position, byte[] dest, int offset, int length) throws IOException {
        long total = size();
        if (position < 0 || dest == null || offset < 0 || length < 0 || offset > dest.length - length) {
            throw new IOException();
        }
        if (length == 0) return 0;
        if (position >= total) return -1;
        int count = (int) Math.min(total - position, length);
        System.arraycopy(bytes, (int) position, dest, offset, count);
        return count;
    }

    synchronized void close() {
        if (bytes != null) Arrays.fill(bytes, (byte) 0);
        bytes = null;
    }

    // The fixture repeats each keyframe for half a second. A busy codec
    // cannot advance either the selected picture or the presentation clock.
    static final class Sequence {
        static final int PERIOD_MS = 100, FRAMES = 120;
        private final byte[][] pictures;
        private int frame;
        private boolean videoDone;

        Sequence(byte[][] pictures) {
            this.pictures = pictures;
        }

        // The audio decoder can hold at most one extra input while the
        // corresponding video packet is busy. Drain both tracks independently.
        boolean pump(VideoDecode decoder, ProbeAudio audio) {
            if (!running(decoder, audio)) return false;
            if (frame < FRAMES) {
                if (audio.pump(frame)) pump(decoder);
                return false;
            }
            if (!videoDone) videoDone = decoder.finish();
            if (!audio.complete() && (videoDone || !decoder.closed())) audio.pump(frame);
            return videoDone && audio.complete();
        }

        boolean running(VideoDecode decoder, ProbeAudio audio) {
            return !audio.failed() && (videoDone ? !audio.complete() : !decoder.closed());
        }

        boolean pump(VideoDecode decoder) {
            if (frame == FRAMES) return decoder.finish();
            long timeUs = (frame + 1L) * PERIOD_MS * 1000;
            if (decoder.step(pictures[(frame / 5) % 2], timeUs)) frame++;
            return false;
        }
    }

    interface Extractor {
        void open(ProbeSource source) throws IOException;
        boolean selectVideo();
        int readKeyframe(ByteBuffer target, long expectedTimeUs);
        boolean advance();
        void release();
    }

    enum Failure { EXTRACT_OPEN, EXTRACT_TRACK, EXTRACT_SAMPLE, EXTRACT_RELEASE }
    Failure failure;

    // Exactly two access units. Never allocate from an extractor-supplied
    // length or continue reading after cancellation. Return no partial data.
    byte[][] extract(Extractor extractor) {
        failure = Failure.EXTRACT_OPEN;
        byte[][] pictures = new byte[2][];
        try {
            checkOpen();
            extractor.open(this);
            checkOpen();
            failure = Failure.EXTRACT_TRACK;
            if (!extractor.selectVideo()) return null;
            failure = Failure.EXTRACT_SAMPLE;
            MessageDigest digest = MessageDigest.getInstance("SHA-256");
            ByteBuffer buffer = ByteBuffer.allocateDirect(256);
            // Use Buffer's cursor methods on the minimum Android API too.
            Buffer cursor = buffer;
            for (int i = 0; i < pictures.length; ++i) {
                checkOpen();
                cursor.clear();
                int n = extractor.readKeyframe(buffer, i * 500000L);
                if (n != (i == 0 ? 78 : 74)) return null;
                cursor.rewind();
                pictures[i] = new byte[n];
                buffer.get(pictures[i]);
                if (!Arrays.equals(digest.digest(pictures[i]), Base64.decode(PICTURES[i], Base64.NO_WRAP))) {
                    return null;
                }
                checkOpen();
                if (extractor.advance() != (i == 0)) return null;
            }
            checkOpen();
            failure = null;
        } catch (IOException | NoSuchAlgorithmException | RuntimeException ignored) {
            // Expose only the fixed stage above.
        } finally {
            close();
            try {
                extractor.release();
            } catch (RuntimeException ignored) {
                failure = Failure.EXTRACT_RELEASE;
            }
        }
        return failure == null ? pictures : null;
    }
}
