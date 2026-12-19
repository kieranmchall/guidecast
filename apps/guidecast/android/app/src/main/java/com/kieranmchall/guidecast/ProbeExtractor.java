package com.kieranmchall.guidecast;

import android.media.MediaDataSource;
import android.media.MediaExtractor;
import android.media.MediaFormat;
import java.io.IOException;
import java.nio.ByteBuffer;

/** All extractor operations, including release, run on the codec worker. */
final class ProbeExtractor implements ProbeSource.Extractor {
    private MediaExtractor extractor;

    @Override
    public void open(ProbeSource source) throws IOException {
        extractor = new MediaExtractor();
        extractor.setDataSource(new MediaDataSource() {
            @Override
            public int readAt(long position, byte[] dest, int offset, int size) throws IOException {
                return source.readAt(position, dest, offset, size);
            }

            @Override
            public long getSize() throws IOException {
                return source.size();
            }

            @Override
            public void close() {
                source.close();
            }
        });
    }

    @Override
    public boolean selectVideo() {
        if (extractor.getTrackCount() != 1) return false;
        MediaFormat format = extractor.getTrackFormat(0);
        if (!MediaFormat.MIMETYPE_VIDEO_VP8.equals(format.getString(MediaFormat.KEY_MIME))
                || format.getInteger(MediaFormat.KEY_WIDTH) != 160
                || format.getInteger(MediaFormat.KEY_HEIGHT) != 96) return false;
        extractor.selectTrack(0);
        return true;
    }

    @Override
    public int readKeyframe(ByteBuffer target, long expectedTimeUs) {
        if (extractor.getSampleTrackIndex() != 0 || extractor.getSampleTime() != expectedTimeUs
                || extractor.getSampleFlags() != MediaExtractor.SAMPLE_FLAG_SYNC) return -1;
        return extractor.readSampleData(target, 0);
    }

    @Override
    public boolean advance() {
        return extractor.advance();
    }

    @Override
    public void release() {
        if (extractor != null) extractor.release();
    }
}
