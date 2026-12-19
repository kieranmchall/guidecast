package com.kieranmchall.guidecast;

import java.util.ArrayList;
import java.util.List;

public final class MediaFocusTest {
    static class Audio implements MediaFocus.Platform {
        Runnable loss;
        boolean grant = true;
        boolean throwOnAcquire;
        boolean throwOnAbandon;
        int releases;

        public boolean acquire(Runnable lost) {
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
        MediaFocus focus = new MediaFocus(audio, lost::add);
        check(focus.acquire(1));
        Runnable old = audio.loss;
        check(focus.acquire(2));
        old.run();
        focus.abandon(1);
        check(lost.isEmpty() && audio.releases == 1);
        audio.loss.run();
        audio.loss.run();
        focus.abandon(2);
        check(lost.equals(List.of(2L)) && audio.releases == 2);

        audio.grant = false;
        check(!focus.acquire(3));
        audio.loss.run();
        audio.throwOnAcquire = true;
        check(!focus.acquire(4));
        check(lost.size() == 1 && audio.releases == 4);
        audio.throwOnAcquire = false;
        audio.grant = true;
        check(focus.acquire(5));
        audio.throwOnAbandon = true;
        focus.detach();
        focus.detach();
        audio.loss.run();
        check(lost.equals(List.of(2L, 5L)) && audio.releases == 5);
        System.out.println("Android audio focus ownership checks passed.");
    }
}
