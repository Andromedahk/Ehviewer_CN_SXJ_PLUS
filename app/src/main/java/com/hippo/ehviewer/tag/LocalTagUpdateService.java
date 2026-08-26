package com.hippo.ehviewer.tag;

import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.Context;
import android.content.Intent;
import android.os.Build;
import android.os.IBinder;
import android.os.PowerManager;

import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.core.app.NotificationCompat;
import androidx.core.content.ContextCompat;

import com.hippo.ehviewer.EhApplication;
import com.hippo.ehviewer.R;
import com.hippo.ehviewer.client.EhEngine;
import com.hippo.ehviewer.client.data.GalleryInfo;
import com.hippo.ehviewer.client.exception.CancelledException;
import com.hippo.ehviewer.ui.LocalTagUpdateActivity;

import java.io.IOException;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

import okhttp3.Call;
import okhttp3.OkHttpClient;

/** Foreground worker that refreshes downloaded-gallery tags without touching source storage. */
public final class LocalTagUpdateService extends Service {
    public static final String ACTION_START = "com.hippo.ehviewer.action.START_LOCAL_TAG_UPDATE";
    public static final String ACTION_RESUME = "com.hippo.ehviewer.action.RESUME_LOCAL_TAG_UPDATE";
    public static final String ACTION_PAUSE = "com.hippo.ehviewer.action.PAUSE_LOCAL_TAG_UPDATE";
    public static final String ACTION_TERMINATE =
            "com.hippo.ehviewer.action.TERMINATE_LOCAL_TAG_UPDATE";

    private static final int CONTROL_RUNNING = 1;
    private static final int CONTROL_PAUSED = 2;
    private static final int CONTROL_TERMINATED = 3;
    private static final int NOTIFICATION_ID = 0x45544147;
    private static final int API_BATCH_SIZE = 25;
    private static final int API_BURST_SIZE = 4;
    private static final long API_BURST_PAUSE_MS = 5000L;

    private final Object workerLock = new Object();
    private final ExecutorService executor = Executors.newSingleThreadExecutor();
    private volatile int control = CONTROL_PAUSED;
    @Nullable private volatile Call currentCall;
    private boolean workerActive;
    private LocalTagUpdateTaskStore store;
    private NotificationManager notificationManager;
    private String channelId;
    @Nullable private PowerManager.WakeLock wakeLock;

    public static void start(@NonNull Context context) {
        ContextCompat.startForegroundService(context, new Intent(context,
                LocalTagUpdateService.class).setAction(ACTION_START));
    }

    public static void resume(@NonNull Context context) {
        ContextCompat.startForegroundService(context, new Intent(context,
                LocalTagUpdateService.class).setAction(ACTION_RESUME));
    }

    public static void pause(@NonNull Context context) {
        context.startService(new Intent(context, LocalTagUpdateService.class)
                .setAction(ACTION_PAUSE));
    }

    public static void terminate(@NonNull Context context) {
        context.startService(new Intent(context, LocalTagUpdateService.class)
                .setAction(ACTION_TERMINATE));
    }

