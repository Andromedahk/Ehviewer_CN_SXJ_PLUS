package com.hippo.ehviewer.smb;

import android.content.Context;
import android.net.Uri;

import androidx.annotation.NonNull;
import androidx.annotation.Nullable;

import com.hierynomus.msdtyp.AccessMask;
import com.hierynomus.mssmb2.SMB2CreateDisposition;
import com.hierynomus.mssmb2.SMB2ShareAccess;
import com.hierynomus.smbj.share.DiskEntry;
import com.hippo.unifile.SmbUriHandler;
import com.hippo.unifile.UriHandler;

import java.io.IOException;
import java.util.EnumSet;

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

    /** Atomically moves an entry inside the configured SMB root without copying its contents. */
    public static void moveWithinProfile(@NonNull String profileId,
                                         @NonNull String sourceRelativePath,
                                         @NonNull String targetRelativePath) throws IOException {
        String basePath = getRemoteBasePath(profileId);
        if (basePath == null) throw new IOException("SMB profile is unavailable");
        String source = remotePath(basePath, sourceRelativePath);
        String target = remotePath(basePath, targetRelativePath);
        sessions().withShare(profileId, share -> {
            try (DiskEntry entry = share.open(source,
                    EnumSet.of(AccessMask.DELETE), null, SMB2ShareAccess.ALL,
                    SMB2CreateDisposition.FILE_OPEN, null)) {
                entry.rename(target, false);
            }
            return null;
        });
    }

    @NonNull
    private static String remotePath(@NonNull String basePath,
                                     @NonNull String relativePath) throws IOException {
        String base = normalizePath(basePath);
        String child = normalizePath(relativePath);
        if (child.isEmpty()) throw new IOException("Empty SMB path");
        return (base.isEmpty() ? child : base + "/" + child).replace('/', '\\');
    }

    @NonNull
    private static String normalizePath(@NonNull String input) throws IOException {
        String value = input.replace('\\', '/');
        StringBuilder result = new StringBuilder();
        for (String segment : value.split("/")) {
            if (segment.isEmpty() || ".".equals(segment)) continue;
            if ("..".equals(segment) || segment.indexOf('\0') >= 0) {
                throw new IOException("Unsafe SMB path");
            }
            if (result.length() > 0) result.append('/');
            result.append(segment);
        }
        return result.toString();
    }
}
