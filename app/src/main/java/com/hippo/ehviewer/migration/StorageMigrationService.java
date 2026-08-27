package com.hippo.ehviewer.migration;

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

import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.core.app.NotificationCompat;
import androidx.core.content.ContextCompat;

import com.hippo.ehviewer.EhApplication;
import com.hippo.ehviewer.EhDB;
import com.hippo.ehviewer.R;
import com.hippo.ehviewer.Settings;
import com.hippo.ehviewer.download.DownloadManager;
import com.hippo.ehviewer.event.SomethingNeedRefresh;
import com.hippo.ehviewer.gallery.GalleryProvider2;
import com.hippo.ehviewer.smb.SmbStorage;
import com.hippo.ehviewer.spider.GalleryStorageManifest;
import com.hippo.ehviewer.spider.SpiderQueen;
import com.hippo.ehviewer.ui.StorageMigrationActivity;
import com.hippo.lib.yorozuya.IOUtils;
import com.hippo.unifile.UniFile;

import org.greenrobot.eventbus.EventBus;

import java.io.IOException;
import java.io.InputStream;
import java.io.InterruptedIOException;
import java.io.OutputStream;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/** Foreground, resumable local/NAS source-image migration worker. */
public final class StorageMigrationService extends Service {
    public static final String ACTION_START =
            "com.hippo.ehviewer.action.START_STORAGE_MIGRATION";
    public static final String ACTION_RESUME =
            "com.hippo.ehviewer.action.RESUME_STORAGE_MIGRATION";
    public static final String ACTION_PAUSE =
            "com.hippo.ehviewer.action.PAUSE_STORAGE_MIGRATION";

    private static final int NOTIFICATION_ID = 0x534d42;
    private static final int COPY_BUFFER_SIZE = 1024 * 1024;
    private static final int CHECKPOINT_FILE_INTERVAL = 128;
    private static final long CHECKPOINT_TIME_INTERVAL_MS = 2000L;

    private final Object workerLock = new Object();
    private final ExecutorService executor = Executors.newSingleThreadExecutor();
    private volatile boolean runRequested;
    private boolean workerActive;
    private StorageMigrationTaskStore store;
    private NotificationManager notificationManager;
    private String channelId;
    @Nullable private PowerManager.WakeLock wakeLock;

    public static void start(@NonNull Context context) {
        Intent intent = new Intent(context, StorageMigrationService.class).setAction(ACTION_START);
        ContextCompat.startForegroundService(context, intent);
    }

    public static void resume(@NonNull Context context) {
        Intent intent = new Intent(context, StorageMigrationService.class).setAction(ACTION_RESUME);
        ContextCompat.startForegroundService(context, intent);
    }

    public static void pause(@NonNull Context context) {
        context.startService(new Intent(context, StorageMigrationService.class)
                .setAction(ACTION_PAUSE));
    }

