package com.hippo.ehviewer.privacy;

import android.app.Activity;
import android.app.Application;
import android.app.Dialog;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.graphics.Color;
import android.graphics.drawable.ColorDrawable;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.PowerManager;
import android.os.SystemClock;
import android.view.Gravity;
import android.view.View;
import android.view.Window;
import android.view.WindowManager;
import android.widget.Button;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.TextView;

import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.appcompat.app.AlertDialog;

import com.hippo.ehviewer.R;
import com.hippo.ehviewer.Settings;

import java.lang.ref.WeakReference;

/**
 * Protects task previews and asks for an explicit acknowledgement when an unlock returns to
 * EhViewer. The receiver is runtime-only, so it cannot launch the app from a stopped state.
 */
public final class AntiEmbarrassmentGuard implements Application.ActivityLifecycleCallbacks {
    private static AntiEmbarrassmentGuard instance;

    private final Application application;
    private final Handler mainHandler = new Handler(Looper.getMainLooper());
    private final PowerManager powerManager;
    private WeakReference<Activity> resumedActivity = new WeakReference<>(null);
    private WeakReference<Dialog> activeDialog = new WeakReference<>(null);
    private boolean lockedFromForeground;
    private boolean promptPending;
    private boolean dialogVisible;
    private boolean closeConfirmationVisible;
    private long lastPausedAt;

    public static synchronized void initialize(@NonNull Application application) {
        if (instance != null) return;
        instance = new AntiEmbarrassmentGuard(application);
        application.registerActivityLifecycleCallbacks(instance);
        instance.registerScreenReceiver();
    }

