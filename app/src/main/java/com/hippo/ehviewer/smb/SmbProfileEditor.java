package com.hippo.ehviewer.smb;

import android.app.Activity;
import android.app.ProgressDialog;
import android.content.Context;
import android.os.Handler;
import android.os.Looper;
import android.text.InputType;
import android.view.ViewGroup;
import android.widget.CheckBox;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.Toast;

import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.appcompat.app.AlertDialog;

import com.hippo.ehviewer.R;
import com.hippo.lib.yorozuya.IOUtils;
import com.hippo.unifile.UniFile;
import com.hippo.util.IoThreadPoolExecutor;

import java.io.InputStream;
import java.io.OutputStream;
import java.util.Arrays;
import java.util.UUID;

/** Shared SMB profile/path editor used by download settings and migration. */
public final class SmbProfileEditor {
    public interface Listener {
        void onSaved(@NonNull String profileId);
    }

    private SmbProfileEditor() {
    }

    public static void show(@NonNull Context context, @Nullable String requestedId,
                            @NonNull Listener listener) {
        SmbProfile profile = SmbStorage.profiles().get(requestedId);
        LinearLayout form = new LinearLayout(context);
        form.setOrientation(LinearLayout.VERTICAL);
        int padding = Math.round(20 * context.getResources().getDisplayMetrics().density);
        form.setPadding(padding, padding / 2, padding, padding / 2);

        EditText host = field(context, form, R.string.settings_smb_host,
                InputType.TYPE_CLASS_TEXT);
        EditText port = field(context, form, R.string.settings_smb_port,
                InputType.TYPE_CLASS_NUMBER);
        EditText share = field(context, form, R.string.settings_smb_share,
                InputType.TYPE_CLASS_TEXT);
        EditText basePath = field(context, form, R.string.settings_smb_base_path,
                InputType.TYPE_CLASS_TEXT);
        EditText username = field(context, form, R.string.settings_smb_username,
                InputType.TYPE_CLASS_TEXT);
        EditText password = field(context, form, R.string.settings_smb_password,
                InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_PASSWORD);
        EditText domain = field(context, form, R.string.settings_smb_domain,
                InputType.TYPE_CLASS_TEXT);
        EditText timeout = field(context, form, R.string.settings_smb_timeout,
                InputType.TYPE_CLASS_NUMBER);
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
                        Toast.makeText(context, R.string.settings_smb_required,
                                Toast.LENGTH_SHORT).show();
                        return;
                    }
                    int portValue = parseRange(port.getText().toString(), 445, 1, 65535);
                    int timeoutValue = parseRange(timeout.getText().toString(), 30, 5, 300);
                    char[] passwordValue = new char[password.length()];
                    password.getText().getChars(0, password.length(), passwordValue, 0);
                    testAndSave(context, editor, requestedId, hostValue, portValue,
                            shareValue, basePath.getText().toString(),
                            username.getText().toString(), domain.getText().toString(),
                            encryption.isChecked(), timeoutValue, passwordValue, listener);
                }));
        editor.show();
    }

    private static void testAndSave(Context context, AlertDialog editor,
                                    @Nullable String requestedId, String host, int port,
                                    String share, String basePath, String username,
                                    String domain, boolean encrypt, int timeout,
                                    char[] password, Listener listener) {
        ProgressDialog progress = new ProgressDialog(context);
        progress.setMessage(context.getString(R.string.settings_smb_testing));
        progress.setCancelable(false);
        progress.show();
        Handler mainHandler = new Handler(Looper.getMainLooper());
        IoThreadPoolExecutor.Companion.getInstance().execute(() -> {
            String savedId = null;
            String testId = null;
            Throwable failure = null;
            try {
                testId = SmbStorage.profiles().save("test-" + UUID.randomUUID(),
                        host, port, share, basePath, username, domain, encrypt, timeout, password);
                runConnectionTest(context, testId);
                savedId = SmbStorage.profiles().save(requestedId, host, port, share,
                        basePath, username, domain, encrypt, timeout, password);
                SmbStorage.sessions().invalidate(savedId);
            } catch (Throwable error) {
                failure = error;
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
                    editor.dismiss();
                    listener.onSaved(resultId);
                    Toast.makeText(context, R.string.settings_smb_test_success,
                            Toast.LENGTH_SHORT).show();
                } else {
                    String reason = resultFailure != null && resultFailure.getMessage() != null
                            ? resultFailure.getMessage() : "SMB";
                    Toast.makeText(context,
                            context.getString(R.string.settings_smb_test_failed, reason),
                            Toast.LENGTH_LONG).show();
                }
            });
        });
    }

    private static void runConnectionTest(Context context, String profileId) throws Exception {
        UniFile root = UniFile.fromUri(context, SmbStorage.createRootUri(profileId));
        if (root == null || !root.ensureDir()) {
            throw new IllegalStateException("Cannot access NAS path");
        }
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

    private static EditText field(Context context, LinearLayout parent, int hint, int inputType) {
        EditText field = new EditText(context);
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
        return !(context instanceof Activity)
                || (!((Activity) context).isFinishing()
                && !((Activity) context).isDestroyed());
    }
}
