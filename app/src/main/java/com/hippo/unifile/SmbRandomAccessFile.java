package com.hippo.unifile;

import com.hierynomus.smbj.share.File;

import java.io.IOException;

final class SmbRandomAccessFile implements UniRandomAccessFile {
    private File file;
    private long pointer;
    private final boolean writable;

    SmbRandomAccessFile(File file, boolean writable) {
        this.file = file;
        this.writable = writable;
    }

    private File requireFile() throws IOException {
        if (file == null) throw new IOException("SMB file is closed");
        return file;
    }

    @Override
    public void close() throws IOException {
        if (file != null) {
            file.close();
            file = null;
        }
    }

    @Override
    public long getFilePointer() throws IOException {
        requireFile();
        return pointer;
    }

    @Override
    public void seek(long pos) throws IOException {
        requireFile();
        if (pos < 0) throw new IOException("Negative seek offset");
        pointer = pos;
    }

    @Override
    public int skipBytes(int n) throws IOException {
        if (n <= 0) return 0;
        long remaining = Math.max(0, length() - pointer);
        int skipped = (int) Math.min(remaining, n);
        pointer += skipped;
        return skipped;
    }

    @Override
    public long length() throws IOException {
        return requireFile().getFileInformation()
                .getStandardInformation().getEndOfFile();
    }

    @Override
    public void setLength(long newLength) throws IOException {
        if (!writable) throw new IOException("SMB file is read-only");
        requireFile().setLength(newLength);
        if (pointer > newLength) pointer = newLength;
    }

    @Override
    public int read(byte[] b) throws IOException {
        return read(b, 0, b.length);
    }

    @Override
    public int read(byte[] b, int off, int len) throws IOException {
        int count = requireFile().read(b, pointer, off, len);
        if (count > 0) pointer += count;
        return count;
    }

    @Override
    public void write(byte[] b) throws IOException {
        write(b, 0, b.length);
    }

    @Override
    public void write(byte[] b, int off, int len) throws IOException {
        if (!writable) throw new IOException("SMB file is read-only");
        long count = requireFile().write(b, pointer, off, len);
        if (count != len) throw new IOException("Incomplete SMB write");
        pointer += count;
    }
}