    /** Applies the privacy flag immediately while a preference change is still pending. */
    public static void applySecureFlag(@NonNull Activity activity, boolean antiModeEnabled) {
        boolean secure = antiModeEnabled || Settings.getEnabledSecurity();
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            // Android's dedicated recent-task API prevents a live task snapshot. FLAG_SECURE
            // below provides the equivalent protection on older releases and blocks screenshots.
            activity.setRecentsScreenshotEnabled(!antiModeEnabled);
        }
        if (secure) {
            activity.getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
        } else {
            activity.getWindow().clearFlags(WindowManager.LayoutParams.FLAG_SECURE);
        }
    }

    private AntiEmbarrassmentGuard(Application application) {
        this.application = application;
        powerManager = (PowerManager) application.getSystemService(Context.POWER_SERVICE);
    }

    private void registerScreenReceiver() {
        IntentFilter filter = new IntentFilter();
        filter.addAction(Intent.ACTION_SCREEN_OFF);
        filter.addAction(Intent.ACTION_USER_PRESENT);
        BroadcastReceiver receiver = new BroadcastReceiver() {
            @Override
            public void onReceive(Context context, Intent intent) {
                if (!Settings.getAntiEmbarrassmentMode()) {
                    lockedFromForeground = false;
                    promptPending = false;
                    return;
                }
                String action = intent.getAction();
                if (Intent.ACTION_SCREEN_OFF.equals(action)) {
                    // onActivityPaused may be delivered just before ACTION_SCREEN_OFF. It records
                    // the same condition by checking PowerManager, so never overwrite true here.
                    if (resumedActivity.get() != null
                            || SystemClock.elapsedRealtime() - lastPausedAt <= 2000L) {
                        lockedFromForeground = true;
                    }
                } else if (Intent.ACTION_USER_PRESENT.equals(action)) {
                    if (!lockedFromForeground) return;
                    lockedFromForeground = false;
                    promptPending = true;
                    mainHandler.postDelayed(() -> {
                        Activity activity = resumedActivity.get();
                        if (activity != null) {
                            showPrompt(activity);
                        } else {
                            // The unlock did not return to EhViewer; do not surprise the user on
                            // a later, unrelated app launch.
                            promptPending = false;
                        }
                    }, 1000L);
                }
            }
        };
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            application.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED);
        } else {
            application.registerReceiver(receiver, filter);
        }
    }

    @Override
    public void onActivityCreated(@NonNull Activity activity, @Nullable Bundle state) {
        applySecureFlag(activity, Settings.getAntiEmbarrassmentMode());
    }

    @Override
    public void onActivityResumed(@NonNull Activity activity) {
        resumedActivity = new WeakReference<>(activity);
        applySecureFlag(activity, Settings.getAntiEmbarrassmentMode());
        if (promptPending) mainHandler.post(() -> showPrompt(activity));
    }

    @Override
    public void onActivityPaused(@NonNull Activity activity) {
        lastPausedAt = SystemClock.elapsedRealtime();
        if (Settings.getAntiEmbarrassmentMode() && powerManager != null
                && !powerManager.isInteractive()) {
            lockedFromForeground = true;
        }
        if (resumedActivity.get() == activity) resumedActivity.clear();
    }

    @Override
    public void onActivityDestroyed(@NonNull Activity activity) {
        Dialog dialog = activeDialog.get();
        if (dialog != null && dialog.getContext() == activity) {
            boolean restoreAfterConfigurationChange = activity.isChangingConfigurations();
            dialog.dismiss();
            activeDialog.clear();
            dialogVisible = false;
            if (restoreAfterConfigurationChange) promptPending = true;
        }
    }

    private void showPrompt(@NonNull Activity activity) {
        if (!promptPending || dialogVisible || closeConfirmationVisible || activity.isFinishing()
                || activity.isDestroyed() || !Settings.getAntiEmbarrassmentMode()) {
            return;
        }
        promptPending = false;
        dialogVisible = true;

        Dialog dialog = new Dialog(activity);
        dialog.requestWindowFeature(Window.FEATURE_NO_TITLE);
        dialog.setCancelable(false);
        dialog.setCanceledOnTouchOutside(false);
        dialog.setContentView(createDialogView(activity, dialog));
        dialog.setOnDismissListener(ignored -> {
            activeDialog.clear();
            dialogVisible = false;
        });
        activeDialog = new WeakReference<>(dialog);
        dialog.show();

        Window window = dialog.getWindow();
        if (window != null) {
            window.setBackgroundDrawable(new ColorDrawable(Color.BLACK));
            window.setLayout(WindowManager.LayoutParams.MATCH_PARENT,
                    WindowManager.LayoutParams.MATCH_PARENT);
            window.addFlags(WindowManager.LayoutParams.FLAG_SECURE);
            window.getDecorView().setSystemUiVisibility(
                    View.SYSTEM_UI_FLAG_FULLSCREEN
                            | View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN
                            | View.SYSTEM_UI_FLAG_LAYOUT_STABLE);
        }
    }

    private View createDialogView(@NonNull Activity activity, @NonNull Dialog dialog) {
        int padding = Math.round(24f * activity.getResources().getDisplayMetrics().density);
        FrameLayout root = new FrameLayout(activity);
        root.setBackgroundColor(Color.BLACK);
        root.setPadding(padding, padding, padding, padding);

        TextView message = new TextView(activity);
        message.setText(R.string.anti_embarrassment_prompt);
        message.setTextColor(Color.WHITE);
        message.setTextSize(28f);
        message.setGravity(Gravity.CENTER);
        FrameLayout.LayoutParams messageParams = new FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT);
        messageParams.setMargins(0, 0, 0, padding * 3);
        root.addView(message, messageParams);

        LinearLayout actions = new LinearLayout(activity);
        actions.setOrientation(LinearLayout.HORIZONTAL);
        actions.setGravity(Gravity.CENTER_VERTICAL);

        Button confirm = new Button(activity);
        confirm.setText(R.string.anti_embarrassment_confirm);
        Button cancel = new Button(activity);
        cancel.setText(R.string.anti_embarrassment_cancel);
        LinearLayout.LayoutParams buttonParams = new LinearLayout.LayoutParams(0,
                LinearLayout.LayoutParams.WRAP_CONTENT, 1f);
        actions.addView(confirm, buttonParams);
        LinearLayout.LayoutParams rightParams = new LinearLayout.LayoutParams(0,
                LinearLayout.LayoutParams.WRAP_CONTENT, 1f);
        rightParams.setMarginStart(padding);
        actions.addView(cancel, rightParams);

        FrameLayout.LayoutParams actionParams = new FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.WRAP_CONTENT,
                Gravity.BOTTOM);
        root.addView(actions, actionParams);

        confirm.setOnClickListener(view -> dialog.dismiss());
        cancel.setOnClickListener(view -> {
            dialog.dismiss();
            showCloseConfirmation(activity);
        });
        return root;
    }

    private void showCloseConfirmation(@NonNull Activity activity) {
        // Keep the guard pending until either the user goes back to it or closes the task. This
        // also prevents a configuration change from bypassing the confirmation.
        promptPending = true;
        AlertDialog confirmation = new AlertDialog.Builder(activity)
                .setTitle(R.string.anti_embarrassment_close_title)
                .setMessage(R.string.anti_embarrassment_close_message)
                .setCancelable(false)
                .setNegativeButton(R.string.anti_embarrassment_return, (dialog, which) -> {
                })
                .setPositiveButton(R.string.anti_embarrassment_close, (dialog, which) -> {
                    promptPending = false;
                    activity.finishAndRemoveTask();
                })
                .create();
        confirmation.setOnDismissListener(dialog -> {
            closeConfirmationVisible = false;
            Activity resumed = resumedActivity.get();
            if (promptPending && resumed != null) mainHandler.post(() -> showPrompt(resumed));
        });
        closeConfirmationVisible = true;
        confirmation.show();
    }

    @Override public void onActivityStarted(@NonNull Activity activity) {}
    @Override public void onActivityStopped(@NonNull Activity activity) {}
    @Override public void onActivitySaveInstanceState(@NonNull Activity activity,
                                                       @NonNull Bundle state) {}
}
