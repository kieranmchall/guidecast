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
        int opens, releases, submissions;
        final VideoDecode decoder = new VideoDecode(this, () -> submissions++,
                progress::add, failures::add);
        LongConsumer rendered;
        VideoDecode.Failure fault;
        boolean busy;
        long next;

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
            return !busy;
        }

        public long draw() {
            fail(CODEC_OUTPUT);
            return next;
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
        for (VideoDecode.Failure stage : VideoDecode.Failure.values()) {
            Fake broken = new Fake();
            broken.fault = stage;
            check(broken.decoder.step(frame, 100) == (stage == CODEC_RELEASE));
            broken.decoder.close();
            check(!broken.decoder.step(frame, 200));
            check(broken.failures.equals(List.of(stage)));
            check(broken.opens == 1 && broken.releases == 1 && broken.submissions == 0);
        }
        checkClose();
        checkSource();
        System.out.println("Android decoder flow, cleanup and redaction checks passed.");
    }

    private static void checkClose() {
        for (String outcome : List.of("RELEASED", "CODEC_RELEASE", "EXTRACT_RELEASE",
                "CODEC_RELEASE_TIMEOUT",
                "CODEC_DETACHED")) {
            ProbeClose session = new ProbeClose(9);
            List<String> replies = new ArrayList<>();
            List<Runnable> barrier = new ArrayList<>(), deadline = new ArrayList<>();
            session.await(replies::add);
            session.begin(barrier::add, deadline::add);
            session.begin(barrier::add, deadline::add);
            check(replies.isEmpty() && barrier.size() == 1 && deadline.size() == 1);
            if (outcome.equals("EXTRACT_RELEASE")) session.extractReleaseFailed();
            if (outcome.equals("CODEC_RELEASE")) session.releaseFailed();
            if (outcome.equals("CODEC_RELEASE_TIMEOUT")) deadline.get(0).run();
            if (outcome.equals("CODEC_DETACHED")) session.detach();
            barrier.get(0).run();
            deadline.get(0).run();
            session.detach();
            check(replies.equals(List.of(outcome)));
            check(session.reusable() == outcome.equals("RELEASED"));
        }
        // Auto-close can finish before the client asks. Never forget its failure.
        ProbeClose auto = new ProbeClose(10);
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
