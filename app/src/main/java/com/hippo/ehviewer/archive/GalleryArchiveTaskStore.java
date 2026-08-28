package com.hippo.ehviewer.archive;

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

/** Persistent gallery-level queue for local source-image ZIP archives. */
public final class GalleryArchiveTaskStore extends SQLiteOpenHelper {
    public static final int TASK_RUNNING = 1;
    public static final int TASK_PAUSED = 2;
    public static final int TASK_FAILED = 3;
    public static final int TASK_COMPLETED = 4;

    private static final int GALLERY_PENDING = 0;
    private static final int GALLERY_RUNNING = 1;
    private static final int GALLERY_DONE = 2;
    private static final int GALLERY_SKIPPED = 3;
    private static final long TASK_ID = 1L;
    private static volatile GalleryArchiveTaskStore instance;

    public static GalleryArchiveTaskStore get(@NonNull Context context) {
        GalleryArchiveTaskStore result = instance;
        if (result == null) {
            synchronized (GalleryArchiveTaskStore.class) {
                result = instance;
                if (result == null) {
                    result = new GalleryArchiveTaskStore(context.getApplicationContext());
                    instance = result;
                }
            }
        }
        return result;
    }

    private GalleryArchiveTaskStore(Context context) {
        super(context, "gallery_archive.db", null, 1);
        setWriteAheadLoggingEnabled(true);
    }

    @Override
    public void onConfigure(SQLiteDatabase db) {
        super.onConfigure(db);
        db.execSQL("PRAGMA synchronous=NORMAL");
    }

    @Override
    public void onCreate(SQLiteDatabase db) {
        db.execSQL("CREATE TABLE task (" +
                "id INTEGER PRIMARY KEY," +
                "source_uri TEXT NOT NULL," +
                "destination_uri TEXT NOT NULL," +
                "state INTEGER NOT NULL," +
                "total_galleries INTEGER NOT NULL DEFAULT 0," +
                "completed_galleries INTEGER NOT NULL DEFAULT 0," +
                "skipped_galleries INTEGER NOT NULL DEFAULT 0," +
                "current_gid INTEGER NOT NULL DEFAULT 0," +
                "current_file TEXT," +
                "error TEXT," +
                "updated_at INTEGER NOT NULL)");
        db.execSQL("CREATE TABLE gallery (" +
                "gid INTEGER PRIMARY KEY," +
                "dirname TEXT NOT NULL," +
                "state INTEGER NOT NULL DEFAULT 0," +
                "skip_reason TEXT)");
        db.execSQL("CREATE INDEX gallery_archive_next ON gallery(state,gid)");
    }

    @Override
    public void onUpgrade(SQLiteDatabase db, int oldVersion, int newVersion) {}

    /** Builds a queue of completed galleries whose original-image binding is local. */
    public int createTask(@NonNull String sourceUri, @NonNull String destinationUri,
                          @NonNull List<DownloadDirname> bindings) {
        SQLiteDatabase db = getWritableDatabase();
        db.beginTransaction();
        int count = 0;
        try {
            db.delete("gallery", null, null);
            db.delete("task", null, null);
            SQLiteStatement insert = db.compileStatement(
                    "INSERT OR IGNORE INTO gallery(gid,dirname,state) VALUES(?,?,?)");
            for (DownloadDirname binding : bindings) {
                if (binding == null || binding.getDirname() == null
                        || Settings.SOURCE_STORAGE_SMB.equals(binding.getStorageType())) continue;
                insert.clearBindings();
                insert.bindLong(1, binding.getGid());
                insert.bindString(2, binding.getDirname());
                insert.bindLong(3, GALLERY_PENDING);
                if (insert.executeInsert() != -1L) count++;
            }
            ContentValues task = new ContentValues();
            task.put("id", TASK_ID);
            task.put("source_uri", sourceUri);
            task.put("destination_uri", destinationUri);
            task.put("state", TASK_PAUSED);
            task.put("total_galleries", count);
            task.put("updated_at", System.currentTimeMillis());
            db.insertOrThrow("task", null, task);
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
            task.sourceUri = stringValue(cursor, "source_uri");
            task.destinationUri = stringValue(cursor, "destination_uri");
            task.state = intValue(cursor, "state");
            task.totalGalleries = longValue(cursor, "total_galleries");
            task.completedGalleries = longValue(cursor, "completed_galleries");
            task.skippedGalleries = longValue(cursor, "skipped_galleries");
            task.currentGid = longValue(cursor, "current_gid");
            task.currentFile = stringValue(cursor, "current_file");
            task.error = stringValue(cursor, "error");
            return task;
        }
    }

