package com.hippo.ehviewer.tag;

import android.content.Context;
import android.content.SharedPreferences;
import android.os.Handler;
import android.os.Looper;
import android.util.Log;

import androidx.annotation.NonNull;
import androidx.annotation.Nullable;

import com.alibaba.fastjson.JSONArray;
import com.alibaba.fastjson.JSONObject;
import com.hippo.ehviewer.EhApplication;
import com.hippo.ehviewer.EhDB;
import com.hippo.ehviewer.client.data.GalleryDetail;
import com.hippo.ehviewer.client.data.GalleryInfo;
import com.hippo.ehviewer.client.data.GalleryTagGroup;
import com.hippo.ehviewer.dao.DownloadInfo;
import com.hippo.ehviewer.dao.GalleryTags;
import com.hippo.ehviewer.spider.SpiderDen;
import com.hippo.lib.yorozuya.IOUtils;
import com.hippo.unifile.UniFile;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Set;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/** Writes per-gallery .extag JSON files and maintains the indexed local search database. */
public final class LocalGalleryTagStore {
    private static final String TAG = "LocalGalleryTagStore";
    private static final int FORMAT_VERSION = 1;
    private static final int INDEX_REBUILD_VERSION = 2;
    private static final String PREFS = "local_gallery_tag_store";
    private static final String KEY_REBUILD_VERSION = "rebuild_version";
    private static final ExecutorService EXECUTOR = Executors.newSingleThreadExecutor();
    private static final Handler MAIN = new Handler(Looper.getMainLooper());
    private static final Object WRITE_LOCK = new Object();
    private static final Object REBUILD_LOCK = new Object();

    public interface SearchCallback {
        void onResult(@NonNull Set<Long> gids);
        void onFailure(@NonNull Throwable error);
    }

    private LocalGalleryTagStore() {
    }

    /** Snapshot on the caller thread, then perform all file/database I/O in order off-main. */
    public static void scheduleWrite(@NonNull GalleryInfo info) {
        TagSnapshot snapshot = snapshot(info);
        if (snapshot.tags.isEmpty()) return;
        Context context = EhApplication.getInstance().getApplicationContext();
        EXECUTOR.execute(() -> writeSnapshot(context, snapshot));
    }

    /** Writes the extag and its local index synchronously on the caller's worker thread. */
    public static boolean writeNow(@NonNull GalleryInfo info) {
        TagSnapshot snapshot = snapshot(info);
        return !snapshot.tags.isEmpty() && writeSnapshot(
                EhApplication.getInstance().getApplicationContext(), snapshot);
    }

    /** Saves namespace-qualified gdata API tags to the legacy DB, extag and local index. */
    public static boolean writeApiTagsNow(@NonNull GalleryInfo info) {
        TagSnapshot snapshot = snapshot(info);
        if (snapshot.tags.isEmpty()) return false;
        GalleryTags database = galleryTagsFromQualified(info.gid, snapshot.tags);
        if (EhDB.inGalleryTags(info.gid)) EhDB.updateGalleryTags(database);
        else EhDB.insertGalleryTags(database);
        return writeSnapshot(EhApplication.getInstance().getApplicationContext(), snapshot);
    }

    /** Adds one deterministic status tag while preserving any tags already stored locally. */
    public static boolean writeStatusNow(long gid, @NonNull String prompt) {
        Context context = EhApplication.getInstance().getApplicationContext();
        rebuildLegacyIndexIfNeeded(context);
        List<String> tags = LocalTagIndex.get(context).getTags(gid);
        for (int i = tags.size() - 1; i >= 0; i--) {
            if (tags.get(i).startsWith("status:")) tags.remove(i);
        }
        String compact = prompt.replaceAll("\\s+", " ").trim();
        if (compact.isEmpty()) compact = "unknown response";
        String responseId = Integer.toHexString(compact.toLowerCase(java.util.Locale.ROOT)
                .hashCode());
        if (compact.length() > 160) compact = compact.substring(0, 160);
        tags.add("status:" + compact + " [" + responseId + "]");
        return writeSnapshot(context, new TagSnapshot(galleryInfo(gid), tags));
    }

    public static void ensureIndexNow(@NonNull Context context) {
        rebuildLegacyIndexIfNeeded(context.getApplicationContext());
    }

    public static boolean hasLocalTags(@NonNull Context context, long gid) {
        Context appContext = context.getApplicationContext();
        rebuildLegacyIndexIfNeeded(appContext);
        return LocalTagIndex.get(appContext).hasTags(gid);
    }

    public static void scheduleWrite(long gid, @NonNull GalleryTags tags) {
        List<String> values = tagsFromDatabase(tags);
        if (values.isEmpty()) return;
        Context context = EhApplication.getInstance().getApplicationContext();
        EXECUTOR.execute(() -> writeSnapshot(context,
                new TagSnapshot(galleryInfo(gid), values)));
    }

