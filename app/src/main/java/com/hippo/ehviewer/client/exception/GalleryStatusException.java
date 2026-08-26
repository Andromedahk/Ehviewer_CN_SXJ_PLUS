package com.hippo.ehviewer.client.exception;

import androidx.annotation.NonNull;

/** A gallery-specific server response that can be stored as a deterministic local status tag. */
public final class GalleryStatusException extends EhException {
    public GalleryStatusException(@NonNull String message) {
        super(message);
    }
}
