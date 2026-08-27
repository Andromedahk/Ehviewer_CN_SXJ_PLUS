package com.hippo.ehviewer.migration;

import android.content.ContentValues;
import android.content.Context;
import android.database.Cursor;
import android.database.sqlite.SQLiteDatabase;
import android.database.sqlite.SQLiteOpenHelper;
import android.database.sqlite.SQLiteStatement;

import androidx.annotation.NonNull;
import androidx.annotation.Nullable;

import com.hippo.ehviewer.Settings;
import com.hippo.ehviewer.dao.DownloadDirname;

import java.util.List;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/** Persistent, constant-memory checkpoint store for local/NAS source-image migration. */
public final class StorageMigrationTaskStore extends SQLiteOpenHelper {
    public static final int DIRECTION_LOCAL_TO_NAS = 0;
    public static final int DIRECTION_NAS_TO_LOCAL = 1;

    public static final int TASK_NONE = 0;
    public static final int TASK_RUNNING = 1;
    public static final int TASK_PAUSED = 2;
    public static final int TASK_FAILED = 3;
    public static final int TASK_COMPLETED = 4;

    public static final int GALLERY_PENDING = 0;
    public static final int GALLERY_COPYING = 1;
    public static final int GALLERY_READY_TO_SWITCH = 2;
    public static final int GALLERY_CLEANUP = 3;
    public static final int GALLERY_DONE = 4;
    public static final int GALLERY_SKIPPED = 5;

    private static final String DATABASE_NAME = "storage_migration.db";
    private static final int DATABASE_VERSION = 3;
    private static final long TASK_ID = 1L;
    private static final Pattern GALLERY_ID_IN_ERROR = Pattern.compile("(?<!\\d)(\\d{4,})(?!\\d)");

    private static volatile StorageMigrationTaskStore instance;

    public static StorageMigrationTaskStore get(@NonNull Context context) {
        StorageMigrationTaskStore result = instance;
        if (result == null) {
            synchronized (StorageMigrationTaskStore.class) {
                result = instance;
                if (result == null) {
                    result = new StorageMigrationTaskStore(context.getApplicationContext());
                    instance = result;
                }
            }
        }
        return result;
    }

    private StorageMigrationTaskStore(Context context) {
        super(context, DATABASE_NAME, null, DATABASE_VERSION);
        setWriteAheadLoggingEnabled(true);
    }

    @Override
    public void onConfigure(SQLiteDatabase db) {
        super.onConfigure(db);
        db.setForeignKeyConstraintsEnabled(true);
        db.execSQL("PRAGMA synchronous=NORMAL");
    }

    @Override
    public void onCreate(SQLiteDatabase db) {
        db.execSQL("CREATE TABLE task (" +
                "id INTEGER PRIMARY KEY," +
                "direction INTEGER NOT NULL," +
                "local_uri TEXT NOT NULL," +
                "smb_profile TEXT NOT NULL," +
                "auto_skip_invalid INTEGER NOT NULL DEFAULT 1," +
                "state INTEGER NOT NULL," +
                "total_galleries INTEGER NOT NULL DEFAULT 0," +
                "completed_galleries INTEGER NOT NULL DEFAULT 0," +
                "skipped_galleries INTEGER NOT NULL DEFAULT 0," +
                "total_files INTEGER NOT NULL DEFAULT 0," +
                "copied_files INTEGER NOT NULL DEFAULT 0," +
                "total_bytes INTEGER NOT NULL DEFAULT 0," +
                "copied_bytes INTEGER NOT NULL DEFAULT 0," +
                "current_gid INTEGER NOT NULL DEFAULT 0," +
                "failed_gid INTEGER NOT NULL DEFAULT 0," +
                "current_file TEXT," +
                "error TEXT," +
                "updated_at INTEGER NOT NULL)");
        db.execSQL("CREATE TABLE gallery (" +
                "task_id INTEGER NOT NULL," +
                "gid INTEGER NOT NULL," +
                "dirname TEXT NOT NULL," +
                "state INTEGER NOT NULL DEFAULT 0," +
                "copy_checkpoint TEXT," +
                "cleanup_checkpoint TEXT," +
                "total_files INTEGER NOT NULL DEFAULT -1," +
                "total_bytes INTEGER NOT NULL DEFAULT -1," +
                "copied_files INTEGER NOT NULL DEFAULT 0," +
                "copied_bytes INTEGER NOT NULL DEFAULT 0," +
                "skip_reason TEXT," +
                "PRIMARY KEY(task_id, gid)," +
                "FOREIGN KEY(task_id) REFERENCES task(id) ON DELETE CASCADE)");
        db.execSQL("CREATE INDEX gallery_next ON gallery(task_id, state, gid)");
    }

