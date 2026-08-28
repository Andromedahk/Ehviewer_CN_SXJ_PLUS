package com.hippo.ehviewer.download;

import android.content.Context;
import android.text.TextUtils;
import android.util.Log;

import androidx.annotation.NonNull;

import com.hippo.ehviewer.EhDB;
import com.hippo.ehviewer.Settings;
import com.hippo.ehviewer.client.data.GalleryInfo;
import com.hippo.ehviewer.spider.SpiderDen;
import com.hippo.unifile.UniFile;
import com.hippo.util.ExceptionUtils;
import com.hippo.util.IoThreadPoolExecutor;

import java.util.List;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.Set;

/** Deletes local gallery data and durably queues SMB originals for a safe move into DEL. */
public final class GalleryFileCleanup {
    private static final String TAG = "GalleryFileCleanup";

    private GalleryFileCleanup() {}

    public static void deleteFilesAsync(@NonNull Context context,
                                        @NonNull List<? extends GalleryInfo> galleries) {
        Context appContext = context.getApplicationContext();
        Set<Long> queuedNasGalleries = new HashSet<>();
        NasDeletionTaskStore queue = NasDeletionTaskStore.get(appContext);
        List<NasDeletionTaskStore.EnqueueRequest> queueRequests = new ArrayList<>();
        for (GalleryInfo info : galleries) {
            if (!Settings.SOURCE_STORAGE_SMB.equals(
                    EhDB.getDownloadStorageType(info.gid))) continue;
            String profileId = EhDB.getDownloadStorageProfileId(info.gid);
            String dirname = EhDB.getDownloadDirname(info.gid);
            if (!TextUtils.isEmpty(profileId) && !TextUtils.isEmpty(dirname)) {
                queueRequests.add(new NasDeletionTaskStore.EnqueueRequest(
                        info.gid, info.title, profileId, dirname));
            }
        }
        boolean queueSaved = false;
        try {
            queueSaved = queue.enqueueAll(queueRequests);
        } catch (Throwable error) {
            ExceptionUtils.throwIfFatal(error);
            Log.w(TAG, "Failed to persist NAS deletion requests", error);
        }
        if (queueSaved) {
            for (NasDeletionTaskStore.EnqueueRequest request : queueRequests) {
                queuedNasGalleries.add(request.gid);
            }
        }
        if (!queuedNasGalleries.isEmpty()) {
            NasDeletionJobService.scheduleIfNeeded(appContext);
        }
        IoThreadPoolExecutor.Companion.getInstance().execute(() -> {
            for (GalleryInfo info : galleries) {
                try {
                    deleteOne(info, queuedNasGalleries.contains(info.gid));
                } catch (Throwable error) {
                    ExceptionUtils.throwIfFatal(error);
                    Log.w(TAG, "Failed to clean gallery " + info.gid, error);
                }
            }
            NasDeletionJobService.scheduleIfNeeded(appContext);
        });
    }

    private static void deleteOne(GalleryInfo info, boolean nasDeletionQueued) {
        String storageType = EhDB.getDownloadStorageType(info.gid);
        UniFile metadataDir = SpiderDen.getExistingGalleryMetadataDir(info);

        if (Settings.SOURCE_STORAGE_SMB.equals(storageType)) {
            if (!nasDeletionQueued) {
                // Preserve the binding and metadata so redundancy cleanup can recover it later.
                return;
            }
            if (metadataDir != null && metadataDir.isDirectory() && !metadataDir.delete()) return;
            EhDB.removeDownloadDirname(info.gid);
            return;
        }

        UniFile sourceDir = SpiderDen.getExistingGallerySourceDir(info);
        if (sourceDir != null && (metadataDir == null
                || !sourceDir.getUri().equals(metadataDir.getUri())) && !sourceDir.delete()) {
            return;
        }
        if (metadataDir != null && metadataDir.isDirectory() && !metadataDir.delete()) return;
        EhDB.removeDownloadDirname(info.gid);
    }
}
