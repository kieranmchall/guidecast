package com.kieranmchall.guidecast;

import static com.kieranmchall.guidecast.PcmOutput.Failure.*;

import java.nio.ByteBuffer;
import java.util.ArrayList;
import java.util.EnumSet;
import java.util.List;
import java.util.concurrent.CountDownLatch;

public final class PcmOutputTest {
    private static void check(boolean value) {
        if (!value) throw new AssertionError();
    }

    static final class Device implements PcmOutput.Track {
        final List<String> calls = new ArrayList<>();
        final EnumSet<PcmOutput.Failure> faults = EnumSet.noneOf(PcmOutput.Failure.class);
        long now;
        final PcmOutput output = new PcmOutput(this, () -> now);
        int minimum = 16, capacity, accepted = 160, head, cursor;
        Runnable duringOpen = () -> {};

        private void call(String name, PcmOutput.Failure stage) {
            calls.add(name);
            if (faults.contains(stage)) throw new IllegalStateException("private marker");
        }

        public int minimumBytes(int rate, int channels) {
            call("minimum", PCM_MINIMUM);
            for (var code : List.of(PCM_MINIMUM_UNSUPPORTED, PCM_MINIMUM_QUERY)) {
                if (faults.contains(code)) throw new PcmOutput.TrackFailure(code);
            }
            return minimum;
        }

        public boolean open(int rate, int channels, int bytes) {
            capacity = bytes;
            duringOpen.run();
            call("open", PCM_OPEN);
            return !faults.contains(PCM_UNINITIALIZED);
        }

        public int write(ByteBuffer pcm) {
            call("write", PCM_WRITE);
            for (var code : List.of(PCM_BAD_VALUE, PCM_INVALID_OPERATION, PCM_DEVICE_LOST)) {
                if (faults.contains(code)) throw new PcmOutput.TrackFailure(code);
            }
            check(pcm.isDirect() && pcm.remaining() <= 320);
            if (accepted < 0) return accepted;
            int count = Math.min(accepted, pcm.remaining());
            for (int i = 0; i < count; ++i) check(pcm.get() == (byte) cursor++);
            return count;
        }

        public void play() { call("play", PCM_PLAY); }
        public int playedFrames() { call("head", PCM_HEAD); return head; }
        public void pause() { call("pause", PCM_PAUSE); }
        public void flush() { call("flush", PCM_FLUSH); }
        public void release() { call("release", PCM_RELEASE); }
    }

    private static ByteBuffer pcm(int bytes) {
        ByteBuffer data = ByteBuffer.allocateDirect(bytes);
        while (data.hasRemaining()) data.put((byte) data.position());
        return data.flip();
    }

    private static void playback() {
        Device d = new Device();
        PcmOutput out = d.output;
        check(out.open(8000, 1) && d.capacity == 1600);
        ByteBuffer data = pcm(640);
        d.accepted = 0;
        check(!out.write(data) && data.position() == 0);
        check(d.calls.equals(List.of("minimum", "open", "write")));
        d.now = PcmOutput.LIMIT_NS - 1;
        d.accepted = 160;
        check(!out.write(data) && data.position() == 160);
        d.accepted = 640;
        check(!out.write(data) && data.position() == 480);
        check(out.write(data) && !data.hasRemaining());
        d.head = 319;
        check(!out.finish() && !out.released() && !out.write(pcm(8)));
        d.head++;
        check(out.finish() && out.released() && out.failures().isEmpty());
        out.stop();
        check(!out.write(pcm(8)) && !out.open(8000, 1));
        check(d.calls.equals(List.of("minimum", "open", "write", "write", "play",
                "write", "write", "head", "head", "pause", "flush", "release")));
    }

    private static void limits() {
        Device d = new Device();
        d.minimum = 19201;
        check(d.output.open(48000, 2) && d.capacity == 19204);
        check(!d.output.write(pcm(2)) && d.output.failures().equals(EnumSet.of(PCM_ALIGNMENT)));
        d = new Device();
        check(!d.output.open(48000, 6) && d.output.failures().equals(EnumSet.of(PCM_FORMAT)));
        check(d.calls.isEmpty());
        d = new Device();
        d.minimum = Integer.MAX_VALUE;
        check(!d.output.open(8000, 1) && d.output.failures().equals(EnumSet.of(PCM_CAPACITY)));
        check(d.calls.equals(List.of("minimum")));
        for (int accepted : List.of(-1, 1, 0, 2, 4)) {
            d = new Device();
            d.accepted = accepted;
            PcmOutput out = d.output;
            check(out.open(8000, 1));
            ByteBuffer data = pcm(4);
            check(out.write(data) == (accepted == 4));
            if (accepted == 4) check(!out.finish());
            d.now = PcmOutput.LIMIT_NS;
            check(!(accepted == 0 ? out.write(data) : out.finish()));
            check(out.failures().equals(EnumSet.of(switch (accepted) {
                case 0 -> PCM_WRITE_TIMEOUT;
                case 2 -> PCM_END;
                case 4 -> PCM_DRAIN_TIMEOUT;
                default -> PCM_WRITE;
            })));
            check(out.released());
        }
    }

