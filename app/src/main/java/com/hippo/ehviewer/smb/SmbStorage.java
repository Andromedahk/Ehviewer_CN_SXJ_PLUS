package com.hippo.ehviewer.smb;

import android.content.Context;
import android.net.Uri;

import androidx.annotation.NonNull;
import androidx.annotation.Nullable;

import com.hippo.unifile.SmbUriHandler;
import com.hippo.unifile.UriHandler;

/** Process-wide entry point for SMB profiles, sessions and smb:// UniFile URIs. */
public final class SmbStorage {
    public static final String SCHEME = "smb";

    private static SmbProfileStore profileStore;
    private static SmbSessionManager sessionManager;
    private static UriHandler uriHandler;

    private SmbStorage() {}

    public static synchronized void initialize(@NonNull Context context) {
        if (profileStore != null) return;
        profileStore = new SmbProfileStore(context);
        sessionManager = new SmbSessionManager(profileStore);
        uriHandler = new SmbUriHandler();
    }

    public static synchronized boolean isInitialized() {
        return profileStore != null;
    }

    @NonNull
    public static synchronized SmbProfileStore profiles() {
        if (profileStore == null) throw new IllegalStateException("SmbStorage is not initialized");
        return profileStore;
    }

    @NonNull
    public static synchronized SmbSessionManager sessions() {
        if (sessionManager == null) throw new IllegalStateException("SmbStorage is not initialized");
        return sessionManager;
    }

    @NonNull
    public static synchronized UriHandler uriHandler() {
        if (uriHandler == null) throw new IllegalStateException("SmbStorage is not initialized");
        return uriHandler;
    }

    @NonNull
    public static Uri createRootUri(@NonNull String profileId) {
        return new Uri.Builder().scheme(SCHEME).authority(profileId).build();
    }

    @Nullable
    public static String getRemoteBasePath(@NonNull String profileId) {
        SmbProfile profile = profiles().get(profileId);
        if (profile == null) return null;
        try {
            return profile.basePath;
        } finally {
            profile.close();
        }
    }
}
