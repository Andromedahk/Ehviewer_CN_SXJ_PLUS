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

/** Indexed local tag lookup. Queries are ANDed and use B-tree prefix ranges. */
public final class LocalTagIndex extends SQLiteOpenHelper {
    private static final String DATABASE_NAME = "local_gallery_tags.db";
    private static final int DATABASE_VERSION = 1;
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
    }

    @Override
    public void onUpgrade(SQLiteDatabase db, int oldVersion, int newVersion) {
        db.execSQL("DROP TABLE IF EXISTS tag");
        onCreate(db);
    }

    public void replace(long gid, @NonNull List<String> tags) {
        SQLiteDatabase db = getWritableDatabase();
        db.beginTransaction();
        try {
            db.delete("tag", "gid=?", new String[]{Long.toString(gid)});
            SQLiteStatement insert = db.compileStatement(
                    "INSERT OR IGNORE INTO tag(gid,qualified,namespace,value) VALUES(?,?,?,?)");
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
            }
            db.setTransactionSuccessful();
        } finally {
            db.endTransaction();
        }
    }

    public void remove(long gid) {
        getWritableDatabase().delete("tag", "gid=?", new String[]{Long.toString(gid)});
    }

    /**
     * Double spaces/newlines separate multiple required tags. A namespace may be supplied as
     * "female:...". Each term uses prefix matching, which stays index-backed and predictable.
     */
    @NonNull
    public Set<Long> search(@NonNull String query) {
        List<String> terms = splitTerms(query);
        if (terms.isEmpty()) return new HashSet<>();

        StringBuilder sql = new StringBuilder("SELECT DISTINCT t0.gid FROM tag t0 ");
        for (int i = 1; i < terms.size(); i++) {
            sql.append("JOIN tag t").append(i).append(" ON t")
                    .append(i).append(".gid=t0.gid ");
        }
        sql.append("WHERE ");
        List<String> args = new ArrayList<>();
        for (int i = 0; i < terms.size(); i++) {
            if (i > 0) sql.append(" AND ");
            String term = terms.get(i);
            boolean qualified = term.indexOf(':') >= 0;
            String column = qualified ? "qualified" : "value";
            sql.append("(t").append(i).append('.').append(column)
                    .append(">=? AND t").append(i).append('.').append(column)
                    .append("<?)");
            args.add(term);
            args.add(upperBound(term));
        }

        Set<Long> result = new LinkedHashSet<>();
        try (Cursor cursor = getReadableDatabase().rawQuery(sql.toString(),
                args.toArray(new String[0]))) {
            while (cursor.moveToNext()) result.add(cursor.getLong(0));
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

    private static String upperBound(String prefix) {
        return prefix + '\uffff';
    }
}
