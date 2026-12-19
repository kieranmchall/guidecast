package com.kieranmchall.guidecast;

import static android.media.MediaCodec.*;
import static android.media.MediaFormat.*;
import static com.kieranmchall.guidecast.AndroidAudioDecode.Binding.*;
import static com.kieranmchall.guidecast.AndroidAudioDecode.Failure.*;
import static com.kieranmchall.guidecast.AndroidAudioDecode.Cause.*;
import static com.kieranmchall.guidecast.AndroidAudioDecode.State.*;
import static com.kieranmchall.guidecast.PcmOutput.Failure.*;

import android.media.MediaCodec;
import android.media.MediaFormat;
import android.os.Handler;
import java.nio.ByteBuffer;
import java.util.EnumMap;
import java.util.EnumSet;
import java.util.List;
import java.util.concurrent.CountDownLatch;

public final class AndroidAudioDecodeTest {
    private static void check(boolean value) {
        if (!value) throw new AssertionError();
    }

    private static final class Worker extends Handler {
        Runnable next;
        long time;
        boolean refused;

        public boolean postDelayed(Runnable runnable, long delayMs) {
            check(next == null && delayMs >= 0 && delayMs <= 5);
            if (refused) return false;
            next = runnable;
            time += delayMs * 1000000;
            return true;
        }

        void step() {
            Runnable current = next;
            next = null;
            current.run();
        }
    }

    private static final class Decoder extends MediaCodec {
        final MediaFormat format = new MediaFormat();
        final EnumSet<AndroidAudioDecode.Failure> faults =
                EnumSet.noneOf(AndroidAudioDecode.Failure.class);
        final EnumMap<AndroidAudioDecode.Failure, CodecException> errors =
                new EnumMap<>(AndroidAudioDecode.Failure.class);
        int index = 7, size = 4, flags, polls, returned, released;
        boolean held;
        ByteBuffer data;
        Runnable onPoll = () -> {};
        Runnable onRelease = () -> {};

        Decoder() {
            format.setString(KEY_MIME, MIMETYPE_AUDIO_RAW);
            format.setInteger(KEY_CHANNEL_COUNT, 1);
            format.setInteger(KEY_SAMPLE_RATE, 8000);
            packet(0, 4, BUFFER_FLAG_END_OF_STREAM);
        }

        void packet(int start, int length, int options) {
            check(!held);
            size = length;
            flags = options;
            data = ByteBuffer.allocateDirect(length + 8);
            data.position(4);
            for (int i = 0; i < length; i++) data.put((byte) (i + start));
            data.flip().position(4);
        }

        void fault(AndroidAudioDecode.Failure stage) {
            if (errors.containsKey(stage)) throw errors.get(stage);
            if (faults.contains(stage)) throw new IllegalStateException("private marker");
        }

        public int dequeueOutputBuffer(BufferInfo info, long timeoutUs) {
            check(!held && timeoutUs == 0 && released == 0);
            polls++;
            fault(AUDIO_DEQUEUE);
            held = index >= 0;
            info.offset = 4;
            info.size = size;
            info.flags = flags;
            onPoll.run();
            return index;
        }

        public MediaFormat getOutputFormat(int selected) {
            check(held && selected == index && size > 0 && (flags & BUFFER_FLAG_CODEC_CONFIG) == 0);
            fault(AUDIO_FORMAT);
            return format;
        }

        public ByteBuffer getOutputBuffer(int selected) {
            check(held && selected == index);
            fault(AUDIO_BUFFER);
            return data;
        }

        public void releaseOutputBuffer(int selected, boolean render) {
            check(held && selected == index && !render);
            held = false;
            returned++;
            fault(AUDIO_BUFFER_RELEASE);
        }

        public void release() {
            check(!held && released++ == 0);
            onRelease.run();
            fault(AUDIO_CODEC_RELEASE);
        }
    }

    private static final class Session {
        final PcmOutputTest.Device device = new PcmOutputTest.Device();
        final MediaFocusTest.Audio platform = new MediaFocusTest.Audio();
        final MediaFocus focus = new MediaFocus(platform, id -> check(id == 1), () -> device);
        final Decoder codec = new Decoder();
        final Worker worker = new Worker();
        final AndroidAudioDecode decoder = new AndroidAudioDecode(codec, worker, result -> {
            check(this.outcome == null && codec.released == 1);
            this.outcome = result;
        }, () -> worker.time);
        AndroidAudioDecode.Result outcome;

