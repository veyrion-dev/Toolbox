package com.github.sisong;

// JNI bridge to libapkpatch.so (sisong/ApkDiffPatch, MIT License).
// Built from source at commit 5236ae52e7595966203ccf3124f375cb0d70e4ad,
// arm64-v8a only, NDK 28.2.13676358, c++_static. Do not replace with a
// prebuilt .so from Releases.
public class ApkPatch {
    static {
        System.loadLibrary("apkpatch");
    }

    /**
     * Reconstructs the new APK from the installed (old) APK + a ZipDiff patch.
     *
     * @return 0 on success, non-zero TPatchResult error code otherwise.
     *         threadNum must stay 1: multi-thread patching failed in our
     *         2026-12-17 experiment when the old APK was not normalized.
     */
    public static native int patch(String oldApkPath, String patchFilePath, String outNewApkPath,
                                   long maxUncompressMemory, String tempUncompressFilePath, int threadNum);
}
