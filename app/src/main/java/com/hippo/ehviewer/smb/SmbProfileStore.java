package com.hippo.ehviewer.smb;

import android.content.Context;
import android.content.SharedPreferences;
import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;
import android.text.TextUtils;
import android.util.Base64;
import android.util.Log;

import androidx.annotation.NonNull;
import androidx.annotation.Nullable;

import java.nio.charset.StandardCharsets;
import java.security.KeyStore;
import java.util.UUID;

import javax.crypto.Cipher;
import javax.crypto.KeyGenerator;
import javax.crypto.SecretKey;
import javax.crypto.spec.GCMParameterSpec;

/** Stores SMB profiles while keeping passwords encrypted with an Android Keystore key. */
public final class SmbProfileStore {
    private static final String TAG = "SmbProfileStore";
    private static final String PREFS = "smb_profiles";
    private static final String KEY_ALIAS = "ehviewer_smb_credentials_v1";
    private static final String ANDROID_KEY_STORE = "AndroidKeyStore";
    private static final String TRANSFORMATION = "AES/GCM/NoPadding";

    private final SharedPreferences preferences;

    public SmbProfileStore(@NonNull Context context) {
        preferences = context.getApplicationContext()
                .getSharedPreferences(PREFS, Context.MODE_PRIVATE);
    }

    @NonNull
    public synchronized String save(@Nullable String requestedId,
                                    @NonNull String host, int port,
                                    @NonNull String share, @NonNull String basePath,
                                    @NonNull String username, @NonNull String domain,
                                    boolean encryptData, int timeoutSeconds,
                                    @NonNull char[] password) throws Exception {
        String id = TextUtils.isEmpty(requestedId) ? UUID.randomUUID().toString() : requestedId;
        String prefix = prefix(id);
        preferences.edit()
                .putString(prefix + "host", host.trim())
                .putInt(prefix + "port", port)
                .putString(prefix + "share", share.trim())
                .putString(prefix + "base_path", normalizeBasePath(basePath))
                .putString(prefix + "username", username)
                .putString(prefix + "domain", domain)
                .putBoolean(prefix + "encrypt", encryptData)
                .putInt(prefix + "timeout", timeoutSeconds)
                .putString(prefix + "password", encrypt(password))
                .apply();
        return id;
    }

    @Nullable
    public synchronized SmbProfile get(@Nullable String id) {
        if (TextUtils.isEmpty(id)) {
            return null;
        }
        String prefix = prefix(id);
        String host = preferences.getString(prefix + "host", null);
        String share = preferences.getString(prefix + "share", null);
        String encryptedPassword = preferences.getString(prefix + "password", null);
        if (TextUtils.isEmpty(host) || TextUtils.isEmpty(share) || encryptedPassword == null) {
            return null;
        }
        try {
            char[] password = decrypt(encryptedPassword);
            return new SmbProfile(
                    id,
                    host,
                    preferences.getInt(prefix + "port", 445),
                    share,
                    preferences.getString(prefix + "base_path", ""),
                    preferences.getString(prefix + "username", ""),
                    preferences.getString(prefix + "domain", ""),
                    preferences.getBoolean(prefix + "encrypt", false),
                    preferences.getInt(prefix + "timeout", 30),
                    password);
        } catch (Exception e) {
            Log.e(TAG, "Unable to decrypt SMB credentials for profile " + id, e);
            return null;
        }
    }

    public synchronized void remove(@NonNull String id) {
        String prefix = prefix(id);
        SharedPreferences.Editor editor = preferences.edit();
        for (String key : preferences.getAll().keySet()) {
            if (key.startsWith(prefix)) {
                editor.remove(key);
            }
        }
        editor.apply();
    }

    private static String prefix(String id) {
        return "profile." + id + ".";
    }

    private static String normalizeBasePath(String path) {
        String value = path.trim().replace('\\', '/');
        while (value.startsWith("/")) value = value.substring(1);
        while (value.endsWith("/")) value = value.substring(0, value.length() - 1);
        return value;
    }

    private String encrypt(char[] password) throws Exception {
        Cipher cipher = Cipher.getInstance(TRANSFORMATION);
        cipher.init(Cipher.ENCRYPT_MODE, getOrCreateKey());
        byte[] ciphertext = cipher.doFinal(new String(password).getBytes(StandardCharsets.UTF_8));
        return Base64.encodeToString(cipher.getIV(), Base64.NO_WRAP) + "." +
                Base64.encodeToString(ciphertext, Base64.NO_WRAP);
    }

    private char[] decrypt(String encoded) throws Exception {
        int separator = encoded.indexOf('.');
        if (separator <= 0 || separator >= encoded.length() - 1) {
            throw new IllegalArgumentException("Invalid encrypted password");
        }
        byte[] iv = Base64.decode(encoded.substring(0, separator), Base64.NO_WRAP);
        byte[] ciphertext = Base64.decode(encoded.substring(separator + 1), Base64.NO_WRAP);
        Cipher cipher = Cipher.getInstance(TRANSFORMATION);
        cipher.init(Cipher.DECRYPT_MODE, getOrCreateKey(), new GCMParameterSpec(128, iv));
        return new String(cipher.doFinal(ciphertext), StandardCharsets.UTF_8).toCharArray();
    }

    private SecretKey getOrCreateKey() throws Exception {
        KeyStore keyStore = KeyStore.getInstance(ANDROID_KEY_STORE);
        keyStore.load(null);
        if (keyStore.containsAlias(KEY_ALIAS)) {
            return (SecretKey) keyStore.getKey(KEY_ALIAS, null);
        }
        KeyGenerator generator = KeyGenerator.getInstance(
                KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEY_STORE);
        generator.init(new KeyGenParameterSpec.Builder(
                KEY_ALIAS,
                KeyProperties.PURPOSE_ENCRYPT | KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .build());
        return generator.generateKey();
    }
}