        Session() {
            focus.setForeground(true);
            check(focus.acquire(1) == MediaFocus.Result.GRANTED);
        }

        void bind() {
            check(focus.bind(focus.output(1), decoder) == STARTED);
        }

        void ended(AndroidAudioDecode.State state) {
            check(outcome.state == state && worker.next == null);
            check(codec.released == 1 && !codec.held);
            check(!outcome.decoder.toString().contains("private marker"));
            check(!outcome.device.toString().contains("private marker"));
            check(!outcome.causes.toString().matches(".*(private marker|[0-9]).*"));
            decoder.run();
            check(codec.released == 1);
        }
    }

    private static void playback(boolean lastPacket) {
        Session s = new Session();
        s.bind();
        s.codec.index = INFO_OUTPUT_FORMAT_CHANGED;
        s.worker.step();
        s.codec.index = INFO_TRY_AGAIN_LATER;
        s.worker.step();
        s.codec.index = 0;
        s.codec.flags = BUFFER_FLAG_CODEC_CONFIG;
        s.worker.step();
        check(s.device.calls.isEmpty() && s.codec.returned == 1);
        s.codec.packet(0, 640, lastPacket ? BUFFER_FLAG_END_OF_STREAM : 0);
        s.codec.format.setInteger(KEY_PCM_ENCODING, 2);
        s.device.accepted = 0;
        s.worker.step();
        check(s.codec.held && s.device.cursor == 0);
        s.device.accepted = 80;
        s.worker.step();
        check(s.codec.held && s.device.cursor == 80);
        s.device.accepted = 640;
        s.worker.step();
        check(s.codec.held && s.device.cursor == 400);
        s.worker.step();
        check(s.device.cursor == 640 && s.codec.returned == 2 && s.codec.polls == 4);
        if (!lastPacket) {
            s.codec.packet(640, 0, BUFFER_FLAG_END_OF_STREAM);
            s.worker.step();
            check(s.codec.returned == 3);
        }
        s.device.head = 319;
        s.worker.step();
        check(s.outcome == null && s.codec.released == 0);
        s.device.head = 320;
        s.worker.step();
        s.ended(ENDED);
        check(s.device.calls.equals(List.of("minimum", "open", "write", "write", "play",
                "write", "write", "head", "head", "head", "pause", "flush", "release")));
    }

    private static void stereo() {
        Session s = new Session();
        s.codec.format.setInteger(KEY_SAMPLE_RATE, 48000);
        s.codec.format.setInteger(KEY_CHANNEL_COUNT, 2);
        s.codec.packet(0, 160, 0);
        s.bind();
        s.worker.step();
        check(s.device.capacity == 19200 && s.codec.returned == 1);
        s.codec.packet(160, 80, BUFFER_FLAG_END_OF_STREAM);
        s.device.head = 60;
        s.worker.step();
        s.ended(ENDED);
        check(s.device.cursor == 240 && s.codec.returned == 2);
    }

    private static void malformed() {
        for (int size : List.of(-1, 8)) {
            Session s = new Session();
            s.codec.size = size;
            s.bind();
            s.worker.step();
            s.ended(FAILED);
            check(s.outcome.decoder.equals(EnumSet.of(AUDIO_SIZE)));
            check(s.device.calls.isEmpty() && s.codec.returned == 1);
        }
        Session heap = new Session();
        heap.codec.data = ByteBuffer.allocate(4);
        heap.bind();
        heap.worker.step();
        heap.ended(FAILED);
        check(heap.outcome.decoder.equals(EnumSet.of(AUDIO_BUFFER)));
        check(heap.device.calls.isEmpty() && heap.codec.returned == 1);
    }

    private static void cancellation() {
        for (int stage = 0; stage <= 5; stage++) {
            Session s = new Session();
            s.bind();
            if (stage == 0) s.focus.detach();
            if (stage == 1) s.codec.onPoll = s.platform.loss;
            if (stage == 2) s.device.duringOpen = s.platform.loss;
            if (stage == 3) {
                s.codec.packet(0, 640, BUFFER_FLAG_END_OF_STREAM);
                s.worker.step();
                check(s.codec.held && s.device.cursor == 160);
                s.focus.setForeground(false);
                check(s.device.calls.contains("release"));
            }
            if (stage == 4) {
                s.worker.step();
                check(s.device.calls.contains("head"));
                s.focus.abandon(1);
            }
            if (stage == 5) Thread.currentThread().interrupt();
            s.worker.step();
            check(Thread.interrupted() == (stage == 5));
            s.ended(CANCELLED);
            if (stage < 3 || stage == 5) check(!s.device.calls.contains("play"));
            if (stage == 3) check(s.device.cursor == 160);
            check(s.codec.returned == s.codec.polls);
        }
    }

