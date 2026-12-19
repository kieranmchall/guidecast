package android.content;

import java.util.concurrent.LinkedBlockingDeque;

public final class Context {
    private final LinkedBlockingDeque<Runnable> queue = new LinkedBlockingDeque<>();
    public LinkedBlockingDeque<Runnable> getMainLooper() { return queue; }
}
