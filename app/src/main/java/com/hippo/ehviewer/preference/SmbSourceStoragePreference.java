package com.hippo.ehviewer.preference;

import android.app.Activity;
import android.app.ProgressDialog;
import android.content.Context;
import android.os.Handler;
import android.os.Looper;
import android.text.InputType;
import android.util.AttributeSet;
import android.view.ViewGroup;
import android.widget.CheckBox;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.Toast;

import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.appcompat.app.AlertDialog;
import androidx.preference.Preference;

import com.hippo.ehviewer.R;
import com.hippo.ehviewer.Settings;
import com.hippo.ehviewer.smb.SmbProfile;
import com.hippo.ehviewer.smb.SmbStorage;
import com.hippo.lib.yorozuya.IOUtils;
import com.hippo.unifile.UniFile;
import com.hippo.util.IoThreadPoolExecutor;

import java.io.InputStream;
import java.io.OutputStream;
import java.util.Arrays;
import java.util.UUID;

/** Selects local source-image storage or configures and verifies a single SMB NAS profile. */
public class SmbSourceStoragePreference extends Preference {
    private final Handler mainHandler = new Handler(Looper.getMainLooper());

    public SmbSourceStoragePreference(Context context, AttributeSet attrs) {
        super(context, attrs);
    }

    public SmbSourceStoragePreference(Context context, AttributeSet attrs, int defStyleAttr) {
        super(context, attrs, defStyleAttr);
    }

    @Override
    public void onAttached() {
        super.onAttached();
        updateSummary();
    }

    @Override
    protected void onClick() {
        int selected = Settings.SOURCE_STORAGE_SMB.equals(Settings.getSourceStorageType()) ? 1 : 0;
        new AlertDialog.Builder(getContext())
                .setTitle(R.string.settings_download_source_storage)
                .setSingleChoiceItems(new String[] {
                        getContext().getString(R.string.settings_download_source_local),
                        getContext().getString(R.string.settings_download_source_smb)
                }, selected, (dialog, which) -> {
                    dialog.dismiss();
                    if (which == 0) {
                        Settings.putSourceStorageType(Settings.SOURCE_STORAGE_LOCAL);
                        updateSummary();
                    } else {
                        showSmbEditor();
                    }
                })
                .setNegativeButton(android.R.string.cancel, null)
                .show();
    }

