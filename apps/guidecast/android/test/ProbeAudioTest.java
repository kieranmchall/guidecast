package com.kieranmchall.guidecast;

import static com.kieranmchall.guidecast.ProbeAudio.Failure.*;

import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.List;
import java.util.function.LongConsumer;

/** Exercise both serialized tracks with an independent G.711 reference decoder. */
public final class ProbeAudioTest {
    private static void check(boolean condition) {
        if (!condition) throw new AssertionError();
    }

    private static final class Audio implements ProbeAudio.Codec {
        final List<ProbeAudio.Failure> failures = new ArrayList<>();
        final ArrayDeque<ByteBuffer> packets = new ArrayDeque<>();
        long now;
        final ProbeAudio decoder = new ProbeAudio(this, failures::add, () -> now);
        ProbeAudio.Failure fault;
        int count, releases, ends, drained;
        boolean busy, defer, ended, premature, split;

        private void fail(ProbeAudio.Failure stage) {
            if (fault == stage) throw new IllegalStateException("private marker");
        }

        public void open() throws IOException {
            if (fault == AUDIO_UNAVAILABLE) throw new IOException("private marker");
            fail(AUDIO_OPEN);
        }

        public boolean offer(byte[] data, long stamp) {
            fail(AUDIO_INPUT);
            check(!ended && releases == 0 && data.length == 800 && stamp == (count + 1L) * 100000);
            if (busy) return false;
            ByteBuffer pcm = ByteBuffer.allocate(1600).order(ByteOrder.nativeOrder());
            for (byte code : data) {
                int bits = ~code;
                int magnitude = ((132 + (bits & 15) * 8) << ((bits >> 4) & 7)) - 132;
                pcm.putShort((short) ((bits & 128) == 0 ? magnitude : -magnitude));
            }
            check(pcm.getShort(0) == (count % 2 == 0 ? 924 : -924));
            check(pcm.getShort(0) == -pcm.getShort(20));
            packets.add(pcm.flip());
            count++;
            return true;
        }

        public boolean offerEnd() {
            fail(AUDIO_END_INPUT);
            check(count == 120 && !ended);
            if (busy) return false;
            ended = true;
            ends++;
            return true;
        }

        public boolean drain(ProbeAudio.Pcm sink) {
            fail(ended ? AUDIO_END_OUTPUT : AUDIO_OUTPUT);
            if (fault == AUDIO_FORMAT) throw new ProbeAudio.UnexpectedFormat();
            if (premature) return true;
            if (defer) return false;
            if (!packets.isEmpty()) {
                ByteBuffer pcm = packets.remove();
                long time = 100000L + drained * 125L;
                if (fault == AUDIO_PCM) pcm.putShort(6, (short) 0);
                if (fault == AUDIO_TIME) time++;
                if (split) {
                    sink.accept(time, pcm.slice(0, 600));
                    pcm.position(600);
                    time += 37500;
                }
                sink.accept(time, pcm);
                drained += 800;
            }
            return ended && packets.isEmpty();
        }

        public void release() {
            releases++;
            fail(AUDIO_RELEASE);
        }
    }

    private static final class Video implements VideoDecode.Codec {
        LongConsumer rendered;
        long next = -1;
        int count, ends, releases;
        boolean busy, end;
        final VideoDecode decoder = new VideoDecode(this, () -> {}, ignored -> {},
                failure -> { throw new AssertionError(failure); }, () -> 0);

        public void open(LongConsumer rendered) { this.rendered = rendered; }

        public boolean offer(byte[] data, long time) {
            check(next == -1 && time == (count + 1L) * 100000);
            if (busy) return false;
            next = time;
            count++;
            return true;
        }

        public boolean offerEnd() { ends++; return true; }

        public VideoDecode.Output draw() {
            long stamp = next;
            next = -1;
            return new VideoDecode.Output(stamp, end);
        }

        public void release() { releases++; }
    }

    private static void paired(boolean audioLast) {
        Audio audio = new Audio();
        Video video = new Video();
        ProbeSource.Sequence track = new ProbeSource.Sequence(new byte[][] {{1}, {2}});
        audio.split = true;
        for (int i = 0; i < 120; ++i) {
            if (i == 8) {
                audio.busy = true;
                check(!track.pump(video.decoder, audio.decoder));
                check(audio.count == i && video.count == i);
                audio.busy = false;
                video.busy = true;
                for (int retry = 0; retry < 3; ++retry) {
                    check(!track.pump(video.decoder, audio.decoder));
                    check(audio.count == i + 1 && video.count == i);
                }
                video.busy = false;
            }
            audio.defer = i == 119 && audioLast;
            check(!track.pump(video.decoder, audio.decoder));
            check(video.count == i + 1 && audio.count == i + 1);
            video.rendered.accept(video.count * 100000L);
        }
        video.end = audioLast;
        check(!track.pump(video.decoder, audio.decoder));
        check(track.running(video.decoder, audio.decoder));
        check(audio.releases + video.releases == 1);
        check(audio.ends == 1 && video.ends == 1);
        audio.defer = false;
        video.end = true;
        check(track.pump(video.decoder, audio.decoder));
        check(audio.decoder.complete() && audio.decoder.samples() == 96000);
        check(!track.running(video.decoder, audio.decoder));
        check(!track.pump(video.decoder, audio.decoder));
        video.decoder.close();
        audio.decoder.close();
        check(audio.releases == 1 && video.releases == 1 && audio.failures.isEmpty());
    }

    private static void reject(ProbeAudio.Failure failure) {
        Audio audio = new Audio();
        audio.fault = failure;
        if (failure == AUDIO_INPUT_TIMEOUT) audio.defer = true;
        for (int i = 0; i < 120 && audio.decoder.pump(i); ++i) {
            check(audio.count == i + 1);
        }
        if (failure == AUDIO_INPUT_TIMEOUT) {
            check(audio.count == VideoDecode.CAPACITY);
            audio.now = VideoDecode.LIMIT_NS;
            check(!audio.decoder.pump(audio.count));
        } else if (!audio.decoder.failed()) {
            audio.busy = failure == AUDIO_DRAIN_TIMEOUT;
            check(!audio.decoder.pump(120));
            if (audio.busy) {
                audio.now = VideoDecode.LIMIT_NS;
                check(!audio.decoder.pump(120));
            }
        }
        check(audio.decoder.failed() && !audio.decoder.complete());
        audio.decoder.close();
        check(audio.releases == 1 && audio.failures.equals(List.of(failure)));
    }

    public static void main(String[] args) {
        paired(true);
        paired(false);
        for (ProbeAudio.Failure failure : ProbeAudio.Failure.values()) reject(failure);
        for (int limit : List.of(0, 120)) {
            Audio audio = new Audio();
            audio.defer = true;
            for (int i = 0; i < limit; ++i) {
                audio.defer = i == 119;
                check(audio.decoder.pump(i));
            }
            audio.premature = true;
            check(!audio.decoder.pump(limit));
            check(audio.failures.equals(List.of(AUDIO_END_OUTPUT)) && audio.releases == 1);
        }
        Audio stopped = new Audio();
        check(stopped.decoder.pump(0));
        stopped.decoder.close();
        check(!stopped.decoder.pump(1) && stopped.ends == 0 && stopped.releases == 1);
        System.out.println("Android paired video and silent PCM checks passed.");
    }
}
