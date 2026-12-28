package local.example.raavu.build;

import org.gradle.api.DefaultTask;
import org.gradle.api.GradleException;
import org.gradle.api.file.DirectoryProperty;
import org.gradle.api.file.RegularFileProperty;
import org.gradle.api.tasks.InputDirectory;
import org.gradle.api.tasks.InputFile;
import org.gradle.api.tasks.PathSensitive;
import org.gradle.api.tasks.PathSensitivity;
import org.gradle.api.tasks.TaskAction;

import java.io.File;
import java.util.Set;

public abstract class VerifyReleaseManifestPrivacyTask extends DefaultTask {
    @InputFile
    public abstract RegularFileProperty getMergedManifest();

    @InputDirectory
    @PathSensitive(PathSensitivity.RELATIVE)
    public abstract DirectoryProperty getAppSrcDir();

    @TaskAction
    public void verify() {
        try {
            File appSrc = getAppSrcDir().get().getAsFile();
            Set<String> ruleFileNames = ReleaseArtifactVerifier.verifyManifestAndBackupRules(
                getMergedManifest().get().getAsFile(),
                new File(appSrc, "main/res/xml")
            );
            ReleaseArtifactVerifier.verifyNoShadowBackupRulesOutsideMain(appSrc, ruleFileNames);
        } catch (IllegalStateException e) {
            throw new GradleException(e.getMessage(), e);
        }
        getLogger().lifecycle(
            "Verified merged release manifest, backup rules, and source tree: 0 unapproved permissions (allowed="
                + ReleaseArtifactVerifier.ALLOWED_PERMISSIONS
                + "), allowBackup=false, debuggable absent/false, all backup domains excluded."
        );
    }
}
