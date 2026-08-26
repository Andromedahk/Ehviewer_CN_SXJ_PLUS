package com.hippo.ehviewer.smb;

import androidx.annotation.NonNull;

import java.util.Arrays;

/** Connection information for one SMB share. The password only lives in memory. */
public final class SmbProfile implements AutoCloseable {
    public final String id;
    public final String host;
    public final int port;
    public final String share;
    public final String basePath;
    public final String username;
    public final String domain;
    public final boolean encryptData;
    public final int timeoutSeconds;
    private final char[] password;

    public SmbProfile(@NonNull String id, @NonNull String host, int port,
                      @NonNull String share, @NonNull String basePath,
                      @NonNull String username, @NonNull String domain,
                      boolean encryptData, int timeoutSeconds, @NonNull char[] password) {
        this.id = id;
        this.host = host;
        this.port = port;
        this.share = share;
        this.basePath = basePath;
        this.username = username;
        this.domain = domain;
        this.encryptData = encryptData;
        this.timeoutSeconds = timeoutSeconds;
        this.password = password.clone();
    }

    public char[] copyPassword() {
        return password.clone();
    }

    @Override
    public void close() {
        Arrays.fill(password, '\0');
    }
}
