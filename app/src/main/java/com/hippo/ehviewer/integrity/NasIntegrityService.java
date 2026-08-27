package com.hippo.ehviewer.integrity;

import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.Context;
import android.content.Intent;
import android.net.Uri;
import android.os.Build;
import android.os.IBinder;
import android.os.PowerManager;
import android.text.TextUtils;

import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.core.app.NotificationCompat;
import androidx.core.content.ContextCompat;

import com.hippo.ehviewer.EhDB;
import com.hippo.ehviewer.R;
import com.hippo.ehviewer.Settings;
import com.hippo.ehviewer.dao.DownloadDirname;
import com.hippo.ehviewer.dao.DownloadInfo;
import com.hippo.ehviewer.gallery.GalleryProvider2;
import com.hippo.ehviewer.smb.SmbStorage;
import com.hippo.ehviewer.spider.SpiderInfo;
import com.hippo.ehviewer.spider.SpiderQueen;
import com.hippo.ehviewer.ui.NasIntegrityActivity;
import com.hippo.unifile.UniFile;

import java.io.IOException;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/** Foreground worker that compares local download metadata with one NAS source root. */
public final class NasIntegrityService extends Service {
    public static final String ACTION_START =
            "com.hippo.ehviewer.action.START_NAS_INTEGRITY";
    public static final String ACTION_STOP =
            "com.hippo.ehviewer.action.STOP_NAS_INTEGRITY";
    public static final String EXTRA_PROFILE_ID = "profile_id";

    private static final int NOTIFICATION_ID = 0x4e4153;
    private static final int CHECKPOINT_INTERVAL = 10;

    private final ExecutorService executor = Executors.newSingleThreadExecutor();
    private volatile boolean scanRequested;
    private volatile boolean workerActive;
    private NasIntegrityTaskStore store;
    private NotificationManager notificationManager;
    private String channelId;
    @Nullable private PowerManager.WakeLock wakeLock;

    public static void start(@NonNull Context context, @NonNull String profileId) {
        Intent intent = new Intent(context, NasIntegrityService.class)
                .setAction(ACTION_START)
                .putExtra(EXTRA_PROFILE_ID, profileId);
        ContextCompat.startForegroundService(context, intent);
    }

    public static void stop(@NonNull Context context) {
        context.startService(new Intent(context, NasIntegrityService.class).setAction(ACTION_STOP));
    }

