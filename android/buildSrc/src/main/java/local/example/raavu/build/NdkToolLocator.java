package local.example.raavu.build;

import java.io.File;
import java.io.FileInputStream;
import java.io.IOException;
import java.util.Properties;

/**
 * Resolves tools from the pinned Android NDK version only. Any NDK discovered via
 * ANDROID_NDK_HOME or SDK ndk/ must match the exact pinned revision in its source.properties.
 */
public final class NdkToolLocator {
    private NdkToolLocator() {}

    public static String readNdkRevision(File ndkDir) {
        File sourceProps = new File(ndkDir, "source.properties");
        if (!sourceProps.isFile()) {
            return null;
        }
        Properties props = new Properties();
        try (FileInputStream in = new FileInputStream(sourceProps)) {
            props.load(in);
        } catch (IOException e) {
            throw new IllegalStateException("Failed to read " + sourceProps + ": " + e.getMessage(), e);
        }
        String rev = props.getProperty("Pkg.Revision");
        return rev != null ? rev.trim() : null;
    }

    public static File resolvePinnedNdkDir(File androidSdkDir, String androidNdkHomeEnv, String pinnedVersion) {
        if (pinnedVersion == null || pinnedVersion.isBlank()) {
            throw new IllegalStateException("Pinned NDK version must not be empty.");
        }
        if (androidSdkDir != null && androidSdkDir.isDirectory()) {
            File sdkPinned = new File(androidSdkDir, "ndk/" + pinnedVersion);
            if (sdkPinned.isDirectory()) {
                String actualRev = readNdkRevision(sdkPinned);
                if (!pinnedVersion.equals(actualRev)) {
                    throw new IllegalStateException(
                        "Android SDK NDK at " + sdkPinned + " has Pkg.Revision="
                            + (actualRev == null ? "<missing source.properties>" : actualRev)
                            + ", expected pinned " + pinnedVersion
                    );
                }
                return sdkPinned;
            }
        }
        if (androidNdkHomeEnv != null && !androidNdkHomeEnv.isBlank()) {
            File envNdk = new File(androidNdkHomeEnv);
            if (!envNdk.isDirectory()) {
                throw new IllegalStateException(
                    "ANDROID_NDK_HOME (" + envNdk + ") is not a directory; expected pinned NDK " + pinnedVersion
                );
            }
            String actualRev = readNdkRevision(envNdk);
            if (!pinnedVersion.equals(actualRev)) {
                throw new IllegalStateException(
                    "ANDROID_NDK_HOME (" + envNdk + ") has Pkg.Revision="
                        + (actualRev == null ? "<missing source.properties>" : actualRev)
                        + ", expected pinned " + pinnedVersion
                );
            }
            return envNdk;
        }
        throw new IllegalStateException(
            "Pinned Android NDK " + pinnedVersion
                + " not found under Android SDK ndk/ (and ANDROID_NDK_HOME is unset)."
        );
    }

    public static File resolveTool(File ndkDir, String toolName) {
        File prebuilt = new File(ndkDir, "toolchains/llvm/prebuilt");
        File[] hostDirs = prebuilt.listFiles(File::isDirectory);
        if (hostDirs == null || hostDirs.length == 0) {
            throw new IllegalStateException("No LLVM prebuilt directory found under " + prebuilt);
        }
        for (File hostDir : hostDirs) {
            File tool = new File(hostDir, "bin/" + toolName);
            if (tool.canExecute()) {
                return tool;
            }
        }
        throw new IllegalStateException("Could not find executable " + toolName + " under " + prebuilt);
    }

    public static File resolvePinnedBuildToolsTool(
        File androidSdkDir,
        String pinnedBuildToolsVersion,
        String toolName
    ) {
        if (pinnedBuildToolsVersion == null || pinnedBuildToolsVersion.isBlank()) {
            throw new IllegalStateException("Pinned Android build-tools version must not be empty.");
        }
        if (androidSdkDir == null || !androidSdkDir.isDirectory()) {
            throw new IllegalStateException(
                "Android SDK directory not found; cannot locate pinned build-tools " + pinnedBuildToolsVersion
            );
        }
        File buildToolsDir = new File(androidSdkDir, "build-tools/" + pinnedBuildToolsVersion);
        if (!buildToolsDir.isDirectory()) {
            throw new IllegalStateException(
                "Pinned Android build-tools " + pinnedBuildToolsVersion + " not found at " + buildToolsDir
            );
        }
        String actualRev = readNdkRevision(buildToolsDir);
        if (!pinnedBuildToolsVersion.equals(actualRev)) {
            throw new IllegalStateException(
                "Android build-tools at " + buildToolsDir + " has Pkg.Revision="
                    + (actualRev == null ? "<missing source.properties>" : actualRev)
                    + ", expected pinned " + pinnedBuildToolsVersion
            );
        }
        File tool = new File(buildToolsDir, toolName);
        if (!tool.canExecute()) {
            throw new IllegalStateException("Could not find executable " + toolName + " at " + tool);
        }
        return tool;
    }
}
