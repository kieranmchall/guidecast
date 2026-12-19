package com.kieranmchall.guidecast;

import java.util.function.Consumer;
import java.util.function.Supplier;

/**
 * One texture per session, independent of the Flutter view displaying it.
 * All transitions run on the platform thread. A producer owns its surfaces.
 */
final class VideoOutput<S> {
    enum State { SUBMITTED, CLEARED, ALLOCATION_FAILED, SURFACE_INVALID, BIND_FAILED, UNBIND_FAILED }

    interface Producer<S> {
        long id();
        void configure(int width, int height, Runnable available, Runnable cleanup);
        S surface();
        void release();
    }

    interface Renderer<S> {
        // Bind synchronously, report submission separately from availability.
        // An asynchronous renderer must marshal submission to the platform thread.
        void bind(S target, Runnable submitted);
        void unbind();
    }

    private final Renderer<S> renderer;
    private final Consumer<State> notify;
    private Producer<S> producer;
    private Object binding;
    private boolean finished;

    VideoOutput(Renderer<S> renderer, Consumer<State> notify) {
        this.renderer = renderer;
        this.notify = notify;
    }

    void start(Supplier<Producer<S>> create, int width, int height) {
        if (finished || producer != null) return;
        try {
            producer = create.get();
            producer.configure(width, height, this::attach, this::clear);
        } catch (RuntimeException failed) {
            fail(State.ALLOCATION_FAILED);
            return;
        }
        attach();
    }

    long texture() {
        return producer.id();
    }

    private void attach() {
        if (finished || binding != null) return;
        S target;
        try {
            target = producer.surface();
            if (target == null) {
                fail(State.SURFACE_INVALID);
                return;
            }
        } catch (RuntimeException failed) {
            fail(State.SURFACE_INVALID);
            return;
        }
        Object generation = binding = new Object();
        try {
            renderer.bind(target, () -> {
                if (!finished && binding == generation) notify.accept(State.SUBMITTED);
            });
        } catch (RuntimeException failed) {
            fail(State.BIND_FAILED);
        }
    }

    private void clear() {
        if (finished || binding == null) return;
        binding = null;
        try {
            renderer.unbind();
        } catch (RuntimeException failed) {
            fail(State.UNBIND_FAILED);
            return;
        }
        notify.accept(State.CLEARED);
    }

    private void fail(State failure) {
        finished = true;
        notify.accept(failure);
        // Release outside the registry's onSurfaceAvailable iteration.
        // The owner schedules close on the platform loop.
    }

    void close() {
        finished = true;
        Producer<S> old = producer;
        producer = null;
        if (old == null) return;
        if (binding != null) {
            binding = null;
            try {
                renderer.unbind();
            } catch (RuntimeException ignored) {
                // Still return the producer. Never wait for a frame or a callback.
            }
        }
        try {
            old.release();
        } catch (RuntimeException ignored) {
            // Ownership is already invalidated.
        }
    }
}