    @Override
    public void onCreate() {
        super.onCreate();
        store = LocalTagUpdateTaskStore.get(this);
        notificationManager = (NotificationManager) getSystemService(NOTIFICATION_SERVICE);
        channelId = getPackageName() + ".local_tag_update";
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            NotificationChannel channel = new NotificationChannel(channelId,
                    getString(R.string.local_tag_update_title), NotificationManager.IMPORTANCE_LOW);
            notificationManager.createNotificationChannel(channel);
        }
        PowerManager powerManager = (PowerManager) getSystemService(POWER_SERVICE);
        wakeLock = powerManager.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK,
                getPackageName() + ":local-tag-update");
        wakeLock.setReferenceCounted(false);
    }

    @Override
    public int onStartCommand(@Nullable Intent intent, int flags, int startId) {
        String action = intent != null ? intent.getAction() : null;
        if (ACTION_PAUSE.equals(action) || ACTION_TERMINATE.equals(action)) {
            boolean terminate = ACTION_TERMINATE.equals(action);
            control = terminate ? CONTROL_TERMINATED : CONTROL_PAUSED;
            store.setState(terminate ? LocalTagUpdateTaskStore.STATE_TERMINATED
                    : LocalTagUpdateTaskStore.STATE_PAUSED, null);
            cancelCurrentCall();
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
            control = CONTROL_RUNNING;
            store.setState(LocalTagUpdateTaskStore.STATE_RUNNING, null);
            startForeground(NOTIFICATION_ID, buildNotification(true));
            scheduleWorker();
        }
        return START_NOT_STICKY;
    }

    private void scheduleWorker() {
        synchronized (workerLock) {
            if (workerActive) return;
            workerActive = true;
            executor.execute(this::runUpdate);
        }
    }

    private void runUpdate() {
        acquireWakeLock();
        try {
            OkHttpClient client = EhApplication.getOkHttpClient(this);
            int requestsInBurst = 0;
            while (control == CONTROL_RUNNING) {
                List<LocalTagUpdateTaskStore.Item> items = store.nextItems(API_BATCH_SIZE);
                if (items.isEmpty()) {
                    control = CONTROL_PAUSED;
                    store.setState(LocalTagUpdateTaskStore.STATE_COMPLETED, null);
                    notificationManager.notify(NOTIFICATION_ID, buildNotification(false));
                    stopForeground(false);
                    stopSelf();
                    return;
                }
                store.setCurrent(items.get(0).gid);
                boolean requested = updateBatch(client, items);
                notificationManager.notify(NOTIFICATION_ID, buildNotification(true));
                if (requested && ++requestsInBurst >= API_BURST_SIZE) {
                    waitWhileRunning(API_BURST_PAUSE_MS);
                    requestsInBurst = 0;
                }
            }
        } catch (CancelledException ignored) {
            finishControlledStop();
        } catch (Throwable error) {
            if (control != CONTROL_RUNNING) {
                finishControlledStop();
            } else {
                control = CONTROL_PAUSED;
                String message = error.getMessage();
                if (message == null || message.trim().isEmpty()) {
                    message = error.getClass().getSimpleName();
                }
                store.setState(LocalTagUpdateTaskStore.STATE_FAILED, message);
                notificationManager.notify(NOTIFICATION_ID, buildNotification(false));
                stopForeground(false);
                stopSelf();
            }
        } finally {
            currentCall = null;
            releaseWakeLock();
            boolean restart;
            synchronized (workerLock) {
                workerActive = false;
                LocalTagUpdateTaskStore.Task task = store.getTask();
                restart = control == CONTROL_RUNNING && task != null
                        && task.state == LocalTagUpdateTaskStore.STATE_RUNNING;
            }
            if (restart) scheduleWorker();
        }
    }

    private boolean updateBatch(OkHttpClient client,
                                List<LocalTagUpdateTaskStore.Item> items) throws Throwable {
        List<GalleryInfo> request = new ArrayList<>(items.size());
        Map<Long, GalleryInfo> byGid = new HashMap<>();
        for (LocalTagUpdateTaskStore.Item item : items) {
            if (item.token == null || item.token.trim().isEmpty()) continue;
            GalleryInfo info = new GalleryInfo();
            info.gid = item.gid;
            info.token = item.token;
            request.add(info);
            byGid.put(item.gid, info);
        }

        Map<Long, String> errors = new HashMap<>();
        if (!request.isEmpty()) {
            errors = EhEngine.getGalleryTagMetadataBatch(client, request, call -> {
                currentCall = call;
                checkRunning();
            });
            currentCall = null;
        }

        for (LocalTagUpdateTaskStore.Item item : items) {
            checkRunning();
            boolean statusTagged = false;
            String error = item.token == null || item.token.trim().isEmpty()
                    ? "missing gallery token" : errors.get(item.gid);
            GalleryInfo info = byGid.get(item.gid);
            if (error == null && (info == null || info.simpleTags == null)) {
                error = "No metadata returned for this gallery";
            }
            if (error == null && info.simpleTags.length == 0) {
                error = "Gallery API returned no tags";
            }
            if (error != null) {
                writeStatus(item.gid, error);
                statusTagged = true;
            } else if (!LocalGalleryTagStore.writeApiTagsNow(info)) {
                throw new IOException("Unable to save tags for " + item.gid);
            }
            checkRunning();
            store.completeItem(item, statusTagged);
        }
        return !request.isEmpty();
    }

    private void writeStatus(long gid, @Nullable String prompt) throws IOException {
        if (!LocalGalleryTagStore.writeStatusNow(gid,
                prompt == null ? "unknown gallery response" : prompt)) {
            throw new IOException("Unable to write status tag for " + gid);
        }
    }

    private void checkRunning() throws CancelledException {
        if (control != CONTROL_RUNNING || Thread.currentThread().isInterrupted()) {
            Call call = currentCall;
            if (call != null) call.cancel();
            throw new CancelledException();
        }
    }

    private void waitWhileRunning(long durationMs) throws CancelledException {
        long end = android.os.SystemClock.elapsedRealtime() + durationMs;
        while (true) {
            checkRunning();
            long remaining = end - android.os.SystemClock.elapsedRealtime();
            if (remaining <= 0L) return;
            try {
                Thread.sleep(Math.min(200L, remaining));
            } catch (InterruptedException error) {
                Thread.currentThread().interrupt();
                throw new CancelledException();
            }
        }
    }

    private void cancelCurrentCall() {
        Call call = currentCall;
        if (call != null) call.cancel();
    }

    private void finishControlledStop() {
        int state = control == CONTROL_TERMINATED
                ? LocalTagUpdateTaskStore.STATE_TERMINATED
                : LocalTagUpdateTaskStore.STATE_PAUSED;
        store.setState(state, null);
        notificationManager.notify(NOTIFICATION_ID, buildNotification(false));
        stopForeground(false);
        stopSelf();
    }

    private android.app.Notification buildNotification(boolean ongoing) {
        LocalTagUpdateTaskStore.Task task = store.getTask();
        long completed = task != null ? task.completed : 0L;
        long total = task != null ? task.total : 0L;
        String content = getString(R.string.local_tag_update_progress, completed, total,
                task != null ? task.currentGid : 0L);
        if (task != null) {
            if (task.state == LocalTagUpdateTaskStore.STATE_PAUSED) {
                content = getString(R.string.local_tag_update_paused);
            } else if (task.state == LocalTagUpdateTaskStore.STATE_FAILED) {
                content = getString(R.string.local_tag_update_failed,
                        task.error == null ? "" : task.error);
            } else if (task.state == LocalTagUpdateTaskStore.STATE_COMPLETED) {
                content = getString(R.string.local_tag_update_completed);
            } else if (task.state == LocalTagUpdateTaskStore.STATE_TERMINATED) {
                content = getString(R.string.local_tag_update_terminated);
            }
        }
        PendingIntent open = PendingIntent.getActivity(this, 0,
                new Intent(this, LocalTagUpdateActivity.class), pendingFlags());
        NotificationCompat.Builder builder = new NotificationCompat.Builder(this, channelId)
                .setSmallIcon(android.R.drawable.stat_notify_sync)
                .setContentTitle(getString(R.string.local_tag_update_title))
                .setContentText(content)
                .setContentIntent(open)
                .setOnlyAlertOnce(true)
                .setOngoing(ongoing)
                .setCategory(NotificationCompat.CATEGORY_PROGRESS);
        if (total > 0) {
            builder.setProgress(1000, (int) Math.min(1000L, completed * 1000L / total), false);
        } else if (ongoing) {
            builder.setProgress(0, 0, true);
        }
        if (ongoing) {
            PendingIntent pause = PendingIntent.getService(this, 1,
                    new Intent(this, LocalTagUpdateService.class).setAction(ACTION_PAUSE),
                    pendingFlags());
            builder.addAction(R.drawable.ic_pause_x24,
                    getString(R.string.local_tag_update_pause), pause);
            PendingIntent terminate = PendingIntent.getService(this, 3,
                    new Intent(this, LocalTagUpdateService.class).setAction(ACTION_TERMINATE),
                    pendingFlags());
            builder.addAction(android.R.drawable.ic_menu_close_clear_cancel,
                    getString(R.string.local_tag_update_terminate), terminate);
        } else if (task != null && (task.state == LocalTagUpdateTaskStore.STATE_PAUSED
                || task.state == LocalTagUpdateTaskStore.STATE_FAILED)) {
            Intent resumeIntent = new Intent(this, LocalTagUpdateService.class)
                    .setAction(ACTION_RESUME);
            PendingIntent resume = Build.VERSION.SDK_INT >= Build.VERSION_CODES.O
                    ? PendingIntent.getForegroundService(this, 2, resumeIntent, pendingFlags())
                    : PendingIntent.getService(this, 2, resumeIntent, pendingFlags());
            builder.addAction(R.drawable.v_play_dark_x24,
                    getString(R.string.local_tag_update_resume), resume);
        }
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
        cancelCurrentCall();
        executor.shutdownNow();
        releaseWakeLock();
        super.onDestroy();
    }

    @Nullable
    @Override
    public IBinder onBind(Intent intent) {
        return null;
    }
}
