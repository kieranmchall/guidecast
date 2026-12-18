package com.kieranmchall.guidecast;

import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;
import java.io.IOException;
import java.security.GeneralSecurityException;
import java.security.InvalidKeyException;
import java.security.Key;
import java.security.KeyStore;
import javax.crypto.KeyGenerator;
import javax.crypto.SecretKey;

final class AndroidKeys implements VaultStore.Keys {
    private static final String PROVIDER = "AndroidKeyStore";

    private KeyStore open() throws GeneralSecurityException, IOException {
        KeyStore store = KeyStore.getInstance(PROVIDER);
        store.load(null);
        return store;
    }

    @Override
    public SecretKey find(String alias) throws GeneralSecurityException, IOException {
        KeyStore store = open();
        if (!store.containsAlias(alias)) return null;
        Key key = store.getKey(alias, null);
        if (!(key instanceof SecretKey)) throw new InvalidKeyException();
        return (SecretKey) key;
    }

    @Override
    public SecretKey generate(String alias) throws GeneralSecurityException {
        KeyGenerator generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, PROVIDER);
        generator.init(new KeyGenParameterSpec.Builder(alias,
                KeyProperties.PURPOSE_ENCRYPT | KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .setRandomizedEncryptionRequired(true)
                .build());
        return generator.generateKey();
    }

    @Override
    public void remove(String alias) throws GeneralSecurityException, IOException {
        KeyStore store = open();
        if (store.containsAlias(alias)) store.deleteEntry(alias);
        if (store.containsAlias(alias)) throw new InvalidKeyException();
    }
}