    @Override
    public void onUpgrade(SQLiteDatabase db, int oldVersion, int newVersion) {
        if (oldVersion < 2) {
            // Keep in-progress v1 tasks so a gallery that is already blocking migration can be
            // skipped immediately after upgrading instead of forcing the user to start over.
            db.execSQL("ALTER TABLE task ADD COLUMN skipped_galleries " +
                    "INTEGER NOT NULL DEFAULT 0");
            db.execSQL("ALTER TABLE task ADD COLUMN failed_gid INTEGER NOT NULL DEFAULT 0");
            db.execSQL("ALTER TABLE gallery ADD COLUMN skip_reason TEXT");
        }
        if (oldVersion < 3) {
            db.execSQL("ALTER TABLE task ADD COLUMN auto_skip_invalid " +
                    "INTEGER NOT NULL DEFAULT 1");
        }
    }

    /**
     * Replaces the previous finished/paused task and writes gallery rows in one transaction.
     * Only one row per gallery is stored, so a million source files never become a million
     * in-memory objects or database queue records.
     */
    public int createTask(int direction, @NonNull String localUri,
                          @NonNull String smbProfile,
                          boolean autoSkipInvalid,
                          @NonNull List<DownloadDirname> bindings) {
        SQLiteDatabase db = getWritableDatabase();
        db.beginTransaction();
        int count = 0;
        try {
            db.delete("gallery", null, null);
            db.delete("task", null, null);

            ContentValues task = new ContentValues();
            task.put("id", TASK_ID);
            task.put("direction", direction);
            task.put("local_uri", localUri);
            task.put("smb_profile", smbProfile);
            task.put("auto_skip_invalid", autoSkipInvalid ? 1 : 0);
            task.put("state", TASK_PAUSED);
            task.put("updated_at", System.currentTimeMillis());
            db.insertOrThrow("task", null, task);

            SQLiteStatement insert = db.compileStatement(
                    "INSERT OR IGNORE INTO gallery(task_id,gid,dirname,state) VALUES(?,?,?,?)");
            for (DownloadDirname binding : bindings) {
                if (binding == null || binding.getDirname() == null) continue;
                boolean matches;
                if (direction == DIRECTION_LOCAL_TO_NAS) {
                    matches = !Settings.SOURCE_STORAGE_SMB.equals(binding.getStorageType());
                } else {
                    matches = Settings.SOURCE_STORAGE_SMB.equals(binding.getStorageType())
                            && smbProfile.equals(binding.getStorageProfileId());
                }
                if (!matches) continue;
                insert.clearBindings();
                insert.bindLong(1, TASK_ID);
                insert.bindLong(2, binding.getGid());
                insert.bindString(3, binding.getDirname());
                insert.bindLong(4, GALLERY_PENDING);
                if (insert.executeInsert() != -1L) count++;
            }
            ContentValues totals = new ContentValues();
            totals.put("total_galleries", count);
            db.update("task", totals, "id=?", new String[]{Long.toString(TASK_ID)});
            db.setTransactionSuccessful();
        } finally {
            db.endTransaction();
        }
        return count;
    }

    @Nullable
    public Task getTask() {
        try (Cursor cursor = getReadableDatabase().query("task", null, "id=?",
                new String[]{Long.toString(TASK_ID)}, null, null, null)) {
            if (!cursor.moveToFirst()) return null;
            Task task = new Task();
            task.direction = intValue(cursor, "direction");
            task.localUri = stringValue(cursor, "local_uri");
            task.smbProfile = stringValue(cursor, "smb_profile");
            task.autoSkipInvalid = intValue(cursor, "auto_skip_invalid") != 0;
            task.state = intValue(cursor, "state");
            task.totalGalleries = longValue(cursor, "total_galleries");
            task.completedGalleries = longValue(cursor, "completed_galleries");
            task.skippedGalleries = longValue(cursor, "skipped_galleries");
            task.totalFiles = longValue(cursor, "total_files");
            task.copiedFiles = longValue(cursor, "copied_files");
            task.totalBytes = longValue(cursor, "total_bytes");
            task.copiedBytes = longValue(cursor, "copied_bytes");
            task.currentGid = longValue(cursor, "current_gid");
            task.failedGid = longValue(cursor, "failed_gid");
            task.currentFile = stringValue(cursor, "current_file");
            task.error = stringValue(cursor, "error");
            task.updatedAt = longValue(cursor, "updated_at");
            return task;
        }
    }