    private void showSmbEditor() {
        Context context = getContext();
        String profileId = Settings.getSourceStorageProfileId();
        SmbProfile profile = SmbStorage.profiles().get(profileId);

        LinearLayout form = new LinearLayout(context);
        form.setOrientation(LinearLayout.VERTICAL);
        int padding = Math.round(20 * context.getResources().getDisplayMetrics().density);
        form.setPadding(padding, padding / 2, padding, padding / 2);

        EditText host = field(form, R.string.settings_smb_host, InputType.TYPE_CLASS_TEXT);
        EditText port = field(form, R.string.settings_smb_port, InputType.TYPE_CLASS_NUMBER);
        EditText share = field(form, R.string.settings_smb_share, InputType.TYPE_CLASS_TEXT);
        EditText basePath = field(form, R.string.settings_smb_base_path, InputType.TYPE_CLASS_TEXT);
        EditText username = field(form, R.string.settings_smb_username, InputType.TYPE_CLASS_TEXT);
        EditText password = field(form, R.string.settings_smb_password,
                InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_PASSWORD);
        EditText domain = field(form, R.string.settings_smb_domain, InputType.TYPE_CLASS_TEXT);
        EditText timeout = field(form, R.string.settings_smb_timeout, InputType.TYPE_CLASS_NUMBER);
        CheckBox encryption = new CheckBox(context);
        encryption.setText(R.string.settings_smb_encryption);
        form.addView(encryption);

        if (profile != null) {
            host.setText(profile.host);
            port.setText(String.valueOf(profile.port));
            share.setText(profile.share);
            basePath.setText(profile.basePath);
            username.setText(profile.username);
            domain.setText(profile.domain);
            timeout.setText(String.valueOf(profile.timeoutSeconds));
            encryption.setChecked(profile.encryptData);
            char[] savedPassword = profile.copyPassword();
            password.setText(savedPassword, 0, savedPassword.length);
            Arrays.fill(savedPassword, '\0');
            profile.close();
        } else {
            port.setText("445");
            timeout.setText("30");
        }

        ScrollView scroll = new ScrollView(context);
        scroll.addView(form, new ScrollView.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        AlertDialog editor = new AlertDialog.Builder(context)
                .setTitle(R.string.settings_smb_configure)
                .setView(scroll)
                .setPositiveButton(R.string.settings_smb_test_save, null)
                .setNegativeButton(android.R.string.cancel, null)
                .create();
        editor.setOnShowListener(ignored -> editor.getButton(AlertDialog.BUTTON_POSITIVE)
                .setOnClickListener(button -> {
                    String hostValue = host.getText().toString().trim();
                    String shareValue = share.getText().toString().trim();
                    if (hostValue.isEmpty() || shareValue.isEmpty()) {
                        Toast.makeText(context, R.string.settings_smb_required, Toast.LENGTH_SHORT).show();
                        return;
                    }
                    int portValue = parseRange(port.getText().toString(), 445, 1, 65535);
                    int timeoutValue = parseRange(timeout.getText().toString(), 30, 5, 300);
                    char[] passwordValue = new char[password.length()];
                    password.getText().getChars(0, password.length(), passwordValue, 0);
                    testAndSave(editor, profileId, hostValue, portValue, shareValue,
                            basePath.getText().toString(), username.getText().toString(),
                            domain.getText().toString(), encryption.isChecked(), timeoutValue,
                            passwordValue);
                }));
        editor.show();
    }

    private void testAndSave(@NonNull AlertDialog editor, @Nullable String requestedId,
                             @NonNull String host, int port, @NonNull String share,
                             @NonNull String basePath, @NonNull String username,
                             @NonNull String domain, boolean encrypt, int timeout,
                             @NonNull char[] password) {
        Context context = getContext();
        ProgressDialog progress = new ProgressDialog(context);
        progress.setMessage(context.getString(R.string.settings_smb_testing));
        progress.setCancelable(false);
        progress.show();
        IoThreadPoolExecutor.Companion.getInstance().execute(() -> {
            String savedId = null;
            String testId = null;
            Throwable failure = null;
            try {
                // Test with an isolated profile so a failed edit cannot break active downloads.
                testId = SmbStorage.profiles().save("test-" + UUID.randomUUID(),
                        host, port, share, basePath,
                        username, domain, encrypt, timeout, password);
                runConnectionTest(testId);
                savedId = SmbStorage.profiles().save(requestedId, host, port, share, basePath,
                        username, domain, encrypt, timeout, password);
                SmbStorage.sessions().invalidate(savedId);
            } catch (Throwable e) {
                failure = e;
            } finally {
                if (testId != null) {
                    SmbStorage.sessions().invalidate(testId);
                    SmbStorage.profiles().remove(testId);
                }
                Arrays.fill(password, '\0');
            }
            String resultId = savedId;
            Throwable resultFailure = failure;
            mainHandler.post(() -> {
                if (isContextUsable(context) && progress.isShowing()) progress.dismiss();
                if (!isContextUsable(context)) return;
                if (resultFailure == null && resultId != null) {
                    Settings.putSourceStorageProfileId(resultId);
                    Settings.putSourceStorageType(Settings.SOURCE_STORAGE_SMB);
                    editor.dismiss();
                    updateSummary();
                    Toast.makeText(context, R.string.settings_smb_test_success, Toast.LENGTH_SHORT).show();
                } else {
                    Toast.makeText(context, context.getString(R.string.settings_smb_test_failed,
                            resultFailure != null && resultFailure.getMessage() != null ?
                                    resultFailure.getMessage() : "SMB"), Toast.LENGTH_LONG).show();
                }
            });
        });
    }

    private void runConnectionTest(@NonNull String profileId) throws Exception {
        UniFile root = UniFile.fromUri(getContext(), SmbStorage.createRootUri(profileId));
        if (root == null || !root.ensureDir()) throw new IllegalStateException("Cannot access NAS path");
        UniFile probeDir = null;
        OutputStream output = null;
        InputStream input = null;
        try {
            probeDir = root.createDirectory(".ehviewer-test-" + UUID.randomUUID());
            if (probeDir == null) throw new IllegalStateException("Cannot create test directory");
            UniFile probe = probeDir.createFile("probe");
            if (probe == null) throw new IllegalStateException("Cannot create test file");
            output = probe.openOutputStream();
            output.write(0x45);
            output.close();
            output = null;
            input = probe.openInputStream();
            if (input.read() != 0x45) throw new IllegalStateException("NAS readback failed");
        } finally {
            IOUtils.closeQuietly(input);
            IOUtils.closeQuietly(output);
            if (probeDir != null) probeDir.delete();
        }
    }

    private void updateSummary() {
        if (!Settings.SOURCE_STORAGE_SMB.equals(Settings.getSourceStorageType())) {
            setSummary(R.string.settings_download_source_local_summary);
            return;
        }
        SmbProfile profile = SmbStorage.profiles().get(Settings.getSourceStorageProfileId());
        if (profile == null) {
            setSummary(R.string.settings_download_source_smb_missing);
            return;
        }
        try {
            String path = "smb://" + profile.host + ":" + profile.port + "/" + profile.share;
            if (!profile.basePath.isEmpty()) path += "/" + profile.basePath;
            setSummary(getContext().getString(R.string.settings_download_source_smb_summary, path));
        } finally {
            profile.close();
        }
    }

    private EditText field(LinearLayout parent, int hint, int inputType) {
        EditText field = new EditText(getContext());
        field.setHint(hint);
        field.setSingleLine(true);
        field.setInputType(inputType);
        parent.addView(field, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        return field;
    }

    private static int parseRange(String text, int fallback, int min, int max) {
        try {
            int value = Integer.parseInt(text);
            return Math.max(min, Math.min(max, value));
        } catch (NumberFormatException ignored) {
            return fallback;
        }
    }

    private static boolean isContextUsable(Context context) {
        return !(context instanceof Activity) ||
                (!((Activity) context).isFinishing() && !((Activity) context).isDestroyed());
    }
}
