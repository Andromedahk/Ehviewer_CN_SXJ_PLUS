package com.hippo.ehviewer.ui;

import android.content.Intent;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.text.TextUtils;
import android.view.LayoutInflater;
import android.view.MenuItem;
import android.view.View;
import android.view.ViewGroup;
import android.widget.Button;
import android.widget.ProgressBar;
import android.widget.TextView;
import android.widget.Toast;

import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.appcompat.app.ActionBar;
import androidx.appcompat.app.AlertDialog;
import androidx.recyclerview.widget.LinearLayoutManager;
import androidx.recyclerview.widget.RecyclerView;

import com.hippo.ehviewer.EhApplication;
import com.hippo.ehviewer.EhDB;
import com.hippo.ehviewer.R;
import com.hippo.ehviewer.Settings;
import com.hippo.ehviewer.client.EhEngine;
import com.hippo.ehviewer.client.EhUrl;
import com.hippo.ehviewer.dao.DownloadInfo;
import com.hippo.ehviewer.download.DownloadManager;
import com.hippo.ehviewer.download.DownloadService;
import com.hippo.ehviewer.download.NasDeletionJobService;
import com.hippo.ehviewer.download.NasTrash;
import com.hippo.ehviewer.integrity.NasIntegrityService;
import com.hippo.ehviewer.integrity.NasIntegrityTaskStore;
import com.hippo.ehviewer.smb.SmbProfile;
import com.hippo.ehviewer.smb.SmbProfileEditor;
import com.hippo.ehviewer.smb.SmbStorage;
import com.hippo.ehviewer.spider.SpiderDen;
import com.hippo.lib.yorozuya.collect.LongList;
import com.hippo.unifile.UniFile;
import com.hippo.util.IoThreadPoolExecutor;

import java.io.IOException;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Set;

/** Displays persistent NAS integrity scan results and explicit per-gallery repairs. */
public final class NasIntegrityActivity extends EhActivity {
    public static final String EXTRA_PROFILE_ID = "profile_id";

    private final Handler handler = new Handler(Looper.getMainLooper());
    private final Runnable refreshTask = new Runnable() {
        @Override
        public void run() {
            refresh();
            handler.postDelayed(this, 1000L);
        }
    };
    private final Set<Long> actionInProgress = new HashSet<>();

    private NasIntegrityTaskStore store;
    private TextView profilePath;
    private TextView status;
    private ProgressBar progress;
    private Button chooseProfile;
    private Button start;
    private Button stop;
    private IssueAdapter adapter;
    private long lastResultsUpdated = Long.MIN_VALUE;
    @Nullable private String selectedProfileId;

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
        setContentView(R.layout.activity_nas_integrity);
        setTitle(R.string.nas_integrity_title);
        ActionBar actionBar = getSupportActionBar();
        if (actionBar != null) actionBar.setDisplayHomeAsUpEnabled(true);

        store = NasIntegrityTaskStore.get(this);
        profilePath = findViewById(R.id.nas_integrity_profile_path);
        status = findViewById(R.id.nas_integrity_status);
        progress = findViewById(R.id.nas_integrity_progress_bar);
        chooseProfile = findViewById(R.id.nas_integrity_choose_profile);
        start = findViewById(R.id.nas_integrity_start);
        stop = findViewById(R.id.nas_integrity_stop);
        RecyclerView list = findViewById(R.id.nas_integrity_issue_list);
        list.setLayoutManager(new LinearLayoutManager(this));
        adapter = new IssueAdapter(this);
        list.setAdapter(adapter);

        String requestedProfileId = getIntent().getStringExtra(EXTRA_PROFILE_ID);
        selectedProfileId = requestedProfileId;
        if (TextUtils.isEmpty(requestedProfileId)) {
            selectedProfileId = Settings.getSourceStorageProfileId();
            NasIntegrityTaskStore.Scan existing = store.getScan();
            if (existing != null && !TextUtils.isEmpty(existing.profileId)) {
                selectedProfileId = existing.profileId;
            }
        }

        chooseProfile.setOnClickListener(view -> chooseProfile());
        start.setOnClickListener(view -> confirmScan());
        stop.setOnClickListener(view -> NasIntegrityService.stop(this));
        updateProfilePath();
        refresh();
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

