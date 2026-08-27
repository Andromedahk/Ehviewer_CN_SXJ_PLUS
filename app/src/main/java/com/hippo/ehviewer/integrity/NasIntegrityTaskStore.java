package com.hippo.ehviewer.integrity;

import android.content.ContentValues;
import android.content.Context;
import android.database.Cursor;
import android.database.sqlite.SQLiteDatabase;
import android.database.sqlite.SQLiteOpenHelper;

import androidx.annotation.NonNull;
import androidx.annotation.Nullable;

import java.util.ArrayList;
import java.util.List;

/** Persistent scan result and repair state for NAS gallery integrity checks. */
public final class NasIntegrityTaskStore extends SQLiteOpenHelper {
    public static final int SCAN_IDLE = 0;
    public static final int SCAN_RUNNING = 1;
    public static final int SCAN_COMPLETED = 2;
    public static final int SCAN_FAILED = 3;
    public static final int SCAN_CANCELLED = 4;

    public static final int ISSUE_MISSING_DIRECTORY = 1;
    public static final int ISSUE_NAME_MISMATCH = 1 << 1;
    public static final int ISSUE_IMAGE_COUNT = 1 << 2;
    public static final int ISSUE_LOCAL_METADATA = 1 << 3;
    public static final int ISSUE_EXTRA_DIRECTORY = 1 << 4;
    public static final int ISSUE_DIRECTORY_UNREADABLE = 1 << 5;

    public static final int ISSUE_OPEN = 0;
    public static final int ISSUE_CHECKING_EH = 1;
    public static final int ISSUE_REDOWNLOADING = 2;
    public static final int ISSUE_REPAIR_FAILED = 3;
    public static final int ISSUE_RESOLVED = 4;
    public static final int ISSUE_SKIPPED = 5;
    public static final int ISSUE_DELETE_FAILED = 6;

    private static final String DATABASE_NAME = "nas_integrity.db";
    private static final int DATABASE_VERSION = 1;
    private static final long SCAN_ID = 1L;

    private static volatile NasIntegrityTaskStore instance;

    public static NasIntegrityTaskStore get(@NonNull Context context) {
        NasIntegrityTaskStore result = instance;
        if (result == null) {
            synchronized (NasIntegrityTaskStore.class) {
                result = instance;
                if (result == null) {
                    result = new NasIntegrityTaskStore(context.getApplicationContext());
                    instance = result;
                }
            }
        }
        return result;
    }

    private NasIntegrityTaskStore(Context context) {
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
        db.execSQL("CREATE TABLE scan (" +
                "id INTEGER PRIMARY KEY," +
                "profile_id TEXT NOT NULL," +
                "state INTEGER NOT NULL," +
                "expected_galleries INTEGER NOT NULL DEFAULT 0," +
                "nas_galleries INTEGER NOT NULL DEFAULT 0," +
                "checked_galleries INTEGER NOT NULL DEFAULT 0," +
                "issue_count INTEGER NOT NULL DEFAULT 0," +
                "error TEXT," +
                "updated_at INTEGER NOT NULL)");
        db.execSQL("CREATE TABLE issue (" +
                "id INTEGER PRIMARY KEY AUTOINCREMENT," +
                "gid INTEGER NOT NULL," +
                "title TEXT," +
                "token TEXT," +
                "label TEXT," +
                "expected_entry INTEGER NOT NULL," +
                "expected_dir TEXT," +
                "actual_dir TEXT," +
                "expected_images INTEGER NOT NULL DEFAULT -1," +
                "actual_images INTEGER NOT NULL DEFAULT -1," +
                "issue_type INTEGER NOT NULL," +
                "status INTEGER NOT NULL DEFAULT 0," +
                "repair_error TEXT)");
        db.execSQL("CREATE INDEX issue_status ON issue(status,id)");
        db.execSQL("CREATE INDEX issue_gid ON issue(gid)");
    }

    @Override
    public void onUpgrade(SQLiteDatabase db, int oldVersion, int newVersion) {
        db.execSQL("DROP TABLE IF EXISTS issue");
        db.execSQL("DROP TABLE IF EXISTS scan");
        onCreate(db);
    }

    public void beginScan(@NonNull String profileId) {
        SQLiteDatabase db = getWritableDatabase();
        db.beginTransaction();
        try {
            db.delete("issue", null, null);
            db.delete("scan", null, null);
            ContentValues values = new ContentValues();
            values.put("id", SCAN_ID);
            values.put("profile_id", profileId);
            values.put("state", SCAN_RUNNING);
            values.put("updated_at", System.currentTimeMillis());
            db.insertOrThrow("scan", null, values);
            db.setTransactionSuccessful();
        } finally {
            db.endTransaction();
        }
    }

    public void setTotals(long expectedGalleries, long nasGalleries) {
        ContentValues values = new ContentValues();
        values.put("expected_galleries", expectedGalleries);
        values.put("nas_galleries", nasGalleries);
        values.put("updated_at", System.currentTimeMillis());
        getWritableDatabase().update("scan", values, "id=?",
                new String[]{Long.toString(SCAN_ID)});
    }

    public void checkpoint(long checkedGalleries) {
        ContentValues values = new ContentValues();
        values.put("checked_galleries", checkedGalleries);
        values.put("updated_at", System.currentTimeMillis());
        getWritableDatabase().update("scan", values, "id=?",
                new String[]{Long.toString(SCAN_ID)});
    }

