package android.os;

import java.util.concurrent.LinkedBlockingDeque;

public class Handler {
    private final LinkedBlockingDeque<Runnable> queue;
    protected Handler() { this(new LinkedBlockingDeque<>()); }
    public Handler(LinkedBlockingDeque<Runnable> queue) { this.queue = queue; }
    public LinkedBlockingDeque<Runnable> getLooper() { return queue; }
    public boolean post(Runnable runnable) { return queue.offer(runnable); }
    public boolean postDelayed(Runnable runnable, long delayMillis) { throw new AssertionError(); }
}
