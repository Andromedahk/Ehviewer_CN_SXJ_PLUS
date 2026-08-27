package com.hippo.ehviewer.ui;

import android.app.Activity;
import android.content.Intent;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.view.MenuItem;
import android.view.View;
import android.view.ViewGroup;
import android.widget.Button;
import android.widget.CheckBox;
import android.widget.ProgressBar;
import android.widget.RadioGroup;
import android.widget.TextView;
import android.widget.Toast;

import androidx.annotation.Nullable;
import androidx.appcompat.app.ActionBar;
import androidx.appcompat.app.AlertDialog;

import com.hippo.ehviewer.EhApplication;
import com.hippo.ehviewer.EhDB;
import com.hippo.ehviewer.R;
import com.hippo.ehviewer.download.DownloadManager;
import com.hippo.ehviewer.migration.StorageMigrationService;
import com.hippo.ehviewer.migration.StorageMigrationTaskStore;
import com.hippo.ehviewer.smb.SmbProfile;
import com.hippo.ehviewer.smb.SmbProfileEditor;
import com.hippo.ehviewer.smb.SmbStorage;
import com.hippo.unifile.UniFile;
import com.hippo.util.IoThreadPoolExecutor;

import java.util.List;

/** Configures and controls persistent bidirectional source-image migration. */
public final class StorageMigrationActivity extends EhActivity {
    private static final int REQUEST_LOCAL_DIRECTORY = 4101;

    private final Handler handler = new Handler(Looper.getMainLooper());
    private final Runnable refreshTask = new Runnable() {
        @Override
        public void run() {
            refreshStatus();
            handler.postDelayed(this, 1000L);
        }
    };

    private StorageMigrationTaskStore store;
    private RadioGroup directionGroup;
    private TextView localPath;
    private TextView nasPath;
    private TextView status;
    private ProgressBar progress;
    private Button start;
    private Button pause;
    private Button resume;
    private Button skip;
    private Button chooseLocal;
    private Button chooseNas;
    private Button openIntegrity;
    private CheckBox autoSkipInvalid;
    private Uri selectedLocalUri;
    @Nullable private String selectedSmbProfile;

    @Override
    protected int getThemeResId(int theme) {
        switch (theme) {
            case com.hippo.ehviewer.Settings.THEME_DARK:
                return R.style.AppTheme_Settings_Dark;
            case com.hippo.ehviewer.Settings.THEME_BLACK:
                return R.style.AppTheme_Settings_Black;
            default:
                return R.style.AppTheme_Settings;
        }
    }

