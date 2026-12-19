package com.kieranmchall.guidecast;

import android.media.AudioFormat;
import android.media.MediaCodec;
import android.media.MediaFormat;
import java.io.IOException;
import java.nio.ByteBuffer;

/** Decode to a private buffer on the codec worker. Never opens an audio device. */
final class PcmCodec implements ProbeAudio.Codec {
    private final MediaCodec.BufferInfo info = new MediaCodec.BufferInfo();
    private MediaCodec codec;

    public void open() throws IOException {
        String mime = MediaFormat.MIMETYPE_AUDIO_G711_MLAW;
        MediaFormat input = MediaFormat.createAudioFormat(mime, ProbeAudio.RATE, 1);
        input.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, ProbeAudio.SAMPLES);
        codec = MediaCodec.createDecoderByType(mime);
        codec.configure(input, null, null, 0);
        codec.start();
    }

    public boolean offer(byte[] data, long stampUs) {
        int index = codec.dequeueInputBuffer(0);
        if (index < 0) return false;
        codec.getInputBuffer(index).put(data);
        codec.queueInputBuffer(index, 0, data.length, stampUs, 0);
        return true;
    }

    public boolean offerEnd() {
        int index = codec.dequeueInputBuffer(0);
        if (index < 0) return false;
        codec.queueInputBuffer(index, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM);
        return true;
    }

    public boolean drain(ProbeAudio.Pcm sink) {
        int index = codec.dequeueOutputBuffer(info, 0);
        if (index < 0) return false;
        try {
            if (info.size > 0 && (info.flags & MediaCodec.BUFFER_FLAG_CODEC_CONFIG) == 0) {
                MediaFormat output = codec.getOutputFormat(index);
                if (!MediaFormat.MIMETYPE_AUDIO_RAW.equals(output.getString(MediaFormat.KEY_MIME))
                        || output.getInteger(MediaFormat.KEY_SAMPLE_RATE) != ProbeAudio.RATE
                        || output.getInteger(MediaFormat.KEY_CHANNEL_COUNT) != 1
                        || (output.containsKey(MediaFormat.KEY_PCM_ENCODING)
                        && output.getInteger(MediaFormat.KEY_PCM_ENCODING) != AudioFormat.ENCODING_PCM_16BIT)) {
                    throw new ProbeAudio.UnexpectedFormat();
                }
                // getOutputBuffer returns a view positioned and limited to the valid data.
                ByteBuffer data = codec.getOutputBuffer(index);
                if (data.remaining() != info.size) throw new IllegalStateException();
                sink.accept(info.presentationTimeUs, data);
            }
            return (info.flags & MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0;
        } finally {
            codec.releaseOutputBuffer(index, false);
        }
    }

    public void release() {
        if (codec != null) codec.release();
    }
}
