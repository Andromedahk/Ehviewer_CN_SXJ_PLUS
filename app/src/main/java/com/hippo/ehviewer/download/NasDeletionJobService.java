package com.hippo.ehviewer.download;

import android.app.job.JobInfo;
import android.app.job.JobParameters;
import android.app.job.JobScheduler;
import android.app.job.JobService;
import android.content.ComponentName;
import android.content.Context;
import android.text.TextUtils;
import android.util.Log;

import androidx.annotation.NonNull;
import androidx.annotation.Nullable;

import com.hippo.util.ExceptionUtils;

import java.util.List;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/** Network-constrained system job that drains the durable NAS deletion queue. */
public final class NasDeletionJobService extends JobService {
    private static final String TAG = "NasDeletionJob";
    private static final int JOB_ID = 0x4e44454c;
    private static final int BATCH_SIZE = 256;
    private static final long RETRY_BACKOFF_MS = 30_000L;

    private final ExecutorService executor = Executors.newSingleThreadExecutor();
    private volatile boolean stopRequested;

    public static void scheduleIfNeeded(@NonNull Context context) {
        try {
            if (NasDeletionTaskStore.get(context).count() == 0) return;
            JobScheduler scheduler =
                    (JobScheduler) context.getSystemService(JOB_SCHEDULER_SERVICE);
            if (scheduler == null) return;
            for (JobInfo pending : scheduler.getAllPendingJobs()) {
                if (pending.getId() == JOB_ID) return;
            }
            JobInfo job = new JobInfo.Builder(JOB_ID,
                    new ComponentName(context, NasDeletionJobService.class))
                    .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
                    .setPersisted(true)
                    .setBackoffCriteria(RETRY_BACKOFF_MS, JobInfo.BACKOFF_POLICY_EXPONENTIAL)
                    .build();
            scheduler.schedule(job);
        } catch (Throwable error) {
            ExceptionUtils.throwIfFatal(error);
            Log.w(TAG, "Cannot schedule NAS deletion job", error);
        }
    }

    /** Cancels scheduler backoff and immediately requests another network-constrained attempt. */
    public static void retryNow(@NonNull Context context) {
        try {
            JobScheduler scheduler =
                    (JobScheduler) context.getSystemService(JOB_SCHEDULER_SERVICE);
            if (scheduler != null) scheduler.cancel(JOB_ID);
        } catch (Throwable error) {
            ExceptionUtils.throwIfFatal(error);
            Log.w(TAG, "Cannot cancel prior NAS deletion job", error);
        }
        scheduleIfNeeded(context);
    }

    public static boolean enqueue(@NonNull Context context, long gid, @Nullable String title,
                                  @NonNull String profileId, @NonNull String dirname) {
        boolean queued = NasDeletionTaskStore.get(context).enqueue(
                gid, title, profileId, dirname);
        if (queued) scheduleIfNeeded(context);
        return queued;
    }

    @Override
    public boolean onStartJob(JobParameters params) {
        stopRequested = false;
        executor.execute(() -> drain(params));
        return true;
    }

    private void drain(JobParameters params) {
        try {
            NasDeletionTaskStore store = NasDeletionTaskStore.get(this);
            List<NasDeletionTaskStore.Task> tasks = store.getTasks(BATCH_SIZE);
            for (NasDeletionTaskStore.Task task : tasks) {
                if (stopRequested) return;
                try {
                    NasTrash.moveGallery(this, task.profileId, task.dirname,
                            task.gid, task.createdAt);
                    // A missing source is complete: it was already moved or removed manually.
                    store.complete(task.id);
                } catch (Throwable error) {
                    ExceptionUtils.throwIfFatal(error);
                    String message = error.getMessage();
                    if (TextUtils.isEmpty(message)) message = error.getClass().getSimpleName();
                    store.fail(task.id, message);
                }
            }
            if (!stopRequested) jobFinished(params, store.count() > 0);
        } catch (Throwable error) {
            ExceptionUtils.throwIfFatal(error);
            Log.w(TAG, "NAS deletion job failed", error);
            if (!stopRequested) jobFinished(params, true);
        }
    }

    @Override
    public boolean onStopJob(JobParameters params) {
        stopRequested = true;
        return true;
    }

    @Override
    public void onDestroy() {
        stopRequested = true;
        executor.shutdownNow();
        super.onDestroy();
    }
}