    @Nullable
    public GalleryTask nextGallery() {
        try (Cursor cursor = getReadableDatabase().query("gallery", null,
                "task_id=? AND state NOT IN (?,?)", new String[]{Long.toString(TASK_ID),
                        Integer.toString(GALLERY_DONE), Integer.toString(GALLERY_SKIPPED)},
                null, null, "gid ASC", "1")) {
            if (!cursor.moveToFirst()) return null;
            GalleryTask gallery = new GalleryTask();
            gallery.gid = longValue(cursor, "gid");
            gallery.dirname = stringValue(cursor, "dirname");
            gallery.state = intValue(cursor, "state");
            gallery.copyCheckpoint = stringValue(cursor, "copy_checkpoint");
            gallery.cleanupCheckpoint = stringValue(cursor, "cleanup_checkpoint");
            gallery.totalFiles = longValue(cursor, "total_files");
            gallery.totalBytes = longValue(cursor, "total_bytes");
            gallery.copiedFiles = longValue(cursor, "copied_files");
            gallery.copiedBytes = longValue(cursor, "copied_bytes");
            return gallery;
        }
    }

    public void setTaskState(int state, @Nullable String error) {
        ContentValues values = new ContentValues();
        values.put("state", state);
        if (state != TASK_FAILED) values.put("failed_gid", 0L);
        if (error == null) values.putNull("error"); else values.put("error", error);
        values.put("updated_at", System.currentTimeMillis());
        getWritableDatabase().update("task", values, "id=?",
                new String[]{Long.toString(TASK_ID)});
    }

    public void setTaskFailure(@Nullable String error, long failedGid) {
        ContentValues values = new ContentValues();
        values.put("state", TASK_FAILED);
        values.put("failed_gid", Math.max(0L, failedGid));
        if (error == null) values.putNull("error"); else values.put("error", error);
        values.put("updated_at", System.currentTimeMillis());
        getWritableDatabase().update("task", values, "id=?",
                new String[]{Long.toString(TASK_ID)});
    }

    /** Records the gallery before any filesystem work, including failures before the first file. */
    public void setCurrentGallery(long gid) {
        ContentValues values = new ContentValues();
        values.put("current_gid", gid);
        values.putNull("current_file");
        values.put("updated_at", System.currentTimeMillis());
        getWritableDatabase().update("task", values, "id=?",
                new String[]{Long.toString(TASK_ID)});
    }

    /** Returns the failed gallery that the UI can offer to skip, including legacy v1 tasks. */
    public long getSkippableFailedGalleryId() {
        SQLiteDatabase db = getReadableDatabase();
        try (Cursor cursor = db.query("task",
                new String[]{"state", "current_gid", "failed_gid", "error"}, "id=?",
                new String[]{Long.toString(TASK_ID)}, null, null, null)) {
            if (!cursor.moveToFirst() || intValue(cursor, "state") != TASK_FAILED) return 0L;
            return resolveFailedGalleryId(db, longValue(cursor, "failed_gid"),
                    longValue(cursor, "current_gid"), stringValue(cursor, "error"));
        }
    }

    /**
     * Marks only the failed gallery as skipped and leaves its files and storage binding untouched.
     * The task becomes paused so resuming remains safe even if the process stops between the two
     * user actions.
     */
    public boolean skipCurrentFailedGallery() {
        SQLiteDatabase db = getWritableDatabase();
        db.beginTransaction();
        try {
            int taskState;
            long gid;
            long failedGid;
            String reason;
            try (Cursor cursor = db.query("task",
                    new String[]{"state", "current_gid", "failed_gid", "error"},
                    "id=?", new String[]{Long.toString(TASK_ID)}, null, null, null)) {
                if (!cursor.moveToFirst()) return false;
                taskState = intValue(cursor, "state");
                gid = longValue(cursor, "current_gid");
                failedGid = longValue(cursor, "failed_gid");
                reason = stringValue(cursor, "error");
            }
            if (taskState != TASK_FAILED) return false;
            gid = resolveFailedGalleryId(db, failedGid, gid, reason);
            if (gid <= 0L) return false;

            if (!skipGallery(db, gid, reason, TASK_PAUSED)) return false;
            db.setTransactionSuccessful();
            return true;
        } finally {
            db.endTransaction();
        }
    }

    /** Skips a known non-retryable gallery while leaving the task running. */
    public boolean skipInvalidGallery(long gid, @Nullable String reason) {
        SQLiteDatabase db = getWritableDatabase();
        db.beginTransaction();
        try {
            if (!skipGallery(db, gid, reason, TASK_RUNNING)) return false;
            db.setTransactionSuccessful();
            return true;
        } finally {
            db.endTransaction();
        }
    }