    private static void errors() {
        for (var stage : List.of(PCM_MINIMUM_UNSUPPORTED, PCM_MINIMUM_QUERY, PCM_MINIMUM)) {
            Device d = new Device();
            if (stage == PCM_MINIMUM) d.minimum = -99;
            else d.faults.add(stage);
            check(!d.output.open(48000, 2));
            check(d.output.failures().equals(EnumSet.of(stage)) && d.output.released());
            check(d.calls.equals(List.of("minimum")));
        }
        for (var stage : List.of(PCM_MINIMUM, PCM_OPEN, PCM_UNINITIALIZED, PCM_WRITE,
                PCM_BAD_VALUE, PCM_INVALID_OPERATION, PCM_DEVICE_LOST, PCM_PLAY, PCM_HEAD,
                PCM_PAUSE, PCM_FLUSH, PCM_RELEASE)) {
            Device d = new Device();
            d.faults.add(stage);
            d.head = 2;
            PcmOutput out = d.output;
            if (out.open(8000, 1) && out.write(pcm(4))) check(!out.finish());
            check(out.failures().equals(EnumSet.of(stage)));
            check(out.released() == (stage != PCM_RELEASE));
            check(stage == PCM_MINIMUM || d.calls.get(d.calls.size() - 1).equals("release"));
        }
    }

    private static void lifecycle() {
        MediaFocusTest.Audio audio = new MediaFocusTest.Audio();
        List<Long> lost = new ArrayList<>();
        List<Device> devices = new ArrayList<>();
        MediaFocus focus = new MediaFocus(audio, id -> {
            check(devices.get(devices.size() - 1).calls.contains("release"));
            check(audio.releases == devices.size());
            lost.add(id);
        }, () -> {
            Device device = new Device();
            devices.add(device);
            return device;
        });
        check(focus.acquire(1) == MediaFocus.Result.DENIED && devices.isEmpty());
        focus.setForeground(true);
        Runnable stale = () -> {};
        for (long id = 1; id <= 5; ++id) {
            check(focus.acquire(id) == MediaFocus.Result.GRANTED && focus.output(id - 1) == null);
            Device device = devices.get(devices.size() - 1);
            check(device.calls.isEmpty());
            PcmOutput out = focus.output(id);
            stale.run();
            stale = audio.loss;
            check(out.open(8000, 1) && !out.write(pcm(640)));
            if (id == 1) focus.abandon(id);
            if (id == 2) audio.loss.run();
            if (id == 3) {
                focus.setForeground(false);
                check(focus.acquire(4) == MediaFocus.Result.DENIED);
                focus.setForeground(true);
            }
            if (id == 4) focus.detach();
            if (id == 5) {
                device.faults.addAll(EnumSet.of(PCM_PAUSE, PCM_FLUSH, PCM_RELEASE));
                check(focus.acquire(6) == MediaFocus.Result.CLEANUP_FAILED);
                check(out.failures().equals(device.faults));
                check(focus.acquire(7) == MediaFocus.Result.CLEANUP_FAILED);
                check(audio.requests == 5);
            }
            focus.setForeground(true);
            check(focus.output(id) == null && !out.write(pcm(8)) && !out.finish());
            check(device.calls.equals(List.of("minimum", "open", "write", "play",
                    "pause", "flush", "release")));
        }
        check(lost.equals(List.of(2L, 3L, 4L)) && audio.releases == 5);
    }

    private static void replacement() {
        List<Device> devices = new ArrayList<>();
        MediaFocusTest.Audio audio = new MediaFocusTest.Audio() {
            public MediaFocus.Result acquire(Runnable lost) {
                if (devices.size() == 2) {
                    check(devices.get(0).calls.get(6).equals("release") && releases == 1);
                }
                return super.acquire(lost);
            }
        };
        MediaFocus focus = new MediaFocus(audio, id -> { throw new AssertionError(); }, () -> {
            Device device = new Device();
            devices.add(device);
            return device;
        });
        focus.setForeground(true);
        check(focus.acquire(1) == MediaFocus.Result.GRANTED);
        PcmOutput first = focus.output(1);
        check(first.open(8000, 1) && first.write(pcm(80)));
        Runnable stale = audio.loss;
        check(focus.acquire(2) == MediaFocus.Result.GRANTED);
        stale.run();
        check(first.released() && !first.write(pcm(4)) && focus.output(1) == null);
        check(focus.output(2) != null && devices.get(1).calls.isEmpty());
        focus.abandon(2);
        audio.grant = MediaFocus.Result.DENIED;
        check(focus.acquire(3) == MediaFocus.Result.DENIED);
        check(focus.output(3) == null && devices.get(2).calls.isEmpty());
    }

    private static void cancelledOpen() throws InterruptedException {
        MediaFocusTest.Audio audio = new MediaFocusTest.Audio();
        Device d = new Device();
        MediaFocus focus = new MediaFocus(audio, id -> {}, () -> d);
        focus.setForeground(true);
        check(focus.acquire(1) == MediaFocus.Result.GRANTED);
        PcmOutput out = focus.output(1);
        CountDownLatch opening = new CountDownLatch(1), resume = new CountDownLatch(1);
        d.duringOpen = () -> {
            opening.countDown();
            try { resume.await(); }
            catch (InterruptedException interrupted) { throw new AssertionError(); }
        };
        Thread worker = new Thread(() -> out.open(8000, 1));
        worker.start();
        opening.await();
        audio.loss.run();
        check(!out.released() && focus.acquire(2) == MediaFocus.Result.CLEANUP_PENDING);
        check(audio.requests == 1);
        resume.countDown();
        worker.join();
        check(out.released() && !out.write(pcm(4)));
        check(d.calls.equals(List.of("minimum", "open", "release")));
        check(focus.acquire(3) == MediaFocus.Result.GRANTED);
        focus.detach();
    }

    public static void main(String[] args) throws InterruptedException {
        playback();
        limits();
        errors();
        lifecycle();
        replacement();
        cancelledOpen();
        System.out.println("Android streaming PCM ownership and backpressure checks passed.");
    }
}