    public long addIssue(long gid, @Nullable String title, @Nullable String token,
                         @Nullable String label, boolean expectedEntry,
                         @Nullable String expectedDir, @Nullable String actualDir,
                         long expectedImages, long actualImages, int issueType) {
        SQLiteDatabase db = getWritableDatabase();
        db.beginTransaction();
        try {
            ContentValues values = new ContentValues();
            values.put("gid", gid);
            putNullable(values, "title", title);
            putNullable(values, "token", token);
            putNullable(values, "label", label);
            values.put("expected_entry", expectedEntry ? 1 : 0);
            putNullable(values, "expected_dir", expectedDir);
            putNullable(values, "actual_dir", actualDir);
            values.put("expected_images", expectedImages);
            values.put("actual_images", actualImages);
            values.put("issue_type", issueType);
            values.put("status", ISSUE_OPEN);
            long id = db.insertOrThrow("issue", null, values);
            db.execSQL("UPDATE scan SET issue_count=issue_count+1,updated_at=? WHERE id=?",
                    new Object[]{System.currentTimeMillis(), SCAN_ID});
            db.setTransactionSuccessful();
            return id;
        } finally {
            db.endTransaction();
        }
    }

    public void finishScan(long checkedGalleries) {
        setScanState(SCAN_COMPLETED, checkedGalleries, null);
    }

    public void failScan(long checkedGalleries, @Nullable String error) {
        setScanState(SCAN_FAILED, checkedGalleries, error);
    }

    public void cancelScan(long checkedGalleries) {
        setScanState(SCAN_CANCELLED, checkedGalleries, null);
    }

    private void setScanState(int state, long checkedGalleries, @Nullable String error) {
        ContentValues values = new ContentValues();
        values.put("state", state);
        values.put("checked_galleries", checkedGalleries);
        putNullable(values, "error", error);
        values.put("updated_at", System.currentTimeMillis());
        getWritableDatabase().update("scan", values, "id=?",
                new String[]{Long.toString(SCAN_ID)});
    }

    @Nullable
    public Scan getScan() {
        try (Cursor cursor = getReadableDatabase().query("scan", null, "id=?",
                new String[]{Long.toString(SCAN_ID)}, null, null, null)) {
            if (!cursor.moveToFirst()) return null;
            Scan scan = new Scan();
            scan.profileId = stringValue(cursor, "profile_id");
            scan.state = intValue(cursor, "state");
            scan.expectedGalleries = longValue(cursor, "expected_galleries");
            scan.nasGalleries = longValue(cursor, "nas_galleries");
            scan.checkedGalleries = longValue(cursor, "checked_galleries");
            scan.issueCount = longValue(cursor, "issue_count");
            scan.error = stringValue(cursor, "error");
            scan.updatedAt = longValue(cursor, "updated_at");
            return scan;
        }
    }

    @NonNull
    public List<Issue> getIssues() {
        List<Issue> result = new ArrayList<>();
        try (Cursor cursor = getReadableDatabase().query("issue", null, null, null,
                null, null, "CASE status WHEN 0 THEN 0 WHEN 3 THEN 1 WHEN 6 THEN 1 WHEN 1 THEN 2 " +
                        "WHEN 2 THEN 3 WHEN 5 THEN 4 ELSE 5 END,id ASC")) {
            while (cursor.moveToNext()) result.add(readIssue(cursor));
        }
        return result;
    }

    @Nullable
    public Issue getIssue(long id) {
        try (Cursor cursor = getReadableDatabase().query("issue", null, "id=?",
                new String[]{Long.toString(id)}, null, null, null)) {
            return cursor.moveToFirst() ? readIssue(cursor) : null;
        }
    }

    public void setIssueStatus(long id, int status, @Nullable String repairError) {
        SQLiteDatabase db = getWritableDatabase();
        db.beginTransaction();
        try {
            ContentValues values = new ContentValues();
            values.put("status", status);
            putNullable(values, "repair_error", repairError);
            db.update("issue", values, "id=?",
                    new String[]{Long.toString(id)});
            db.execSQL("UPDATE scan SET updated_at=? WHERE id=?",
                    new Object[]{System.currentTimeMillis(), SCAN_ID});
            db.setTransactionSuccessful();
        } finally {
            db.endTransaction();
        }
    }

    private static Issue readIssue(Cursor cursor) {
        Issue issue = new Issue();
        issue.id = longValue(cursor, "id");
        issue.gid = longValue(cursor, "gid");
        issue.title = stringValue(cursor, "title");
        issue.token = stringValue(cursor, "token");
        issue.label = stringValue(cursor, "label");
        issue.expectedEntry = intValue(cursor, "expected_entry") != 0;
        issue.expectedDir = stringValue(cursor, "expected_dir");
        issue.actualDir = stringValue(cursor, "actual_dir");
        issue.expectedImages = longValue(cursor, "expected_images");
        issue.actualImages = longValue(cursor, "actual_images");
        issue.issueType = intValue(cursor, "issue_type");
        issue.status = intValue(cursor, "status");
        issue.repairError = stringValue(cursor, "repair_error");
        return issue;
    }

    private static void putNullable(ContentValues values, String key, @Nullable String value) {
        if (value == null) values.putNull(key); else values.put(key, value);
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

    public static final class Scan {
        public String profileId;
        public int state;
        public long expectedGalleries;
        public long nasGalleries;
        public long checkedGalleries;
        public long issueCount;
        @Nullable public String error;
        public long updatedAt;
    }

    public static final class Issue {
        public long id;
        public long gid;
        @Nullable public String title;
        @Nullable public String token;
        @Nullable public String label;
        public boolean expectedEntry;
        @Nullable public String expectedDir;
        @Nullable public String actualDir;
        public long expectedImages;
        public long actualImages;
        public int issueType;
        public int status;
        @Nullable public String repairError;
    }
}
