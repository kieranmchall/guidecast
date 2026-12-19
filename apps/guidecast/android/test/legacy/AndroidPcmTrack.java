package com.kieranmchall.guidecast;

import android.media.AudioAttributes;
import android.media.AudioFormat;
import android.media.AudioTrack;
import java.nio.ByteBuffer;

/** Lazily allocated by the native decoder. No channel exposes PCM to Flutter. */
final class AndroidPcmTrack implements PcmOutput.Track {
    private AudioTrack track;

    private static int mask(int channels) {
        return channels == 1 ? AudioFormat.CHANNEL_OUT_MONO : AudioFormat.CHANNEL_OUT_STEREO;
    }

    public int minimumBytes(int rate, int channels) {
        int minimum = AudioTrack.getMinBufferSize(rate, mask(channels), AudioFormat.ENCODING_PCM_16BIT);
        if (minimum == AudioTrack.ERROR_BAD_VALUE) {
            throw new PcmOutput.TrackFailure(PcmOutput.Failure.PCM_MINIMUM_UNSUPPORTED);
        }
        if (minimum == AudioTrack.ERROR) {
            throw new PcmOutput.TrackFailure(PcmOutput.Failure.PCM_MINIMUM_QUERY);
        }
        return minimum;
    }

    public boolean open(int rate, int channels, int bytes) {
        track = new AudioTrack.Builder()
                .setAudioAttributes(new AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE)
                        .build())
                .setAudioFormat(new AudioFormat.Builder()
                        .setSampleRate(rate)
                        .setChannelMask(mask(channels))
                        .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                        .build())
                .setTransferMode(AudioTrack.MODE_STREAM)
                .setBufferSizeInBytes(bytes)
                .build();
        return track.getState() == AudioTrack.STATE_INITIALIZED;
    }

    public int write(ByteBuffer pcm) {
        int count = track.write(pcm, pcm.remaining(), AudioTrack.WRITE_NON_BLOCKING);
        switch (count) {
            case AudioTrack.ERROR_BAD_VALUE:
                throw new PcmOutput.TrackFailure(PcmOutput.Failure.PCM_BAD_VALUE);
            case AudioTrack.ERROR_INVALID_OPERATION:
                throw new PcmOutput.TrackFailure(PcmOutput.Failure.PCM_INVALID_OPERATION);
            case AudioTrack.ERROR_DEAD_OBJECT:
                throw new PcmOutput.TrackFailure(PcmOutput.Failure.PCM_DEVICE_LOST);
            default:
                return count;
        }
    }

    public void play() { track.play(); }
    public int playedFrames() { return track.getPlaybackHeadPosition(); }
    public void pause() { track.pause(); }
    public void flush() { track.flush(); }

    public void release() {
        if (track != null) track.release();
    }
}
