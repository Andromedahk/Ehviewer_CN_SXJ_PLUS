package com.hippo.ehviewer.ui;

import android.annotation.SuppressLint;
import android.app.Activity;
import android.content.Intent;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.view.MenuItem;
import android.widget.Button;
import android.widget.ProgressBar;
import android.widget.TextView;
import android.widget.Toast;

import androidx.annotation.Nullable;
import androidx.appcompat.app.ActionBar;
import androidx.appcompat.app.AlertDialog;

import com.hippo.ehviewer.EhDB;
import com.hippo.ehviewer.R;
import com.hippo.ehviewer.Settings;
import com.hippo.ehviewer.archive.GalleryArchiveService;
import com.hippo.ehviewer.archive.GalleryArchiveTaskStore;
import com.hippo.unifile.UniFile;
import com.hippo.util.IoThreadPoolExecutor;

import java.util.List;

/** Selects an archive folder and controls the persistent gallery-level ZIP task. */
public final class GalleryArchiveActivity extends EhActivity {
    private static final int REQUEST_DESTINATION = 4301;

    private final Handler handler = new Handler(Looper.getMainLooper());
    private final Runnable refreshTask = new Runnable() {
        @Override
        public void run() {
            refreshStatus();
            handler.postDelayed(this, 1000L);
        }
    };

    private GalleryArchiveTaskStore store;
    private TextView destinationPath;
    private TextView status;
    private ProgressBar progress;
    private Button choose;
    private Button start;
    private Button pause;
    private Button resume;
    @Nullable private Uri selectedDestination;

    @Override
    protected int getThemeResId(int theme) {
        switch (theme) {
            case Settings.THEME_DARK:
                return R.style.AppTheme_Settings_Dark;
            case Settings.THEME_BLACK:
                return R.style.AppTheme_Settings_Black;
            default:
                return R.style.AppTheme_Settings;
        }
    }

    @Override
    protected void onCreate(@Nullable Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        setContentView(R.layout.activity_gallery_archive);
        setTitle(R.string.gallery_archive_title);
        ActionBar actionBar = getSupportActionBar();
        if (actionBar != null) actionBar.setDisplayHomeAsUpEnabled(true);

        store = GalleryArchiveTaskStore.get(this);
        destinationPath = findViewById(R.id.gallery_archive_destination_path);
        status = findViewById(R.id.gallery_archive_status);
        progress = findViewById(R.id.gallery_archive_progress_bar);
        choose = findViewById(R.id.gallery_archive_choose_destination);
        start = findViewById(R.id.gallery_archive_start);
        pause = findViewById(R.id.gallery_archive_pause);
        resume = findViewById(R.id.gallery_archive_resume);

        GalleryArchiveTaskStore.Task existing = store.getTask();
        if (existing != null && existing.destinationUri != null) {
            selectedDestination = Uri.parse(existing.destinationUri);
        }
        choose.setOnClickListener(view -> chooseDestination());
        start.setOnClickListener(view -> confirmStart());
        pause.setOnClickListener(view -> GalleryArchiveService.pause(this));
        resume.setOnClickListener(view -> GalleryArchiveService.start(this));
        updateDestinationPath();
        refreshStatus();
    }

    @Override
    protected void onResume() {
        super.onResume();
        handler.removeCallbacks(refreshTask);
        handler.post(refreshTask);
    }

    @Override
    protected void onPause() {
        handler.removeCallbacks(refreshTask);
        super.onPause();
    }

