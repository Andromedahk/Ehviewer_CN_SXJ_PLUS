package com.hippo.unifile;

import android.content.Context;
import android.net.Uri;

import com.hippo.ehviewer.smb.SmbStorage;

/** Converts credential-free smb://profile-id/relative/path URIs into UniFile objects. */
public final class SmbUriHandler implements UriHandler {
    @Override
    public UniFile fromUri(Context context, Uri uri) {
        if (!SmbStorage.SCHEME.equalsIgnoreCase(uri.getScheme()) ||
                uri.getAuthority() == null || !SmbStorage.isInitialized()) {
            return null;
        }
        StringBuilder path = new StringBuilder();
        for (String segment : uri.getPathSegments()) {
            if (path.length() > 0) path.append('/');
            path.append(segment);
        }
        try {
            return new SmbUniFile(null, uri.getAuthority(), path.toString());
        } catch (IllegalArgumentException e) {
            return null;
        }
    }
}
