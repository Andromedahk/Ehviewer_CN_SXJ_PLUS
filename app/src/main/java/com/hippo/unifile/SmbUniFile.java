package com.hippo.unifile;

import android.net.Uri;
import android.webkit.MimeTypeMap;

import androidx.annotation.NonNull;
import androidx.annotation.Nullable;

import com.hierynomus.msdtyp.AccessMask;
import com.hierynomus.msfscc.FileAttributes;
import com.hierynomus.msfscc.fileinformation.FileAllInformation;
import com.hierynomus.msfscc.fileinformation.FileIdBothDirectoryInformation;
import com.hierynomus.mssmb2.SMB2CreateDisposition;
import com.hierynomus.mssmb2.SMB2CreateOptions;
import com.hierynomus.mssmb2.SMB2ShareAccess;
import com.hierynomus.protocol.commons.EnumWithValue;
import com.hierynomus.smbj.share.DiskEntry;
import com.hierynomus.smbj.share.DiskShare;
import com.hippo.ehviewer.smb.SmbStorage;
import com.hippo.ehviewer.smb.SmbProfile;

import java.io.FilterInputStream;
import java.io.FilterOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.util.ArrayList;
import java.util.EnumSet;
import java.util.List;

/** UniFile implementation backed by a configured SMB2/SMB3 disk share. */
final class SmbUniFile extends UniFile {
    private final String profileId;
    private String relativePath;
    private volatile boolean directoryReady;
    private volatile boolean fileReady;
    private volatile long knownLength = -1L;

    SmbUniFile(@Nullable UniFile parent, @NonNull String profileId, @NonNull String relativePath) {
        super(parent);
        this.profileId = profileId;
        this.relativePath = normalizePath(relativePath);
    }

    @NonNull
    private static String normalizePath(@NonNull String input) {
        String value = input.replace('\\', '/');
        StringBuilder result = new StringBuilder();
        for (String segment : value.split("/")) {
            if (segment.isEmpty() || ".".equals(segment)) continue;
            if ("..".equals(segment) || segment.indexOf('\0') >= 0) {
                throw new IllegalArgumentException("Unsafe SMB path");
            }
            if (result.length() > 0) result.append('/');
            result.append(segment);
        }
        return result.toString();
    }

    private String remotePath() throws IOException {
        String base = SmbStorage.getRemoteBasePath(profileId);
        if (base == null) throw new IOException("SMB profile is unavailable");
        String normalizedBase = normalizePath(base);
        String combined;
        if (normalizedBase.isEmpty()) combined = relativePath;
        else if (relativePath.isEmpty()) combined = normalizedBase;
        else combined = normalizedBase + "/" + relativePath;
        return combined.replace('/', '\\');
    }

    private <T> T withShare(com.hippo.ehviewer.smb.SmbSessionManager.ShareOperation<T> operation)
            throws IOException {
        return SmbStorage.sessions().withShare(profileId, operation);
    }

    @Override
    public UniFile createFile(String displayName) {
        SmbUniFile child = (SmbUniFile) subFile(displayName);
        if (child == null || !ensureDir()) return null;
        try {
            return child.withShare(share -> {
                try (com.hierynomus.smbj.share.File ignored = share.openFile(
                        child.remotePath(),
                        EnumSet.of(AccessMask.FILE_WRITE_DATA, AccessMask.FILE_READ_ATTRIBUTES),
                        EnumSet.of(FileAttributes.FILE_ATTRIBUTE_NORMAL),
                        SMB2ShareAccess.ALL,
                        SMB2CreateDisposition.FILE_OPEN_IF,
                        EnumSet.of(SMB2CreateOptions.FILE_NON_DIRECTORY_FILE))) {
                    child.fileReady = true;
                    child.knownLength = -1L;
                    return child;
                }
            });
        } catch (IOException e) {
            return null;
        }
    }

