package com.kieranmchall.guidecast;

import android.system.ErrnoException;
import android.system.Os;
import android.system.OsConstants;
import java.io.File;
import java.io.FileDescriptor;
import java.io.IOException;

/** File operations available since API 21. No desugared java.nio.file provider. */
final class AndroidVaultFiles implements VaultStore.FileOps {
    public boolean exists(File file, boolean directory) throws IOException {
        try {
            int mode = Os.lstat(file.getPath()).st_mode;
            if (!(directory ? OsConstants.S_ISDIR(mode) : OsConstants.S_ISREG(mode))) {
                throw new IOException();
            }
            return true;
        } catch (ErrnoException failure) {
            if (failure.errno == OsConstants.ENOENT) return false;
            if (failure.errno == OsConstants.EACCES || failure.errno == OsConstants.EPERM) {
                throw new SecurityException();
            }
            throw new IOException();
        }
    }

    public void rename(File stage, File file) throws IOException {
        try {
            Os.rename(stage.getPath(), file.getPath());
        } catch (ErrnoException failure) {
            throw new IOException();
        }
    }

    public void sync(File directory) throws IOException {
        try {
            FileDescriptor stream = Os.open(directory.getPath(),
                    OsConstants.O_RDONLY | OsConstants.O_NOFOLLOW | OsConstants.O_NONBLOCK, 0);
            try {
                // Check the opened object before syncing it. A path check alone
                // cannot detect replacement between lookup and open.
                if (!OsConstants.S_ISDIR(Os.fstat(stream).st_mode)) throw new IOException();
                Os.fsync(stream);
            } finally {
                Os.close(stream);
            }
        } catch (ErrnoException failure) {
            throw new IOException();
        }
    }
}
