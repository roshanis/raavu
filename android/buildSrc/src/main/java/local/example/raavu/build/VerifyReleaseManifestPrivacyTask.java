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

public abstract class VerifyReleaseManifestPrivacyTask extends DefaultTask {
    @InputFile
    public abstract RegularFileProperty getMergedManifest();

    @InputDirectory
    @PathSensitive(PathSensitivity.RELATIVE)
    public abstract DirectoryProperty getResXmlDir();

    @TaskAction
    public void verify() {
        try {
            ReleaseArtifactVerifier.verifyManifestAndBackupRules(
                getMergedManifest().get().getAsFile(),
                getResXmlDir().get().getAsFile()
            );
        } catch (IllegalStateException e) {
            throw new GradleException(e.getMessage(), e);
        }
        getLogger().lifecycle(
            "Verified merged release manifest and referenced backup rules: 0 unapproved permissions (allowed="
                + ReleaseArtifactVerifier.ALLOWED_PERMISSIONS + "), allowBackup=false, all backup domains excluded."
        );
    }
}
