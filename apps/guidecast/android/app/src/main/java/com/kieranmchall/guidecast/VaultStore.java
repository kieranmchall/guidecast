package com.kieranmchall.guidecast;

import java.io.FileOutputStream;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.channels.FileChannel;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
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

    private final Path root;
    private final Keys keys;

    VaultStore(Path root, Keys keys) {
        this.root = root;
        this.keys = keys;
    }

    // The background platform queue is serial per engine. Also serialize the
    // handover between a destroyed activity and the next engine in this process.
    byte[] perform(String action, String id, String slot, byte[] value) throws Failure {
        synchronized (VaultStore.class) {
            try {
                if (id == null || !id.matches("[0-9a-f]{32}")) throw new Failure("invalid");
                Path directory = Files.createDirectories(root.resolve(id));
                String alias = "guidecast.v1." + id;
                Path pending = directory.resolve("pending");
                if ("clear".equals(action)) {
                    clear(directory, pending, alias);
                    return new byte[0];
                }
                // Only a confirmed marker authorizes automatic cleanup. An
                // indeterminate stat must not turn a denial into a reset.
                if (Files.exists(pending, LinkOption.NOFOLLOW_LINKS)) {
                    throw new Failure("cleanupRequired");
                }
                if (!Files.notExists(pending, LinkOption.NOFOLLOW_LINKS)) {
                    throw new Failure("inaccessible");
                }
                if (!Arrays.asList(SLOTS).contains(slot)) throw new Failure("invalid");
                Path file = directory.resolve(slot);
                if ("read".equals(action)) return read(file, alias, slot);
                if ("replace".equals(action)) {
                    replace(file, alias, slot, value);
                } else if ("delete".equals(action)) {
                    Files.deleteIfExists(directory.resolve(slot + ".stage"));
                    Files.deleteIfExists(file);
                } else {
                    throw new Failure("invalid");
                }
                return new byte[0];
            } catch (SecurityException denied) {
                throw new Failure("denied");
            } catch (AEADBadTagException corrupt) {
                throw new Failure("invalid");
            } catch (GeneralSecurityException unavailable) {
                throw new Failure("inaccessible");
            } catch (IOException | RuntimeException error) {
                throw new Failure("failed");
            } finally {
                if (value != null) Arrays.fill(value, (byte) 0);
            }
        }
    }

    private static byte[] context(String alias, String slot) {
        return (alias + "/" + slot).getBytes(StandardCharsets.US_ASCII);
    }

    private byte[] read(Path file, String alias, String slot)
            throws Failure, GeneralSecurityException, IOException {
        if (Files.notExists(file, LinkOption.NOFOLLOW_LINKS)) throw new Failure("missing");
        long length = Files.size(file);
        if (length <= OVERHEAD || length > OVERHEAD + LIMIT) throw new Failure("invalid");
        byte[] record = Files.readAllBytes(file);
        if (record.length != length || record[0] != VERSION) throw new Failure("invalid");
        SecretKey key = keys.find(alias);
        if (key == null) throw new Failure("invalid");
        Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(Cipher.DECRYPT_MODE, key,
                new GCMParameterSpec(TAG_BYTES * 8, record, 1, IV_BYTES));
        cipher.updateAAD(context(alias, slot));
        return cipher.doFinal(record, 1 + IV_BYTES, record.length - 1 - IV_BYTES);
    }

    private void replace(Path file, String alias, String slot, byte[] value)
            throws Failure, GeneralSecurityException, IOException {
        if (value == null || value.length == 0 || value.length > LIMIT) throw new Failure("invalid");
        SecretKey key = keys.find(alias);
        if (key == null) {
            // A lost or inaccessible key must never orphan the other slots.
            for (String name : SLOTS) {
                Path existing = file.resolveSibling(name);
                if (Files.exists(existing, LinkOption.NOFOLLOW_LINKS)) throw new Failure("invalid");
                if (!Files.notExists(existing, LinkOption.NOFOLLOW_LINKS)) {
                    throw new Failure("inaccessible");
                }
            }
            key = keys.generate(alias);
        }
        Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(Cipher.ENCRYPT_MODE, key);
        byte[] iv = cipher.getIV();
        if (iv.length != IV_BYTES) throw new GeneralSecurityException();
        cipher.updateAAD(context(alias, slot));
        byte[] ciphertext = cipher.doFinal(value);
        if (ciphertext.length != value.length + TAG_BYTES) throw new GeneralSecurityException();
        byte[] record = ByteBuffer.allocate(value.length + OVERHEAD)
                .put(VERSION).put(iv).put(ciphertext).array();
        Path stage = file.resolveSibling(slot + ".stage");
        try {
            try (FileOutputStream output = new FileOutputStream(stage.toFile())) {
                output.write(record);
                output.getFD().sync();
            }
            Files.move(stage, file, StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING);
        } finally {
            Files.deleteIfExists(stage);
        }
    }

    private static void sync(Path directory) throws IOException {
        try (FileChannel channel = FileChannel.open(directory)) {
            channel.force(true);
        }
    }

    private void clear(Path directory, Path pending, String alias) throws Failure {
        try {
            if (Files.notExists(pending)) Files.createFile(pending);
            sync(directory);
            keys.remove(alias);
            for (String slot : SLOTS) {
                Files.deleteIfExists(directory.resolve(slot));
                Files.deleteIfExists(directory.resolve(slot + ".stage"));
            }
            sync(directory);
            Files.deleteIfExists(pending);
        } catch (GeneralSecurityException | IOException | RuntimeException failed) {
            throw new Failure("cleanupRequired");
        }
    }
}