    @Override
    public UniFile createFileForOverwrite(String displayName) {
        SmbUniFile child = (SmbUniFile) subFile(displayName);
        if (child == null || !ensureDir()) return null;
        // FILE_OVERWRITE_IF in openOutputStream creates or truncates in one SMB request.
        child.fileReady = true;
        child.knownLength = -1L;
        return child;
    }

    @Override
    public UniFile createDirectory(String displayName) {
        SmbUniFile child = (SmbUniFile) subFile(displayName);
        return child != null && child.ensureDir() ? child : null;
    }

    @NonNull
    @Override
    public Uri getUri() {
        Uri.Builder builder = new Uri.Builder().scheme(SmbStorage.SCHEME).authority(profileId);
        if (!relativePath.isEmpty()) {
            for (String segment : relativePath.split("/")) builder.appendPath(segment);
        }
        return builder.build();
    }

    @Nullable
    @Override
    public String getName() {
        if (relativePath.isEmpty()) return profileId;
        int index = relativePath.lastIndexOf('/');
        return index >= 0 ? relativePath.substring(index + 1) : relativePath;
    }

    @Nullable
    @Override
    public String getType() {
        if (isDirectory()) return null;
        String name = getName();
        if (name != null) {
            int dot = name.lastIndexOf('.');
            if (dot >= 0 && dot < name.length() - 1) {
                String type = MimeTypeMap.getSingleton()
                        .getMimeTypeFromExtension(name.substring(dot + 1).toLowerCase());
                if (type != null) return type;
            }
        }
        return "application/octet-stream";
    }

    @Override
    public boolean isDirectory() {
        if (directoryReady) return true;
        try {
            boolean result = withShare(
                    share -> remotePath().isEmpty() || share.folderExists(remotePath()));
            if (result) directoryReady = true;
            return result;
        } catch (IOException e) {
            return false;
        }
    }

    @Override
    public boolean isFile() {
        if (fileReady) return true;
        try {
            boolean result = withShare(
                    share -> !remotePath().isEmpty() && share.fileExists(remotePath()));
            if (result) fileReady = true;
            return result;
        } catch (IOException e) {
            return false;
        }
    }

    @Override
    public long lastModified() {
        try {
            return withShare(share -> share.getFileInformation(remotePath())
                    .getBasicInformation().getLastWriteTime().toEpochMillis());
        } catch (IOException e) {
            return -1L;
        }
    }

    @Override
    public long length() {
        if (fileReady && knownLength >= 0L) return knownLength;
        try {
            long result = withShare(share -> share.getFileInformation(remotePath())
                    .getStandardInformation().getEndOfFile());
            knownLength = result;
            return result;
        } catch (IOException e) {
            return -1L;
        }
    }

    @Override
    public boolean canRead() {
        return exists();
    }

    @Override
    public boolean canWrite() {
        SmbProfile profile = SmbStorage.profiles().get(profileId);
        if (profile == null) return false;
        profile.close();
        return true;
    }

    @Override
    public boolean ensureDir() {
        if (directoryReady) return true;
        try {
            boolean result = withShare(share -> {
                String path = remotePath();
                if (path.isEmpty()) return true;
                StringBuilder current = new StringBuilder();
                for (String segment : path.split("\\\\")) {
                    if (segment.isEmpty()) continue;
                    if (current.length() > 0) current.append('\\');
                    current.append(segment);
                    String currentPath = current.toString();
                    if (share.fileExists(currentPath)) return false;
                    if (!share.folderExists(currentPath)) share.mkdir(currentPath);
                }
                return true;
            });
            if (result) directoryReady = true;
            return result;
        } catch (IOException e) {
            return false;
        }
    }

    @Override
    public boolean ensureFile() {
        if (fileReady) return true;
        if (isDirectory()) return false;
        if (isFile()) return true;
        UniFile parent = getParentFile();
        return parent != null && parent.ensureDir() && parent.createFile(getName()) != null;
    }