    @Override
    public void onCreate() {
        super.onCreate();
        store = NasIntegrityTaskStore.get(this);
        notificationManager = (NotificationManager) getSystemService(NOTIFICATION_SERVICE);
        channelId = getPackageName() + ".nas_integrity";
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            NotificationChannel channel = new NotificationChannel(channelId,
                    getString(R.string.nas_integrity_title), NotificationManager.IMPORTANCE_LOW);
            notificationManager.createNotificationChannel(channel);
        }
        PowerManager powerManager = (PowerManager) getSystemService(POWER_SERVICE);
        wakeLock = powerManager.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK,
                getPackageName() + ":nas-integrity");
        wakeLock.setReferenceCounted(false);
    }

    @Override
    public int onStartCommand(@Nullable Intent intent, int flags, int startId) {
        String action = intent != null ? intent.getAction() : null;
        if (ACTION_STOP.equals(action)) {
            scanRequested = false;
            if (!workerActive) stopSelf(startId);
            return START_NOT_STICKY;
        }
        if (ACTION_START.equals(action)) {
            String profileId = intent.getStringExtra(EXTRA_PROFILE_ID);
            if (TextUtils.isEmpty(profileId)) {
                stopSelf(startId);
                return START_NOT_STICKY;
            }
            if (workerActive) return START_NOT_STICKY;
            scanRequested = true;
            store.beginScan(profileId);
            startForeground(NOTIFICATION_ID, buildNotification(true));
            workerActive = true;
            executor.execute(() -> runScan(profileId));
        }
        return START_NOT_STICKY;
    }

    private void runScan(String profileId) {
        long checked = 0L;
        acquireWakeLock();
        try {
            Map<Long, DownloadInfo> downloads = new HashMap<>();
            for (DownloadInfo info : EhDB.getAllDownloadInfo()) downloads.put(info.gid, info);

            List<ExpectedGallery> expected = new ArrayList<>();
            for (DownloadDirname binding : EhDB.getFinishedDownloadStorageBindings()) {
                if (!Settings.SOURCE_STORAGE_SMB.equals(binding.getStorageType())
                        || !profileId.equals(binding.getStorageProfileId())) continue;
                DownloadInfo info = downloads.get(binding.getGid());
                if (info == null || binding.getDirname() == null) continue;
                expected.add(new ExpectedGallery(info, binding.getDirname()));
            }
            expected.sort(Comparator.comparingLong(value -> value.info.gid));

            UniFile root = UniFile.fromUri(this, SmbStorage.createRootUri(profileId));
            if (root == null || !root.isDirectory()) {
                throw new IOException(getString(R.string.storage_migration_nas_unavailable));
            }
            UniFile[] rootFiles = root.listFiles();
            if (rootFiles == null) throw new IOException(getString(R.string.nas_integrity_list_failed));

            List<UniFile> nasGalleries = new ArrayList<>();
            Map<String, UniFile> byName = new HashMap<>();
            Map<Long, List<UniFile>> byGid = new HashMap<>();
            for (UniFile file : rootFiles) {
                if (!file.isDirectory()) continue;
                String name = file.getName();
                long gid = parseGalleryId(name);
                if (gid <= 0L || name == null) continue;
                nasGalleries.add(file);
                byName.put(name, file);
                byGid.computeIfAbsent(gid, ignored -> new ArrayList<>()).add(file);
            }
            store.setTotals(expected.size(), nasGalleries.size());

            Set<String> consumed = new HashSet<>();
            UniFile metadataRoot = Settings.getDownloadLocation();
            for (ExpectedGallery gallery : expected) {
                ensureRunning();
                int issueType = 0;
                long expectedImages = readExpectedImages(metadataRoot, gallery.dirname,
                        gallery.info.gid, gallery.info.token);
                if (expectedImages < 0L) {
                    issueType |= NasIntegrityTaskStore.ISSUE_LOCAL_METADATA;
                }

                UniFile actual = byName.get(gallery.dirname);
                if (actual == null) {
                    actual = firstUnconsumed(byGid.get(gallery.info.gid), consumed);
                    if (actual == null) {
                        issueType |= NasIntegrityTaskStore.ISSUE_MISSING_DIRECTORY;
                    } else {
                        issueType |= NasIntegrityTaskStore.ISSUE_NAME_MISMATCH;
                    }
                }

                long actualImages = -1L;
                String actualName = actual != null ? actual.getName() : null;
                if (actualName != null) consumed.add(actualName);
                if (actual != null) {
                    actualImages = countSourceImages(actual);
                    if (actualImages < 0L) {
                        issueType |= NasIntegrityTaskStore.ISSUE_DIRECTORY_UNREADABLE;
                    } else if (expectedImages >= 0L && actualImages != expectedImages) {
                        issueType |= NasIntegrityTaskStore.ISSUE_IMAGE_COUNT;
                    }
                }

                if (issueType != 0) {
                    store.addIssue(gallery.info.gid, gallery.info.title, gallery.info.token,
                            gallery.info.label, true, gallery.dirname, actualName,
                            expectedImages, actualImages, issueType);
                }
                checked++;
                if (checked % CHECKPOINT_INTERVAL == 0L) {
                    store.checkpoint(checked);
                    notificationManager.notify(NOTIFICATION_ID, buildNotification(true));
                }
            }

            for (UniFile actual : nasGalleries) {
                ensureRunning();
                String name = actual.getName();
                if (name == null || consumed.contains(name)) continue;
                long gid = parseGalleryId(name);
                DownloadInfo info = downloads.get(gid);
                store.addIssue(gid, info != null ? info.title : name,
                        info != null ? info.token : null, info != null ? info.label : null,
                        false, null, name, -1L, countSourceImages(actual),
                        NasIntegrityTaskStore.ISSUE_EXTRA_DIRECTORY);
            }

            store.finishScan(checked);
        } catch (ScanCancelledException ignored) {
            store.cancelScan(checked);
        } catch (Throwable error) {
            String message = error.getMessage();
            if (TextUtils.isEmpty(message)) message = error.getClass().getSimpleName();
            store.failScan(checked, message);
        } finally {
            scanRequested = false;
            workerActive = false;
            releaseWakeLock();
            notificationManager.notify(NOTIFICATION_ID, buildNotification(false));
            stopForeground(false);
            stopSelf();
        }
    }

    private static long readExpectedImages(@Nullable UniFile metadataRoot, String dirname,
                                           long gid, @Nullable String token) {
        if (metadataRoot == null || token == null) return -1L;
        UniFile dir = metadataRoot.subFile(dirname);
        if (dir == null || !dir.isDirectory()) return -1L;
        SpiderInfo info = SpiderInfo.read(dir.findFile(SpiderQueen.SPIDER_INFO_FILENAME));
        return info != null && info.gid == gid && token.equals(info.token) ? info.pages : -1L;
    }

    private static long countSourceImages(UniFile directory) {
        UniFile[] files = directory.listFiles();
        if (files == null) return -1L;
        long count = 0L;
        for (UniFile file : files) {
            String name = file.getName();
            if (name != null && file.isFile() && isImageFilename(name)) count++;
        }
        return count;
    }

    private static boolean isImageFilename(String filename) {
        String lower = filename.toLowerCase(Locale.US);
        for (String extension : GalleryProvider2.SUPPORT_IMAGE_EXTENSIONS) {
            if (lower.endsWith(extension)) return true;
        }
        return false;
    }

    private static long parseGalleryId(@Nullable String name) {
        if (name == null) return -1L;
        int separator = name.indexOf('-');
        if (separator <= 0) return -1L;
        try {
            return Long.parseLong(name.substring(0, separator));
        } catch (NumberFormatException ignored) {
            return -1L;
        }
    }

    @Nullable
    private static UniFile firstUnconsumed(@Nullable List<UniFile> files, Set<String> consumed) {
        if (files == null) return null;
        for (UniFile file : files) {
            String name = file.getName();
            if (name != null && !consumed.contains(name)) return file;
        }
        return null;
    }

    private void ensureRunning() throws ScanCancelledException {
        if (!scanRequested || Thread.currentThread().isInterrupted()) {
            throw new ScanCancelledException();
        }
    }

    private android.app.Notification buildNotification(boolean ongoing) {
        NasIntegrityTaskStore.Scan scan = store.getScan();
        String content = getString(R.string.nas_integrity_waiting);
        int progress = 0;
        int max = 0;
        if (scan != null) {
            content = getString(R.string.nas_integrity_progress, scan.checkedGalleries,
                    scan.expectedGalleries, scan.issueCount);
            if (scan.expectedGalleries > 0L) {
                max = 1000;
                progress = (int) Math.min(max,
                        scan.checkedGalleries * (long) max / scan.expectedGalleries);
            }
        }
        Intent openIntent = new Intent(this, NasIntegrityActivity.class);
        PendingIntent open = PendingIntent.getActivity(this, 0, openIntent, pendingFlags());
        NotificationCompat.Builder builder = new NotificationCompat.Builder(this, channelId)
                .setSmallIcon(android.R.drawable.stat_notify_sync)
                .setContentTitle(getString(R.string.nas_integrity_title))
                .setContentText(content)
                .setContentIntent(open)
                .setOnlyAlertOnce(true)
                .setOngoing(ongoing)
                .setCategory(NotificationCompat.CATEGORY_PROGRESS);
        if (ongoing) {
            Intent stopIntent = new Intent(this, NasIntegrityService.class).setAction(ACTION_STOP);
            PendingIntent stop = PendingIntent.getService(this, 1, stopIntent, pendingFlags());
            builder.addAction(android.R.drawable.ic_menu_close_clear_cancel,
                    getString(R.string.nas_integrity_stop), stop);
        }
        if (max > 0) builder.setProgress(max, progress, false);
        else if (ongoing) builder.setProgress(0, 0, true);
        return builder.build();
    }

    private static int pendingFlags() {
        return PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE;
    }

    private void acquireWakeLock() {
        if (wakeLock != null && !wakeLock.isHeld()) wakeLock.acquire();
    }

    private void releaseWakeLock() {
        if (wakeLock != null && wakeLock.isHeld()) wakeLock.release();
    }

    @Override
    public void onDestroy() {
        scanRequested = false;
        executor.shutdownNow();
        releaseWakeLock();
        super.onDestroy();
    }

    @Nullable
    @Override
    public IBinder onBind(Intent intent) {
        return null;
    }

    private static final class ExpectedGallery {
        final DownloadInfo info;
        final String dirname;

        ExpectedGallery(DownloadInfo info, String dirname) {
            this.info = info;
            this.dirname = dirname;
        }
    }

    private static final class ScanCancelledException extends Exception {
    }
}
