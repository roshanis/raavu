package local.example.raavu.build;

import org.gradle.api.DefaultTask;
import org.gradle.api.file.DirectoryProperty;
import org.gradle.api.file.FileSystemOperations;
import org.gradle.api.tasks.InputDirectory;
import org.gradle.api.tasks.OutputDirectory;
import org.gradle.api.tasks.PathSensitive;
import org.gradle.api.tasks.PathSensitivity;
import org.gradle.api.tasks.TaskAction;

import javax.inject.Inject;

public abstract class PublishSwiftJniLibsTask extends DefaultTask {
    private final FileSystemOperations fsOps;

    @Inject
    public PublishSwiftJniLibsTask(FileSystemOperations fsOps) {
        this.fsOps = fsOps;
    }

    @InputDirectory
    @PathSensitive(PathSensitivity.RELATIVE)
    public abstract DirectoryProperty getStagedJniLibsDir();

    @OutputDirectory
    public abstract DirectoryProperty getOutputDir();

    @TaskAction
    public void publish() {
        fsOps.sync(spec -> {
            spec.from(getStagedJniLibsDir());
            spec.into(getOutputDir());
        });
    }
}
