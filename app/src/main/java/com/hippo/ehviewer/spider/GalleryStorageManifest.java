package com.hippo.ehviewer.spider;

import androidx.annotation.NonNull;
import androidx.annotation.Nullable;

import com.hippo.ehviewer.EhDB;
import com.hippo.ehviewer.Settings;
import com.hippo.lib.yorozuya.IOUtils;
import com.hippo.unifile.UniFile;

import org.json.JSONObject;

import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;

/** Small local manifest used to restore a gallery's source-image backend after DB recovery. */
public final class GalleryStorageManifest {
    public static final String FILENAME = ".storage.json";

    private GalleryStorageManifest() {}

    public static void write(@NonNull UniFile metadataDir, long gid) {
        OutputStream output = null;
        try {
            JSONObject json = new JSONObject();
            json.put("version", 1);
            json.put("storageType", EhDB.getDownloadStorageType(gid));
            String profileId = EhDB.getDownloadStorageProfileId(gid);
            if (profileId != null) {
                json.put("profileId", profileId);
            }
            UniFile file = metadataDir.createFile(FILENAME);
            if (file == null) return;
            output = file.openOutputStream();
            output.write(json.toString().getBytes(StandardCharsets.UTF_8));
        } catch (Exception ignored) {
            // A missing manifest must not stop image downloads; DB binding remains authoritative.
        } finally {
            IOUtils.closeQuietly(output);
        }
    }

    @Nullable
    public static Binding read(@NonNull UniFile metadataDir) {
        InputStream input = null;
        try {
            UniFile file = metadataDir.findFile(FILENAME);
            if (file == null) return null;
            input = file.openInputStream();
            ByteArrayOutputStream output = new ByteArrayOutputStream();
            IOUtils.copy(input, output);
            JSONObject json = new JSONObject(output.toString(StandardCharsets.UTF_8.name()));
            String type = json.optString("storageType", Settings.SOURCE_STORAGE_LOCAL);
            if (!Settings.SOURCE_STORAGE_SMB.equals(type)) {
                type = Settings.SOURCE_STORAGE_LOCAL;
            }
            String profileId = json.optString("profileId", null);
            return new Binding(type, profileId);
        } catch (Exception ignored) {
            return null;
        } finally {
            IOUtils.closeQuietly(input);
        }
    }

    public static final class Binding {
        @NonNull public final String storageType;
        @Nullable public final String profileId;

        Binding(@NonNull String storageType, @Nullable String profileId) {
            this.storageType = storageType;
            this.profileId = profileId;
        }
    }
}