    private void chooseProfile() {
        SmbProfileEditor.show(this, selectedProfileId, profileId -> {
            selectedProfileId = profileId;
            updateProfilePath();
        });
    }

    private void updateProfilePath() {
        SmbProfile profile = SmbStorage.profiles().get(selectedProfileId);
        if (profile == null) {
            profilePath.setText(R.string.storage_migration_not_selected);
            return;
        }
        StringBuilder path = new StringBuilder("smb://")
                .append(profile.host).append(':').append(profile.port)
                .append('/').append(profile.share);
        if (!profile.basePath.isEmpty()) path.append('/').append(profile.basePath);
        profilePath.setText(path.toString());
        profile.close();
    }

    private void confirmScan() {
        SmbProfile profile = SmbStorage.profiles().get(selectedProfileId);
        if (profile == null) {
            Toast.makeText(this, R.string.nas_integrity_select_profile,
                    Toast.LENGTH_LONG).show();
            return;
        }
        profile.close();
        new AlertDialog.Builder(this)
                .setTitle(R.string.nas_integrity_title)
                .setMessage(R.string.nas_integrity_confirm)
                .setNegativeButton(android.R.string.cancel, null)
                .setPositiveButton(android.R.string.ok,
                        (dialog, which) -> NasIntegrityService.start(this, selectedProfileId))
                .show();
    }

    private void refresh() {
        NasIntegrityTaskStore.Scan scan = store.getScan();
        if (scan == null) {
            status.setText(R.string.nas_integrity_waiting);
            progress.setProgress(0);
            setScanButtons(false);
            adapter.replace(new ArrayList<>());
            return;
        }
        long total = scan.expectedGalleries;
        progress.setProgress(total > 0L ? (int) Math.min(1000L,
                scan.checkedGalleries * 1000L / total) : 0);
        String text = getString(R.string.nas_integrity_summary, scan.expectedGalleries,
                scan.nasGalleries, scan.checkedGalleries, scan.issueCount);
        if (scan.state == NasIntegrityTaskStore.SCAN_RUNNING) {
            text = getString(R.string.nas_integrity_scanning) + "\n" + text;
            setScanButtons(true);
        } else if (scan.state == NasIntegrityTaskStore.SCAN_FAILED) {
            text = getString(R.string.nas_integrity_failed,
                    scan.error == null ? "-" : scan.error) + "\n" + text;
            setScanButtons(false);
        } else if (scan.state == NasIntegrityTaskStore.SCAN_CANCELLED) {
            text = getString(R.string.nas_integrity_cancelled) + "\n" + text;
            setScanButtons(false);
        } else {
            text = getString(scan.issueCount == 0L ? R.string.nas_integrity_clean
                    : R.string.nas_integrity_completed) + "\n" + text;
            setScanButtons(false);
        }
        status.setText(text);
        if (lastResultsUpdated != scan.updatedAt) {
            lastResultsUpdated = scan.updatedAt;
            adapter.replace(store.getIssues());
        }
    }

    private void setScanButtons(boolean running) {
        start.setVisibility(running ? View.GONE : View.VISIBLE);
        start.setEnabled(!running && actionInProgress.isEmpty());
        stop.setVisibility(running ? View.VISIBLE : View.GONE);
        chooseProfile.setEnabled(!running && actionInProgress.isEmpty());
    }

    private void confirmDelete(NasIntegrityTaskStore.Issue issue) {
        new AlertDialog.Builder(this)
                .setTitle(R.string.nas_integrity_delete)
                .setMessage(getString(R.string.nas_integrity_delete_confirm,
                        issue.gid, displayTitle(issue)))
                .setNegativeButton(android.R.string.cancel, null)
                .setPositiveButton(R.string.nas_integrity_delete,
                        (dialog, which) -> deleteIssue(issue.id))
                .show();
    }

