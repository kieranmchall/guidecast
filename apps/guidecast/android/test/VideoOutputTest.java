package com.kieranmchall.guidecast;

import static com.kieranmchall.guidecast.VideoOutput.State.*;

import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.List;

public final class VideoOutputTest {
    private static void check(boolean condition) {
        if (!condition) throw new AssertionError();
    }

    private static class Driver implements VideoOutput.Producer<Object>,
            VideoOutput.Renderer<Object> {
        final List<VideoOutput.State> states = new ArrayList<>();
        final VideoOutput<Object> output = new VideoOutput<>(this, states::add);
        final List<Runnable> submissions = new ArrayList<>();
        Object surface, bound;
        Runnable available, cleanup;
        int releases, unbinds;
        boolean invalid, failConfigure, failBind, failCleanup;

        public long id() { return 0; } // Texture IDs can start at zero.
        public void configure(int width, int height, Runnable available, Runnable cleanup) {
            check(width == 3840 && height == 2160);
            this.available = available;
            this.cleanup = cleanup;
            if (failConfigure) throw new SecurityException("private marker");
        }
        public Object surface() {
            return surface = invalid ? null : new Object();
        }
        public void release() {
            releases++;
            if (failCleanup) throw new IllegalStateException("private marker");
        }
        public void bind(Object target, Runnable submitted) {
            check(bound == null && target == surface && target != null);
            bound = target;
            submissions.add(submitted);
            if (failBind) throw new IllegalStateException("private marker");
        }
        public void unbind() {
            unbinds++;
            bound = null;
            if (failCleanup) throw new IllegalStateException("private marker");
        }

        void start() { output.start(() -> this, 3840, 2160); }
    }

    private static void failedRebind(String expected) {
        // Unbind enqueues release, then the replacement binding is ready before
        // the platform thread has processed the old binding's failure.
        var worker = new ArrayDeque<Runnable>();
        var platform = new ArrayDeque<Runnable>();
        List<String> events = new ArrayList<>();
        List<ProbeClose> owners = new ArrayList<>();
        ProbeClose session = new ProbeClose(9, (owner, reason) ->
                platform.add(() -> {
                    owners.add(owner);
                    events.add(reason);
                }));
        Driver driver = new Driver() {
            @Override public void unbind() {
                super.unbind();
                worker.add(expected.equals("EXTRACT_RELEASE")
                        ? session::extractReleaseFailed : session::releaseFailed);
            }
            @Override public void bind(Object target, Runnable submitted) {
                super.bind(target, submitted);
                worker.add(() -> session.runBinding(() -> {
                    submitted.run();
                    if (unbinds > 0) events.add("ENDED");
                }));
            }
        };
        driver.start();
        worker.remove().run();
        driver.cleanup.run();
        driver.available.run();
        check(worker.size() == 2 && platform.isEmpty());
        worker.remove().run(); // Retired binding fails.
        worker.remove().run(); // Queued replacement must not submit or end.
        check(driver.states.equals(List.of(SUBMITTED, CLEARED)));
        check(!session.healthy() && !session.reusable() && events.isEmpty());
        session.releaseFailed(); // A secondary failure cannot replace the first one.
        check(platform.size() == 1);
        platform.remove().run();
        check(events.equals(List.of(expected)) && owners.equals(List.of(session)));
        driver.output.close();
        worker.remove().run();
        check(platform.isEmpty() && driver.releases == 1);
        session.begin(Runnable::run, ignored -> { throw new AssertionError(); });
        List<String> replies = new ArrayList<>();
        session.await(replies::add);
        check(replies.equals(List.of(expected)) && !session.reusable());
        // Session identity, not the caller's numeric ID, owns the failure.
        ProbeClose separate = new ProbeClose(9, (owner, reason) -> { throw new AssertionError(); });
        separate.runBinding(() -> events.add("SEPARATE"));
        check(events.equals(List.of(expected, "SEPARATE")) && separate.healthy());
    }

    public static void main(String[] args) {
        failedRebind("CODEC_RELEASE");
        failedRebind("EXTRACT_RELEASE");
        Driver first = new Driver();
        first.start();
        first.start();
        first.available.run();
        check(first.output.texture() == 0 && first.submissions.size() == 1);
        check(first.states.isEmpty()); // Allocation isn't a frame.
        Object original = first.surface;
        Runnable stale = first.submissions.get(0);
        stale.run();
        first.cleanup.run();
        first.cleanup.run();
        stale.run();
        check(first.bound == null && first.unbinds == 1 && first.releases == 0);
        first.available.run();
        stale.run();
        check(first.states.equals(List.of(SUBMITTED, CLEARED)));
        check(first.bound != original && first.output.texture() == 0);
        first.submissions.get(1).run();
        first.output.close();
        first.output.close();
        first.cleanup.run();
        first.available.run();
        first.submissions.get(1).run();
        check(first.states.equals(List.of(SUBMITTED, CLEARED, SUBMITTED)));
        check(first.releases == 1 && first.unbinds == 2 && first.submissions.size() == 2);

        Driver missing = new Driver();
        missing.output.start(() -> { throw new IllegalStateException("private marker"); }, 1, 1);
        missing.output.close();
        check(missing.states.equals(List.of(ALLOCATION_FAILED)) && missing.releases == 0);

        Driver partial = new Driver();
        partial.failConfigure = true;
        partial.start();
        partial.available.run();
        partial.output.close();
        check(partial.states.equals(List.of(ALLOCATION_FAILED)) && partial.releases == 1);

        Driver loss = new Driver();
        loss.start();
        loss.cleanup.run();
        loss.invalid = true;
        loss.available.run();
        loss.output.close();
        check(loss.states.equals(List.of(CLEARED, SURFACE_INVALID)) && loss.releases == 1);

        Driver broken = new Driver();
        broken.failBind = broken.failCleanup = true;
        broken.start();
        broken.submissions.get(0).run();
        broken.output.close();
        check(broken.states.equals(List.of(BIND_FAILED)) && broken.unbinds == 1
                && broken.releases == 1);

        Driver pending = new Driver();
        pending.start();
        pending.failCleanup = true;
        pending.cleanup.run();
        pending.available.run();
        pending.output.close();
        check(pending.states.equals(List.of(UNBIND_FAILED)) && pending.releases == 1);
        System.out.println("Android texture ownership and stale frame checks passed.");
    }
}
