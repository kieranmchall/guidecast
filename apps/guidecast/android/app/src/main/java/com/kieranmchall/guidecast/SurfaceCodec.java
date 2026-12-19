package com.kieranmchall.guidecast;

import android.media.MediaCodec;
import android.media.MediaFormat;
import android.os.Handler;
import android.view.Surface;
import java.io.IOException;
import java.util.function.LongConsumer;

/** No URI, extractor or network access. This adapter consumes individual encoded frames. */
final class SurfaceCodec implements VideoDecode.Codec {
    private final Surface target;
    private final Handler worker;
    private final MediaFormat format;
    private final MediaCodec.BufferInfo info = new MediaCodec.BufferInfo();
    private MediaCodec codec;

    SurfaceCodec(Surface target, Handler worker, MediaFormat format) {
        this.target = target;
        this.worker = worker;
        this.format = format;
    }

    public void open(LongConsumer rendered) throws IOException {
        codec = MediaCodec.createDecoderByType(format.getString(MediaFormat.KEY_MIME));
        codec.configure(format, target, null, 0);
        codec.setOnFrameRenderedListener((decoder, stamp, nanoTime) -> rendered.accept(stamp), worker);
        codec.start();
    }

    public boolean offer(byte[] data, long timeUs) {
        int index = codec.dequeueInputBuffer(0);
        if (index < 0) return false;
        codec.getInputBuffer(index).put(data);
        codec.queueInputBuffer(index, 0, data.length, timeUs, 0);
        return true;
    }

    public boolean offerEnd() {
        int index = codec.dequeueInputBuffer(0);
        if (index < 0) return false;
        codec.queueInputBuffer(index, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM);
        return true;
    }

    public VideoDecode.Output draw() {
        int index = codec.dequeueOutputBuffer(info, 0);
        if (index < 0) return VideoDecode.Output.PENDING;
        boolean frame = info.size > 0 && (info.flags & MediaCodec.BUFFER_FLAG_CODEC_CONFIG) == 0;
        codec.releaseOutputBuffer(index, frame);
        boolean end = (info.flags & MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0;
        if (frame && info.presentationTimeUs < 0) throw new IllegalStateException();
        return new VideoDecode.Output(frame ? info.presentationTimeUs : -1, end);
    }

    public void release() {
        if (codec != null) codec.release();
    }
}