    @Nullable
    @Override
    public UniFile subFile(String displayName) {
        if (displayName == null || displayName.isEmpty() || displayName.contains("/") ||
                displayName.contains("\\") || ".".equals(displayName) || "..".equals(displayName)) {
            return null;
        }
        String childPath = relativePath.isEmpty() ? displayName : relativePath + "/" + displayName;
        return new SmbUniFile(this, profileId, childPath);
    }

    @Override
    public boolean delete() {
        try {
            boolean result = withShare(share -> {
                String path = remotePath();
                if (path.isEmpty()) return false;
                if (directoryReady) share.rmdir(path, true);
                else if (fileReady) share.rm(path);
                else if (share.folderExists(path)) share.rmdir(path, true);
                else if (share.fileExists(path)) share.rm(path);
                else return true;
                return true;
            });
            if (result) {
                directoryReady = false;
                fileReady = false;
                knownLength = -1L;
            }
            return result;
        } catch (IOException e) {
            return false;
        }
    }

    @Override
    public boolean exists() {
        return isDirectory() || isFile();
    }

    @Nullable
    @Override
    public UniFile[] listFiles() {
        try {
            return withShare(share -> {
                List<FileIdBothDirectoryInformation> list = share.list(remotePath());
                List<UniFile> result = new ArrayList<>(list.size());
                for (FileIdBothDirectoryInformation item : list) {
                    String name = item.getFileName();
                    if (".".equals(name) || "..".equals(name)) continue;
                    SmbUniFile child = (SmbUniFile) subFile(name);
                    if (child != null) {
                        boolean directory = EnumWithValue.EnumUtils.isSet(
                                item.getFileAttributes(),
                                FileAttributes.FILE_ATTRIBUTE_DIRECTORY);
                        child.directoryReady = directory;
                        child.fileReady = !directory;
                        child.knownLength = directory ? -1L : item.getEndOfFile();
                        result.add(child);
                    }
                }
                return result.toArray(new UniFile[0]);
            });
        } catch (IOException e) {
            return null;
        }
    }

    @Nullable
    @Override
    public UniFile[] listFiles(FilenameFilter filter) {
        UniFile[] files = listFiles();
        if (files == null || filter == null) return files;
        List<UniFile> result = new ArrayList<>();
        for (UniFile file : files) {
            if (filter.accept(this, file.getName())) result.add(file);
        }
        return result.toArray(new UniFile[0]);
    }

    @Nullable
    @Override
    public UniFile findFile(String displayName) {
        UniFile child = subFile(displayName);
        return child != null && child.exists() ? child : null;
    }

    @Override
    public boolean renameTo(String displayName) {
        UniFile parent = getParentFile();
        if (!(parent instanceof SmbUniFile) || displayName == null || displayName.isEmpty()) return false;
        SmbUniFile target = (SmbUniFile) parent.subFile(displayName);
        if (target == null) return false;
        try {
            boolean renamed = withShare(share -> {
                String path = remotePath();
                try (DiskEntry entry = share.open(
                        path,
                        EnumSet.of(AccessMask.DELETE),
                        null,
                        SMB2ShareAccess.ALL,
                        SMB2CreateDisposition.FILE_OPEN,
                        null)) {
                    entry.rename(target.remotePath(), true);
                    return true;
                }
            });
            if (renamed) relativePath = target.relativePath;
            return renamed;
        } catch (IOException e) {
            return false;
        }
    }

    @NonNull
    @Override
    public OutputStream openOutputStream() throws IOException {
        return openOutputStream(false);
    }

    @NonNull
    @Override
    public OutputStream openOutputStream(boolean append) throws IOException {
        if (!ensureFile()) throw new IOException("Unable to create SMB file");
        knownLength = -1L;
        return withShare(share -> {
            com.hierynomus.smbj.share.File file = share.openFile(
                    remotePath(),
                    EnumSet.of(AccessMask.FILE_WRITE_DATA, AccessMask.FILE_APPEND_DATA,
                            AccessMask.FILE_READ_ATTRIBUTES),
                    EnumSet.of(FileAttributes.FILE_ATTRIBUTE_NORMAL),
                    SMB2ShareAccess.ALL,
                    append ? SMB2CreateDisposition.FILE_OPEN_IF : SMB2CreateDisposition.FILE_OVERWRITE_IF,
                    EnumSet.of(SMB2CreateOptions.FILE_NON_DIRECTORY_FILE));
            return new OwnedOutputStream(file.getOutputStream(append), file, this, !append);
        });
    }

