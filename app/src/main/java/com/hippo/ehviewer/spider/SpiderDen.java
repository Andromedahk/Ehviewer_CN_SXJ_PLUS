/*
 * Copyright 2016 Hippo Seven
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

package com.hippo.ehviewer.spider;

import android.content.Context;
import android.graphics.BitmapFactory;
import android.os.Looper;
import android.os.Process;
import android.webkit.MimeTypeMap;

import androidx.annotation.NonNull;
import androidx.annotation.Nullable;

import com.hippo.beerbelly.SimpleDiskCache;
import com.hippo.ehviewer.EhApplication;
import com.hippo.ehviewer.EhDB;
import com.hippo.ehviewer.Settings;
import com.hippo.ehviewer.client.EhCacheKeyFactory;
import com.hippo.ehviewer.client.EhUtils;
import com.hippo.ehviewer.client.data.GalleryInfo;
import com.hippo.ehviewer.smb.SmbStorage;
import com.hippo.ehviewer.gallery.GalleryProvider2;
import com.hippo.io.UniFileInputStreamPipe;
import com.hippo.io.UniFileOutputStreamPipe;
import com.hippo.streampipe.InputStreamPipe;
import com.hippo.streampipe.OutputStreamPipe;
import com.hippo.unifile.FilenameFilter;
import com.hippo.unifile.UniFile;
import com.hippo.lib.yorozuya.FileUtils;
import com.hippo.lib.yorozuya.IOUtils;
import com.hippo.lib.yorozuya.MathUtils;
import com.hippo.lib.yorozuya.Utilities;
import com.hippo.lib.yorozuya.thread.PriorityThreadFactory;

import java.io.File;
import java.io.FilterInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.InterruptedIOException;
import java.io.OutputStream;
import java.util.Arrays;
import java.util.HashMap;
import java.util.Locale;
import java.util.Map;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.RejectedExecutionException;

public final class SpiderDen {

    private static final int MIN_READ_CACHE_MEGABYTES = 5 * 1024;
    private static final int MAX_READ_CACHE_MEGABYTES = 20 * 1024;
    private static final long MEGABYTE = 1024L * 1024L;
    private static final int READ_AHEAD_PAGE_COUNT = 5;
    private static final int READ_BEHIND_PAGE_COUNT = 1;
    private static final int INVALID_PAGE = -1;
    private static final int NAS_TRANSFER_BUFFER_SIZE = 256 * 1024;
    private static final String SOURCE_STAGING_DIRNAME = ".source-staging";

    @NonNull
    private final GalleryInfo mGalleryInfo;
    private final Object mDownloadDirLock = new Object();
    private final Object mSourceIndexLock = new Object();
    private final Map<Integer, UniFile> mSourceFileIndex = new HashMap<>();
    private boolean mSourceIndexAttempted;
    private boolean mSourceIndexInitialized;
    private final Object mRemoteReadLock = new Object();
    private final Object mReadAheadLock = new Object();
    private final ExecutorService mReadAheadExecutor;
    @Nullable
    private Future<?> mReadAheadFuture;
    private long mReadAheadGeneration;
    private int mReadAheadAnchor = INVALID_PAGE;
    private int mReadAheadDirection = 1;
    private boolean mClosed;
    @Nullable
    private UniFile mMetadataDir;
    @Nullable
    private UniFile mSourceDir;
    @Nullable
    private UniFile mSourceStagingDir;
    private volatile boolean mReadSourceUnavailable;
    private volatile int mMode = SpiderQueen.MODE_READ;


    private long mGid;

    @Nullable
    private static SimpleDiskCache sCache;

    public static void initialize(Context context) {
        sCache = new SimpleDiskCache(new File(context.getCacheDir(), "image"),
                getReadCacheMaxBytes(Settings.getReadCacheSize()));
    }

    private static long getReadCacheMaxBytes(int megabytes) {
        return MathUtils.clamp(megabytes, MIN_READ_CACHE_MEGABYTES,
                MAX_READ_CACHE_MEGABYTES) * MEGABYTE;
    }

    public static void setReadCacheSizeMegabytes(int megabytes) {
        SimpleDiskCache cache = sCache;
        if (cache != null) {
            cache.setMaxSize(getReadCacheMaxBytes(megabytes));
        }
    }

    public static class StartWithFilenameFilter implements FilenameFilter {

        private final String mPrefix;

        public StartWithFilenameFilter(String prefix) {
            mPrefix = prefix;
        }

        @Override
        public boolean accept(UniFile dir, String filename) {
            return filename.startsWith(mPrefix);
        }
    }

    @Nullable
    private static String findDownloadDirname(GalleryInfo galleryInfo, UniFile parentDir) {
        String dirname = EhDB.getDownloadDirname(galleryInfo.gid);
        if (null != dirname) {
            // Some dirname may be invalid in some version
            dirname = FileUtils.sanitizeFilename(dirname);
            EhDB.putDownloadDirname(galleryInfo.gid, dirname);
            return dirname;
        }

        // Directory listing is slow on SAF and must not run on the main thread.
        if (Looper.getMainLooper().getThread() == Thread.currentThread()) {
            return null;
        }

        try {
            UniFile[] files = parentDir.listFiles(new StartWithFilenameFilter(galleryInfo.gid + "-"));
            if (null != files) {
                // Get max-length-name dir
                int maxLength = -1;
                for (UniFile file : files) {
                    if (file.isDirectory()) {
                        String name = file.getName();
                        int length = name.length();
                        if (length > maxLength) {
                            maxLength = length;
                            dirname = name;
                        }
                    }
                }
                if (null != dirname) {
                    EhDB.putDownloadDirname(galleryInfo.gid, dirname);
                }
            }
        } catch (Exception e) {
            // Failed to list files, maybe storage is unavailable or permission lost
            android.util.Log.w("SpiderDen", "Failed to list files in download directory", e);
        }
        return dirname;
    }

    /**
     * Returns the gallery download folder if it already exists or is known in DB.
     * Never creates a new folder. Safe to call from the UI thread when deleting downloads.
     */
    @Nullable
    public static UniFile getExistingGalleryMetadataDir(GalleryInfo galleryInfo) {
        UniFile dir = Settings.getDownloadLocation();
        if (dir == null) {
            return null;
        }
        String dirname = findDownloadDirname(galleryInfo, dir);
        return dirname != null ? dir.subFile(dirname) : null;
    }

    public static UniFile getGalleryMetadataDir(GalleryInfo galleryInfo) {
        UniFile dir = Settings.getDownloadLocation();
        if (dir != null) {
            String dirname = findDownloadDirname(galleryInfo, dir);

            // Create it
            if (null == dirname) {
                dirname = FileUtils.sanitizeFilename(galleryInfo.gid + "-" + EhUtils.getSuitableTitle(galleryInfo));
                EhDB.putDownloadDirname(galleryInfo.gid, dirname);
            }

            return dir.subFile(dirname);
        } else {
            return null;
        }
    }

    /**
     * Returns the directory containing the original image files. It may be local or SMB,
     * while {@link #getGalleryMetadataDir(GalleryInfo)} is always local.
     */
    @Nullable
    public static UniFile getGallerySourceDir(GalleryInfo galleryInfo) {
        String dirname = EhDB.getDownloadDirname(galleryInfo.gid);
        if (dirname == null) {
            UniFile metadataDir = getGalleryMetadataDir(galleryInfo);
            dirname = metadataDir != null ? metadataDir.getName() : null;
        }
        if (dirname == null) {
            return null;
        }
        UniFile sourceRoot = Settings.getSourceLocation(
                EhDB.getDownloadStorageType(galleryInfo.gid),
                EhDB.getDownloadStorageProfileId(galleryInfo.gid));
        return sourceRoot != null ? sourceRoot.subFile(dirname) : null;
    }

    /** Returns a known source directory without allocating a new gallery dirname. */
    @Nullable
    public static UniFile getExistingGallerySourceDir(GalleryInfo galleryInfo) {
        String dirname = EhDB.getDownloadDirname(galleryInfo.gid);
        if (dirname == null) {
            return null;
        }
        UniFile sourceRoot = Settings.getSourceLocation(
                EhDB.getDownloadStorageType(galleryInfo.gid),
                EhDB.getDownloadStorageProfileId(galleryInfo.gid));
        return sourceRoot != null ? sourceRoot.subFile(dirname) : null;
    }

    /** Clears local SMB staging state after the remote source was safely moved out of the way. */
    public static boolean resetSmbSourceForRedownload(@NonNull Context context,
                                                       @NonNull GalleryInfo galleryInfo) {
        if (!Settings.SOURCE_STORAGE_SMB.equals(
                EhDB.getDownloadStorageType(galleryInfo.gid))) return false;
        UniFile sourceDir = getExistingGallerySourceDir(galleryInfo);
        // Never permanently delete NAS originals here. The integrity repair flow must first move
        // them into DEL; if they are still present, abort instead of risking an irreversible loss.
        if (sourceDir != null && sourceDir.isDirectory()) return false;

        UniFile metadataDir = getExistingGalleryMetadataDir(galleryInfo);
        if (metadataDir != null && metadataDir.isDirectory()) {
            UniFile staging = metadataDir.subFile(SOURCE_STAGING_DIRNAME);
            if (staging != null && staging.isDirectory() && !staging.delete()) return false;
            UniFile spiderInfo = metadataDir.subFile(SpiderQueen.SPIDER_INFO_FILENAME);
            if (spiderInfo != null && spiderInfo.isFile() && !spiderInfo.delete()) return false;
        }
        EhApplication.getSpiderInfoCache(context).remove(Long.toString(galleryInfo.gid));
        return true;
    }

    /** @deprecated Metadata callers should use the explicit method above. */
    @Deprecated
    @Nullable
    public static UniFile getGalleryDownloadDir(GalleryInfo galleryInfo) {
        return getGalleryMetadataDir(galleryInfo);
    }

    /** @deprecated Metadata callers should use the explicit method above. */
    @Deprecated
    @Nullable
    public static UniFile getExistingGalleryDownloadDir(GalleryInfo galleryInfo) {
        return getExistingGalleryMetadataDir(galleryInfo);
    }

    public SpiderDen(GalleryInfo galleryInfo) {
        mGalleryInfo = galleryInfo;
        mGid = galleryInfo.gid;
        mReadAheadExecutor = Executors.newSingleThreadExecutor(
                new PriorityThreadFactory("SmbReadAhead-" + mGid,
                        Process.THREAD_PRIORITY_BACKGROUND));
    }

    /**
     * Resolves {@link #mSourceDir}. Must be called with {@link #mDownloadDirLock} held.
     * On the main thread, skips SAF directory listing when the DB has no folder name yet
     * (that listing runs on a worker via {@link #prepareDownloadStorage()}).
     */
    @Nullable
    private UniFile resolveSourceDirLocked() {
        if (mSourceDir != null) {
            return mSourceDir;
        }
        if (Looper.getMainLooper().getThread() == Thread.currentThread()
                && EhDB.getDownloadDirname(mGalleryInfo.gid) == null) {
            return null;
        }
        mSourceDir = getGallerySourceDir(mGalleryInfo);
        return mSourceDir;
    }

    @Nullable
    private UniFile resolveMetadataDirLocked() {
        if (mMetadataDir != null) {
            return mMetadataDir;
        }
        if (Looper.getMainLooper().getThread() == Thread.currentThread()
                && EhDB.getDownloadDirname(mGalleryInfo.gid) == null) {
            return null;
        }
        mMetadataDir = getGalleryMetadataDir(mGalleryInfo);
        return mMetadataDir;
    }

    @Nullable
    private UniFile resolveSourceStagingDirLocked(boolean create) {
        if (mSourceStagingDir != null) {
            return mSourceStagingDir;
        }
        UniFile metadataDir = resolveMetadataDirLocked();
        if (metadataDir == null) {
            return null;
        }
        if (create && !metadataDir.ensureDir()) {
            return null;
        }
        UniFile stagingDir = metadataDir.subFile(SOURCE_STAGING_DIRNAME);
        if (stagingDir != null && stagingDir.isDirectory()) {
            mSourceStagingDir = stagingDir;
        } else if (create) {
            mSourceStagingDir = metadataDir.createDirectory(SOURCE_STAGING_DIRNAME);
        }
        return mSourceStagingDir;
    }

    private boolean usesSmbSourceStorageLocked() {
        return isSmbFile(resolveSourceDirLocked());
    }

    /**
     * Ensures the gallery download folder exists. Call from downloader worker threads only.
     */
    public boolean prepareDownloadStorage() {
        if (mMode != SpiderQueen.MODE_DOWNLOAD) {
            return true;
        }
        synchronized (mDownloadDirLock) {
            if (mMetadataDir == null) {
                mMetadataDir = getGalleryMetadataDir(mGalleryInfo);
            }
            if (mSourceDir == null) {
                mSourceDir = getGallerySourceDir(mGalleryInfo);
            }
            boolean metadataReady = mMetadataDir != null && mMetadataDir.ensureDir();
            boolean ready;
            if (metadataReady && usesSmbSourceStorageLocked()) {
                // Keep every source page on local storage until the whole gallery is complete.
                // This avoids interleaving small SMB writes with network downloads.
                ready = resolveSourceStagingDirLocked(true) != null;
                boolean sourceAvailable = mSourceDir != null && ensureSourceIndex(mSourceDir);
                mReadSourceUnavailable = !sourceAvailable
                        && EhDB.hasDownloadInfo(mGalleryInfo.gid);
            } else {
                ready = metadataReady && mSourceDir != null && mSourceDir.ensureDir();
            }
            if (ready) {
                GalleryStorageManifest.write(mMetadataDir, mGalleryInfo.gid);
            }
            return ready;
        }
    }

    public void setMGid(long mGid) {
        this.mGid = mGid;
    }

    public void setMode(@SpiderQueen.Mode int mode) {
        mMode = mode;
        if (mode != SpiderQueen.MODE_READ) {
            cancelReadAhead();
        }
    }

    public boolean isDownloadMode() {
        return mMode == SpiderQueen.MODE_DOWNLOAD;
    }

    private boolean shouldSyncDownloadWhileReading() {
        return mMode == SpiderQueen.MODE_READ && !mReadSourceUnavailable
                && Settings.getSyncDownloadWhileReading();
    }

    public boolean shouldWriteToDownloadDir() {
        return isDownloadMode() || shouldSyncDownloadWhileReading();
    }

    private boolean ensureDownloadDirExists() {
        synchronized (mDownloadDirLock) {
            if (mSourceDir == null) {
                if (EhDB.getDownloadDirname(mGalleryInfo.gid) == null) {
                    EhDB.putDownloadStorage(mGalleryInfo.gid,
                            Settings.getSourceStorageType(), Settings.getSourceStorageProfileId());
                }
                mSourceDir = getGallerySourceDir(mGalleryInfo);
            }
            return mSourceDir != null && mSourceDir.ensureDir();
        }
    }

    public boolean isReady() {
        switch (mMode) {
            case SpiderQueen.MODE_READ:
                return sCache != null;
            case SpiderQueen.MODE_DOWNLOAD:
                synchronized (mDownloadDirLock) {
                    if (mMetadataDir == null || !mMetadataDir.isDirectory()) {
                        return false;
                    }
                    if (usesSmbSourceStorageLocked()) {
                        return mSourceStagingDir != null && mSourceStagingDir.isDirectory();
                    }
                    return mSourceDir != null && mSourceDir.isDirectory();
                }
            default:
                return false;
        }
    }

    @Nullable
    public UniFile getDownloadDir() {
        UniFile dir;
        synchronized (mDownloadDirLock) {
            dir = resolveSourceDirLocked();
        }
        return dir != null && dir.isDirectory() ? dir : null;
    }

    /**
     * Directory used while downloading. SMB downloads use a local persistent staging folder;
     * local downloads write directly to their final source folder.
     */
    @Nullable
    public UniFile getDownloadWorkingDir() {
        synchronized (mDownloadDirLock) {
            if (usesSmbSourceStorageLocked()) {
                return resolveSourceStagingDirLocked(false);
            }
            UniFile dir = resolveSourceDirLocked();
            return dir != null && dir.isDirectory() ? dir : null;
        }
    }

    /** Local-only directory for .ehviewer, .thumb and storage metadata. */
    @Nullable
    public UniFile getMetadataDir() {
        UniFile dir;
        synchronized (mDownloadDirLock) {
            dir = resolveMetadataDirLocked();
        }
        return dir != null && dir.isDirectory() ? dir : null;
    }

    @Nullable
    public UniFile getDownloadDirName() {
        synchronized (mDownloadDirLock) {
            return resolveSourceDirLocked();
        }
    }

    private boolean containInCache(int index) {
        if (sCache == null) {
            return false;
        }

        String key = EhCacheKeyFactory.getImageKey(mGid, index);
        return sCache.contain(key);
    }

    /**
     * @param extension with dot
     */
    public static String generateImageFilename(int index, String extension) {
        return String.format(Locale.US, "%08d%s", index + 1, extension);
    }

    @Nullable
    public static UniFile findImageFile(UniFile dir, int index) {
        for (String extension : GalleryProvider2.SUPPORT_IMAGE_EXTENSIONS) {
            String filename = generateImageFilename(index, extension);
            UniFile file = dir.findFile(filename);
            if (file != null) {
                return file;
            }
        }
        return null;
    }

    private static boolean isSmbFile(@Nullable UniFile file) {
        return file != null && SmbStorage.SCHEME.equalsIgnoreCase(file.getUri().getScheme());
    }

    private static int parseImageIndex(@Nullable String filename) {
        if (filename == null) return INVALID_PAGE;
        String lower = filename.toLowerCase(Locale.US);
        String number = null;
        for (String extension : GalleryProvider2.SUPPORT_IMAGE_EXTENSIONS) {
            if (lower.endsWith(extension)) {
                number = lower.substring(0, lower.length() - extension.length());
                break;
            }
        }
        if (number == null || number.isEmpty()) return INVALID_PAGE;
        try {
            int page = Integer.parseInt(number);
            return page > 0 ? page - 1 : INVALID_PAGE;
        } catch (NumberFormatException e) {
            return INVALID_PAGE;
        }
    }

    @Nullable
    private UniFile getResolvedSourceDir() {
        synchronized (mDownloadDirLock) {
            return resolveSourceDirLocked();
        }
    }

    private boolean ensureSourceIndex(@NonNull UniFile dir) {
        if (!isSmbFile(dir)) return dir.isDirectory();
        synchronized (mSourceIndexLock) {
            if (mSourceIndexInitialized) return true;
            if (mSourceIndexAttempted) return false;
            mSourceIndexAttempted = true;
            UniFile[] files = dir.listFiles();
            if (files == null) return false;
            mSourceFileIndex.clear();
            for (UniFile file : files) {
                int index = parseImageIndex(file.getName());
                if (index != INVALID_PAGE) {
                    mSourceFileIndex.put(index, file);
                }
            }
            mSourceIndexInitialized = true;
            return true;
        }
    }

    public void prepareReadSourceIndex() {
        UniFile dir = getResolvedSourceDir();
        boolean sourceAvailable = dir != null && ensureSourceIndex(dir);
        // A broken/incomplete download entry must behave like online reading when its source
        // folder does not exist. Do not recreate that folder merely by opening the gallery.
        mReadSourceUnavailable = !sourceAvailable && EhDB.hasDownloadInfo(mGalleryInfo.gid);
    }

    private void recordSourceFile(int index, @Nullable UniFile file) {
        if (file == null || !isSmbFile(file)) return;
        synchronized (mSourceIndexLock) {
            mSourceFileIndex.put(index, file);
        }
    }

    private void forgetSourceFile(int index) {
        synchronized (mSourceIndexLock) {
            mSourceFileIndex.remove(index);
        }
    }

    @Nullable
    private UniFile findSourceImageFile(int index) {
        if (mMode == SpiderQueen.MODE_READ && mReadSourceUnavailable) return null;
        UniFile dir = getResolvedSourceDir();
        if (dir == null) return null;
        if (!isSmbFile(dir)) {
            return dir.isDirectory() ? findImageFile(dir, index) : null;
        }

        ensureSourceIndex(dir);
        synchronized (mSourceIndexLock) {
            if (mSourceIndexInitialized) {
                return mSourceFileIndex.get(index);
            }
        }
        // A single failed listing is treated as unavailable for this session. This avoids
        // multiplying one NAS outage into several existence probes for every page.
        return null;
    }

    private boolean containInDownloadDir(int index) {
        return findSourceImageFile(index) != null;
    }

    @Nullable
    private UniFile getExistingSourceStagingDir() {
        synchronized (mDownloadDirLock) {
            return resolveSourceStagingDirLocked(false);
        }
    }

    @Nullable
    private UniFile findStagedImageFile(int index) {
        UniFile dir = getExistingSourceStagingDir();
        return dir != null ? findImageFile(dir, index) : null;
    }

    private boolean containInSourceStagingDir(int index) {
        return findStagedImageFile(index) != null;
    }

    /**
     * @param extension with dot
     */
    private String fixExtension(String extension) {
        if (Utilities.contain(GalleryProvider2.SUPPORT_IMAGE_EXTENSIONS, extension)) {
            return extension;
        } else {
            return GalleryProvider2.SUPPORT_IMAGE_EXTENSIONS[0];
        }
    }

    private boolean copyFromCacheToDir(int index, @Nullable UniFile dir,
                                       boolean sourceFile) {
        if (sCache == null) {
            return false;
        }
        if (dir == null) {
            return false;
        }
        // Find image file in cache
        String key = EhCacheKeyFactory.getImageKey(mGid, index);
        InputStreamPipe pipe = sCache.getInputStreamPipe(key);
        if (pipe == null) {
            return false;
        }

        OutputStream os = null;
        try {
            // Get extension
            String extension;
            BitmapFactory.Options options = new BitmapFactory.Options();
            options.inJustDecodeBounds = true;
            pipe.obtain();
            BitmapFactory.decodeStream(pipe.open(), null, options);
            pipe.close();
            extension = MimeTypeMap.getSingleton().getExtensionFromMimeType(options.outMimeType);
            if (extension != null) {
                extension = '.' + extension;
            } else {
                return false;
            }
            // Fix extension
            extension = fixExtension(extension);
            // Copy from cache to download dir
            UniFile file = dir.createFile(generateImageFilename(index, extension));
            if (file == null) {
                return false;
            }
            if (sourceFile) {
                recordSourceFile(index, file);
            }
            os = file.openOutputStream();
            IOUtils.copy(pipe.open(), os);
            return true;
        } catch (IOException e) {
            return false;
        } finally {
            IOUtils.closeQuietly(os);
            pipe.close();
            pipe.release();
        }
    }

    private boolean copyFromCacheToDownloadWorkingDir(int index) {
        if (mMode == SpiderQueen.MODE_DOWNLOAD) {
            UniFile dir = getDownloadWorkingDir();
            return copyFromCacheToDir(index, dir, isSmbFile(dir));
        }
        UniFile dir = getDownloadDir();
        return copyFromCacheToDir(index, dir, true);
    }

    public boolean contain(int index) {
        if (mMode == SpiderQueen.MODE_READ) {
            return containInCache(index) || containInSourceStagingDir(index)
                    || containInDownloadDir(index);
        } else if (mMode == SpiderQueen.MODE_DOWNLOAD) {
            return containInSourceStagingDir(index) || containInDownloadDir(index)
                    || copyFromCacheToDownloadWorkingDir(index);
        } else {
            return false;
        }
    }

    private boolean removeFromCache(int index) {
        if (sCache == null) {
            return false;
        }

        String key = EhCacheKeyFactory.getImageKey(mGid, index);
        return sCache.remove(key);
    }

    private boolean removeFromDownloadDir(int index) {
        UniFile dir = getDownloadDir();
        if (dir == null) {
            return false;
        }

        boolean result = false;
        for (int i = 0, n = GalleryProvider2.SUPPORT_IMAGE_EXTENSIONS.length; i < n; i++) {
            String filename = generateImageFilename(index, GalleryProvider2.SUPPORT_IMAGE_EXTENSIONS[i]);
            UniFile file = dir.subFile(filename);
            if (file != null) {
                result |= file.delete();
            }
        }
        forgetSourceFile(index);
        return result;
    }

    private boolean removeFromSourceStagingDir(int index) {
        UniFile dir = getExistingSourceStagingDir();
        if (dir == null) {
            return false;
        }
        boolean result = false;
        for (String extension : GalleryProvider2.SUPPORT_IMAGE_EXTENSIONS) {
            UniFile file = dir.subFile(generateImageFilename(index, extension));
            if (file != null) {
                result |= file.delete();
            }
        }
        return result;
    }

    public boolean remove(int index) {
        boolean result = removeFromCache(index);
        result |= removeFromSourceStagingDir(index);
        result |= removeFromDownloadDir(index);
        return result;
    }

    @Nullable
    private OutputStreamPipe openCacheOutputStreamPipe(int index) {
        if (sCache == null) {
            return null;
        }

        String key = EhCacheKeyFactory.getImageKey(mGid, index);
        return sCache.getOutputStreamPipe(key);
    }

    /**
     * @param extension without dot
     */
    @Nullable
    private OutputStreamPipe openDownloadOutputStreamPipe(int index, @Nullable String extension,
                                                          boolean useWorkingDir) {
        UniFile dir = useWorkingDir ? getDownloadWorkingDir() : getDownloadDir();
        if (dir == null) {
            return null;
        }
        if (extension==null||!extension.contains(".")){
            extension = fixExtension('.' + extension);
        }else {
            extension = fixExtension(extension);
        }

        UniFile file = dir.createFile(generateImageFilename(index, extension));
        if (file != null) {
            if (!useWorkingDir || isSmbFile(file)) {
                recordSourceFile(index, file);
            }
            return new UniFileOutputStreamPipe(file);
        } else {
            return null;
        }
    }

    @Nullable
    public OutputStreamPipe openOutputStreamPipe(int index, @Nullable String extension) {
        if (mMode == SpiderQueen.MODE_READ) {
            if (shouldSyncDownloadWhileReading() && ensureDownloadDirExists()) {
                OutputStreamPipe pipe = openDownloadOutputStreamPipe(index, extension, false);
                if (pipe != null) {
                    return pipe;
                }
            }
            return openCacheOutputStreamPipe(index);
        } else if (mMode == SpiderQueen.MODE_DOWNLOAD) {
            return openDownloadOutputStreamPipe(index, extension, true);
        } else {
            return null;
        }
    }


    @Nullable
    private InputStreamPipe openCacheInputStreamPipe(int index) {
        if (sCache == null) {
            return null;
        }

        String key = EhCacheKeyFactory.getImageKey(mGid, index);
        return sCache.getInputStreamPipe(key);
    }

    public void onReadPageRequested(int index) {
        if (mMode != SpiderQueen.MODE_READ) return;
        synchronized (mReadAheadLock) {
            if (mClosed || index == mReadAheadAnchor) return;
            if (mReadAheadAnchor != INVALID_PAGE) {
                mReadAheadDirection = index < mReadAheadAnchor ? -1 : 1;
            }
            mReadAheadAnchor = index;
            mReadAheadGeneration++;
            if (mReadAheadFuture != null) {
                mReadAheadFuture.cancel(true);
                mReadAheadFuture = null;
            }
        }
    }

    public void cancelReadAhead(int index) {
        synchronized (mReadAheadLock) {
            if (index != mReadAheadAnchor) return;
            cancelReadAheadLocked();
        }
    }

    public void cancelReadAhead() {
        synchronized (mReadAheadLock) {
            cancelReadAheadLocked();
        }
    }

    private void cancelReadAheadLocked() {
        mReadAheadAnchor = INVALID_PAGE;
        mReadAheadGeneration++;
        if (mReadAheadFuture != null) {
            mReadAheadFuture.cancel(true);
            mReadAheadFuture = null;
        }
    }

    private boolean isSmbReadSource() {
        return mMode == SpiderQueen.MODE_READ && !mReadSourceUnavailable
                && isSmbFile(getResolvedSourceDir());
    }

    /** Copies the requested SMB page into the local LRU before decoding it. */
    public boolean cachePageForReading(int index) {
        return isSmbReadSource() && copyRemotePageToReadCache(index);
    }

    public void startReadAhead(int index, int pageCount) {
        if (!isSmbReadSource()) return;
        final long generation;
        final int direction;
        synchronized (mReadAheadLock) {
            if (mClosed || index != mReadAheadAnchor) return;
            generation = mReadAheadGeneration;
            direction = mReadAheadDirection;
            if (mReadAheadFuture != null) {
                mReadAheadFuture.cancel(true);
            }
            try {
                mReadAheadFuture = mReadAheadExecutor.submit(
                        () -> runReadAhead(index, pageCount, direction, generation));
            } catch (RejectedExecutionException ignored) {
                mReadAheadFuture = null;
            }
        }
    }

    private void runReadAhead(int index, int pageCount, int direction, long generation) {
        for (int distance = 1; distance <= READ_AHEAD_PAGE_COUNT; distance++) {
            int target = index + distance * direction;
            if (target < 0 || target >= pageCount) break;
            if (!isReadAheadCurrent(generation)) return;
            copyRemotePageToReadCache(target);
        }
        for (int distance = 1; distance <= READ_BEHIND_PAGE_COUNT; distance++) {
            int target = index - distance * direction;
            if (target < 0 || target >= pageCount) break;
            if (!isReadAheadCurrent(generation)) return;
            copyRemotePageToReadCache(target);
        }
    }

    private boolean isReadAheadCurrent(long generation) {
        if (Thread.currentThread().isInterrupted()) return false;
        synchronized (mReadAheadLock) {
            return !mClosed && generation == mReadAheadGeneration;
        }
    }

    private boolean copyRemotePageToReadCache(int index) {
        SimpleDiskCache cache = sCache;
        if (cache == null) return false;
        String key = EhCacheKeyFactory.getImageKey(mGid, index);
        if (cache.contain(key)) return true;

        synchronized (mRemoteReadLock) {
            if (Thread.currentThread().isInterrupted()) return false;
            if (cache.contain(key)) return true;
            UniFile source = findSourceImageFile(index);
            if (!isSmbFile(source)) return false;

            InputStream input = null;
            try {
                input = source.openInputStream();
                return cache.put(key, new InterruptibleInputStream(input));
            } catch (IOException e) {
                return false;
            } finally {
                IOUtils.closeQuietly(input);
            }
        }
    }

    /**
     * Sequentially transfers a completed local staging folder to its SMB destination.
     * Successfully transferred pages are removed from staging, so a failed transfer resumes
     * from the first page that is still local on the next download attempt.
     */
    public boolean commitStagedDownloadsToSource() {
        final UniFile sourceDir;
        final UniFile stagingDir;
        synchronized (mDownloadDirLock) {
            sourceDir = resolveSourceDirLocked();
            if (!isSmbFile(sourceDir)) {
                return true;
            }
            stagingDir = resolveSourceStagingDirLocked(false);
        }
        if (sourceDir == null || stagingDir == null || !sourceDir.ensureDir()) {
            return false;
        }

        UniFile[] files = stagingDir.listFiles();
        if (files == null) {
            return false;
        }
        Arrays.sort(files, (left, right) -> {
            String leftName = left.getName();
            String rightName = right.getName();
            if (leftName == null) return rightName == null ? 0 : 1;
            if (rightName == null) return -1;
            return leftName.compareTo(rightName);
        });

        byte[] buffer = new byte[NAS_TRANSFER_BUFFER_SIZE];
        for (UniFile stagedFile : files) {
            String filename = stagedFile.getName();
            int index = parseImageIndex(filename);
            if (index == INVALID_PAGE) {
                continue;
            }
            if (Thread.currentThread().isInterrupted()) {
                return false;
            }
            UniFile target = sourceDir.createFile(filename);
            if (target == null) {
                return false;
            }

            InputStream input = null;
            OutputStream output = null;
            boolean copied = false;
            try {
                input = stagedFile.openInputStream();
                output = target.openOutputStream();
                int count;
                while ((count = input.read(buffer)) != -1) {
                    if (Thread.currentThread().isInterrupted()) {
                        throw new InterruptedIOException("SMB gallery transfer cancelled");
                    }
                    output.write(buffer, 0, count);
                }
                output.flush();
                output.close();
                output = null;
                copied = true;
            } catch (IOException e) {
                android.util.Log.w("SpiderDen", "Failed to transfer staged page to SMB", e);
            } finally {
                IOUtils.closeQuietly(input);
                IOUtils.closeQuietly(output);
            }
            if (!copied) {
                target.delete();
                return false;
            }

            recordSourceFile(index, target);
            if (!stagedFile.delete()) {
                android.util.Log.w("SpiderDen", "Failed to remove transferred staging file");
            }
        }

        if (!stagingDir.delete()) {
            android.util.Log.w("SpiderDen", "Failed to remove empty source staging folder");
        }
        synchronized (mDownloadDirLock) {
            mSourceStagingDir = null;
        }
        synchronized (mSourceIndexLock) {
            mSourceIndexAttempted = true;
            mSourceIndexInitialized = true;
        }
        mReadSourceUnavailable = false;
        return true;
    }

    public void close() {
        synchronized (mReadAheadLock) {
            if (mClosed) return;
            mClosed = true;
            cancelReadAheadLocked();
        }
        mReadAheadExecutor.shutdownNow();
    }

    private static final class InterruptibleInputStream extends FilterInputStream {
        InterruptibleInputStream(InputStream input) {
            super(input);
        }

        private void throwIfInterrupted() throws InterruptedIOException {
            if (Thread.currentThread().isInterrupted()) {
                throw new InterruptedIOException("SMB read-ahead cancelled");
            }
        }

        @Override
        public int read() throws IOException {
            throwIfInterrupted();
            return super.read();
        }

        @Override
        public int read(@NonNull byte[] buffer, int offset, int length) throws IOException {
            throwIfInterrupted();
            return super.read(buffer, offset, length);
        }
    }

    @Nullable
    public InputStreamPipe openDownloadInputStreamPipe(int index) {
        for (int i = 0; i < 2; i++) {
            UniFile file = mMode == SpiderQueen.MODE_DOWNLOAD
                    ? findStagedImageFile(index) : null;
            if (file == null) {
                file = findSourceImageFile(index);
            }
            if (file != null) {
                return new UniFileInputStreamPipe(file);
            } else if (!copyFromCacheToDownloadWorkingDir(index)) {
                return null;
            }
        }

        return null;
    }

    @Nullable
    private InputStreamPipe openDownloadInputStreamPipeReadOnly(int index) {
        UniFile file = findSourceImageFile(index);
        return file != null ? new UniFileInputStreamPipe(file) : null;
    }

    @Nullable
    private InputStreamPipe openStagingInputStreamPipeReadOnly(int index) {
        UniFile file = findStagedImageFile(index);
        return file != null ? new UniFileInputStreamPipe(file) : null;
    }

    @Nullable
    public InputStreamPipe openInputStreamPipe(int index) {
        if (mMode == SpiderQueen.MODE_READ) {
            if (shouldSyncDownloadWhileReading()) {
                InputStreamPipe pipe = openDownloadInputStreamPipe(index);
                if (pipe == null) {
                    pipe = openCacheInputStreamPipe(index);
                }
                return pipe;
            }
            InputStreamPipe pipe = openCacheInputStreamPipe(index);
            if (pipe == null) {
                // An interrupted SMB download can still serve its completed local pages.
                pipe = openStagingInputStreamPipeReadOnly(index);
            }
            if (pipe == null) {
                // Read mode must not trigger cache-to-download copy.
                pipe = openDownloadInputStreamPipeReadOnly(index);
            }
            return pipe;
        } else if (mMode == SpiderQueen.MODE_DOWNLOAD) {
            return openDownloadInputStreamPipe(index);
        } else {
            return null;
        }
    }
}
