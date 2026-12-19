package com.kieranmchall.guidecast;

import android.content.Context;
import android.content.pm.ApplicationInfo;
import android.media.AudioAttributes;
import android.media.AudioFocusRequest;
import android.media.AudioManager;
import android.os.Bundle;
import android.view.View;
import android.view.WindowManager;
import io.flutter.embedding.android.FlutterActivity;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodChannel;
import io.flutter.plugin.common.StandardMethodCodec;
import java.io.File;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Arrays;

public final class MainActivity extends FlutterActivity {
    private MethodChannel storage;
    private MethodChannel audio;
    private MediaFocus focus;
    private VideoProbe probe;

    private static final class AudioService implements MediaFocus.Platform {
        private final Context app;
        private AudioManager manager;
        private AudioFocusRequest request;

        AudioService(Context app) {
            this.app = app;
        }

        @Override
        public MediaFocus.Result acquire(Runnable lost) {
            manager = app.getSystemService(AudioManager.class);
            if (manager == null) return MediaFocus.Result.UNAVAILABLE;
            request = new AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
                    .setAudioAttributes(new AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_MEDIA)
                            .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE)
                            .build())
                    .setWillPauseWhenDucked(true)
                    .setOnAudioFocusChangeListener(change -> {
                        // Permanent, transient and duck requests all stop playback.
                        if (change < 0) lost.run();
                    })
                    .build();
            return manager.requestAudioFocus(request) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
                    ? MediaFocus.Result.GRANTED : MediaFocus.Result.DENIED;
        }

        @Override
        public void abandon() {
            AudioFocusRequest old = request;
            request = null;
            if (old != null) manager.abandonAudioFocusRequest(old);
        }
    }

    @Override
    protected void onCreate(Bundle state) {
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
        super.onCreate(state);
        getWindow().getDecorView().setImportantForAutofill(
                View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS);
    }

    @Override
    public boolean shouldRestoreAndSaveState() {
        return false;
    }

    @Override
    public void configureFlutterEngine(FlutterEngine engine) {
        super.configureFlutterEngine(engine);
        Context app = getApplicationContext();
        BinaryMessenger messenger = engine.getDartExecutor().getBinaryMessenger();
        if ((app.getApplicationInfo().flags & ApplicationInfo.FLAG_DEBUGGABLE) != 0) {
            probe = new VideoProbe(engine.getRenderer(), messenger);
        }
        audio = new MethodChannel(messenger, "guidecast.android/focus");
        focus = new MediaFocus(new AudioService(app), id -> audio.invokeMethod("lost", id),
                AndroidPcmTrack::new);
        audio.setMethodCallHandler((call, result) -> {
            if (!(call.arguments instanceof Number)) {
                result.notImplemented();
                return;
            }
            long id = ((Number) call.arguments).longValue();
            if ("acquire".equals(call.method)) {
                result.success(focus.acquire(id).name());
            } else if ("abandon".equals(call.method)) {
                focus.abandon(id);
                result.success(null);
            } else {
                result.notImplemented();
            }
        });
        storage = new MethodChannel(messenger, "guidecast.android/storage",
                StandardMethodCodec.INSTANCE, messenger.makeBackgroundTaskQueue());
        storage.setMethodCallHandler((call, result) -> {
            byte[] output = null;
            try {
                File root = app.getNoBackupFilesDir();
                if (root == null) throw new IOException();
                Path home = Files.createDirectories(root.toPath().resolve("guidecast"));
                if ("directory".equals(call.method)) {
                    result.success(home.toString());
                    return;
                }
                VaultStore vault = new VaultStore(home.resolve("vault"), new AndroidKeys());
                output = vault.perform(call.method, call.argument("account"),
                        call.argument("slot"), call.argument("record"));
                result.success(output);
            } catch (VaultStore.Failure failure) {
                result.error(failure.code, null, null);
            } catch (SecurityException denied) {
                result.error("denied", null, null);
            } catch (IOException | RuntimeException failure) {
                result.error("inaccessible", null, null);
            } finally {
                if (output != null) Arrays.fill(output, (byte) 0);
            }
        });
    }

    @Override
    protected void onStart() {
        super.onStart();
        if (focus != null) focus.setForeground(true);
    }

    @Override
    protected void onStop() {
        if (focus != null) focus.setForeground(false);
        if (probe != null) probe.close();
        super.onStop();
    }

    @Override
    public void cleanUpFlutterEngine(FlutterEngine engine) {
        if (probe != null) probe.detach();
        if (focus != null) focus.detach();
        if (audio != null) audio.setMethodCallHandler(null);
        if (storage != null) storage.setMethodCallHandler(null);
        super.cleanUpFlutterEngine(engine);
    }
}