    public static void remove(long gid) {
        Context context = EhApplication.getInstance().getApplicationContext();
        EXECUTOR.execute(() -> LocalTagIndex.get(context).remove(gid));
    }

    public static void searchAsync(@NonNull Context context, @NonNull String query,
                                   @NonNull SearchCallback callback) {
        Context appContext = context.getApplicationContext();
        EXECUTOR.execute(() -> {
            try {
                rebuildLegacyIndexIfNeeded(appContext);
                Set<Long> result = LocalTagIndex.get(appContext).search(query);
                MAIN.post(() -> callback.onResult(result));
            } catch (Throwable error) {
                MAIN.post(() -> callback.onFailure(error));
            }
        });
    }

    private static boolean writeSnapshot(Context context, TagSnapshot snapshot) {
        synchronized (WRITE_LOCK) {
            return writeSnapshotLocked(context, snapshot);
        }
    }

    private static boolean writeSnapshotLocked(Context context, TagSnapshot snapshot) {
        UniFile metadataDir = SpiderDen.getGalleryMetadataDir(snapshot.galleryInfo);
        if (metadataDir == null || !metadataDir.ensureDir()) return false;
        String filename = snapshot.gid + ".extag";
        UniFile temporary = metadataDir.createFile(filename + ".tmp");
        if (temporary == null) return false;

        JSONObject root = new JSONObject(true);
        root.put("version", FORMAT_VERSION);
        root.put("gid", snapshot.gid);
        root.put("updatedAt", System.currentTimeMillis());
        JSONArray array = new JSONArray();
        for (String qualified : snapshot.tags) {
            String normalized = LocalTagIndex.normalize(qualified);
            if (normalized.isEmpty()) continue;
            int separator = normalized.indexOf(':');
            JSONObject tag = new JSONObject(true);
            tag.put("namespace", separator > 0 ? normalized.substring(0, separator) : "");
            tag.put("name", separator > 0 ? normalized.substring(separator + 1) : normalized);
            tag.put("qualified", normalized);
            array.add(tag);
        }
        root.put("tags", array);

        OutputStream output = null;
        boolean written = false;
        try {
            output = temporary.openOutputStream();
            output.write(root.toJSONString().getBytes(StandardCharsets.UTF_8));
            output.flush();
            output.close();
            output = null;
            UniFile existing = metadataDir.findFile(filename);
            if (existing != null && !existing.delete()) return false;
            written = temporary.renameTo(filename);
        } catch (IOException error) {
            Log.w(TAG, "Unable to write " + filename, error);
        } finally {
            IOUtils.closeQuietly(output);
            if (!written) temporary.delete();
        }
        if (written) LocalTagIndex.get(context).replace(snapshot.gid, snapshot.tags);
        return written;
    }

    private static void rebuildLegacyIndexIfNeeded(Context context) {
        synchronized (REBUILD_LOCK) {
            SharedPreferences preferences = context.getSharedPreferences(
                    PREFS, Context.MODE_PRIVATE);
            if (preferences.getInt(KEY_REBUILD_VERSION, 0) >= INDEX_REBUILD_VERSION) return;
            LocalTagIndex index = LocalTagIndex.get(context);

            for (GalleryTags tags : EhDB.getAllGalleryTags()) {
                List<String> values = tagsFromDatabase(tags);
                if (!values.isEmpty()) index.replace(tags.getGid(), values);
            }
            for (DownloadInfo info : EhDB.getAllDownloadInfo()) {
                List<String> values = readExtag(info);
                if (!values.isEmpty()) index.replace(info.gid, values);
            }
            preferences.edit().putInt(KEY_REBUILD_VERSION, INDEX_REBUILD_VERSION).apply();
        }
    }

    @NonNull
    private static List<String> readExtag(GalleryInfo info) {
        UniFile directory = SpiderDen.getExistingGalleryMetadataDir(info);
        if (directory == null || !directory.isDirectory()) return new ArrayList<>();
        UniFile file = directory.findFile(info.gid + ".extag");
        if (file == null) return new ArrayList<>();
        InputStream input = null;
        try {
            input = file.openInputStream();
            ByteArrayOutputStream output = new ByteArrayOutputStream();
            byte[] buffer = new byte[16 * 1024];
            int count;
            while ((count = input.read(buffer)) != -1) output.write(buffer, 0, count);
            JSONObject root = JSONObject.parseObject(output.toString(StandardCharsets.UTF_8.name()));
            JSONArray tags = root.getJSONArray("tags");
            List<String> result = new ArrayList<>();
            if (tags != null) {
                for (int i = 0; i < tags.size(); i++) {
                    JSONObject tag = tags.getJSONObject(i);
                    String qualified = tag != null ? tag.getString("qualified") : null;
                    if (qualified != null && !qualified.trim().isEmpty()) result.add(qualified);
                }
            }
            return result;
        } catch (Throwable error) {
            Log.w(TAG, "Unable to read extag for " + info.gid, error);
            return new ArrayList<>();
        } finally {
            IOUtils.closeQuietly(input);
        }
    }