    private boolean skipGallery(SQLiteDatabase db, long gid, @Nullable String reason,
                                int nextTaskState) {
        GalleryTask target = gallery(gid, db);
        if (target == null || target.state == GALLERY_DONE || target.state == GALLERY_SKIPPED) {
            return false;
        }
        ContentValues gallery = new ContentValues();
        gallery.put("state", GALLERY_SKIPPED);
        if (reason == null) gallery.putNull("skip_reason");
        else gallery.put("skip_reason", reason);
        int changed = db.update("gallery", gallery, "task_id=? AND gid=?",
                new String[]{Long.toString(TASK_ID), Long.toString(gid)});
        if (changed == 0) return false;

        long galleryFiles = Math.max(0L, target.totalFiles);
        long galleryBytes = Math.max(0L, target.totalBytes);
        db.execSQL("UPDATE task SET skipped_galleries=skipped_galleries+1," +
                        "total_files=MAX(0,total_files-?)," +
                        "copied_files=MAX(0,copied_files-?)," +
                        "total_bytes=MAX(0,total_bytes-?)," +
                        "copied_bytes=MAX(0,copied_bytes-?)," +
                        "state=?,current_gid=0,failed_gid=0,current_file=NULL," +
                        "error=NULL,updated_at=? WHERE id=?",
                new Object[]{galleryFiles, Math.max(0L, target.copiedFiles), galleryBytes,
                        Math.max(0L, target.copiedBytes), nextTaskState,
                        System.currentTimeMillis(), TASK_ID});
        return true;
    }

    private boolean isGalleryPending(SQLiteDatabase db, long gid) {
        try (Cursor cursor = db.query("gallery", new String[]{"state"}, "task_id=? AND gid=?",
                new String[]{Long.toString(TASK_ID), Long.toString(gid)},
                null, null, null)) {
            if (!cursor.moveToFirst()) return false;
            int state = intValue(cursor, "state");
            return state != GALLERY_DONE && state != GALLERY_SKIPPED;
        }
    }

    private long resolveFailedGalleryId(SQLiteDatabase db, long failedGid, long currentGid,
                                         @Nullable String error) {
        if (failedGid > 0L && isGalleryPending(db, failedGid)) return failedGid;
        // v1 stored only current_gid, and failures before the first file left that value at zero.
        if (currentGid > 0L && isGalleryPending(db, currentGid)) return currentGid;
        if (error == null) return 0L;
        Matcher matcher = GALLERY_ID_IN_ERROR.matcher(error);
        while (matcher.find()) {
            try {
                long candidate = Long.parseLong(matcher.group(1));
                if (isGalleryPending(db, candidate)) return candidate;
            } catch (NumberFormatException ignored) {
            }
        }
        return 0L;
    }

    public void beginCopy(long gid, long totalFiles, long totalBytes) {
        SQLiteDatabase db = getWritableDatabase();
        db.beginTransaction();
        try {
            GalleryTask old = gallery(gid, db);
            ContentValues gallery = new ContentValues();
            gallery.put("state", GALLERY_COPYING);
            if (old != null && old.totalFiles < 0) {
                gallery.put("total_files", totalFiles);
                gallery.put("total_bytes", totalBytes);
                db.execSQL("UPDATE task SET total_files=total_files+?," +
                                "total_bytes=total_bytes+?,updated_at=? WHERE id=?",
                        new Object[]{totalFiles, totalBytes, System.currentTimeMillis(), TASK_ID});
            }
            db.update("gallery", gallery, "task_id=? AND gid=?",
                    new String[]{Long.toString(TASK_ID), Long.toString(gid)});
            db.setTransactionSuccessful();
        } finally {
            db.endTransaction();
        }
    }

    public void checkpointCopy(long gid, @Nullable String filename,
                               long filesDelta, long bytesDelta) {
        SQLiteDatabase db = getWritableDatabase();
        db.beginTransaction();
        try {
            ContentValues gallery = new ContentValues();
            if (filename == null) gallery.putNull("copy_checkpoint");
            else gallery.put("copy_checkpoint", filename);
            gallery.put("state", GALLERY_COPYING);
            db.update("gallery", gallery, "task_id=? AND gid=?",
                    new String[]{Long.toString(TASK_ID), Long.toString(gid)});
            db.execSQL("UPDATE gallery SET copied_files=copied_files+?," +
                            "copied_bytes=copied_bytes+? WHERE task_id=? AND gid=?",
                    new Object[]{filesDelta, bytesDelta, TASK_ID, gid});
            db.execSQL("UPDATE task SET copied_files=copied_files+?," +
                            "copied_bytes=copied_bytes+?,current_gid=?,current_file=?," +
                            "updated_at=? WHERE id=?",
                    new Object[]{filesDelta, bytesDelta, gid, filename,
                            System.currentTimeMillis(), TASK_ID});
            db.setTransactionSuccessful();
        } finally {
            db.endTransaction();
        }
    }

