package com.hippo.ehviewer.archive;

import android.annotation.SuppressLint;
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

import com.hippo.ehviewer.R;
import com.hippo.ehviewer.gallery.GalleryProvider2;
import com.hippo.ehviewer.ui.GalleryArchiveActivity;
import com.hippo.unifile.UniFile;

import java.io.IOException;
import java.io.InputStream;
import java.io.InterruptedIOException;
import java.io.OutputStream;
import java.util.ArrayList;
import java.util.Collections;
import java.util.Comparator;
import java.util.List;
import java.util.Locale;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.zip.Deflater;
import java.util.zip.ZipEntry;
import java.util.zip.ZipOutputStream;

/** Foreground worker that writes one ZIP per locally stored completed gallery. */
public final class GalleryArchiveService extends Service {
    public static final String ACTION_START =
            "com.hippo.ehviewer.action.START_GALLERY_ARCHIVE";
    public static final String ACTION_PAUSE =
            "com.hippo.ehviewer.action.PAUSE_GALLERY_ARCHIVE";

    private static final int NOTIFICATION_ID = 0x415243;
    private static final int COPY_BUFFER_SIZE = 1024 * 1024;

    private final Object workerLock = new Object();
    private final ExecutorService executor = Executors.newSingleThreadExecutor();
    private volatile boolean runRequested;
    private boolean workerActive;
    private GalleryArchiveTaskStore store;
    private NotificationManager notificationManager;
    private String channelId;
    @Nullable private PowerManager.WakeLock wakeLock;

    public static void start(@NonNull Context context) {
        Intent intent = new Intent(context, GalleryArchiveService.class).setAction(ACTION_START);
        ContextCompat.startForegroundService(context, intent);
    }

    public static void pause(@NonNull Context context) {
        context.startService(new Intent(context, GalleryArchiveService.class)
                .setAction(ACTION_PAUSE));
    }