    private void deleteIssue(long issueId) {
        if (!actionInProgress.add(issueId)) return;
        NasIntegrityTaskStore.Issue selectedIssue = store.getIssue(issueId);
        DownloadInfo downloadInfo = selectedIssue != null
                ? EhApplication.getDownloadManager(this).getDownloadInfo(selectedIssue.gid) : null;
        refresh();
        IoThreadPoolExecutor.Companion.getInstance().execute(() -> {
            NasIntegrityTaskStore.Issue issue = store.getIssue(issueId);
            String error = null;
            try {
                if (issue == null) throw new IOException("Issue not found");
                queueRemoteDirectories(issue);
                if (issue.expectedEntry) {
                    if (downloadInfo != null) {
                        UniFile metadata = SpiderDen.getExistingGalleryMetadataDir(downloadInfo);
                        if (metadata != null && metadata.isDirectory() && !metadata.delete()) {
                            throw new IOException(getString(R.string.nas_integrity_local_delete_failed));
                        }
                    }
                }
            } catch (Throwable failure) {
                error = errorMessage(failure);
            }
            String finalError = error;
            runOnUiThread(() -> {
                actionInProgress.remove(issueId);
                NasIntegrityTaskStore.Issue latest = store.getIssue(issueId);
                if (finalError == null && latest != null) {
                    if (latest.expectedEntry) {
                        EhApplication.getDownloadManager(this).deleteDownload(latest.gid);
                        EhDB.removeDownloadDirname(latest.gid);
                    }
                    store.setIssueStatus(issueId, NasIntegrityTaskStore.ISSUE_RESOLVED, null);
                } else {
                    store.setIssueStatus(issueId, NasIntegrityTaskStore.ISSUE_DELETE_FAILED,
                            finalError);
                }
                refresh();
            });
        });
    }

    private void confirmRedownload(NasIntegrityTaskStore.Issue issue) {
        new AlertDialog.Builder(this)
                .setTitle(R.string.nas_integrity_redownload)
                .setMessage(getString(R.string.nas_integrity_redownload_confirm,
                        issue.gid, displayTitle(issue)))
                .setNegativeButton(android.R.string.cancel, null)
                .setPositiveButton(R.string.nas_integrity_redownload,
                        (dialog, which) -> redownload(issue.id))
                .show();
    }

    private void redownload(long issueId) {
        if (!actionInProgress.add(issueId)) return;
        NasIntegrityTaskStore.Issue issue = store.getIssue(issueId);
        DownloadManager manager = EhApplication.getDownloadManager(this);
        DownloadInfo info = issue != null ? manager.getDownloadInfo(issue.gid) : null;
        if (issue == null || !issue.expectedEntry || info == null
                || TextUtils.isEmpty(info.token)) {
            actionInProgress.remove(issueId);
            store.setIssueStatus(issueId, NasIntegrityTaskStore.ISSUE_REPAIR_FAILED,
                    getString(R.string.nas_integrity_redownload_metadata_missing));
            refresh();
            return;
        }
        store.setIssueStatus(issueId, NasIntegrityTaskStore.ISSUE_CHECKING_EH, null);
        refresh();
        IoThreadPoolExecutor.Companion.getInstance().execute(() -> {
            String error = null;
            try {
                // Verify access before deleting any existing file. Removed/restricted galleries
                // therefore remain recoverable and can be explicitly skipped by the user.
                EhEngine.getGalleryDetail(EhApplication.getOkHttpClient(this),
                        EhUrl.getGalleryDetailUrl(info.gid, info.token), null);
                moveRemoteDirectoriesToTrash(issue);
                if (!SpiderDen.resetSmbSourceForRedownload(this, info)) {
                    throw new IOException(getString(R.string.nas_integrity_reset_failed));
                }
            } catch (Throwable failure) {
                error = errorMessage(failure);
            }
            String finalError = error;
            runOnUiThread(() -> {
                actionInProgress.remove(issueId);
                if (finalError != null) {
                    store.setIssueStatus(issueId, NasIntegrityTaskStore.ISSUE_REPAIR_FAILED,
                            finalError);
                } else {
                    LongList gids = new LongList();
                    gids.add(info.gid);
                    Intent intent = new Intent(this, DownloadService.class)
                            .setAction(DownloadService.ACTION_START_RANGE)
                            .putExtra(DownloadService.KEY_GID_LIST, gids);
                    startService(intent);
                    store.setIssueStatus(issueId, NasIntegrityTaskStore.ISSUE_REDOWNLOADING,
                            null);
                }
                refresh();
            });
        });
    }

