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
 * Verifies the actual shipped Release APK or AAB produced by assembleRelease / bundleRelease:
 * exact Release JNI exports in libRaavuEngineJNI.so, zero debug classes/strings in DEX,
 * zero unapproved manifest permissions, allowBackup=false, and full domain exclusions in
 * the referenced backup rules XML files.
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
    public abstract Property<String> getLibDirPrefix();

    @Input
    public abstract Property<String> getDexEntryPrefix();

    @InputFile
    public abstract RegularFileProperty getMergedManifest();

    @InputDirectory
    @PathSensitive(PathSensitivity.RELATIVE)
    public abstract DirectoryProperty getResXmlDir();

    @Input
    public abstract Property<String> getPinnedNdkVersion();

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

            ReleaseArtifactVerifier.verifyShippedArchive(
                archive,
                getLibDirPrefix().get(),
                getDexEntryPrefix().get(),
                llvmNm,
                getMergedManifest().get().getAsFile(),
                getResXmlDir().get().getAsFile()
            );
            getLogger().lifecycle(
                "Verified shipped release archive " + archive.getName()
                    + ": exact 2 Release JNI exports, 0 debug DEX classes/strings, 0 unapproved permissions, full backup exclusions."
            );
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
