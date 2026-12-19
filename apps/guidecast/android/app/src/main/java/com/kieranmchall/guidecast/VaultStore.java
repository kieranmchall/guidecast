package com.kieranmchall.guidecast;

import java.io.DataInputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.util.Arrays;
import javax.crypto.AEADBadTagException;
import javax.crypto.Cipher;
import javax.crypto.SecretKey;
import javax.crypto.spec.GCMParameterSpec;

/** One private directory and a non-exportable key per random installation ID. */
final class VaultStore {
    interface Keys {
        SecretKey find(String alias) throws GeneralSecurityException, IOException;
        SecretKey generate(String alias) throws GeneralSecurityException, IOException;
        void remove(String alias) throws GeneralSecurityException, IOException;
    }

    interface FileOps {
        // False means confirmed absence only. Refuse links, wrong types and indeterminate access.
        boolean exists(File file, boolean directory) throws IOException;
        void rename(File stage, File file) throws IOException;
        void sync(File directory) throws IOException;
    }

    static final class Failure extends Exception {
        final String code;

        Failure(String code) {
            this.code = code;
        }
    }

    private static final int LIMIT = 64 * 1024;
    private static final byte VERSION = 1;
    private static final int IV_BYTES = 12;
    private static final int TAG_BYTES = 16;
    private static final int OVERHEAD = 1 + IV_BYTES + TAG_BYTES;
    private static final String[] SLOTS = {"login", "guide", "verifier", "subtitles"};

    private final File root;
    private final Keys keys;
    private final FileOps files;

    VaultStore(File root, Keys keys, FileOps files) {
        this.root = root;
        this.keys = keys;
        this.files = files;
    }

    static File directory(FileOps files, File parent, String name) throws IOException {
        File child = new File(parent, name);
        if (!files.exists(child, true)) {
            child.mkdir();
            if (!files.exists(child, true)) throw new IOException();
        }
        return child;
    }

    // The background platform queue is serial per engine. Also serialize the
    // handover between a destroyed activity and the next engine in this process.
    byte[] perform(String action, String id, String slot, byte[] value) throws Failure {
        synchronized (VaultStore.class) {
            try {
                if (id == null || !id.matches("[0-9a-f]{32}")) throw new Failure("invalid");
                File directory = directory(files, root, id);
                String alias = "guidecast.v1." + id;
                File pending = new File(directory, "pending");
                if ("clear".equals(action)) {
                    clear(directory, pending, alias);
                    return new byte[0];
                }
                if (files.exists(pending, false)) throw new Failure("cleanupRequired");
                if (!Arrays.asList(SLOTS).contains(slot)) throw new Failure("invalid");
                File file = new File(directory, slot);
                if ("read".equals(action)) return read(file, alias, slot);
                if ("replace".equals(action)) {
                    replace(file, alias, slot, value);
                } else if ("delete".equals(action)) {
                    remove(new File(directory, slot + ".stage"));
                    remove(file);
                } else {
                    throw new Failure("invalid");
                }
                return new byte[0];
            } catch (SecurityException denied) {
                throw new Failure("fileDenied");
            } catch (IOException error) {
                throw new Failure("fileAccess");
            } catch (RuntimeException error) {
                throw new Failure("failed");
            } finally {
                if (value != null) Arrays.fill(value, (byte) 0);
            }
        }
    }

    private void remove(File file) throws IOException {
        if (files.exists(file, false) && !file.delete()) throw new IOException();
    }

    private static byte[] context(String alias, String slot) {
        return (alias + "/" + slot).getBytes(StandardCharsets.US_ASCII);
    }

    private SecretKey find(String alias) throws Failure {
        try {
            return keys.find(alias);
        } catch (SecurityException denied) {
            throw new Failure("keyDenied");
        } catch (GeneralSecurityException | IOException | RuntimeException error) {
            throw new Failure("keyAccess");
        }
    }

    private byte[] read(File file, String alias, String slot) throws Failure, IOException {
        if (!files.exists(file, false)) throw new Failure("missing");
        byte[] record;
        try (FileInputStream input = new FileInputStream(file)) {
            long length = input.getChannel().size();
            if (length <= OVERHEAD || length > OVERHEAD + LIMIT) throw new Failure("envelope");
            record = new byte[(int) length];
            new DataInputStream(input).readFully(record);
            if (input.read() != -1 || record[0] != VERSION) throw new Failure("envelope");
        } catch (IOException error) {
            throw new Failure("fileRead");
        }
        SecretKey key = find(alias);
        if (key == null) throw new Failure("keyMissing");
        try {
            Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
            cipher.init(Cipher.DECRYPT_MODE, key,
                    new GCMParameterSpec(TAG_BYTES * 8, record, 1, IV_BYTES));
            cipher.updateAAD(context(alias, slot));
            return cipher.doFinal(record, 1 + IV_BYTES, record.length - 1 - IV_BYTES);
        } catch (AEADBadTagException corrupt) {
            throw new Failure("authentication");
        } catch (GeneralSecurityException | RuntimeException unavailable) {
            throw new Failure("decrypt");
        }
    }

    private void replace(File file, String alias, String slot, byte[] value)
            throws Failure, IOException {
        if (value == null || value.length == 0 || value.length > LIMIT) throw new Failure("invalid");
        SecretKey key = find(alias);
        File directory = file.getParentFile();
        if (key == null) {
            // A lost or inaccessible key must never orphan the other slots.
            for (String name : SLOTS) {
                if (files.exists(new File(directory, name), false)) throw new Failure("keyMissing");
            }
            try {
                key = keys.generate(alias);
            } catch (GeneralSecurityException | IOException | RuntimeException error) {
                throw new Failure("keyCreate");
            }
        }
        byte[] record;
        try {
            Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
            cipher.init(Cipher.ENCRYPT_MODE, key);
            byte[] iv = cipher.getIV();
            if (iv.length != IV_BYTES) throw new GeneralSecurityException();
            cipher.updateAAD(context(alias, slot));
            byte[] ciphertext = cipher.doFinal(value);
            if (ciphertext.length != value.length + TAG_BYTES) throw new GeneralSecurityException();
            record = ByteBuffer.allocate(value.length + OVERHEAD)
                    .put(VERSION).put(iv).put(ciphertext).array();
        } catch (GeneralSecurityException | RuntimeException error) {
            throw new Failure("encrypt");
        }
        File stage = new File(directory, slot + ".stage");
        try {
            remove(stage);
            if (!stage.createNewFile()) throw new IOException();
            try (FileOutputStream output = new FileOutputStream(stage)) {
                output.write(record);
                output.getFD().sync();
            }
            files.exists(file, false);
            files.rename(stage, file);
        } catch (IOException error) {
            try { remove(stage); } catch (IOException ignored) {}
            throw new Failure("fileWrite");
        }
    }

    private void clear(File directory, File pending, String alias) throws Failure {
        try {
            if (!files.exists(pending, false) && !pending.createNewFile()) throw new IOException();
            files.sync(directory);
            keys.remove(alias);
            for (String slot : SLOTS) {
                remove(new File(directory, slot));
                remove(new File(directory, slot + ".stage"));
            }
            files.sync(directory);
            remove(pending);
        } catch (GeneralSecurityException | IOException | RuntimeException failed) {
            throw new Failure("cleanupRequired");
        }
    }
}