    public void setGalleryState(long gid, int state) {
        ContentValues values = new ContentValues();
        values.put("state", state);
        getWritableDatabase().update("gallery", values, "task_id=? AND gid=?",
                new String[]{Long.toString(TASK_ID), Long.toString(gid)});
    }

    public void checkpointCleanup(long gid, @Nullable String filename) {
        SQLiteDatabase db = getWritableDatabase();
        db.beginTransaction();
        try {
            ContentValues values = new ContentValues();
            values.put("state", GALLERY_CLEANUP);
            if (filename == null) values.putNull("cleanup_checkpoint");
            else values.put("cleanup_checkpoint", filename);
            db.update("gallery", values, "task_id=? AND gid=?",
                    new String[]{Long.toString(TASK_ID), Long.toString(gid)});
            ContentValues task = new ContentValues();
            task.put("current_gid", gid);
            if (filename == null) task.putNull("current_file");
            else task.put("current_file", filename);
            task.put("updated_at", System.currentTimeMillis());
            db.update("task", task, "id=?", new String[]{Long.toString(TASK_ID)});
            db.setTransactionSuccessful();
        } finally {
            db.endTransaction();
        }
    }

    public void completeGallery(long gid) {
        SQLiteDatabase db = getWritableDatabase();
        db.beginTransaction();
        try {
            ContentValues gallery = new ContentValues();
            gallery.put("state", GALLERY_DONE);
            db.update("gallery", gallery, "task_id=? AND gid=?",
                    new String[]{Long.toString(TASK_ID), Long.toString(gid)});
            db.execSQL("UPDATE task SET completed_galleries=completed_galleries+1," +
                            "current_gid=0,current_file=NULL,updated_at=? WHERE id=?",
                    new Object[]{System.currentTimeMillis(), TASK_ID});
            db.setTransactionSuccessful();
        } finally {
            db.endTransaction();
        }
    }

    @Nullable
    private GalleryTask gallery(long gid, SQLiteDatabase db) {
        try (Cursor cursor = db.query("gallery", null, "task_id=? AND gid=?",
                new String[]{Long.toString(TASK_ID), Long.toString(gid)},
                null, null, null)) {
            if (!cursor.moveToFirst()) return null;
            GalleryTask gallery = new GalleryTask();
            gallery.gid = gid;
            gallery.dirname = stringValue(cursor, "dirname");
            gallery.state = intValue(cursor, "state");
            gallery.copyCheckpoint = stringValue(cursor, "copy_checkpoint");
            gallery.cleanupCheckpoint = stringValue(cursor, "cleanup_checkpoint");
            gallery.totalFiles = longValue(cursor, "total_files");
            gallery.totalBytes = longValue(cursor, "total_bytes");
            gallery.copiedFiles = longValue(cursor, "copied_files");
            gallery.copiedBytes = longValue(cursor, "copied_bytes");
            return gallery;
        }
    }

    private static int intValue(Cursor cursor, String column) {
        return cursor.getInt(cursor.getColumnIndexOrThrow(column));
    }

    private static long longValue(Cursor cursor, String column) {
        return cursor.getLong(cursor.getColumnIndexOrThrow(column));
    }

    @Nullable
    private static String stringValue(Cursor cursor, String column) {
        int index = cursor.getColumnIndexOrThrow(column);
        return cursor.isNull(index) ? null : cursor.getString(index);
    }

    public static final class Task {
        public int direction;
        public String localUri;
        public String smbProfile;
        public boolean autoSkipInvalid;
        public int state;
        public long totalGalleries;
        public long completedGalleries;
        public long skippedGalleries;
        public long totalFiles;
        public long copiedFiles;
        public long totalBytes;
        public long copiedBytes;
        public long currentGid;
        public long failedGid;
        @Nullable public String currentFile;
        @Nullable public String error;
        public long updatedAt;
    }

    public static final class GalleryTask {
        public long gid;
        public String dirname;
        public int state;
        @Nullable public String copyCheckpoint;
        @Nullable public String cleanupCheckpoint;
        public long totalFiles;
        public long totalBytes;
        public long copiedFiles;
        public long copiedBytes;
    }
}
