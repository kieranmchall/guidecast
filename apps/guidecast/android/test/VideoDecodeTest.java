package com.kieranmchall.guidecast;

import static com.kieranmchall.guidecast.VideoDecode.Failure.*;

import java.io.IOException;
import java.nio.ByteBuffer;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.List;
import java.util.function.LongConsumer;

public final class VideoDecodeTest {
    private static void check(boolean condition) {
        if (!condition) throw new AssertionError();
    }

    private static final class Fake implements VideoDecode.Codec {
        final List<VideoDecode.Failure> failures = new ArrayList<>();
        final List<Long> progress = new ArrayList<>();
        int opens, releases, submissions, offers, ends, draws;
        long now, next = -1;
        byte[] lastFrame;
        long lastStamp;
        final VideoDecode decoder = new VideoDecode(this, () -> submissions++,
                progress::add, failures::add, () -> now);
        LongConsumer rendered;
        VideoDecode.Failure fault;
        boolean busy, end;

        private void fail(VideoDecode.Failure stage) {
            if (fault == stage) throw new IllegalStateException("private marker");
        }

        public void open(LongConsumer callback) throws IOException {
            opens++;
            if (fault == CODEC_UNAVAILABLE) throw new IOException("private marker");
            fail(CODEC_OPEN);
            rendered = callback;
        }

        public boolean offer(byte[] data, long stamp) {
            fail(CODEC_INPUT);
            offers++;
            lastFrame = data;
            lastStamp = stamp;
            return !busy;
        }

        public boolean offerEnd() {
            fail(CODEC_END_INPUT);
            if (!busy) ends++;
            return !busy;
        }

        public VideoDecode.Output draw() {
            draws++;
            fail(CODEC_OUTPUT);
            fail(CODEC_END_OUTPUT);
            return new VideoDecode.Output(next, end);
        }

        public void release() {
            releases++;
            fail(CODEC_RELEASE);
        }
    }

    public static void main(String[] args) throws Exception {
        byte[] frame = {7};
        Fake live = new Fake();
        check(live.decoder.step(frame, 100));
        check(live.submissions == 0);
        // Codec input backpressure must not prevent draining an older picture.
        live.busy = true;
        live.next = 100;
        check(!live.decoder.step(frame, 200));
        check(live.submissions == 1 && live.progress.isEmpty());
        live.rendered.accept(50); // Never submitted.
        live.rendered.accept(200); // Not submitted.
        live.rendered.accept(100);
        live.rendered.accept(100); // Duplicate.
        live.busy = false;
        live.next = 200;
        check(live.decoder.step(frame, 200));
        live.rendered.accept(200);
        live.rendered.accept(100); // Old.
        live.next = 300;
        check(live.decoder.step(frame, 300));
        live.decoder.close();
        live.rendered.accept(300); // Queued before close.
        check(!live.decoder.step(frame, 400));
        live.decoder.close();
        check(live.progress.equals(List.of(100L, 200L)));
        check(live.opens == 1 && live.submissions == 1 && live.releases == 1);
        check(live.failures.isEmpty());

        Fake invalid = new Fake();
        invalid.next = 200;
        check(!invalid.decoder.step(frame, 100));
        check(invalid.failures.equals(List.of(CODEC_OUTPUT)) && invalid.submissions == 0);
        for (VideoDecode.Failure stage : List.of(CODEC_UNAVAILABLE, CODEC_OPEN, CODEC_INPUT,
                CODEC_OUTPUT, CODEC_RELEASE)) {
            Fake broken = new Fake();
            broken.fault = stage;
            check(broken.decoder.step(frame, 100) == (stage == CODEC_RELEASE));
            broken.decoder.close();
            check(!broken.decoder.step(frame, 200));
            check(broken.failures.equals(List.of(stage)));
            check(broken.opens == 1 && broken.releases == 1 && broken.submissions == 0);
        }
        checkSequence();
        checkBackpressure(frame);
        checkDrain(frame);
        checkClose();
        checkSource();
        System.out.println("Android decoder flow, cleanup and redaction checks passed.");
    }

    private static void checkSequence() {
        byte[][] pictures = new ProbeSource().extract(new Samples(""));
        ProbeSource.Sequence sequence = new ProbeSource.Sequence(pictures);
        Fake clip = new Fake();
        for (int i = 0; i < 120; i++) {
            long stamp = (i + 1L) * 100000;
            clip.next = -1;
            clip.busy = true;
            // Six missed inputs in the middle used to consume six ticks.
            if (i == 22) {
                for (int j = 0; j < 6; j++) {
                    check(!sequence.pump(clip.decoder));
                    check(clip.lastStamp == stamp && clip.lastFrame == pictures[0]);
                }
            }
            clip.busy = false;
            if (i < 119) clip.next = stamp;
            check(!sequence.pump(clip.decoder));
            check(clip.lastStamp == stamp && clip.lastFrame == pictures[(i / 5) % 2]);
            if (i < 119) clip.rendered.accept(stamp);
        }
        check(clip.offers == 126 && clip.progress.size() == 119 && clip.ends == 0);
        clip.busy = true;
        clip.next = 12000000L;
        check(!sequence.pump(clip.decoder)); // End submission busy, last frame still drains.
        clip.busy = false;
        clip.next = -1;
        clip.end = true;
        check(!sequence.pump(clip.decoder)); // Empty EOS, final callback still pending.
        int draws = clip.draws;
        check(!sequence.pump(clip.decoder) && clip.draws == draws && clip.ends == 1);
        clip.rendered.accept(12000000L);
        check(sequence.pump(clip.decoder));
        check(!sequence.pump(clip.decoder));
        check(clip.progress.size() == 120 && clip.releases == 1 && clip.failures.isEmpty());
    }