    private void confirmSkip(NasIntegrityTaskStore.Issue issue) {
        new AlertDialog.Builder(this)
                .setTitle(R.string.nas_integrity_skip)
                .setMessage(getString(R.string.nas_integrity_skip_confirm,
                        issue.gid, issue.repairError == null ? "-" : issue.repairError))
                .setNegativeButton(android.R.string.cancel, null)
                .setPositiveButton(R.string.nas_integrity_skip, (dialog, which) -> {
                    store.setIssueStatus(issue.id, NasIntegrityTaskStore.ISSUE_SKIPPED,
                            issue.repairError);
                    refresh();
                })
                .show();
    }

    private void queueRemoteDirectories(NasIntegrityTaskStore.Issue issue) throws IOException {
        String repairProfileId = getRepairProfileId();
        queueDirectory(issue, repairProfileId, issue.actualDir);
        if (!TextUtils.equals(issue.actualDir, issue.expectedDir)) {
            queueDirectory(issue, repairProfileId, issue.expectedDir);
        }
    }

    private void queueDirectory(NasIntegrityTaskStore.Issue issue, String profileId,
                                @Nullable String name) throws IOException {
        if (TextUtils.isEmpty(name)) return;
        if (!NasDeletionJobService.enqueue(this, issue.gid, issue.title, profileId, name)) {
            throw new IOException(getString(R.string.nas_integrity_delete_queue_failed));
        }
    }

    private void moveRemoteDirectoriesToTrash(NasIntegrityTaskStore.Issue issue)
            throws IOException {
        String repairProfileId = getRepairProfileId();
        long createdAt = System.currentTimeMillis();
        moveDirectoryToTrash(issue, repairProfileId, issue.actualDir, createdAt);
        if (!TextUtils.equals(issue.actualDir, issue.expectedDir)) {
            moveDirectoryToTrash(issue, repairProfileId, issue.expectedDir, createdAt);
        }
    }

    private String getRepairProfileId() throws IOException {
        NasIntegrityTaskStore.Scan scan = store.getScan();
        String repairProfileId = scan != null ? scan.profileId : null;
        if (TextUtils.isEmpty(repairProfileId)) {
            throw new IOException(getString(R.string.nas_integrity_select_profile));
        }
        return repairProfileId;
    }

    private void moveDirectoryToTrash(NasIntegrityTaskStore.Issue issue, String profileId,
                                      @Nullable String name, long createdAt) throws IOException {
        if (TextUtils.isEmpty(name)) return;
        NasTrash.moveGallery(this, profileId, name, issue.gid, createdAt);
    }

    private String formatIssue(NasIntegrityTaskStore.Issue issue) {
        StringBuilder reasons = new StringBuilder();
        appendReason(reasons, issue.issueType, NasIntegrityTaskStore.ISSUE_MISSING_DIRECTORY,
                R.string.nas_integrity_reason_missing);
        appendReason(reasons, issue.issueType, NasIntegrityTaskStore.ISSUE_NAME_MISMATCH,
                R.string.nas_integrity_reason_name);
        appendReason(reasons, issue.issueType, NasIntegrityTaskStore.ISSUE_IMAGE_COUNT,
                R.string.nas_integrity_reason_count);
        appendReason(reasons, issue.issueType, NasIntegrityTaskStore.ISSUE_LOCAL_METADATA,
                R.string.nas_integrity_reason_metadata);
        appendReason(reasons, issue.issueType, NasIntegrityTaskStore.ISSUE_EXTRA_DIRECTORY,
                R.string.nas_integrity_reason_extra);
        appendReason(reasons, issue.issueType, NasIntegrityTaskStore.ISSUE_DIRECTORY_UNREADABLE,
                R.string.nas_integrity_reason_unreadable);
        String result = getString(R.string.nas_integrity_issue_detail, issue.gid,
                displayTitle(issue), reasons, valueOrDash(issue.expectedDir),
                valueOrDash(issue.actualDir), countOrDash(issue.expectedImages),
                countOrDash(issue.actualImages), statusText(issue.status));
        if (!TextUtils.isEmpty(issue.repairError)) {
            result += "\n" + getString(R.string.nas_integrity_repair_error, issue.repairError);
        }
        return result;
    }

    private void appendReason(StringBuilder builder, int value, int flag, int stringId) {
        if ((value & flag) == 0) return;
        if (builder.length() > 0) builder.append(", ");
        builder.append(getString(stringId));
    }

