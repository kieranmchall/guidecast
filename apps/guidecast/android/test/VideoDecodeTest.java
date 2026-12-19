package com.kieranmchall.guidecast;

import static com.kieranmchall.guidecast.VideoDecode.Failure.*;

import java.io.IOException;
import java.util.ArrayList;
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

    public static void main(String[] args) {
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
        System.out.println("Android decoder flow, cleanup and redaction checks passed.");
    }

    private static void checkClose() {
        for (String outcome : List.of("RELEASED", "CODEC_RELEASE", "CODEC_RELEASE_TIMEOUT",
                "CODEC_DETACHED")) {
            ProbeClose session = new ProbeClose(9);
            List<String> replies = new ArrayList<>();
            List<Runnable> barrier = new ArrayList<>(), deadline = new ArrayList<>();
            session.await(replies::add);
            session.begin(barrier::add, deadline::add);
            session.begin(barrier::add, deadline::add);
            check(replies.isEmpty() && barrier.size() == 1 && deadline.size() == 1);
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
}
