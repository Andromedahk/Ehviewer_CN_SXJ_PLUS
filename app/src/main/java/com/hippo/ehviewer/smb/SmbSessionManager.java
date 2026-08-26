package com.hippo.ehviewer.smb;

import androidx.annotation.NonNull;

import com.hierynomus.smbj.SMBClient;
import com.hierynomus.smbj.SmbConfig;
import com.hierynomus.smbj.auth.AuthenticationContext;
import com.hierynomus.smbj.connection.Connection;
import com.hierynomus.smbj.session.Session;
import com.hierynomus.smbj.share.DiskShare;
import com.hierynomus.smbj.share.Share;

import java.io.IOException;
import java.util.HashMap;
import java.util.Map;
import java.util.concurrent.TimeUnit;

/** Reuses authenticated SMB sessions and shares across gallery image streams. */
public final class SmbSessionManager implements AutoCloseable {
    public interface ShareOperation<T> {
        T run(DiskShare share) throws Exception;
    }

    private final SmbProfileStore profileStore;
    private final Map<String, Holder> holders = new HashMap<>();

    public SmbSessionManager(@NonNull SmbProfileStore profileStore) {
        this.profileStore = profileStore;
    }

    public <T> T withShare(@NonNull String profileId, @NonNull ShareOperation<T> operation)
            throws IOException {
        DiskShare share = getShare(profileId);
        try {
            return operation.run(share);
        } catch (IOException e) {
            invalidate(profileId);
            throw e;
        } catch (Exception e) {
            invalidate(profileId);
            throw new IOException("SMB operation failed", e);
        }
    }

    @NonNull
    private DiskShare getShare(@NonNull String profileId) throws IOException {
        Holder holder;
        synchronized (holders) {
            holder = holders.get(profileId);
            if (holder == null) {
                holder = new Holder();
                holders.put(profileId, holder);
            }
        }
        synchronized (holder) {
            if (holder.share != null && holder.share.isConnected()) {
                return holder.share;
            }
            holder.closeQuietly();
            SmbProfile profile = profileStore.get(profileId);
            if (profile == null) {
                throw new IOException("SMB profile is missing or its credentials cannot be read");
            }
            char[] password = profile.copyPassword();
            try {
                SmbConfig config = SmbConfig.builder()
                        .withTimeout(profile.timeoutSeconds, TimeUnit.SECONDS)
                        .withSoTimeout(profile.timeoutSeconds, TimeUnit.SECONDS)
                        .withEncryptData(profile.encryptData)
                        .build();
                holder.client = new SMBClient(config);
                holder.connection = holder.client.connect(profile.host, profile.port);
                AuthenticationContext authentication = new AuthenticationContext(
                        profile.username, password, profile.domain);
                holder.session = holder.connection.authenticate(authentication);
                Share connectedShare = holder.session.connectShare(profile.share);
                if (!(connectedShare instanceof DiskShare)) {
                    connectedShare.close();
                    throw new IOException("The selected SMB share is not a disk share");
                }
                holder.share = (DiskShare) connectedShare;
                return holder.share;
            } catch (Exception e) {
                holder.closeQuietly();
                throw e instanceof IOException ? (IOException) e :
                        new IOException("Unable to connect to SMB share", e);
            } finally {
                java.util.Arrays.fill(password, '\0');
                profile.close();
            }
        }
    }

    public void invalidate(@NonNull String profileId) {
        Holder holder;
        synchronized (holders) {
            holder = holders.remove(profileId);
        }
        if (holder != null) {
            synchronized (holder) {
                holder.closeQuietly();
            }
        }
    }

    @Override
    public void close() {
        Holder[] values;
        synchronized (holders) {
            values = holders.values().toArray(new Holder[0]);
            holders.clear();
        }
        for (Holder holder : values) {
            synchronized (holder) {
                holder.closeQuietly();
            }
        }
    }

    private static final class Holder {
        SMBClient client;
        Connection connection;
        Session session;
        DiskShare share;

        void closeQuietly() {
            if (share != null) {
                try { share.close(); } catch (Exception ignored) {}
            }
            if (session != null) {
                try { session.close(); } catch (Exception ignored) {}
            }
            if (connection != null) {
                try { connection.close(); } catch (Exception ignored) {}
            }
            if (client != null) {
                try { client.close(); } catch (Exception ignored) {}
            }
            share = null;
            session = null;
            connection = null;
            client = null;
        }
    }
}
