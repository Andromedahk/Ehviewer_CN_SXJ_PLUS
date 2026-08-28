package com.hippo.ehviewer.download;

import android.content.Context;
import android.text.TextUtils;

import androidx.annotation.NonNull;

import com.hippo.ehviewer.smb.SmbStorage;
import com.hippo.unifile.UniFile;

import java.io.IOException;
import java.util.HashSet;
import java.util.Set;

/** Moves SMB gallery folders to the user-managed DEL directory without deleting data. */
public final class NasTrash {
    public static final String DIRECTORY_NAME = "DEL";

    private NasTrash() {}

    /** Returns false only when the source folder is already absent. */
    public static boolean moveGallery(@NonNull Context context, @NonNull String profileId,
                                      @NonNull String dirname, long gid, long createdAt)
            throws IOException {
        UniFile root = UniFile.fromUri(context, SmbStorage.createRootUri(profileId));
        if (root == null || !root.isDirectory()) {
            throw new IOException("NAS is unavailable");
        }
        UniFile[] rootFiles = root.listFiles();
        if (rootFiles == null) throw new IOException("Cannot list NAS directory");
        boolean sourceFound = false;
        for (UniFile file : rootFiles) {
            if (TextUtils.equals(dirname, file.getName()) && file.isDirectory()) {
                sourceFound = true;
                break;
            }
        }
        if (!sourceFound) return false;

        UniFile trash = root.createDirectory(DIRECTORY_NAME);
        if (trash == null || !trash.isDirectory()) {
            throw new IOException("Cannot create NAS DEL directory");
        }
        UniFile[] trashFiles = trash.listFiles();
        if (trashFiles == null) throw new IOException("Cannot list NAS DEL directory");
        Set<String> names = new HashSet<>();
        for (UniFile file : trashFiles) {
            if (file.getName() != null) names.add(file.getName());
        }

        String targetName = dirname;
        if (names.contains(targetName)) {
            String suffix = gid + "__deleted_" + createdAt;
            targetName = suffix;
            int collision = 1;
            while (names.contains(targetName)) {
                targetName = suffix + "_" + collision++;
            }
        }
        SmbStorage.moveWithinProfile(profileId, dirname,
                DIRECTORY_NAME + "/" + targetName);
        return true;
    }
}