    private static void checkBackpressure(byte[] frame) {
        Fake slow = new Fake();
        int cap = VideoDecode.CAPACITY;
        for (int i = 0; i < cap; i++) {
            slow.next = i;
            check(slow.decoder.step(frame, i));
        }
        slow.next = -1;
        check(!slow.decoder.step(frame, cap) && slow.offers == cap);
        slow.rendered.accept(cap); // Never accepted.
        check(!slow.decoder.step(frame, cap) && slow.progress.isEmpty());
        slow.rendered.accept(cap - 1); // Batched notifications free credit.
        slow.next = cap;
        check(slow.decoder.step(frame, cap));
        slow.decoder.close();
        check(slow.releases == 1 && slow.failures.isEmpty());

        Fake blocked = new Fake();
        blocked.busy = true;
        check(!blocked.decoder.step(frame, 0));
        blocked.now = VideoDecode.LIMIT_NS - 1;
        check(!blocked.decoder.step(frame, 0) && blocked.failures.isEmpty());
        blocked.now++;
        check(!blocked.decoder.step(frame, 0) && blocked.releases == 1);
        check(blocked.failures.equals(List.of(CODEC_INPUT_TIMEOUT)));
    }

    private static void checkDrain(byte[] frame) {
        for (boolean cancel : List.of(false, true)) {
            Fake combined = new Fake();
            check(combined.decoder.step(frame, 0));
            combined.next = 0;
            combined.end = true;
            check(!combined.decoder.finish());
            check(!combined.decoder.step(frame, 1) && combined.offers == 1);
            if (cancel) combined.decoder.close();
            combined.rendered.accept(0);
            check(combined.decoder.finish() != cancel);
            check(combined.progress.size() == (cancel ? 0 : 1));
            check(combined.ends == 1 && combined.releases == 1 && combined.failures.isEmpty());
        }
        Fake early = new Fake();
        early.end = true;
        check(!early.decoder.step(frame, 0) && early.failures.equals(List.of(CODEC_OUTPUT)));
        Fake dropped = new Fake();
        check(dropped.decoder.step(frame, 5));
        dropped.end = true;
        check(!dropped.decoder.finish() && dropped.failures.equals(List.of(CODEC_END_OUTPUT)));
        Fake incomplete = new Fake();
        check(incomplete.decoder.step(frame, 1));
        incomplete.next = 1;
        incomplete.end = true;
        check(!incomplete.decoder.finish());
        incomplete.now = VideoDecode.LIMIT_NS;
        check(!incomplete.decoder.finish());
        incomplete.rendered.accept(1);
        check(incomplete.progress.isEmpty() && incomplete.releases == 1);
        check(incomplete.failures.equals(List.of(CODEC_DRAIN_TIMEOUT)));
        for (VideoDecode.Failure fault : List.of(CODEC_END_INPUT, CODEC_END_OUTPUT, CODEC_RELEASE)) {
            Fake bad = new Fake();
            bad.next = 0;
            check(bad.decoder.step(frame, 0));
            bad.rendered.accept(0);
            bad.next = -1;
            bad.end = true;
            bad.fault = fault;
            check(!bad.decoder.finish() && bad.decoder.closed());
            check(bad.failures.equals(List.of(fault)) && bad.releases == 1);
        }
    }

    private static void checkClose() {
        for (String outcome : List.of("RELEASED", "CODEC_RELEASE", "AUDIO_RELEASE", "EXTRACT_RELEASE",
                "CODEC_RELEASE_TIMEOUT",
                "CODEC_DETACHED")) {
            ProbeClose session = new ProbeClose(9, (owner, reason) -> check(reason.equals(outcome)));
            List<String> replies = new ArrayList<>();
            List<Runnable> barrier = new ArrayList<>(), deadline = new ArrayList<>();
            session.await(replies::add);
            session.begin(barrier::add, deadline::add);
            session.begin(barrier::add, deadline::add);
            check(replies.isEmpty() && barrier.size() == 1 && deadline.size() == 1);
            if (outcome.equals("EXTRACT_RELEASE")) session.extractReleaseFailed();
            if (outcome.equals("CODEC_RELEASE")) session.releaseFailed();
            if (outcome.equals("AUDIO_RELEASE")) session.audioReleaseFailed();
            if (outcome.equals("CODEC_RELEASE_TIMEOUT")) deadline.get(0).run();
            if (outcome.equals("CODEC_DETACHED")) session.detach();
            barrier.get(0).run();
            deadline.get(0).run();
            session.detach();
            check(replies.equals(List.of(outcome)));
            check(session.reusable() == outcome.equals("RELEASED"));
        }
        // Auto-close can finish before the client asks. Never forget its failure.
        ProbeClose auto = new ProbeClose(10, (owner, reason) -> check(reason.equals("CODEC_RELEASE")));
        auto.releaseFailed();
        auto.begin(Runnable::run, ignored -> { throw new AssertionError(); });
        List<String> replies = new ArrayList<>();
        auto.await(replies::add);
        check(replies.equals(List.of("CODEC_RELEASE")));
    }

