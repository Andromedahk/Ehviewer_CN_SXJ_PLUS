package com.hippo.ehviewer.tag;

import android.content.ContentValues;
import android.content.Context;
import android.database.Cursor;
import android.database.sqlite.SQLiteDatabase;
import android.database.sqlite.SQLiteOpenHelper;
import android.database.sqlite.SQLiteStatement;

import androidx.annotation.NonNull;
import androidx.annotation.Nullable;

import com.hippo.ehviewer.dao.DownloadInfo;

import java.util.ArrayList;
import java.util.List;

/** Persistent queue for refreshing tags of already-downloaded galleries. */
public final class LocalTagUpdateTaskStore extends SQLiteOpenHelper {
    public static final int MODE_ALL = 0;
    public static final int MODE_MISSING_ONLY = 1;

    public static final int STATE_RUNNING = 1;
    public static final int STATE_PAUSED = 2;
    public static final int STATE_FAILED = 3;
    public static final int STATE_COMPLETED = 4;
    public static final int STATE_TERMINATED = 5;

    private static final String DATABASE_NAME = "local_tag_update.db";
    private static final int DATABASE_VERSION = 1;
    private static final long TASK_ID = 1L;
    private static volatile LocalTagUpdateTaskStore instance;

    private final Context context;

    public static LocalTagUpdateTaskStore get(@NonNull Context context) {
        LocalTagUpdateTaskStore result = instance;
        if (result == null) {
            synchronized (LocalTagUpdateTaskStore.class) {
                result = instance;
                if (result == null) {
                    result = new LocalTagUpdateTaskStore(context.getApplicationContext());
                    instance = result;
                }
            }
        }
        return result;
    }

    private LocalTagUpdateTaskStore(Context context) {
        super(context, DATABASE_NAME, null, DATABASE_VERSION);
        this.context = context;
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
                "mode INTEGER NOT NULL," +
                "state INTEGER NOT NULL," +
                "total INTEGER NOT NULL DEFAULT 0," +
                "completed INTEGER NOT NULL DEFAULT 0," +
                "status_tagged INTEGER NOT NULL DEFAULT 0," +
                "next_position INTEGER NOT NULL DEFAULT 0," +
                "current_gid INTEGER NOT NULL DEFAULT 0," +
                "error TEXT," +
                "updated_at INTEGER NOT NULL)");
        db.execSQL("CREATE TABLE item (" +
                "position INTEGER PRIMARY KEY," +
                "gid INTEGER NOT NULL," +
                "token TEXT)");
    }

    @Override
    public void onUpgrade(SQLiteDatabase db, int oldVersion, int newVersion) {
        db.execSQL("DROP TABLE IF EXISTS item");
        db.execSQL("DROP TABLE IF EXISTS task");
        onCreate(db);
    }

    public int createTask(int mode, @NonNull List<DownloadInfo> downloads) {
        LocalGalleryTagStore.ensureIndexNow(context);
        List<DownloadInfo> selected = new ArrayList<>();
        LocalTagIndex index = LocalTagIndex.get(context);
        for (DownloadInfo info : downloads) {
            if (info == null || info.gid <= 0) continue;
            if (mode == MODE_MISSING_ONLY && index.hasTags(info.gid)) continue;
            selected.add(info);
        }

        SQLiteDatabase db = getWritableDatabase();
        db.beginTransaction();
        try {
            db.delete("item", null, null);
            db.delete("task", null, null);
            ContentValues task = new ContentValues();
            task.put("id", TASK_ID);
            task.put("mode", mode);
            task.put("state", STATE_PAUSED);
            task.put("total", selected.size());
            task.put("updated_at", System.currentTimeMillis());
            db.insertOrThrow("task", null, task);
            SQLiteStatement insert = db.compileStatement(
                    "INSERT INTO item(position,gid,token) VALUES(?,?,?)");
            for (int position = 0; position < selected.size(); position++) {
                DownloadInfo info = selected.get(position);
                insert.clearBindings();
                insert.bindLong(1, position);
                insert.bindLong(2, info.gid);
                if (info.token == null) insert.bindNull(3); else insert.bindString(3, info.token);
                insert.executeInsert();
            }
            db.setTransactionSuccessful();
        } finally {
            db.endTransaction();
        }
        return selected.size();
    }

    @Nullable
    public Task getTask() {
        try (Cursor cursor = getReadableDatabase().query("task", null, "id=?",
                new String[]{Long.toString(TASK_ID)}, null, null, null)) {
            if (!cursor.moveToFirst()) return null;
            Task result = new Task();
            result.mode = intValue(cursor, "mode");
            result.state = intValue(cursor, "state");
            result.total = longValue(cursor, "total");
            result.completed = longValue(cursor, "completed");
            result.statusTagged = longValue(cursor, "status_tagged");
            result.nextPosition = longValue(cursor, "next_position");
            result.currentGid = longValue(cursor, "current_gid");
            result.error = stringValue(cursor, "error");
            result.updatedAt = longValue(cursor, "updated_at");
            return result;
        }
    }

    @NonNull
    public List<Item> nextItems(int limit) {
        Task task = getTask();
        List<Item> result = new ArrayList<>();
        if (task == null || limit <= 0) return result;
        try (Cursor cursor = getReadableDatabase().query("item", null, "position>=?",
                new String[]{Long.toString(task.nextPosition)}, null, null,
                "position ASC", Integer.toString(limit))) {
            while (cursor.moveToNext()) {
                Item item = new Item();
                item.position = longValue(cursor, "position");
                item.gid = longValue(cursor, "gid");
                item.token = stringValue(cursor, "token");
                result.add(item);
            }
        }
        return result;
    }

    public void setState(int state, @Nullable String error) {
        ContentValues values = new ContentValues();
        values.put("state", state);
        if (error == null) values.putNull("error"); else values.put("error", error);
        values.put("updated_at", System.currentTimeMillis());
        getWritableDatabase().update("task", values, "id=?",
                new String[]{Long.toString(TASK_ID)});
    }

    public void setCurrent(long gid) {
        ContentValues values = new ContentValues();
        values.put("current_gid", gid);
        values.put("updated_at", System.currentTimeMillis());
        getWritableDatabase().update("task", values, "id=?",
                new String[]{Long.toString(TASK_ID)});
    }

    public void completeItem(@NonNull Item item, boolean statusTagged) {
        SQLiteDatabase db = getWritableDatabase();
        db.beginTransaction();
        try {
            db.execSQL("UPDATE task SET completed=completed+1,status_tagged=status_tagged+?," +
                            "next_position=?,current_gid=0,error=NULL,updated_at=? WHERE id=?",
                    new Object[]{statusTagged ? 1 : 0, item.position + 1,
                            System.currentTimeMillis(), TASK_ID});
            db.setTransactionSuccessful();
        } finally {
            db.endTransaction();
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
        public int mode;
        public int state;
        public long total;
        public long completed;
        public long statusTagged;
        public long nextPosition;
        public long currentGid;
        @Nullable public String error;
        public long updatedAt;
    }

    public static final class Item {
        public long position;
        public long gid;
        @Nullable public String token;
    }
}