    private static void concurrentLoss() throws InterruptedException {
        Session s = new Session();
        CountDownLatch polling = new CountDownLatch(1), resume = new CountDownLatch(1);
        s.codec.onPoll = () -> {
            polling.countDown();
            try { resume.await(); }
            catch (InterruptedException interrupted) { throw new AssertionError(); }
        };
        s.bind();
        Thread decoder = new Thread(s.worker::step);
        decoder.start();
        polling.await();
        check(s.codec.held);
        s.platform.loss.run();
        check(s.focus.acquire(2) == MediaFocus.Result.CLEANUP_PENDING);
        check(s.device.calls.isEmpty() && s.codec.released == 0);
        resume.countDown();
        decoder.join();
        s.ended(CANCELLED);
        check(s.codec.returned == 1 && s.device.calls.isEmpty());
        check(s.focus.acquire(3) == MediaFocus.Result.GRANTED);
    }

    private static void stalls() {
        for (var stage : List.of(PCM_WRITE_TIMEOUT, PCM_DRAIN_TIMEOUT)) {
            Session s = new Session();
            if (stage == PCM_WRITE_TIMEOUT) s.device.accepted = 0;
            // The fixture's standalone grant has a deterministic device clock.
            check(s.decoder.start(s.device.output) == STARTED);
            s.worker.step();
            check(s.codec.held == (stage == PCM_WRITE_TIMEOUT));
            s.device.now = PcmOutput.LIMIT_NS;
            s.worker.step();
            s.ended(FAILED);
            check(s.outcome.device.equals(EnumSet.of(stage)) && s.codec.returned == 1);
        }
    }

    private static void replacement() {
        Session s = new Session();
        PcmOutput previous = s.focus.output(1);
        check(s.focus.acquire(1) == MediaFocus.Result.GRANTED);
        check(s.focus.bind(previous, s.decoder) == STALE_GRANT);
        s.bind();
        check(s.focus.bind(s.focus.output(1), s.decoder) == ALREADY_BOUND);
        check(s.focus.acquire(2) == MediaFocus.Result.CLEANUP_PENDING);
        check(s.platform.requests == 2);
        s.codec.onRelease = () -> check(s.focus.acquire(3) == MediaFocus.Result.CLEANUP_PENDING);
        s.worker.step();
        s.ended(CANCELLED);
        check(s.focus.acquire(4) == MediaFocus.Result.GRANTED && s.platform.requests == 3);
        check(s.focus.bind(s.focus.output(4), s.decoder) == ALREADY_BOUND);
        s.focus.abandon(4);
        s.focus.detach();

        Session rejected = new Session();
        rejected.worker.refused = true;
        check(rejected.focus.bind(rejected.focus.output(1), rejected.decoder) == WORKER_UNAVAILABLE);
        check(rejected.codec.released == 0 && rejected.worker.next == null);
        rejected.codec.release();
        check(rejected.focus.acquire(2) == MediaFocus.Result.GRANTED);
    }