    @NonNull
    private static TagSnapshot snapshot(GalleryInfo info) {
        LinkedHashSet<String> tags = new LinkedHashSet<>();
        if (info instanceof GalleryDetail) {
            GalleryTagGroup[] groups = ((GalleryDetail) info).tags;
            if (groups != null) {
                for (GalleryTagGroup group : groups) {
                    if (group == null) continue;
                    for (int i = 0; i < group.size(); i++) {
                        add(tags, group.groupName, group.getTagAt(i));
                    }
                }
            }
        }
        if (info.tgList != null) {
            for (String tag : info.tgList) add(tags, null, tag);
        }
        if (info.simpleTags != null) {
            for (String tag : info.simpleTags) add(tags, null, tag);
        }
        if (tags.isEmpty()) {
            GalleryTags databaseTags = EhDB.queryGalleryTags(info.gid);
            if (databaseTags != null) tags.addAll(tagsFromDatabase(databaseTags));
        }
        return new TagSnapshot(info.getDownloadInfo(null), new ArrayList<>(tags));
    }

    private static void add(Set<String> output, @Nullable String namespace,
                            @Nullable String rawName) {
        if (rawName == null) return;
        String value = rawName.trim();
        if (value.isEmpty()) return;
        String qualified = namespace == null || namespace.trim().isEmpty()
                || value.indexOf(':') >= 0 ? value : namespace.trim() + ':' + value;
        qualified = LocalTagIndex.normalize(qualified);
        if (!qualified.isEmpty()) output.add(qualified);
    }

    @NonNull
    private static List<String> tagsFromDatabase(GalleryTags tags) {
        LinkedHashSet<String> result = new LinkedHashSet<>();
        addCsv(result, "rows", tags.rows);
        addCsv(result, "artist", tags.artist);
        addCsv(result, "cosplayer", tags.cosplayer);
        addCsv(result, "character", tags.character);
        addCsv(result, "female", tags.female);
        addCsv(result, "group", tags.group);
        addCsv(result, "language", tags.language);
        addCsv(result, "male", tags.male);
        addCsv(result, "misc", tags.misc);
        addCsv(result, "mixed", tags.mixed);
        addCsv(result, "other", tags.other);
        addCsv(result, "parody", tags.parody);
        addCsv(result, "reclass", tags.reclass);
        return new ArrayList<>(result);
    }

    private static void addCsv(Set<String> output, String namespace, @Nullable String csv) {
        if (csv == null || csv.isEmpty()) return;
        for (String value : csv.split(",")) add(output, namespace, value);
    }

    private static GalleryTags galleryTagsFromQualified(long gid, List<String> qualifiedTags) {
        java.util.Map<String, List<String>> groups = new java.util.LinkedHashMap<>();
        for (String raw : qualifiedTags) {
            String qualified = LocalTagIndex.normalize(raw);
            int separator = qualified.indexOf(':');
            String namespace = separator > 0 ? qualified.substring(0, separator) : "rows";
            String value = separator > 0 ? qualified.substring(separator + 1) : qualified;
            if (!value.isEmpty()) groups.computeIfAbsent(namespace,
                    ignored -> new ArrayList<>()).add(value);
        }
        GalleryTags tags = new GalleryTags(gid);
        tags.rows = csv(groups.get("rows"));
        tags.artist = csv(groups.get("artist"));
        tags.cosplayer = csv(groups.get("cosplayer"));
        tags.character = csv(groups.get("character"));
        tags.female = csv(groups.get("female"));
        tags.group = csv(groups.get("group"));
        tags.language = csv(groups.get("language"));
        tags.male = csv(groups.get("male"));
        tags.misc = csv(groups.get("misc"));
        tags.mixed = csv(groups.get("mixed"));
        tags.other = csv(groups.get("other"));
        tags.parody = csv(groups.get("parody"));
        tags.reclass = csv(groups.get("reclass"));
        return tags;
    }

    @Nullable
    private static String csv(@Nullable List<String> values) {
        return values == null || values.isEmpty() ? null : android.text.TextUtils.join(",", values);
    }

    private static GalleryInfo galleryInfo(long gid) {
        GalleryInfo info = new GalleryInfo();
        info.gid = gid;
        return info;
    }

    private static final class TagSnapshot {
        final long gid;
        final GalleryInfo galleryInfo;
        final List<String> tags;

        TagSnapshot(GalleryInfo galleryInfo, List<String> tags) {
            this.gid = galleryInfo.gid;
            this.galleryInfo = galleryInfo;
            this.tags = tags;
        }
    }
}