    private static void rejected(ProbeSource source, long position, int offset, int n) {
        byte[] buffer = new byte[8];
        try {
            source.readAt(position, buffer, offset, n);
            throw new AssertionError();
        } catch (IOException expected) {
            check(Arrays.equals(buffer, new byte[8]));
        }
    }

    // Simulate the platform returning the two known block payloads of this
    // one fixture. Android obtains them only from MediaExtractor.
    private static final class Samples implements ProbeSource.Extractor {
        final String fault;
        ProbeSource source;
        int index, reads, releases;
        final CountDownLatch reading = new CountDownLatch(1), resumed = new CountDownLatch(1);

        Samples(String fault) { this.fault = fault; }

        public void open(ProbeSource source) throws IOException {
            this.source = source;
            if (fault.equals("open")) throw new IOException("private marker");
            if (fault.equals("cancel")) {
                reading.countDown();
                try {
                    check(resumed.await(2, TimeUnit.SECONDS));
                } catch (InterruptedException error) {
                    throw new AssertionError(error);
                }
                source.size();
            }
        }

        public boolean selectVideo() { return !fault.equals("track"); }

        public int readKeyframe(ByteBuffer target, long timeUs) {
            check(index < 2 && timeUs == index * 500000L && target.capacity() == 256);
            reads++;
            byte[] sample = new byte[index == 0 ? 78 : 74];
            try {
                check(source.readAt(index == 0 ? 320 : 404, sample, 0, sample.length) == sample.length);
            } catch (IOException error) {
                throw new AssertionError(error);
            }
            if (fault.equals("corrupt")) sample[0]++;
            target.put(sample);
            return switch (fault) {
                case "missing" -> -1;
                case "oversize" -> Integer.MAX_VALUE;
                default -> sample.length;
            };
        }

        public boolean advance() { return ++index < 2 || fault.equals("extra"); }

        public void release() {
            releases++;
            if (fault.equals("release")) throw new IllegalStateException("private marker");
        }
    }

    private static void checkSource() throws Exception {
        ProbeSource source = new ProbeSource();
        check(source.size() == 478);
        byte[] dest = new byte[8];
        check(source.readAt(0, dest, 2, 2) == 2);
        check(dest[1] == 0 && dest[2] == 0x1a && dest[3] == 0x45 && dest[4] == 0);
        check(source.readAt(476, dest, 2, 6) == 2 && dest[1] == 0 && dest[4] == 0);
        check(source.readAt(478, dest, 0, 1) == -1);
        check(source.readAt(Long.MAX_VALUE, dest, 0, 1) == -1);
        check(source.readAt(0, dest, 8, 0) == 0);
        rejected(source, -1, 0, 1);
        rejected(source, 0, -1, 1);
        rejected(source, 0, 0, -1);
        rejected(source, 0, 1, Integer.MAX_VALUE);
        rejected(source, 0, Integer.MAX_VALUE, 1);
        Samples valid = new Samples("");
        byte[][] pictures = source.extract(valid);
        check(pictures[0].length == 78 && pictures[1].length == 74 && source.failure == null);
        check(valid.reads == 2 && valid.releases == 1);
        source.close();
        rejected(source, 0, 0, 1);

        for (String fault : List.of("open", "track", "missing", "oversize", "corrupt", "extra", "release")) {
            ProbeSource bad = new ProbeSource();
            Samples samples = new Samples(fault);
            check(bad.extract(samples) == null && samples.releases == 1);
            check(bad.failure == switch (fault) {
                case "open" -> ProbeSource.Failure.EXTRACT_OPEN;
                case "track" -> ProbeSource.Failure.EXTRACT_TRACK;
                case "release" -> ProbeSource.Failure.EXTRACT_RELEASE;
                default -> ProbeSource.Failure.EXTRACT_SAMPLE;
            });
            rejected(bad, 0, 0, 1);
        }

        ProbeSource interrupted = new ProbeSource();
        Samples pending = new Samples("cancel");
        Thread worker = new Thread(() -> interrupted.extract(pending));
        worker.start();
        check(pending.reading.await(2, TimeUnit.SECONDS));
        interrupted.close();
        rejected(interrupted, 0, 0, 1);
        pending.resumed.countDown();
        worker.join(2000);
        check(!worker.isAlive() && pending.reads == 0 && pending.releases == 1);
        check(interrupted.failure == ProbeSource.Failure.EXTRACT_OPEN);
    }
}