    private void chooseDestination() {
        Intent intent = new Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION
                        | Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                        | Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION);
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && selectedDestination != null) {
            intent.putExtra("android.provider.extra.INITIAL_URI", selectedDestination);
        }
        startActivityForResult(intent, REQUEST_DESTINATION);
    }

    @Override
    @SuppressLint("WrongConstant")
    protected void onActivityResult(int requestCode, int resultCode, @Nullable Intent data) {
        super.onActivityResult(requestCode, resultCode, data);
        if (requestCode != REQUEST_DESTINATION || resultCode != Activity.RESULT_OK
                || data == null || data.getData() == null) return;
        Uri picked = data.getData();
        try {
            getContentResolver().takePersistableUriPermission(picked,
                    data.getFlags() & (Intent.FLAG_GRANT_READ_URI_PERMISSION
                            | Intent.FLAG_GRANT_WRITE_URI_PERMISSION));
        } catch (SecurityException ignored) {
        }
        UniFile destination = UniFile.fromUri(this, picked);
        if (destination == null || !destination.isDirectory() || !destination.canWrite()) {
            Toast.makeText(this, R.string.gallery_archive_destination_unavailable,
                    Toast.LENGTH_LONG).show();
            return;
        }
        selectedDestination = picked;
        updateDestinationPath();
    }

    private void updateDestinationPath() {
        destinationPath.setText(selectedDestination == null
                ? getString(R.string.gallery_archive_not_selected)
                : selectedDestination.toString());
    }

    private void confirmStart() {
        if (selectedDestination == null) {
            Toast.makeText(this, R.string.gallery_archive_select_destination,
                    Toast.LENGTH_LONG).show();
            return;
        }
        UniFile source = Settings.getDownloadLocation();
        UniFile destination = UniFile.fromUri(this, selectedDestination);
        if (source == null || !source.isDirectory()) {
            Toast.makeText(this, R.string.gallery_archive_source_unavailable,
                    Toast.LENGTH_LONG).show();
            return;
        }
        if (destination == null || !destination.isDirectory() || !destination.canWrite()) {
            Toast.makeText(this, R.string.gallery_archive_destination_unavailable,
                    Toast.LENGTH_LONG).show();
            return;
        }
        new AlertDialog.Builder(this)
                .setTitle(R.string.gallery_archive_title)
                .setMessage(R.string.gallery_archive_confirm)
                .setNegativeButton(android.R.string.cancel, null)
                .setPositiveButton(android.R.string.ok,
                        (dialog, which) -> createAndStart(source.getUri(), selectedDestination))
                .show();
    }

    private void createAndStart(Uri source, Uri destination) {
        start.setEnabled(false);
        status.setText(R.string.gallery_archive_preparing);
        IoThreadPoolExecutor.Companion.getInstance().execute(() -> {
            List<com.hippo.ehviewer.dao.DownloadDirname> bindings =
                    EhDB.getFinishedDownloadStorageBindings();
            int count = store.createTask(source.toString(), destination.toString(), bindings);
            runOnUiThread(() -> {
                if (count == 0) {
                    store.setFailed(getString(R.string.gallery_archive_no_galleries));
                    Toast.makeText(this, R.string.gallery_archive_no_galleries,
                            Toast.LENGTH_LONG).show();
                    refreshStatus();
                } else {
                    GalleryArchiveService.start(this);
                }
            });
        });
    }

    private void refreshStatus() {
        GalleryArchiveTaskStore.Task task = store.getTask();
        if (task == null) {
            status.setText(R.string.gallery_archive_waiting);
            progress.setProgress(0);
            setButtons(true, true, false, false);
            return;
        }
        long processed = task.completedGalleries + task.skippedGalleries;
        progress.setProgress(task.totalGalleries == 0L ? 0
                : (int) Math.min(1000L, processed * 1000L / task.totalGalleries));
        String detail = getString(R.string.gallery_archive_detail,
                task.completedGalleries, task.totalGalleries, task.skippedGalleries,
                task.currentGid, task.currentFile == null ? "-" : task.currentFile);
        if (task.state == GalleryArchiveTaskStore.TASK_RUNNING) {
            status.setText(getString(R.string.gallery_archive_status_with_detail,
                    getString(R.string.gallery_archive_running), detail));
            setButtons(false, false, true, false);
        } else if (task.state == GalleryArchiveTaskStore.TASK_PAUSED) {
            status.setText(getString(R.string.gallery_archive_status_with_detail,
                    getString(R.string.gallery_archive_paused), detail));
            setButtons(true, true, false, true);
        } else if (task.state == GalleryArchiveTaskStore.TASK_FAILED) {
            status.setText(getString(R.string.gallery_archive_status_with_detail,
                    getString(R.string.gallery_archive_failed,
                            task.error == null ? "-" : task.error), detail));
            setButtons(true, true, false, true);
        } else {
            String completed = getString(R.string.gallery_archive_completed,
                    task.completedGalleries, task.skippedGalleries);
            if (task.error != null && task.skippedGalleries > 0L) {
                completed = getString(R.string.gallery_archive_status_with_detail, completed,
                        getString(R.string.gallery_archive_last_skip, task.error));
            }
            status.setText(getString(R.string.gallery_archive_status_with_detail,
                    completed, detail));
            setButtons(true, true, false, false);
        }
    }

    private void setButtons(boolean chooseEnabled, boolean startEnabled,
                            boolean pauseEnabled, boolean resumeEnabled) {
        choose.setEnabled(chooseEnabled);
        start.setEnabled(startEnabled);
        pause.setEnabled(pauseEnabled);
        resume.setEnabled(resumeEnabled);
    }

    @Override
    public boolean onOptionsItemSelected(MenuItem item) {
        if (item.getItemId() == android.R.id.home) {
            finish();
            return true;
        }
        return super.onOptionsItemSelected(item);
    }
}
