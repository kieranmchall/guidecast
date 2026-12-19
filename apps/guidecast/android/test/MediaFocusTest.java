package com.kieranmchall.guidecast;

import java.util.ArrayList;
import java.util.List;

public final class MediaFocusTest {
    static class Audio implements MediaFocus.Platform {
        Runnable loss;
        MediaFocus.Result grant = MediaFocus.Result.GRANTED;
        boolean throwOnAcquire;
        boolean throwOnAbandon;
        int requests, releases;

        public MediaFocus.Result acquire(Runnable lost) {
            requests++;
            loss = lost;
            if (throwOnAcquire) throw new SecurityException("private marker");
            return grant;
        }

        public void abandon() {
            releases++;
            if (throwOnAbandon) throw new IllegalStateException("private marker");
        }
    }

    private static void check(boolean condition) {
        if (!condition) throw new AssertionError();
    }

    public static void main(String[] args) {
        Audio audio = new Audio();
        List<Long> lost = new ArrayList<>();
        MediaFocus focus = new MediaFocus(audio, lost::add, PcmOutputTest.Device::new);
        focus.setForeground(true);
        check(focus.acquire(1) == MediaFocus.Result.GRANTED);
        Runnable old = audio.loss;
        check(focus.acquire(2) == MediaFocus.Result.GRANTED);
        old.run();
        focus.abandon(1);
        check(lost.isEmpty() && audio.releases == 1);
        audio.loss.run();
        audio.loss.run();
        focus.abandon(2);
        check(lost.equals(List.of(2L)) && audio.releases == 2);

        audio.grant = MediaFocus.Result.DENIED;
        check(focus.acquire(3) == MediaFocus.Result.DENIED);
        audio.loss.run();
        audio.throwOnAcquire = true;
        check(focus.acquire(4) == MediaFocus.Result.NATIVE_FAILURE);
        check(lost.size() == 1 && audio.requests == 4 && audio.releases == 4);
        audio.throwOnAcquire = false;
        audio.grant = MediaFocus.Result.GRANTED;
        check(focus.acquire(5) == MediaFocus.Result.GRANTED);
        audio.throwOnAbandon = true;
        focus.detach();
        focus.detach();
        audio.loss.run();
        check(lost.equals(List.of(2L, 5L)) && audio.releases == 5);
        focus.setForeground(true);
        audio.grant = MediaFocus.Result.UNAVAILABLE;
        check(focus.acquire(6) == MediaFocus.Result.UNAVAILABLE);
        check(audio.releases == 6);
        System.out.println("Android audio focus ownership checks passed.");
    }
}