    private static void codecErrors() {
        for (var stage : List.of(AUDIO_DEQUEUE, AUDIO_FORMAT, AUDIO_BUFFER,
                AUDIO_BUFFER_RELEASE, AUDIO_CODEC_RELEASE)) {
            for (int code : List.of(CodecException.ERROR_RECLAIMED,
                    CodecException.ERROR_INSUFFICIENT_RESOURCE, 876543)) {
                Session s = new Session();
                s.device.head = 2;
                s.codec.errors.put(stage, new CodecException(code, true, false));
                s.bind();
                s.worker.step();
                s.ended(FAILED);
                var cause = switch (code) {
                    case CodecException.ERROR_RECLAIMED -> RECLAIMED;
                    case CodecException.ERROR_INSUFFICIENT_RESOURCE -> INSUFFICIENT_RESOURCE;
                    default -> UNKNOWN;
                };
                check(s.outcome.decoder.equals(EnumSet.of(stage)));
                check(s.outcome.causes.get(stage).equals(EnumSet.of(cause, TRANSIENT)));
                check(s.codec.polls == 1 && s.codec.returned == (stage == AUDIO_DEQUEUE ? 0 : 1));
            }
        }
        Session s = new Session();
        s.codec.errors.put(AUDIO_FORMAT, new CodecException(
                CodecException.ERROR_INSUFFICIENT_RESOURCE, false, true));
        s.codec.errors.put(AUDIO_BUFFER_RELEASE, new CodecException(876543, false, false));
        s.codec.errors.put(AUDIO_CODEC_RELEASE, new CodecException(
                CodecException.ERROR_RECLAIMED, false, false));
        s.bind();
        s.worker.step();
        s.ended(FAILED);
        check(s.outcome.causes.get(AUDIO_FORMAT).equals(EnumSet.of(INSUFFICIENT_RESOURCE, RECOVERABLE)));
        check(s.outcome.causes.get(AUDIO_BUFFER_RELEASE).equals(EnumSet.of(UNKNOWN)));
        check(s.outcome.causes.get(AUDIO_CODEC_RELEASE).equals(EnumSet.of(RECLAIMED)));
        check(s.focus.acquire(2) == MediaFocus.Result.CLEANUP_FAILED);
    }

    private static void failures() {
        for (var code : AndroidAudioDecode.Failure.values()) {
            Session s = new Session();
            s.bind();
            s.device.head = 2;
            switch (code) {
                case AUDIO_MIME -> s.codec.format.setString(KEY_MIME, "private marker");
                case AUDIO_ENCODING -> s.codec.format.setInteger(KEY_PCM_ENCODING, 4);
                case AUDIO_RATE_CHANGE, AUDIO_CHANNEL_CHANGE -> {
                    s.codec.flags = 0;
                    s.worker.step();
                    s.codec.format.setInteger(code == AUDIO_RATE_CHANGE
                            ? KEY_SAMPLE_RATE : KEY_CHANNEL_COUNT, 2);
                }
                case AUDIO_SIZE -> s.codec.packet(0, 48004, 0);
                case AUDIO_WORKER -> {
                    s.worker.refused = true;
                    s.codec.index = INFO_TRY_AGAIN_LATER;
                }
                case AUDIO_OUTPUT_TIMEOUT -> {
                    s.codec.index = INFO_TRY_AGAIN_LATER;
                    s.worker.step();
                    s.worker.time = PcmOutput.LIMIT_NS;
                }
                default -> s.codec.faults.add(code);
            }
            s.worker.step();
            s.ended(FAILED);
            check(s.outcome.decoder.equals(EnumSet.of(code)) && s.outcome.device.isEmpty());
            if (s.codec.faults.contains(code)) {
                check(s.outcome.causes.get(code).equals(EnumSet.of(UNKNOWN)));
            }
            if (code == AUDIO_CODEC_RELEASE) {
                check(s.focus.acquire(2) == MediaFocus.Result.CLEANUP_FAILED);
                check(s.platform.requests == 1);
            }
        }
        Session errors = new Session();
        errors.device.faults.addAll(EnumSet.of(PCM_DEVICE_LOST, PCM_RELEASE));
        errors.codec.faults.addAll(EnumSet.of(AUDIO_BUFFER_RELEASE, AUDIO_CODEC_RELEASE));
        errors.bind();
        errors.worker.step();
        errors.ended(FAILED);
        check(errors.outcome.decoder.equals(errors.codec.faults));
        check(errors.outcome.device.equals(errors.device.faults));

        for (int bytes : List.of(0, 3)) {
            Session s = new Session();
            s.codec.packet(0, bytes, BUFFER_FLAG_END_OF_STREAM);
            s.bind();
            s.worker.step();
            s.ended(FAILED);
            check(s.outcome.device.equals(EnumSet.of(bytes == 0 ? PCM_END : PCM_ALIGNMENT)));
        }
    }

    public static void main(String[] args) throws InterruptedException {
        playback(true);
        playback(false);
        stereo();
        malformed();
        cancellation();
        concurrentLoss();
        stalls();
        replacement();
        failures();
        codecErrors();
        System.out.println("Android decoder buffer, focus, PCM drain and release checks passed.");
    }
}