    @Override
    public void onCreate() {
        super.onCreate();
        store = StorageMigrationTaskStore.get(this);
        notificationManager = (NotificationManager) getSystemService(NOTIFICATION_SERVICE);
        channelId = getPackageName() + ".storage_migration";
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            NotificationChannel channel = new NotificationChannel(channelId,
                    getString(R.string.storage_migration_title),
                    NotificationManager.IMPORTANCE_LOW);
            channel.setDescription(getString(R.string.storage_migration_notification_channel));
            notificationManager.createNotificationChannel(channel);
        }
        PowerManager powerManager = (PowerManager) getSystemService(POWER_SERVICE);
        wakeLock = powerManager.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK,
                getPackageName() + ":storage-migration");
        wakeLock.setReferenceCounted(false);
    }

    @Override
    public int onStartCommand(@Nullable Intent intent, int flags, int startId) {
        String action = intent != null ? intent.getAction() : null;
        if (ACTION_PAUSE.equals(action)) {
            runRequested = false;
            store.setTaskState(StorageMigrationTaskStore.TASK_PAUSED, null);
            notificationManager.notify(NOTIFICATION_ID, buildNotification(false));
            synchronized (workerLock) {
                if (!workerActive) {
                    stopForeground(false);
                    stopSelf(startId);
                }
            }
            return START_NOT_STICKY;
        }
        if (ACTION_START.equals(action) || ACTION_RESUME.equals(action)) {
            runRequested = true;
            store.setTaskState(StorageMigrationTaskStore.TASK_RUNNING, null);
            startForeground(NOTIFICATION_ID, buildNotification(true));
            scheduleWorker();
        }
        return START_NOT_STICKY;
    }

    private void scheduleWorker() {
        synchronized (workerLock) {
            if (workerActive) return;
            workerActive = true;
            executor.execute(this::runMigration);
        }
    }

    private void runMigration() {
        acquireWakeLock();
        long activeGalleryGid = 0L;
        try {
            StorageMigrationTaskStore.Task task = store.getTask();
            if (task == null) throw new IOException("Migration task is missing");
            UniFile localRoot = UniFile.fromUri(this, Uri.parse(task.localUri));
            UniFile nasRoot = UniFile.fromUri(this,
                    SmbStorage.createRootUri(task.smbProfile));
            if (localRoot == null || !localRoot.isDirectory()) {
                throw new IOException(getString(R.string.storage_migration_local_unavailable));
            }
            if (nasRoot == null || !nasRoot.ensureDir()) {
                throw new IOException(getString(R.string.storage_migration_nas_unavailable));
            }

            while (runRequested) {
                checkDownloadsIdle();
                StorageMigrationTaskStore.GalleryTask gallery = store.nextGallery();
                if (gallery == null) {
                    runRequested = false;
                    store.setTaskState(StorageMigrationTaskStore.TASK_COMPLETED, null);
                    EventBus.getDefault().post(SomethingNeedRefresh.downloadInfoNeedRefresh());
                    notificationManager.notify(NOTIFICATION_ID, buildNotification(false));
                    stopForeground(false);
                    stopSelf();
                    return;
                }
                activeGalleryGid = gallery.gid;
                store.setCurrentGallery(gallery.gid);
                try {
                    migrateGallery(task, gallery, localRoot, nasRoot);
                } catch (SkippableGalleryException error) {
                    if (!task.autoSkipInvalid
                            || !store.skipInvalidGallery(gallery.gid, error.getMessage())) {
                        throw error;
                    }
                }
                activeGalleryGid = 0L;
                notificationManager.notify(NOTIFICATION_ID, buildNotification(true));
            }
        } catch (PauseRequestedException ignored) {
            store.setTaskState(StorageMigrationTaskStore.TASK_PAUSED, null);
            notificationManager.notify(NOTIFICATION_ID, buildNotification(false));
            stopForeground(false);
            stopSelf();
        } catch (Throwable error) {
            runRequested = false;
            String message = error.getMessage();
            if (message == null || message.trim().isEmpty()) {
                message = error.getClass().getSimpleName();
            }
            store.setTaskFailure(message, activeGalleryGid);
            notificationManager.notify(NOTIFICATION_ID, buildNotification(false));
            stopForeground(false);
            stopSelf();
        } finally {
            releaseWakeLock();
            boolean restart;
            synchronized (workerLock) {
                workerActive = false;
                StorageMigrationTaskStore.Task latest = store.getTask();
                restart = runRequested && latest != null
                        && latest.state == StorageMigrationTaskStore.TASK_RUNNING;
            }
            if (restart) scheduleWorker();
        }
    }

    private void migrateGallery(StorageMigrationTaskStore.Task task,
                                StorageMigrationTaskStore.GalleryTask gallery,
                                UniFile localRoot, UniFile nasRoot) throws Exception {
        boolean localToNas = task.direction ==
                StorageMigrationTaskStore.DIRECTION_LOCAL_TO_NAS;
        UniFile sourceRoot = localToNas ? localRoot : nasRoot;
        UniFile destinationRoot = localToNas ? nasRoot : localRoot;
        UniFile sourceDir = sourceRoot.findFile(gallery.dirname);
        if (sourceDir == null || !sourceDir.isDirectory()) {
            throw new SkippableGalleryException(getString(
                    R.string.storage_migration_gallery_missing,
                    gallery.gid));
        }

        UniFile[] sourceFiles = null;
        if (gallery.state <= StorageMigrationTaskStore.GALLERY_COPYING) {
            sourceFiles = listSourceImages(sourceDir);
            if (sourceFiles.length == 0) {
                throw new SkippableGalleryException(
                        getString(R.string.storage_migration_no_images, gallery.gid));
            }
        }
        UniFile destinationDir = destinationRoot.createDirectory(gallery.dirname);
        if (destinationDir == null || !destinationDir.isDirectory()) {
            throw new IOException(getString(R.string.storage_migration_destination_failed,
                    gallery.gid));
        }

        UniFile[] copiedSources = null;
        if (gallery.state <= StorageMigrationTaskStore.GALLERY_COPYING) {
            copiedSources = copyGallery(gallery, destinationDir, localToNas, sourceFiles);
            store.setGalleryState(gallery.gid,
                    StorageMigrationTaskStore.GALLERY_READY_TO_SWITCH);
            gallery.state = StorageMigrationTaskStore.GALLERY_READY_TO_SWITCH;
        }

        if (gallery.state == StorageMigrationTaskStore.GALLERY_READY_TO_SWITCH) {
            checkContinue();
            boolean switched = SpiderQueen.runIfGalleryInactive(gallery.gid, () -> {
                if (localToNas) {
                    EhDB.putDownloadStorage(gallery.gid, Settings.SOURCE_STORAGE_SMB,
                            task.smbProfile);
                } else {
                    EhDB.putDownloadStorage(gallery.gid, Settings.SOURCE_STORAGE_LOCAL, null);
                }
                // This local manifest is used if the downloads database is restored later.
                GalleryStorageManifest.write(localToNas ? sourceDir : destinationDir,
                        gallery.gid);
            });
            if (!switched) {
                throw new IOException(getString(R.string.storage_migration_gallery_in_use,
                        gallery.gid));
            }
            store.setGalleryState(gallery.gid, StorageMigrationTaskStore.GALLERY_CLEANUP);
            gallery.state = StorageMigrationTaskStore.GALLERY_CLEANUP;
        }

        if (gallery.state == StorageMigrationTaskStore.GALLERY_CLEANUP) {
            cleanupSource(gallery, sourceDir, localToNas, copiedSources);
            store.completeGallery(gallery.gid);
        }
    }

    private UniFile[] copyGallery(StorageMigrationTaskStore.GalleryTask gallery,
                                  UniFile destinationDir, boolean destinationIsSmb,
                                  @NonNull UniFile[] sourceFiles) throws Exception {
        long totalBytes = 0L;
        for (UniFile source : sourceFiles) {
            totalBytes += Math.max(0L, source.length());
        }
        store.beginCopy(gallery.gid, sourceFiles.length, totalBytes);

        Map<String, UniFile> localDestinationFiles = null;
        if (!destinationIsSmb) {
            UniFile[] existing = destinationDir.listFiles();
            if (existing == null) {
                throw new IOException("Cannot list " + destinationDir.getUri());
            }
            localDestinationFiles = new HashMap<>(existing.length * 2 + 1);
            for (UniFile file : existing) {
                String name = file.getName();
                if (name != null) localDestinationFiles.put(name, file);
            }
        }

        long pendingFiles = 0L;
        long pendingBytes = 0L;
        String lastCheckpoint = gallery.copyCheckpoint;
        long lastCheckpointTime = android.os.SystemClock.elapsedRealtime();
        for (UniFile source : sourceFiles) {
            checkContinue();
            String filename = source.getName();
            if (filename == null) continue;
            if (gallery.copyCheckpoint != null
                    && filename.compareTo(gallery.copyCheckpoint) <= 0) {
                continue;
            }
            long copied = copyFile(source, destinationDir, filename, destinationIsSmb,
                    localDestinationFiles);
            pendingFiles++;
            pendingBytes += copied;
            lastCheckpoint = filename;
            long now = android.os.SystemClock.elapsedRealtime();
            if (pendingFiles >= CHECKPOINT_FILE_INTERVAL
                    || now - lastCheckpointTime >= CHECKPOINT_TIME_INTERVAL_MS) {
                store.checkpointCopy(gallery.gid, lastCheckpoint, pendingFiles, pendingBytes);
                pendingFiles = 0L;
                pendingBytes = 0L;
                lastCheckpointTime = now;
                notificationManager.notify(NOTIFICATION_ID, buildNotification(true));
            }
        }
        if (pendingFiles > 0L || lastCheckpoint != null) {
            store.checkpointCopy(gallery.gid, lastCheckpoint, pendingFiles, pendingBytes);
        }
        return sourceFiles;
    }

    private long copyFile(UniFile source, UniFile destinationDir, String filename,
                          boolean destinationIsSmb,
                          @Nullable Map<String, UniFile> localDestinationFiles)
            throws Exception {
        long sourceLength = source.length();
        // An SMB existence probe costs one or more network round trips per file. Checkpoints make
        // overwriting the small uncommitted tail safe, and SMB rename commits with replace.
        UniFile existing = destinationIsSmb || localDestinationFiles == null
                ? null : localDestinationFiles.get(filename);

        String tempName = filename + ".ehmigrate.part";
        UniFile temp = localDestinationFiles != null
                ? localDestinationFiles.get(tempName) : null;
        if (temp == null) temp = destinationDir.createFileForOverwrite(tempName);
        if (temp == null) throw new IOException("Cannot create " + tempName);
        InputStream input = null;
        OutputStream output = null;
        long copied = 0L;
        byte[] buffer = new byte[COPY_BUFFER_SIZE];
        try {
            input = source.openInputStream();
            output = temp.openOutputStream();
            int count;
            while ((count = input.read(buffer)) != -1) {
                checkContinue();
                output.write(buffer, 0, count);
                copied += count;
            }
            output.close();
            output = null;
        } catch (PauseRequestedException error) {
            throw error;
        } catch (IOException error) {
            throw new IOException("Copy failed: " + filename, error);
        } finally {
            IOUtils.closeQuietly(input);
            IOUtils.closeQuietly(output);
        }
        if (sourceLength >= 0L && copied != sourceLength) {
            throw new IOException("Incomplete copy: " + filename);
        }
        long tempLength = temp.length();
        if (tempLength >= 0L && tempLength != copied) {
            throw new IOException("Destination verification failed: " + filename);
        }
        if (existing != null && !existing.delete()) {
            throw new IOException("Cannot replace destination: " + filename);
        }
        if (!temp.renameTo(filename)) {
            throw new IOException("Cannot commit destination: " + filename);
        }
        return copied;
    }

    private void cleanupSource(StorageMigrationTaskStore.GalleryTask gallery,
                               UniFile sourceDir, boolean localToNas,
                               @Nullable UniFile[] knownSourceFiles) throws Exception {
        // Reuse the copy listing on the normal path. This avoids a second full SMB directory
        // enumeration for NAS-to-local migration; after a process restart we simply list again.
        UniFile[] sourceFiles = knownSourceFiles != null
                ? knownSourceFiles : listSourceImages(sourceDir);
        int pending = 0;
        String checkpoint = gallery.cleanupCheckpoint;
        long lastCheckpointTime = android.os.SystemClock.elapsedRealtime();
        for (UniFile source : sourceFiles) {
            checkContinue();
            String filename = source.getName();
            if (filename == null) continue;
            if (gallery.cleanupCheckpoint != null
                    && filename.compareTo(gallery.cleanupCheckpoint) <= 0) {
                continue;
            }
            if (!source.delete()) {
                throw new IOException("Cannot remove source: " + filename);
            }
            checkpoint = filename;
            pending++;
            long now = android.os.SystemClock.elapsedRealtime();
            if (pending >= CHECKPOINT_FILE_INTERVAL
                    || now - lastCheckpointTime >= CHECKPOINT_TIME_INTERVAL_MS) {
                store.checkpointCleanup(gallery.gid, checkpoint);
                pending = 0;
                lastCheckpointTime = now;
            }
        }
        if (checkpoint != null) store.checkpointCleanup(gallery.gid, checkpoint);
        // Local gallery folders also contain metadata, thumbnails and .extag, so keep them.
        if (!localToNas) {
            UniFile[] remaining = sourceDir.listFiles();
            if (remaining != null && remaining.length == 0) sourceDir.delete();
        }
    }

    private UniFile[] listSourceImages(UniFile directory) throws IOException {
        UniFile[] files = directory.listFiles();
        if (files == null) throw new IOException("Cannot list " + directory.getUri());
        List<UniFile> images = new ArrayList<>();
        for (UniFile file : files) {
            String name = file.getName();
            if (name != null && isImageFilename(name) && file.isFile()) images.add(file);
        }
        UniFile[] result = images.toArray(new UniFile[0]);
        Arrays.sort(result, (left, right) -> {
            String l = left.getName();
            String r = right.getName();
            if (l == null) return r == null ? 0 : 1;
            if (r == null) return -1;
            return l.compareTo(r);
        });
        return result;
    }

    private static boolean isImageFilename(String filename) {
        String lower = filename.toLowerCase(Locale.US);
        for (String extension : GalleryProvider2.SUPPORT_IMAGE_EXTENSIONS) {
            if (lower.endsWith(extension)) return true;
        }
        return false;
    }

    private void checkDownloadsIdle() throws IOException {
        DownloadManager manager = EhApplication.getDownloadManager(this);
        if (!manager.isIdle()) {
            throw new IOException(getString(R.string.storage_migration_downloads_active));
        }
    }

    private void checkContinue() throws PauseRequestedException {
        if (!runRequested || Thread.currentThread().isInterrupted()) {
            throw new PauseRequestedException();
        }
    }

    private android.app.Notification buildNotification(boolean ongoing) {
        StorageMigrationTaskStore.Task task = store.getTask();
        String content = getString(R.string.storage_migration_waiting);
        int progress = 0;
        int max = 0;
        if (task != null) {
            if (task.totalFiles > 0) {
                content = getString(R.string.storage_migration_file_progress,
                        task.copiedFiles, task.totalFiles);
                max = 1000;
                progress = (int) Math.min(max,
                        task.copiedFiles * (long) max / task.totalFiles);
            } else {
                content = getString(R.string.storage_migration_gallery_progress,
                        task.completedGalleries + task.skippedGalleries,
                        task.totalGalleries);
            }
            if (task.state == StorageMigrationTaskStore.TASK_PAUSED) {
                content = getString(R.string.storage_migration_paused);
            } else if (task.state == StorageMigrationTaskStore.TASK_FAILED) {
                content = getString(R.string.storage_migration_failed_short,
                        task.error == null ? "" : task.error);
            } else if (task.state == StorageMigrationTaskStore.TASK_COMPLETED) {
                content = getString(R.string.storage_migration_completed);
            }
        }

        PendingIntent open = PendingIntent.getActivity(this, 0,
                new Intent(this, StorageMigrationActivity.class), pendingFlags());
        Intent controlIntent = new Intent(this, StorageMigrationService.class)
                .setAction(ongoing ? ACTION_PAUSE : ACTION_RESUME);
        PendingIntent control = !ongoing && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O
                ? PendingIntent.getForegroundService(this, 1, controlIntent, pendingFlags())
                : PendingIntent.getService(this, 1, controlIntent, pendingFlags());
        NotificationCompat.Builder builder = new NotificationCompat.Builder(this, channelId)
                .setSmallIcon(android.R.drawable.stat_sys_upload)
                .setContentTitle(getString(R.string.storage_migration_title))
                .setContentText(content)
                .setContentIntent(open)
                .setOngoing(ongoing)
                .setOnlyAlertOnce(true)
                .setCategory(NotificationCompat.CATEGORY_PROGRESS);
        if (task == null || task.state != StorageMigrationTaskStore.TASK_COMPLETED) {
            builder.addAction(ongoing ? R.drawable.ic_pause_x24 : R.drawable.v_play_dark_x24,
                    getString(ongoing ? R.string.storage_migration_pause
                            : R.string.storage_migration_resume), control);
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
        runRequested = false;
        executor.shutdownNow();
        releaseWakeLock();
        super.onDestroy();
    }

    @Nullable
    @Override
    public IBinder onBind(Intent intent) {
        return null;
    }

    private static final class PauseRequestedException extends InterruptedIOException {
    }

    /** A gallery-local condition that retrying cannot fix without restoring source files. */
    private static final class SkippableGalleryException extends IOException {
        SkippableGalleryException(String message) {
            super(message);
        }
    }
}
