package local.example.raavu.build;

import org.gradle.api.DefaultTask;
import org.gradle.api.GradleException;
import org.gradle.api.file.DirectoryProperty;
import org.gradle.api.file.RegularFileProperty;
import org.gradle.api.provider.Property;
import org.gradle.api.tasks.Input;
import org.gradle.api.tasks.InputDirectory;
import org.gradle.api.tasks.InputFile;
import org.gradle.api.tasks.Optional;
import org.gradle.api.tasks.PathSensitive;
import org.gradle.api.tasks.PathSensitivity;
import org.gradle.api.tasks.TaskAction;

import java.io.File;

/**
 * Verifies the actual shipped Release APK or AAB produced by `assembleRelease` / `bundleRelease`:
 * - APK mode: reads `AndroidManifest.xml` and every packaged variant of the referenced backup rules
 *   directly from the finished APK with the pinned build-tools `aapt2`, rejects shadow backup rules
 *   outside `src/main`, checks exact 2 Release `Java_*` exports in `libRaavuEngineJNI.so` via pinned
 *   NDK `llvm-nm`, and checks zero debug class descriptors/strings in shipped `classes*.dex`.
 * - Bundle mode (depends on the APK check task in Gradle): checks merged manifest, shadow rules
 *   outside `src/main`, packaged `base/res/xml/...` entries, exact Release `Java_*` exports in
 *   `base/lib/arm64-v8a/libRaavuEngineJNI.so`, and zero debug classes/strings in `base/dex/*.dex`.
 *
 * Limits: checks DEX names and `libRaavuEngineJNI.so` exports only (not other libraries or assets),
 * and runs as a finalizer on `assembleRelease` and `bundleRelease` (not low-level `packageRelease`).
 */
public abstract class VerifyReleaseArtifactsTask extends DefaultTask {
    @Optional
    @InputFile
    public abstract RegularFileProperty getArchiveFile();

    @Optional
    @InputDirectory
    @PathSensitive(PathSensitivity.RELATIVE)
    public abstract DirectoryProperty getApkDirectory();

    @Input
    public abstract Property<Boolean> getBundleMode();

    @Optional
    @InputFile
    public abstract RegularFileProperty getMergedManifest();

    @InputDirectory
    @PathSensitive(PathSensitivity.RELATIVE)
    public abstract DirectoryProperty getAppSrcDir();

    @Input
    public abstract Property<String> getPinnedNdkVersion();

    @Optional
    @Input
    public abstract Property<String> getPinnedBuildToolsVersion();

    @Optional
    @Input
    public abstract Property<String> getAndroidSdkDirPath();

    @TaskAction
    public void verify() {
        try {
            File archive = resolveArchiveFile();
            File sdkDir = getAndroidSdkDirPath().isPresent() && !getAndroidSdkDirPath().get().isBlank()
                ? new File(getAndroidSdkDirPath().get())
                : null;
            File ndkDir = NdkToolLocator.resolvePinnedNdkDir(
                sdkDir,
                System.getenv("ANDROID_NDK_HOME"),
                getPinnedNdkVersion().get()
            );
            File llvmNm = NdkToolLocator.resolveTool(ndkDir, "llvm-nm");
            File appSrc = getAppSrcDir().get().getAsFile();

            if (Boolean.TRUE.equals(getBundleMode().get())) {
                if (!getMergedManifest().isPresent()) {
                    throw new GradleException("mergedManifest is required for Release bundle verification.");
                }
                ReleaseArtifactVerifier.verifyShippedBundle(
                    archive,
                    llvmNm,
                    getMergedManifest().get().getAsFile(),
                    appSrc
                );
                getLogger().lifecycle(
                    "Verified shipped release bundle " + archive.getName()
                        + ": exact " + ReleaseArtifactVerifier.ALLOWED_RELEASE_JNI_EXPORTS.size()
                        + " Release JNI exports, 0 debug DEX classes/strings, packaged rule entries present"
                        + " (packaged manifest and backup rules verified via aapt2 in the APK of the same build)."
                );
            } else {
                String buildToolsVersion = getPinnedBuildToolsVersion().getOrElse("");
                File aapt2 = NdkToolLocator.resolvePinnedBuildToolsTool(sdkDir, buildToolsVersion, "aapt2");
                ReleaseArtifactVerifier.verifyShippedApk(archive, aapt2, llvmNm, appSrc);
                getLogger().lifecycle(
                    "Verified shipped release APK " + archive.getName()
                        + " via pinned aapt2 + llvm-nm: exact " + ReleaseArtifactVerifier.ALLOWED_RELEASE_JNI_EXPORTS.size()
                        + " Release JNI exports, 0 debug DEX classes/strings, 0 unapproved permissions, debuggable absent/false, all packaged backup rule variants excluded."
                );
            }
        } catch (IllegalStateException e) {
            throw new GradleException(e.getMessage(), e);
        }
    }

    private File resolveArchiveFile() {
        if (getArchiveFile().isPresent()) {
            return getArchiveFile().get().getAsFile();
        }
        if (getApkDirectory().isPresent()) {
            File dir = getApkDirectory().get().getAsFile();
            File[] apks = dir.listFiles((d, name) -> name.endsWith(".apk"));
            if (apks == null || apks.length != 1) {
                throw new GradleException(
                    "Expected exactly 1 Release APK in " + dir + ", found " + (apks == null ? 0 : apks.length)
                );
            }
            return apks[0];
        }
        throw new GradleException("Either archiveFile or apkDirectory must be configured.");
    }
}
