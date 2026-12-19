package com.kieranmchall.guidecast;

import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.GeneralSecurityException;
import java.util.Arrays;
import java.util.HashMap;
import java.util.Map;
import javax.crypto.KeyGenerator;
import javax.crypto.SecretKey;

/** Runs the exact file/crypto implementation on the host with disposable JVM keys. */
public final class VaultStoreTest {
    private static final String FIRST = "0123456789abcdef0123456789abcdef";
    private static final String OTHER = "11111111111111111111111111111111";
    private static final String MARKER = "synthetic-record-to-keep-private";

    private static final class TestKeys implements VaultStore.Keys {
        final Map<String, SecretKey> aliases = new HashMap<>();
        boolean denied;
        boolean unavailable;

        private void check() {
            if (denied) throw new SecurityException(MARKER);
        }

        public SecretKey find(String name) throws GeneralSecurityException {
            check();
            if (unavailable) throw new GeneralSecurityException(MARKER);
            return aliases.get(name);
        }

        public SecretKey generate(String name) throws GeneralSecurityException {
            check();
            SecretKey key = KeyGenerator.getInstance("AES").generateKey();
            aliases.put(name, key);
            return key;
        }

        public void remove(String name) {
            check();
            aliases.remove(name);
        }
    }

    private interface Operation {
        void run() throws VaultStore.Failure;
    }

    private static void require(boolean success) {
        if (!success) throw new AssertionError();
    }

    private static void fails(String code, Operation operation) {
        try {
            operation.run();
            throw new AssertionError("Expected " + code);
        } catch (VaultStore.Failure error) {
            require(error.code.equals(code));
            require(error.getMessage() == null && error.getCause() == null);
        }
    }

    private static byte[] record() {
        return MARKER.getBytes(StandardCharsets.UTF_8);
    }