    private String statusText(int value) {
        switch (value) {
            case NasIntegrityTaskStore.ISSUE_CHECKING_EH:
                return getString(R.string.nas_integrity_status_checking);
            case NasIntegrityTaskStore.ISSUE_REDOWNLOADING:
                return getString(R.string.nas_integrity_status_redownloading);
            case NasIntegrityTaskStore.ISSUE_REPAIR_FAILED:
                return getString(R.string.nas_integrity_status_failed);
            case NasIntegrityTaskStore.ISSUE_DELETE_FAILED:
                return getString(R.string.nas_integrity_status_delete_failed);
            case NasIntegrityTaskStore.ISSUE_RESOLVED:
                return getString(R.string.nas_integrity_status_resolved);
            case NasIntegrityTaskStore.ISSUE_SKIPPED:
                return getString(R.string.nas_integrity_status_skipped);
            default:
                return getString(R.string.nas_integrity_status_open);
        }
    }

    private static String valueOrDash(@Nullable String value) {
        return TextUtils.isEmpty(value) ? "-" : value;
    }

    private static String countOrDash(long count) {
        return count < 0L ? "-" : Long.toString(count);
    }

    private static String displayTitle(NasIntegrityTaskStore.Issue issue) {
        return TextUtils.isEmpty(issue.title) ? "-" : issue.title;
    }

    private static String errorMessage(Throwable error) {
        String message = error.getMessage();
        return TextUtils.isEmpty(message) ? error.getClass().getSimpleName() : message;
    }

    @Override
    public boolean onOptionsItemSelected(MenuItem item) {
        if (item.getItemId() == android.R.id.home) {
            getOnBackPressedDispatcher().onBackPressed();
            return true;
        }
        return super.onOptionsItemSelected(item);
    }

    private final class IssueAdapter extends RecyclerView.Adapter<IssueViewHolder> {
        private final LayoutInflater inflater;
        private List<NasIntegrityTaskStore.Issue> issues = new ArrayList<>();

        IssueAdapter(NasIntegrityActivity activity) {
            inflater = LayoutInflater.from(activity);
        }

        void replace(List<NasIntegrityTaskStore.Issue> replacement) {
            issues = replacement;
            notifyDataSetChanged();
        }

        @NonNull
        @Override
        public IssueViewHolder onCreateViewHolder(@NonNull ViewGroup parent, int viewType) {
            return new IssueViewHolder(inflater.inflate(R.layout.item_nas_integrity_issue,
                    parent, false));
        }

        @Override
        public void onBindViewHolder(@NonNull IssueViewHolder holder, int position) {
            NasIntegrityTaskStore.Issue issue = issues.get(position);
            holder.detail.setText(formatIssue(issue));
            boolean actionable = issue.status == NasIntegrityTaskStore.ISSUE_OPEN
                    || issue.status == NasIntegrityTaskStore.ISSUE_REPAIR_FAILED
                    || issue.status == NasIntegrityTaskStore.ISSUE_DELETE_FAILED;
            boolean busy = actionInProgress.contains(issue.id);
            holder.delete.setVisibility(actionable ? View.VISIBLE : View.GONE);
            holder.redownload.setVisibility(actionable && issue.expectedEntry
                    ? View.VISIBLE : View.GONE);
            holder.skip.setVisibility(issue.status == NasIntegrityTaskStore.ISSUE_REPAIR_FAILED
                    && issue.expectedEntry ? View.VISIBLE : View.GONE);
            holder.delete.setEnabled(!busy);
            holder.redownload.setEnabled(!busy);
            holder.skip.setEnabled(!busy);
            holder.delete.setOnClickListener(view -> confirmDelete(issue));
            holder.redownload.setOnClickListener(view -> confirmRedownload(issue));
            holder.skip.setOnClickListener(view -> confirmSkip(issue));
        }

        @Override
        public int getItemCount() {
            return issues.size();
        }
    }

    private static final class IssueViewHolder extends RecyclerView.ViewHolder {
        final TextView detail;
        final Button delete;
        final Button redownload;
        final Button skip;

        IssueViewHolder(View itemView) {
            super(itemView);
            detail = itemView.findViewById(R.id.nas_integrity_issue_detail);
            delete = itemView.findViewById(R.id.nas_integrity_issue_delete);
            redownload = itemView.findViewById(R.id.nas_integrity_issue_redownload);
            skip = itemView.findViewById(R.id.nas_integrity_issue_skip);
        }
    }
}
