package com.hippo.ehviewer.download;

import android.content.ContentValues;
import android.content.Context;
import android.database.Cursor;
import android.database.sqlite.SQLiteDatabase;
import android.database.sqlite.SQLiteOpenHelper;

import androidx.annotation.NonNull;
import androidx.annotation.Nullable;

import java.util.ArrayList;
import java.util.Collections;
import java.util.List;

/** Durable queue for SMB gallery folders that still need to be moved into DEL. */
public final class NasDeletionTaskStore extends SQLiteOpenHelper {
    private static final String DATABASE_NAME = "nas_deletion_queue.db";
    private static final int DATABASE_VERSION = 1;

    private static volatile NasDeletionTaskStore instance;

    @NonNull
    public static NasDeletionTaskStore get(@NonNull Context context) {
        NasDeletionTaskStore result = instance;
        if (result == null) {
            synchronized (NasDeletionTaskStore.class) {
                result = instance;
                if (result == null) {
                    result = new NasDeletionTaskStore(context.getApplicationContext());
                    instance = result;
                }
            }
        }
        return result;
    }

    private NasDeletionTaskStore(Context context) {
        super(context, DATABASE_NAME, null, DATABASE_VERSION);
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
                "id INTEGER PRIMARY KEY AUTOINCREMENT," +
                "gid INTEGER NOT NULL," +
                "title TEXT," +
                "profile_id TEXT NOT NULL," +
                "dirname TEXT NOT NULL," +
                "created_at INTEGER NOT NULL," +
                "attempts INTEGER NOT NULL DEFAULT 0," +
                "last_error TEXT," +
                "UNIQUE(profile_id,dirname))");
        db.execSQL("CREATE INDEX task_created ON task(created_at,id)");
    }

    @Override
    public void onUpgrade(SQLiteDatabase db, int oldVersion, int newVersion) {
        db.execSQL("DROP TABLE IF EXISTS task");
        onCreate(db);
    }

    public boolean enqueue(long gid, @Nullable String title, @NonNull String profileId,
                           @NonNull String dirname) {
        return enqueueAll(Collections.singletonList(
                new EnqueueRequest(gid, title, profileId, dirname)));
    }

    /** Stores a bulk delete request in one transaction so range deletion does not block per item. */
    public boolean enqueueAll(@NonNull List<EnqueueRequest> requests) {
        if (requests.isEmpty()) return true;
        SQLiteDatabase db = getWritableDatabase();
        db.beginTransaction();
        try {
            for (EnqueueRequest request : requests) {
                ContentValues values = new ContentValues();
                values.put("gid", request.gid);
                putNullable(values, "title", request.title);
                values.put("profile_id", request.profileId);
                values.put("dirname", request.dirname);
                values.put("created_at", request.createdAt);
                values.put("attempts", 0);
                values.putNull("last_error");
                if (db.insertWithOnConflict("task", null, values,
                        SQLiteDatabase.CONFLICT_REPLACE) == -1L) return false;
            }
            db.setTransactionSuccessful();
            return true;
        } finally {
            db.endTransaction();
        }
    }

    @NonNull
    public List<Task> getTasks(int limit) {
        List<Task> result = new ArrayList<>();
        String limitValue = Integer.toString(Math.max(1, limit));
        try (Cursor cursor = getReadableDatabase().query("task", null, null, null,
                null, null, "created_at ASC,id ASC", limitValue)) {
            while (cursor.moveToNext()) result.add(readTask(cursor));
        }
        return result;
    }

    public void complete(long id) {
        getWritableDatabase().delete("task", "id=?", new String[]{Long.toString(id)});
    }

    public void fail(long id, @Nullable String error) {
        getWritableDatabase().execSQL(
                "UPDATE task SET attempts=attempts+1,last_error=? WHERE id=?",
                new Object[]{error, id});
    }

    public int count() {
        try (Cursor cursor = getReadableDatabase().rawQuery("SELECT COUNT(*) FROM task", null)) {
            return cursor.moveToFirst() ? cursor.getInt(0) : 0;
        }
    }

    @NonNull
    private static Task readTask(Cursor cursor) {
        Task task = new Task();
        task.id = cursor.getLong(cursor.getColumnIndexOrThrow("id"));
        task.gid = cursor.getLong(cursor.getColumnIndexOrThrow("gid"));
        task.title = nullableString(cursor, "title");
        task.profileId = cursor.getString(cursor.getColumnIndexOrThrow("profile_id"));
        task.dirname = cursor.getString(cursor.getColumnIndexOrThrow("dirname"));
        task.createdAt = cursor.getLong(cursor.getColumnIndexOrThrow("created_at"));
        task.attempts = cursor.getInt(cursor.getColumnIndexOrThrow("attempts"));
        task.lastError = nullableString(cursor, "last_error");
        return task;
    }

    private static void putNullable(ContentValues values, String key, @Nullable String value) {
        if (value == null) values.putNull(key); else values.put(key, value);
    }

    @Nullable
    private static String nullableString(Cursor cursor, String column) {
        int index = cursor.getColumnIndexOrThrow(column);
        return cursor.isNull(index) ? null : cursor.getString(index);
    }

    public static final class Task {
        public long id;
        public long gid;
        @Nullable public String title;
        public String profileId;
        public String dirname;
        public long createdAt;
        public int attempts;
        @Nullable public String lastError;
    }

    public static final class EnqueueRequest {
        public final long gid;
        @Nullable public final String title;
        public final String profileId;
        public final String dirname;
        public final long createdAt;

        public EnqueueRequest(long gid, @Nullable String title, @NonNull String profileId,
                              @NonNull String dirname) {
            this.gid = gid;
            this.title = title;
            this.profileId = profileId;
            this.dirname = dirname;
            this.createdAt = System.currentTimeMillis();
        }
    }
}