    @NonNull
    @Override
    public InputStream openInputStream() throws IOException {
        return withShare(share -> {
            com.hierynomus.smbj.share.File file = share.openFile(
                    remotePath(),
                    EnumSet.of(AccessMask.FILE_READ_DATA, AccessMask.FILE_READ_ATTRIBUTES),
                    null,
                    SMB2ShareAccess.ALL,
                    SMB2CreateDisposition.FILE_OPEN,
                    EnumSet.of(SMB2CreateOptions.FILE_NON_DIRECTORY_FILE));
            return new OwnedInputStream(file.getInputStream(), file);
        });
    }

    @NonNull
    @Override
    public UniRandomAccessFile createRandomAccessFile(String mode) throws IOException {
        boolean writable = "rw".equals(mode);
        if (!writable && !"r".equals(mode)) throw new IllegalArgumentException("mode must be r or rw");
        return withShare(share -> {
            EnumSet<AccessMask> access = writable ?
                    EnumSet.of(AccessMask.FILE_READ_DATA, AccessMask.FILE_WRITE_DATA,
                            AccessMask.FILE_READ_ATTRIBUTES) :
                    EnumSet.of(AccessMask.FILE_READ_DATA, AccessMask.FILE_READ_ATTRIBUTES);
            com.hierynomus.smbj.share.File file = share.openFile(
                    remotePath(), access, null, SMB2ShareAccess.ALL,
                    writable ? SMB2CreateDisposition.FILE_OPEN_IF : SMB2CreateDisposition.FILE_OPEN,
                    EnumSet.of(SMB2CreateOptions.FILE_NON_DIRECTORY_FILE));
            return new SmbRandomAccessFile(file, writable);
        });
    }

    private static final class OwnedInputStream extends FilterInputStream {
        private final com.hierynomus.smbj.share.File file;
        OwnedInputStream(InputStream in, com.hierynomus.smbj.share.File file) {
            super(in);
            this.file = file;
        }
        @Override public void close() throws IOException {
            IOException failure = null;
            try { super.close(); } catch (IOException e) { failure = e; }
            try { file.close(); } catch (Exception e) {
                if (failure == null) failure = new IOException("Unable to close SMB file", e);
            }
            if (failure != null) throw failure;
        }
    }

    private static final class OwnedOutputStream extends FilterOutputStream {
        private final com.hierynomus.smbj.share.File file;
        private final SmbUniFile owner;
        private final boolean trackLength;
        private long written;
        OwnedOutputStream(OutputStream out, com.hierynomus.smbj.share.File file,
                          SmbUniFile owner, boolean trackLength) {
            super(out);
            this.file = file;
            this.owner = owner;
            this.trackLength = trackLength;
        }
        @Override public void write(int value) throws IOException {
            out.write(value);
            if (trackLength) written++;
        }
        @Override public void write(byte[] buffer, int offset, int length) throws IOException {
            out.write(buffer, offset, length);
            if (trackLength) written += length;
        }
        @Override public void close() throws IOException {
            IOException failure = null;
            try { super.close(); } catch (IOException e) { failure = e; }
            try { file.flush(); } catch (Exception e) {
                if (failure == null) failure = new IOException("Unable to flush SMB file", e);
            }
            try { file.close(); } catch (Exception e) {
                if (failure == null) failure = new IOException("Unable to close SMB file", e);
            }
            if (failure == null && trackLength) owner.knownLength = written;
            if (failure != null) throw failure;
        }
    }
}