    @Override
    protected void onCreate(@Nullable Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        setContentView(R.layout.activity_storage_migration);
        setTitle(R.string.storage_migration_title);
        ActionBar actionBar = getSupportActionBar();
        if (actionBar != null) actionBar.setDisplayHomeAsUpEnabled(true);

        store = StorageMigrationTaskStore.get(this);
        directionGroup = findViewById(R.id.storage_migration_direction_group);
        localPath = findViewById(R.id.storage_migration_local_path);
        nasPath = findViewById(R.id.storage_migration_nas_path);
        status = findViewById(R.id.storage_migration_status);
        progress = findViewById(R.id.storage_migration_progress);
        start = findViewById(R.id.storage_migration_start);
        pause = findViewById(R.id.storage_migration_pause);
        resume = findViewById(R.id.storage_migration_resume);
        skip = findViewById(R.id.storage_migration_skip);
        autoSkipInvalid = findViewById(R.id.storage_migration_auto_skip_invalid);
        openIntegrity = findViewById(R.id.storage_migration_open_integrity);

        UniFile configuredLocal = com.hippo.ehviewer.Settings.getDownloadLocation();
        selectedLocalUri = configuredLocal != null ? configuredLocal.getUri() : null;
        selectedSmbProfile = com.hippo.ehviewer.Settings.getSourceStorageProfileId();
        StorageMigrationTaskStore.Task existing = store.getTask();
        if (existing != null && existing.state != StorageMigrationTaskStore.TASK_COMPLETED) {
            selectedLocalUri = Uri.parse(existing.localUri);
            selectedSmbProfile = existing.smbProfile;
            autoSkipInvalid.setChecked(existing.autoSkipInvalid);
            directionGroup.check(existing.direction ==
                    StorageMigrationTaskStore.DIRECTION_LOCAL_TO_NAS
                    ? R.id.storage_migration_local_to_nas
                    : R.id.storage_migration_nas_to_local);
        }

        chooseLocal = findViewById(R.id.storage_migration_choose_local);
        chooseNas = findViewById(R.id.storage_migration_choose_nas);
        chooseLocal.setOnClickListener(view -> chooseLocalDirectory());
        chooseNas.setOnClickListener(view -> chooseNasDirectory());
        start.setOnClickListener(view -> confirmStart());
        pause.setOnClickListener(view -> StorageMigrationService.pause(this));
        resume.setOnClickListener(view -> StorageMigrationService.resume(this));
        skip.setOnClickListener(view -> confirmSkip());
        openIntegrity.setOnClickListener(view -> {
            Intent intent = new Intent(this, NasIntegrityActivity.class);
            if (selectedSmbProfile != null) {
                intent.putExtra(NasIntegrityActivity.EXTRA_PROFILE_ID, selectedSmbProfile);
            }
            startActivity(intent);
        });
        updateSelectedPaths();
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

    private void chooseLocalDirectory() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.LOLLIPOP) {
            Toast.makeText(this, R.string.storage_migration_picker_requires_lollipop,
                    Toast.LENGTH_LONG).show();
            return;
        }
        Intent intent = new Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION
                        | Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                        | Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION);
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && selectedLocalUri != null) {
            intent.putExtra("android.provider.extra.INITIAL_URI", selectedLocalUri);
        }
        startActivityForResult(intent, REQUEST_LOCAL_DIRECTORY);
    }

    @Override
    protected void onActivityResult(int requestCode, int resultCode, @Nullable Intent data) {
        super.onActivityResult(requestCode, resultCode, data);
        if (requestCode != REQUEST_LOCAL_DIRECTORY || resultCode != Activity.RESULT_OK
                || data == null || data.getData() == null) return;
        Uri picked = data.getData();
        UniFile current = com.hippo.ehviewer.Settings.getDownloadLocation();
        if (current == null || !current.getUri().equals(picked)) {
            Toast.makeText(this, R.string.storage_migration_local_must_match,
                    Toast.LENGTH_LONG).show();
            return;
        }
        try {
            getContentResolver().takePersistableUriPermission(picked,
                    data.getFlags() & (Intent.FLAG_GRANT_READ_URI_PERMISSION
                            | Intent.FLAG_GRANT_WRITE_URI_PERMISSION));
        } catch (SecurityException ignored) {
        }
        selectedLocalUri = picked;
        updateSelectedPaths();
    }

    private void chooseNasDirectory() {
        SmbProfileEditor.show(this, selectedSmbProfile, profileId -> {
            selectedSmbProfile = profileId;
            updateSelectedPaths();
        });
    }

    private void updateSelectedPaths() {
        localPath.setText(selectedLocalUri == null
                ? getString(R.string.storage_migration_not_selected)
                : selectedLocalUri.toString());
        SmbProfile profile = SmbStorage.profiles().get(selectedSmbProfile);
        if (profile == null) {
            nasPath.setText(R.string.storage_migration_not_selected);
            return;
        }
        StringBuilder path = new StringBuilder("smb://")
                .append(profile.host).append(':').append(profile.port)
                .append('/').append(profile.share);
        if (!profile.basePath.isEmpty()) path.append('/').append(profile.basePath);
        nasPath.setText(path.toString());
        profile.close();
    }

    private void confirmStart() {
        if (!validateSelection()) return;
        new AlertDialog.Builder(this)
                .setTitle(R.string.storage_migration_title)
                .setMessage(R.string.storage_migration_confirm)
                .setNegativeButton(android.R.string.cancel, null)
                .setPositiveButton(android.R.string.ok, (dialog, which) -> createAndStart())
                .show();
    }

    private boolean validateSelection() {
        SmbProfile selectedProfile = selectedSmbProfile == null
                ? null : SmbStorage.profiles().get(selectedSmbProfile);
        if (selectedLocalUri == null || selectedProfile == null) {
            Toast.makeText(this, R.string.storage_migration_select_both,
                    Toast.LENGTH_LONG).show();
            return false;
        }
        selectedProfile.close();
        UniFile configured = com.hippo.ehviewer.Settings.getDownloadLocation();
        if (configured == null || !configured.getUri().equals(selectedLocalUri)) {
            Toast.makeText(this, R.string.storage_migration_local_must_match,
                    Toast.LENGTH_LONG).show();
            return false;
        }
        return true;
    }

    private void createAndStart() {
        DownloadManager manager = EhApplication.getDownloadManager(this);
        manager.stopAllDownload();
        start.setEnabled(false);
        status.setText(R.string.storage_migration_preparing);
        int direction = directionGroup.getCheckedRadioButtonId()
                == R.id.storage_migration_nas_to_local
                ? StorageMigrationTaskStore.DIRECTION_NAS_TO_LOCAL
                : StorageMigrationTaskStore.DIRECTION_LOCAL_TO_NAS;
        String localUri = selectedLocalUri.toString();
        String profile = selectedSmbProfile;
        boolean shouldAutoSkipInvalid = autoSkipInvalid.isChecked();
        IoThreadPoolExecutor.Companion.getInstance().execute(() -> {
            List<com.hippo.ehviewer.dao.DownloadDirname> bindings =
                    EhDB.getFinishedDownloadStorageBindings();
            int count = store.createTask(direction, localUri, profile,
                    shouldAutoSkipInvalid, bindings);
            runOnUiThread(() -> {
                if (count == 0) {
                    store.setTaskState(StorageMigrationTaskStore.TASK_FAILED,
                            getString(R.string.storage_migration_no_galleries));
                    Toast.makeText(this, R.string.storage_migration_no_galleries,
                            Toast.LENGTH_LONG).show();
                    refreshStatus();
                } else {
                    StorageMigrationService.start(this);
                }
            });
        });
    }

    private void refreshStatus() {
        StorageMigrationTaskStore.Task task = store.getTask();
        if (task == null) {
            status.setText(R.string.storage_migration_waiting);
            progress.setProgress(0);
            setButtons(true, false, false, false);
            return;
        }
        long processedGalleries = task.completedGalleries + task.skippedGalleries;
        if (task.totalFiles > 0) {
            progress.setProgress((int) Math.min(1000L,
                    task.copiedFiles * 1000L / task.totalFiles));
        } else if (task.totalGalleries > 0) {
            progress.setProgress((int) Math.min(1000L,
                    processedGalleries * 1000L / task.totalGalleries));
        } else {
            progress.setProgress(0);
        }
        String base = getString(R.string.storage_migration_detailed_progress,
                task.completedGalleries, task.totalGalleries,
                task.skippedGalleries, task.copiedFiles, task.totalFiles, task.currentGid,
                task.currentFile == null ? "-" : task.currentFile);
        if (task.state == StorageMigrationTaskStore.TASK_PAUSED) {
            base = getString(R.string.storage_migration_paused) + "\n" + base;
            setButtons(false, false, true, false);
        } else if (task.state == StorageMigrationTaskStore.TASK_FAILED) {
            base = getString(R.string.storage_migration_failed_short,
                    task.error == null ? "" : task.error) + "\n" + base;
            setButtons(true, false, true, store.getSkippableFailedGalleryId() > 0L);
        } else if (task.state == StorageMigrationTaskStore.TASK_COMPLETED) {
            base = getString(R.string.storage_migration_completed) + "\n" + base;
            setButtons(true, false, false, false);
        } else {
            // Resume is also visible for RUNNING, so a process-killed foreground service can be
            // reattached without first toggling the persistent task to paused.
            setButtons(false, true, true, false);
        }
        status.setText(base);
    }

    private void confirmSkip() {
        StorageMigrationTaskStore.Task task = store.getTask();
        long gid = store.getSkippableFailedGalleryId();
        if (task == null || task.state != StorageMigrationTaskStore.TASK_FAILED || gid <= 0L) {
            Toast.makeText(this, R.string.storage_migration_skip_unavailable,
                    Toast.LENGTH_LONG).show();
            return;
        }
        String reason = task.error == null ? "-" : task.error;
        new AlertDialog.Builder(this)
                .setTitle(R.string.storage_migration_skip)
                .setMessage(getString(R.string.storage_migration_skip_confirm, gid, reason))
                .setNegativeButton(android.R.string.cancel, null)
                .setPositiveButton(R.string.storage_migration_skip, (dialog, which) -> {
                    skip.setEnabled(false);
                    IoThreadPoolExecutor.Companion.getInstance().execute(() -> {
                        boolean skipped = store.skipCurrentFailedGallery();
                        runOnUiThread(() -> {
                            if (skipped) {
                                StorageMigrationService.resume(this);
                            } else {
                                Toast.makeText(this,
                                        R.string.storage_migration_skip_unavailable,
                                        Toast.LENGTH_LONG).show();
                                refreshStatus();
                            }
                        });
                    });
                })
                .show();
    }

    private void setButtons(boolean showStart, boolean showPause, boolean showResume,
                            boolean showSkip) {
        start.setVisibility(showStart ? View.VISIBLE : View.GONE);
        start.setEnabled(showStart);
        pause.setVisibility(showPause ? View.VISIBLE : View.GONE);
        resume.setVisibility(showResume ? View.VISIBLE : View.GONE);
        skip.setVisibility(showSkip ? View.VISIBLE : View.GONE);
        skip.setEnabled(showSkip);
        setEnabledRecursively(directionGroup, showStart);
        chooseLocal.setEnabled(showStart);
        chooseNas.setEnabled(showStart);
        autoSkipInvalid.setEnabled(showStart);
        openIntegrity.setEnabled(!showPause);
    }

    private static void setEnabledRecursively(View view, boolean enabled) {
        view.setEnabled(enabled);
        if (!(view instanceof ViewGroup)) return;
        ViewGroup group = (ViewGroup) view;
        for (int i = 0; i < group.getChildCount(); i++) {
            setEnabledRecursively(group.getChildAt(i), enabled);
        }
    }

    @Override
    public boolean onOptionsItemSelected(MenuItem item) {
        if (item.getItemId() == android.R.id.home) {
            getOnBackPressedDispatcher().onBackPressed();
            return true;
        }
        return super.onOptionsItemSelected(item);
    }
}