    @Nullable
    public GalleryTask nextGallery() {
        try (Cursor cursor = getReadableDatabase().query("gallery", null,
                "state NOT IN (?,?)", new String[]{Integer.toString(GALLERY_DONE),
                        Integer.toString(GALLERY_SKIPPED)}, null, null, "gid ASC", "1")) {
            if (!cursor.moveToFirst()) return null;
            return new GalleryTask(longValue(cursor, "gid"), stringValue(cursor, "dirname"));
        }
    }

    public void setRunning() {
        updateTask(TASK_RUNNING, null, null, null);
    }

    public void setPaused() {
        updateTask(TASK_PAUSED, null, null, null);
    }

    public void setFailed(@NonNull String error) {
        updateTask(TASK_FAILED, null, null, error);
    }

    public void setCompleted() {
        updateTask(TASK_COMPLETED, 0L, null, null);
    }

    public void setCurrent(long gid, @Nullable String file) {
        ContentValues gallery = new ContentValues();
        gallery.put("state", GALLERY_RUNNING);
        getWritableDatabase().update("gallery", gallery, "gid=?",
                new String[]{Long.toString(gid)});
        updateTask(null, gid, file, null);
    }

    public void markCompleted(long gid) {
        finishGallery(gid, GALLERY_DONE, null, "completed_galleries");
    }

    public void markSkipped(long gid, @NonNull String reason) {
        finishGallery(gid, GALLERY_SKIPPED, reason, "skipped_galleries");
    }

    private void finishGallery(long gid, int state, @Nullable String reason,
                               @NonNull String counter) {
        SQLiteDatabase db = getWritableDatabase();
        db.beginTransaction();
        try {
            ContentValues gallery = new ContentValues();
            gallery.put("state", state);
            gallery.put("skip_reason", reason);
            db.update("gallery", gallery, "gid=?", new String[]{Long.toString(gid)});
            ContentValues task = new ContentValues();
            task.put("current_gid", 0L);
            task.putNull("current_file");
            task.put("error", reason);
            task.put("updated_at", System.currentTimeMillis());
            db.update("task", task, "id=?", new String[]{Long.toString(TASK_ID)});
            db.execSQL("UPDATE task SET " + counter + "=" + counter + "+1 WHERE id=" + TASK_ID);
            db.setTransactionSuccessful();
        } finally {
            db.endTransaction();
        }
    }

    private void updateTask(@Nullable Integer state, @Nullable Long gid,
                            @Nullable String file, @Nullable String error) {
        ContentValues values = new ContentValues();
        if (state != null) values.put("state", state);
        if (gid != null) values.put("current_gid", gid);
        if (file != null) values.put("current_file", file); else values.putNull("current_file");
        if (error != null) values.put("error", error);
        values.put("updated_at", System.currentTimeMillis());
        getWritableDatabase().update("task", values, "id=?",
                new String[]{Long.toString(TASK_ID)});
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
        public String sourceUri;
        public String destinationUri;
        public int state;
        public long totalGalleries;
        public long completedGalleries;
        public long skippedGalleries;
        public long currentGid;
        @Nullable public String currentFile;
        @Nullable public String error;
    }

    public static final class GalleryTask {
        public final long gid;
        public final String dirname;

        GalleryTask(long gid, String dirname) {
            this.gid = gid;
            this.dirname = dirname;
        }
    }
}