    public static void main(String[] args) throws Exception {
        Path root = Path.of(args[0]);
        Path login = root.resolve(FIRST).resolve("login");
        Path guide = login.resolveSibling("guide");
        Path subtitles = login.resolveSibling("subtitles");
        Path staged = login.resolveSibling("subtitles.stage");
        TestKeys keys = new TestKeys();
        VaultStore store = new VaultStore(root, keys);
        fails("invalid", () -> store.perform("read", "../", "login", null));
        fails("invalid", () -> store.perform("read", FIRST, "../outside", null));
        fails("invalid", () -> store.perform("replace", FIRST, "unknown", record()));
        fails("invalid", () -> store.perform("read", FIRST, "subtitles.stage", null));
        fails("missing", () -> store.perform("read", FIRST, "login", null));

        // A subtitle session alone must also prevent replacing a lost key.
        store.perform("replace", FIRST, "subtitles", record());
        TestKeys absent = new TestKeys();
        VaultStore orphan = new VaultStore(root, absent);
        fails("invalid", () -> orphan.perform("replace", FIRST, "login", record()));
        require(absent.aliases.isEmpty());
        byte[] input = record();
        store.perform("replace", FIRST, "login", input);
        require(Arrays.equals(input, new byte[input.length]));
        byte[] original = Files.readAllBytes(login);
        require(!new String(original, StandardCharsets.ISO_8859_1).contains(MARKER));
        store.perform("replace", FIRST, "login", record());
        byte[] next = Files.readAllBytes(login);
        require(!Arrays.equals(original, next));
        store.perform("replace", FIRST, "guide", record());
        store.perform("replace", OTHER, "guide", record());
        require(keys.aliases.size() == 2);
        VaultStore reopened = new VaultStore(root, keys);
        require(Arrays.equals(record(), reopened.perform("read", FIRST, "login", null)));
        // Authenticate the slot separately. Disconnecting this session must
        // leave the login and other account usable, even after reopening.
        require(Arrays.equals(record(), reopened.perform("read", FIRST, "subtitles", null)));
        require(!new String(Files.readAllBytes(subtitles), StandardCharsets.ISO_8859_1).contains(MARKER));
        store.perform("replace", OTHER, "subtitles", record());
        Files.write(subtitles, next);
        fails("invalid", () -> reopened.perform("read", FIRST, "subtitles", null));
        Files.copy(subtitles, staged);
        reopened.perform("delete", FIRST, "subtitles", null);
        require(!Files.exists(subtitles) && !Files.exists(staged));
        fails("missing", () -> store.perform("read", FIRST, "subtitles", null));
        require(Arrays.equals(record(), store.perform("read", FIRST, "login", null)));
        require(Arrays.equals(record(), store.perform("read", OTHER, "subtitles", null)));
        store.perform("replace", FIRST, "subtitles", record());
        Files.copy(subtitles, staged);

        fails("invalid", () -> store.perform("replace", FIRST, "login", new byte[65537]));
        Files.createDirectory(login.resolveSibling("login.stage"));
        fails("failed", () -> store.perform("replace", FIRST, "login", new byte[1]));
        require(Arrays.equals(next, Files.readAllBytes(login)));
        // Corrupt lengths, envelope version, slot identity and tag are all
        // invalid records, never missing logins or transient access errors.
        byte[] wrongVersion = Files.readAllBytes(guide);
        wrongVersion[0]++;
        byte[] wrongTag = Files.readAllBytes(guide);
        wrongTag[wrongTag.length - 1] ^= 1;
        for (byte[] damaged : new byte[][]{new byte[0], new byte[29], new byte[65566],
                                           wrongVersion, next, wrongTag}) {
            Files.write(guide, damaged);
            fails("invalid", () -> reopened.perform("read", FIRST, "guide", null));
            require(Arrays.equals(damaged, Files.readAllBytes(guide)));
        }
        store.perform("delete", FIRST, "guide", null);
        store.perform("delete", FIRST, "guide", null);
        fails("missing", () -> reopened.perform("read", FIRST, "guide", null));
        // Do not generate another key over a library whose key cannot be found.
        TestKeys missing = new TestKeys();
        VaultStore lost = new VaultStore(root, missing);
        fails("invalid", () -> lost.perform("read", FIRST, "login", null));
        fails("invalid", () -> lost.perform("replace", FIRST, "guide", record()));
        fails("invalid", () -> lost.perform("replace", FIRST, "login", record()));
        require(missing.aliases.isEmpty());
        keys.unavailable = true;
        fails("inaccessible", () -> store.perform("read", FIRST, "login", null));
        fails("inaccessible", () -> store.perform("replace", FIRST, "login", record()));
        keys.unavailable = false;
        require(Arrays.equals(record(), store.perform("read", FIRST, "login", null)));
        keys.denied = true;
        fails("denied", () -> store.perform("read", FIRST, "login", null));
        fails("denied", () -> store.perform("replace", FIRST, "login", new byte[1]));
        require(Arrays.equals(next, Files.readAllBytes(login)));
        fails("cleanupRequired", () -> store.perform("clear", FIRST, "", null));
        keys.denied = false;
        VaultStore afterInterruption = new VaultStore(root, keys);
        fails("cleanupRequired", () -> afterInterruption.perform("read", FIRST, "login", null));
        fails("cleanupRequired", () -> afterInterruption.perform("read", FIRST, "subtitles", null));
        fails("cleanupRequired", () -> afterInterruption.perform("replace", FIRST, "guide", record()));
        afterInterruption.perform("clear", FIRST, "", null);
        afterInterruption.perform("clear", FIRST, "", null);
        require(keys.aliases.size() == 1);
        require(!Files.exists(login));
        require(!Files.exists(subtitles) && !Files.exists(staged));
        require(Arrays.equals(record(), reopened.perform("read", OTHER, "subtitles", null)));
        fails("missing", () -> afterInterruption.perform("read", FIRST, "login", null));
        require(Arrays.equals(record(), reopened.perform("read", OTHER, "guide", null)));
        System.out.println("Encrypted store and recovery checks passed with disposable JVM keys.");
    }
}
