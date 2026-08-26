package com.hippo.ehviewer.ui;

import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.view.MenuItem;
import android.view.View;
import android.widget.Button;
import android.widget.ProgressBar;
import android.widget.TextView;
import android.widget.Toast;

import androidx.annotation.Nullable;
import androidx.appcompat.app.ActionBar;
import androidx.appcompat.app.AlertDialog;

import com.hippo.ehviewer.EhDB;
import com.hippo.ehviewer.R;
import com.hippo.ehviewer.dao.DownloadInfo;
import com.hippo.ehviewer.tag.LocalTagUpdateService;
import com.hippo.ehviewer.tag.LocalTagUpdateTaskStore;
import com.hippo.util.IoThreadPoolExecutor;

import java.util.List;

/** Controls persistent batch refresh of local tags for downloaded galleries. */
public final class LocalTagUpdateActivity extends EhActivity {
    private final Handler handler = new Handler(Looper.getMainLooper());
    private final Runnable refresh = new Runnable() {
        @Override
        public void run() {
            refreshStatus();
            handler.postDelayed(this, 1000L);
        }
    };

    private LocalTagUpdateTaskStore store;
    private TextView status;
    private ProgressBar progress;
    private Button updateAll;
    private Button updateMissing;
    private Button resume;
    private Button pause;
    private Button terminate;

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
        setContentView(R.layout.activity_local_tag_update);
        setTitle(R.string.local_tag_update_title);
        ActionBar actionBar = getSupportActionBar();
        if (actionBar != null) actionBar.setDisplayHomeAsUpEnabled(true);
        store = LocalTagUpdateTaskStore.get(this);
        status = findViewById(R.id.local_tag_update_status);
        progress = findViewById(R.id.local_tag_update_progress);
        updateAll = findViewById(R.id.local_tag_update_all);
        updateMissing = findViewById(R.id.local_tag_update_missing);
        resume = findViewById(R.id.local_tag_update_resume);
        pause = findViewById(R.id.local_tag_update_pause);
        terminate = findViewById(R.id.local_tag_update_terminate);
        updateAll.setOnClickListener(view -> confirmCreate(LocalTagUpdateTaskStore.MODE_ALL));
        updateMissing.setOnClickListener(view ->
                confirmCreate(LocalTagUpdateTaskStore.MODE_MISSING_ONLY));
        resume.setOnClickListener(view -> LocalTagUpdateService.resume(this));
        pause.setOnClickListener(view -> LocalTagUpdateService.pause(this));
        terminate.setOnClickListener(view -> confirmTerminate());
        refreshStatus();
    }

    @Override
    protected void onResume() {
        super.onResume();
        handler.removeCallbacks(refresh);
        handler.post(refresh);
    }

    @Override
    protected void onPause() {
        handler.removeCallbacks(refresh);
        super.onPause();
    }

    private void confirmCreate(int mode) {
        int message = mode == LocalTagUpdateTaskStore.MODE_ALL
                ? R.string.local_tag_update_confirm_all
                : R.string.local_tag_update_confirm_missing;
        new AlertDialog.Builder(this)
                .setTitle(R.string.local_tag_update_title)
                .setMessage(message)
                .setNegativeButton(android.R.string.cancel, null)
                .setPositiveButton(android.R.string.ok, (dialog, which) -> createTask(mode))
                .show();
    }

    private void createTask(int mode) {
        setPlanning(true);
        status.setText(R.string.local_tag_update_preparing);
        IoThreadPoolExecutor.Companion.getInstance().execute(() -> {
            List<DownloadInfo> downloads = EhDB.getAllDownloadInfo();
            int count = store.createTask(mode, downloads);
            runOnUiThread(() -> {
                setPlanning(false);
                if (count == 0) {
                    store.setState(LocalTagUpdateTaskStore.STATE_COMPLETED, null);
                    Toast.makeText(this, R.string.local_tag_update_nothing,
                            Toast.LENGTH_LONG).show();
                    refreshStatus();
                } else {
                    LocalTagUpdateService.start(this);
                }
            });
        });
    }

    private void confirmTerminate() {
        new AlertDialog.Builder(this)
                .setTitle(R.string.local_tag_update_terminate)
                .setMessage(R.string.local_tag_update_confirm_terminate)
                .setNegativeButton(android.R.string.cancel, null)
                .setPositiveButton(android.R.string.ok,
                        (dialog, which) -> LocalTagUpdateService.terminate(this))
                .show();
    }

    private void setPlanning(boolean planning) {
        updateAll.setEnabled(!planning);
        updateMissing.setEnabled(!planning);
        resume.setEnabled(!planning);
        pause.setEnabled(!planning);
        terminate.setEnabled(!planning);
    }

    private void refreshStatus() {
        LocalTagUpdateTaskStore.Task task = store.getTask();
        if (task == null) {
            progress.setProgress(0);
            status.setText(R.string.local_tag_update_waiting);
            showButtons(true, true, false, false, false);
            return;
        }
        progress.setProgress(task.total > 0
                ? (int) Math.min(1000L, task.completed * 1000L / task.total) : 0);
        String detail = getString(R.string.local_tag_update_detail, task.completed,
                task.total, task.statusTagged, task.currentGid);
        if (task.state == LocalTagUpdateTaskStore.STATE_RUNNING) {
            status.setText(detail);
            showButtons(false, false, false, true, true);
        } else if (task.state == LocalTagUpdateTaskStore.STATE_PAUSED) {
            status.setText(getString(R.string.local_tag_update_paused) + "\n" + detail);
            showButtons(true, true, true, false, true);
        } else if (task.state == LocalTagUpdateTaskStore.STATE_FAILED) {
            status.setText(getString(R.string.local_tag_update_failed,
                    task.error == null ? "" : task.error) + "\n" + detail);
            showButtons(true, true, true, false, true);
        } else if (task.state == LocalTagUpdateTaskStore.STATE_COMPLETED) {
            status.setText(getString(R.string.local_tag_update_completed) + "\n" + detail);
            showButtons(true, true, false, false, false);
        } else {
            status.setText(getString(R.string.local_tag_update_terminated) + "\n" + detail);
            showButtons(true, true, false, false, false);
        }
    }

    private void showButtons(boolean all, boolean missing, boolean showResume,
                             boolean showPause, boolean showTerminate) {
        updateAll.setVisibility(all ? View.VISIBLE : View.GONE);
        updateMissing.setVisibility(missing ? View.VISIBLE : View.GONE);
        resume.setVisibility(showResume ? View.VISIBLE : View.GONE);
        pause.setVisibility(showPause ? View.VISIBLE : View.GONE);
        terminate.setVisibility(showTerminate ? View.VISIBLE : View.GONE);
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
