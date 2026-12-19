package com.kieranmchall.guidecast;

import android.content.Context;
import android.os.Build;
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
import java.util.Arrays;

public final class MainActivity extends FlutterActivity {
    private MethodChannel storage;

    @Override
    protected void onCreate(Bundle state) {
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
        super.onCreate(state);
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            getWindow().getDecorView().setImportantForAutofill(
                    View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS);
        }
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
        storage = new MethodChannel(messenger, "guidecast.android/storage",
                StandardMethodCodec.INSTANCE, messenger.makeBackgroundTaskQueue());
        storage.setMethodCallHandler((call, result) -> {
            byte[] output = null;
            try {
                File root = app.getNoBackupFilesDir();
                if (root == null) throw new IOException();
                AndroidVaultFiles files = new AndroidVaultFiles();
                File home = VaultStore.directory(files, root, "guidecast");
                if ("directory".equals(call.method)) {
                    result.success(home.toString());
                    return;
                }
                File vaultRoot = VaultStore.directory(files, home, "vault");
                VaultStore vault = new VaultStore(vaultRoot, new AndroidKeys(), files);
                output = vault.perform(call.method, call.argument("account"),
                        call.argument("slot"), call.argument("record"));
                result.success(output);
            } catch (VaultStore.Failure failure) {
                result.error(failure.code, null, null);
            } catch (SecurityException denied) {
                result.error("denied", null, null);
            } catch (IOException | RuntimeException failure) {
                result.error("fileAccess", null, null);
            } finally {
                if (output != null) Arrays.fill(output, (byte) 0);
            }
        });
    }

    @Override
    public void cleanUpFlutterEngine(FlutterEngine engine) {
        if (storage != null) storage.setMethodCallHandler(null);
        super.cleanUpFlutterEngine(engine);
    }
}