    @Override
    public void onCreate() {
        super.onCreate();
        store = GalleryArchiveTaskStore.get(this);
        notificationManager = (NotificationManager) getSystemService(NOTIFICATION_SERVICE);
        channelId = getPackageName() + ".gallery_archive";
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            NotificationChannel channel = new NotificationChannel(channelId,
                    getString(R.string.gallery_archive_title), NotificationManager.IMPORTANCE_LOW);
            channel.setDescription(getString(R.string.gallery_archive_notification_channel));
            notificationManager.createNotificationChannel(channel);
        }
        PowerManager manager = (PowerManager) getSystemService(POWER_SERVICE);
        wakeLock = manager.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK,
                getPackageName() + ":gallery-archive");
        wakeLock.setReferenceCounted(false);
    }

    @Override
    public int onStartCommand(@Nullable Intent intent, int flags, int startId) {
        String action = intent != null ? intent.getAction() : null;
        if (ACTION_PAUSE.equals(action)) {
            runRequested = false;
            store.setPaused();
            notificationManager.notify(NOTIFICATION_ID, buildNotification(false));
            synchronized (workerLock) {
                if (!workerActive) {
                    stopForeground(false);
                    stopSelf(startId);
                }
            }
            return START_NOT_STICKY;
        }
        if (ACTION_START.equals(action)) {
            if (store.getTask() == null) {
                stopSelf(startId);
                return START_NOT_STICKY;
            }
            runRequested = true;
            store.setRunning();
            startForeground(NOTIFICATION_ID, buildNotification(true));
            scheduleWorker();
        }
        return START_NOT_STICKY;
    }

    private void scheduleWorker() {
        synchronized (workerLock) {
            if (workerActive) return;
            workerActive = true;
            executor.execute(this::runArchive);
        }
    }

    private void runArchive() {
        acquireWakeLock();
        try {
            GalleryArchiveTaskStore.Task task = store.getTask();
            if (task == null) throw new IOException(getString(R.string.gallery_archive_no_task));
            UniFile sourceRoot = UniFile.fromUri(this, Uri.parse(task.sourceUri));
            UniFile destinationRoot = UniFile.fromUri(this, Uri.parse(task.destinationUri));
            if (sourceRoot == null || !sourceRoot.isDirectory()) {
                throw new IOException(getString(R.string.gallery_archive_source_unavailable));
            }
            if (destinationRoot == null || !destinationRoot.isDirectory()
                    || !destinationRoot.canWrite()) {
                throw new IOException(getString(R.string.gallery_archive_destination_unavailable));
            }

            while (runRequested) {
                GalleryArchiveTaskStore.GalleryTask gallery = store.nextGallery();
                if (gallery == null) {
                    runRequested = false;
                    store.setCompleted();
                    notificationManager.notify(NOTIFICATION_ID, buildNotification(false));
                    stopForeground(false);
                    stopSelf();
                    return;
                }
                try {
                    archiveGallery(gallery, sourceRoot, destinationRoot);
                    store.markCompleted(gallery.gid);
                } catch (PauseRequestedException error) {
                    throw error;
                } catch (Throwable error) {
                    store.markSkipped(gallery.gid, readableError(error));
                }
                notificationManager.notify(NOTIFICATION_ID, buildNotification(true));
            }
            throw new PauseRequestedException();
        } catch (PauseRequestedException ignored) {
            store.setPaused();
            notificationManager.notify(NOTIFICATION_ID, buildNotification(false));
            stopForeground(false);
            stopSelf();
        } catch (Throwable error) {
            runRequested = false;
            store.setFailed(readableError(error));
            notificationManager.notify(NOTIFICATION_ID, buildNotification(false));
            stopForeground(false);
            stopSelf();
        } finally {
            releaseWakeLock();
            boolean restart;
            synchronized (workerLock) {
                workerActive = false;
                GalleryArchiveTaskStore.Task latest = store.getTask();
                restart = runRequested && latest != null
                        && latest.state == GalleryArchiveTaskStore.TASK_RUNNING;
            }
            if (restart) scheduleWorker();
        }
    }

    private void archiveGallery(GalleryArchiveTaskStore.GalleryTask gallery,
                                UniFile sourceRoot, UniFile destinationRoot) throws Exception {
        ensureRunning();
        UniFile sourceDir = sourceRoot.findFile(gallery.dirname);
        if (sourceDir == null || !sourceDir.isDirectory()) {
            throw new IOException(getString(R.string.gallery_archive_gallery_missing, gallery.gid));
        }
        UniFile[] listed = sourceDir.listFiles();
        if (listed == null) {
            throw new IOException(getString(R.string.gallery_archive_gallery_unreadable, gallery.gid));
        }
        List<UniFile> images = new ArrayList<>();
        for (UniFile file : listed) {
            String name = file.getName();
            if (file.isFile() && name != null && isImageFilename(name)) images.add(file);
        }
        if (images.isEmpty()) {
            throw new IOException(getString(R.string.gallery_archive_gallery_empty, gallery.gid));
        }
        Collections.sort(images, new Comparator<UniFile>() {
            @Override
            public int compare(UniFile left, UniFile right) {
                String leftName = left.getName();
                String rightName = right.getName();
                return (leftName == null ? "" : leftName)
                        .compareTo(rightName == null ? "" : rightName);
            }
        });

        String finalName = archiveName(gallery.gid, gallery.dirname);
        String temporaryName = finalName + ".part";
        UniFile stale = destinationRoot.findFile(temporaryName);
        if (stale != null && !stale.delete()) {
            throw new IOException(getString(R.string.gallery_archive_temp_cleanup_failed,
                    gallery.gid));
        }
        UniFile temporary = destinationRoot.createFileForOverwrite(temporaryName);
        if (temporary == null) {
            throw new IOException(getString(R.string.gallery_archive_create_failed, gallery.gid));
        }
        try (OutputStream raw = temporary.openOutputStream();
             ZipOutputStream zip = new ZipOutputStream(raw)) {
            // JPEG/PNG/WebP are already compressed. Store them without a costly second pass.
            zip.setLevel(Deflater.NO_COMPRESSION);
            byte[] buffer = new byte[COPY_BUFFER_SIZE];
            for (UniFile image : images) {
                ensureRunning();
                String imageName = image.getName();
                if (imageName == null) continue;
                store.setCurrent(gallery.gid, imageName);
                ZipEntry entry = new ZipEntry(imageName);
                entry.setTime(Math.max(0L, image.lastModified()));
                zip.putNextEntry(entry);
                try (InputStream input = image.openInputStream()) {
                    int read;
                    while ((read = input.read(buffer)) != -1) {
                        ensureRunning();
                        zip.write(buffer, 0, read);
                    }
                }
                zip.closeEntry();
            }
            zip.finish();
        } catch (Throwable error) {
            temporary.delete();
            throw error;
        }

        ensureRunning();
        UniFile existing = destinationRoot.findFile(finalName);
        String backupName = finalName + ".old";
        UniFile backup = destinationRoot.findFile(backupName);
        if (backup != null && !backup.delete()) {
            temporary.delete();
            throw new IOException(getString(R.string.gallery_archive_replace_failed, gallery.gid));
        }
        if (existing != null && !existing.renameTo(backupName)) {
            temporary.delete();
            throw new IOException(getString(R.string.gallery_archive_replace_failed, gallery.gid));
        }
        if (!temporary.renameTo(finalName)) {
            // Best-effort rollback. Keep the complete .part if the provider cannot restore the
            // old filename either, so the user still has both valid payloads to recover.
            UniFile movedBackup = destinationRoot.findFile(backupName);
            if (movedBackup != null) movedBackup.renameTo(finalName);
            throw new IOException(getString(R.string.gallery_archive_commit_failed, gallery.gid));
        }
        UniFile committedBackup = destinationRoot.findFile(backupName);
        if (committedBackup != null) committedBackup.delete();
    }

    private void ensureRunning() throws PauseRequestedException {
        if (!runRequested || Thread.currentThread().isInterrupted()) {
            throw new PauseRequestedException();
        }
    }

    private static boolean isImageFilename(String filename) {
        String lower = filename.toLowerCase(Locale.US);
        for (String extension : GalleryProvider2.SUPPORT_IMAGE_EXTENSIONS) {
            if (lower.endsWith(extension)) return true;
        }
        return false;
    }

    private static String archiveName(long gid, String dirname) {
        String safe = dirname.replaceAll("[\\\\/:*?\"<>|\\p{Cntrl}]", "_").trim();
        if (safe.length() > 96) safe = safe.substring(0, 96).trim();
        if (safe.isEmpty()) safe = "gallery";
        String gidPrefix = gid + "-";
        return (safe.startsWith(gidPrefix) ? safe : gidPrefix + safe) + ".zip";
    }

    private static String readableError(Throwable error) {
        String message = error.getMessage();
        return message == null || message.trim().isEmpty()
                ? error.getClass().getSimpleName() : message;
    }

    private android.app.Notification buildNotification(boolean ongoing) {
        GalleryArchiveTaskStore.Task task = store.getTask();
        String content = getString(R.string.gallery_archive_waiting);
        int progress = 0;
        if (task != null) {
            content = getString(R.string.gallery_archive_progress,
                    task.completedGalleries, task.totalGalleries,
                    task.skippedGalleries, task.currentGid);
            if (task.totalGalleries > 0L) {
                progress = (int) Math.min(1000L,
                        (task.completedGalleries + task.skippedGalleries) * 1000L
                                / task.totalGalleries);
            }
        }
        PendingIntent open = PendingIntent.getActivity(this, 0,
                new Intent(this, GalleryArchiveActivity.class), pendingFlags());
        NotificationCompat.Builder builder = new NotificationCompat.Builder(this, channelId)
                .setSmallIcon(android.R.drawable.stat_notify_sync)
                .setContentTitle(getString(R.string.gallery_archive_title))
                .setContentText(content)
                .setContentIntent(open)
                .setOnlyAlertOnce(true)
                .setOngoing(ongoing)
                .setCategory(NotificationCompat.CATEGORY_PROGRESS);
        if (task != null && task.totalGalleries > 0L) {
            builder.setProgress(1000, progress, false);
        } else if (ongoing) {
            builder.setProgress(0, 0, true);
        }
        if (ongoing) {
            PendingIntent pause = PendingIntent.getService(this, 1,
                    new Intent(this, GalleryArchiveService.class).setAction(ACTION_PAUSE),
                    pendingFlags());
            builder.addAction(android.R.drawable.ic_media_pause,
                    getString(R.string.gallery_archive_pause), pause);
        }
        return builder.build();
    }

    private static int pendingFlags() {
        return PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE;
    }

    @SuppressLint("WakelockTimeout")
    private void acquireWakeLock() {
        // This is a user-started, potentially multi-hour archive. It is always released when the
        // worker pauses, completes, fails, or the service is destroyed.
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

    private static final class PauseRequestedException extends InterruptedIOException {}
}
