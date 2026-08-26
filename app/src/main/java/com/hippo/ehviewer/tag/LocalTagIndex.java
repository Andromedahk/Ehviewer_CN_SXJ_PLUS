package com.hippo.ehviewer.tag;

import android.content.Context;
import android.database.Cursor;
import android.database.sqlite.SQLiteDatabase;
import android.database.sqlite.SQLiteOpenHelper;
import android.database.sqlite.SQLiteStatement;

import androidx.annotation.NonNull;

import java.util.ArrayList;
import java.util.HashSet;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Locale;
import java.util.Set;

/** Local tag lookup. One compact search row per gallery supports substring matching. */
public final class LocalTagIndex extends SQLiteOpenHelper {
    private static final String DATABASE_NAME = "local_gallery_tags.db";
    private static final int DATABASE_VERSION = 2;
    private static final int MAX_QUERY_TERMS = 8;
    private static volatile LocalTagIndex instance;

    public static LocalTagIndex get(@NonNull Context context) {
        LocalTagIndex result = instance;
        if (result == null) {
            synchronized (LocalTagIndex.class) {
                result = instance;
                if (result == null) {
                    result = new LocalTagIndex(context.getApplicationContext());
                    instance = result;
                }
            }
        }
        return result;
    }

    private LocalTagIndex(Context context) {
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
        db.execSQL("CREATE TABLE tag (" +
                "gid INTEGER NOT NULL," +
                "qualified TEXT NOT NULL," +
                "namespace TEXT NOT NULL," +
                "value TEXT NOT NULL," +
                "PRIMARY KEY(gid, qualified)) WITHOUT ROWID");
        db.execSQL("CREATE INDEX tag_qualified ON tag(qualified, gid)");
        db.execSQL("CREATE INDEX tag_value ON tag(value, gid)");
        db.execSQL("CREATE TABLE gallery_search (" +
                "gid INTEGER PRIMARY KEY," +
                "search_text TEXT NOT NULL)");
    }

    @Override
    public void onUpgrade(SQLiteDatabase db, int oldVersion, int newVersion) {
        db.execSQL("DROP TABLE IF EXISTS tag");
        db.execSQL("DROP TABLE IF EXISTS gallery_search");
        onCreate(db);
    }

    public void replace(long gid, @NonNull List<String> tags) {
        SQLiteDatabase db = getWritableDatabase();
        db.beginTransaction();
        try {
            db.delete("tag", "gid=?", new String[]{Long.toString(gid)});
            db.delete("gallery_search", "gid=?", new String[]{Long.toString(gid)});
            SQLiteStatement insert = db.compileStatement(
                    "INSERT OR IGNORE INTO tag(gid,qualified,namespace,value) VALUES(?,?,?,?)");
            StringBuilder searchText = new StringBuilder();
            for (String raw : tags) {
                String qualified = normalize(raw);
                if (qualified.isEmpty()) continue;
                int separator = qualified.indexOf(':');
                String namespace = separator > 0 ? qualified.substring(0, separator) : "";
                String value = separator > 0 ? qualified.substring(separator + 1) : qualified;
                if (value.isEmpty()) continue;
                insert.clearBindings();
                insert.bindLong(1, gid);
                insert.bindString(2, qualified);
                insert.bindString(3, namespace);
                insert.bindString(4, value);
                insert.executeInsert();
                if (searchText.length() > 0) searchText.append('\n');
                searchText.append(qualified);
            }
            if (searchText.length() > 0) {
                SQLiteStatement search = db.compileStatement(
                        "INSERT OR REPLACE INTO gallery_search(gid,search_text) VALUES(?,?)");
                search.bindLong(1, gid);
                search.bindString(2, searchText.toString());
                search.executeInsert();
            }
            db.setTransactionSuccessful();
        } finally {
            db.endTransaction();
        }
    }

    public void remove(long gid) {
        SQLiteDatabase db = getWritableDatabase();
        db.beginTransaction();
        try {
            String[] args = new String[]{Long.toString(gid)};
            db.delete("tag", "gid=?", args);
            db.delete("gallery_search", "gid=?", args);
            db.setTransactionSuccessful();
        } finally {
            db.endTransaction();
        }
    }

    /**
     * Double spaces/newlines separate required terms. Every term is a case-insensitive substring,
     * so incomplete words and namespace-qualified fragments both match. Only this local database
     * is read; source image folders and SMB storage are never touched.
     */
    @NonNull
    public Set<Long> search(@NonNull String query) {
        List<String> terms = splitTerms(query);
        if (terms.isEmpty()) return new HashSet<>();

        StringBuilder sql = new StringBuilder("SELECT gid FROM gallery_search WHERE ");
        List<String> args = new ArrayList<>();
        for (int i = 0; i < terms.size(); i++) {
            if (i > 0) sql.append(" AND ");
            sql.append("instr(search_text, ?) > 0");
            args.add(terms.get(i));
        }

        Set<Long> result = new LinkedHashSet<>();
        try (Cursor cursor = getReadableDatabase().rawQuery(sql.toString(),
                args.toArray(new String[0]))) {
            while (cursor.moveToNext()) result.add(cursor.getLong(0));
        }
        return result;
    }

    public boolean hasTags(long gid) {
        try (Cursor cursor = getReadableDatabase().rawQuery(
                "SELECT 1 FROM gallery_search WHERE gid=? LIMIT 1",
                new String[]{Long.toString(gid)})) {
            return cursor.moveToFirst();
        }
    }

    @NonNull
    public List<String> getTags(long gid) {
        List<String> result = new ArrayList<>();
        try (Cursor cursor = getReadableDatabase().rawQuery(
                "SELECT qualified FROM tag WHERE gid=? ORDER BY qualified",
                new String[]{Long.toString(gid)})) {
            while (cursor.moveToNext()) result.add(cursor.getString(0));
        }
        return result;
    }

    @NonNull
    private static List<String> splitTerms(String query) {
        String normalized = query == null ? "" : query.trim().toLowerCase(Locale.ROOT);
        if (normalized.isEmpty()) return new ArrayList<>();
        String[] raw = normalized.split("(?:\\s{2,}|\\n+)");
        List<String> result = new ArrayList<>(Math.min(raw.length, MAX_QUERY_TERMS));
        for (String term : raw) {
            String value = normalize(term);
            if (value.endsWith("*")) value = value.substring(0, value.length() - 1).trim();
            if (!value.isEmpty() && !result.contains(value)) result.add(value);
            if (result.size() == MAX_QUERY_TERMS) break;
        }
        return result;
    }

    @NonNull
    static String normalize(String value) {
        if (value == null) return "";
        String normalized = value.trim().toLowerCase(Locale.ROOT);
        int separator = normalized.indexOf(':');
        if (separator >= 0) {
            String namespace = normalized.substring(0, separator).trim();
            String name = normalized.substring(separator + 1).trim();
            return namespace.isEmpty() ? name : namespace + ':' + name;
        }
        return normalized;
    }

}
