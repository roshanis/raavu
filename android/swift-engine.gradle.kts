// Cross-compiles android/engine (RaavuEngineJNI) for Android using the pinned open-source
// Swift 6.4.4 toolchain (via swiftly) and official Swift SDK for Android.
//
// - Debug builds produce arm64-v8a and x86_64 (for both Apple Silicon and x86_64 emulators).
// - Release builds produce arm64-v8a only (as specified in issue #180).
// - Built .so outputs are staged under build/generated/swiftJniLibs/<buildType>/<abi>/
//   so src/ never holds build artifacts.

import org.gradle.api.GradleException
import org.gradle.api.artifacts.VersionCatalogsExtension
import org.gradle.api.tasks.Copy
import org.gradle.api.tasks.Exec
import java.io.File
import java.util.Properties
import java.util.concurrent.Callable

data class SwiftAndroidArch(
    val abi: String,
    val ndkLibTriple: String,
    val swiftTargetPrefix: String,
    val taskSuffix: String
)

val swiftAndroidArches = mapOf(
    "arm64-v8a" to SwiftAndroidArch(
        abi = "arm64-v8a",
        ndkLibTriple = "aarch64-linux-android",
        swiftTargetPrefix = "aarch64-unknown-linux-android",
        taskSuffix = "Arm64"
    ),
    "x86_64" to SwiftAndroidArch(
        abi = "x86_64",
        ndkLibTriple = "x86_64-linux-android",
        swiftTargetPrefix = "x86_64-unknown-linux-android",
        taskSuffix = "X86_64"
    )
)

val pinnedSwiftVersion = "6.4.4"
val pinnedSwiftAndroidSdkId = "swift-6.4.4-RELEASE_android"
val swiftAndroidApiLevel = 31

fun resolveSwiftlyExecutable(): String {
    System.getenv("SWIFTLY_BIN")?.takeIf { it.isNotBlank() && File(it).canExecute() }?.let { return it }
    val home = System.getProperty("user.home")
    val candidates = listOf(
        "/opt/homebrew/bin/swiftly",
        "/usr/local/bin/swiftly",
        "$home/.swiftly/bin/swiftly",
        "$home/.local/bin/swiftly"
    )
    return candidates.firstOrNull { File(it).canExecute() }
        ?: throw GradleException(
            "swiftly executable not found. Install swiftly and Swift $pinnedSwiftVersion " +
                "(without changing Xcode's default Swift) or set SWIFTLY_BIN."
        )
}

fun resolveSwiftAndroidSdkRoot(): File {
    val home = System.getProperty("user.home")
    val roots = listOf(
        "$home/Library/org.swift.swiftpm/swift-sdks",
        "$home/.swiftpm/swift-sdks",
        "$home/.config/swiftpm/swift-sdks"
    )
    for (root in roots) {
        val bundle = File(root, "$pinnedSwiftAndroidSdkId.artifactbundle/swift-android")
        if (bundle.isDirectory) return bundle
    }
    throw GradleException(
        "Swift SDK for Android ($pinnedSwiftAndroidSdkId) not found under standard SwiftPM swift-sdks folders."
    )
}

fun resolveAndroidSdkDir(): File? {
    System.getenv("ANDROID_HOME")?.takeIf { it.isNotBlank() }?.let { return File(it) }
    System.getenv("ANDROID_SDK_ROOT")?.takeIf { it.isNotBlank() }?.let { return File(it) }
    val localProps = rootProject.file("local.properties")
    if (localProps.isFile) {
        val props = Properties()
        localProps.inputStream().use { props.load(it) }
        props.getProperty("sdk.dir")?.takeIf { it.isNotBlank() }?.let { return File(it) }
    }
    val defaultMacSdk = File(System.getProperty("user.home"), "Library/Android/sdk")
    return defaultMacSdk.takeIf { it.isDirectory }
}

val pinnedNdkVersion = project.extensions
    .getByType(VersionCatalogsExtension::class.java)
    .named("libs")
    .findVersion("ndk")
    .orElseThrow { GradleException("Missing 'ndk' version in gradle/libs.versions.toml") }
    .requiredVersion

fun resolveReadelfExecutable(): File? {
    val sdkPinnedNdk = resolveAndroidSdkDir()?.let { sdk ->
        File(sdk, "ndk/$pinnedNdkVersion").takeIf { it.isDirectory }
    }
    val ndkHome = sdkPinnedNdk
        ?: System.getenv("ANDROID_NDK_HOME")?.takeIf { it.isNotBlank() }?.let { File(it) }
    if (ndkHome == null || !ndkHome.isDirectory) {
        throw GradleException(
            "Pinned Android NDK $pinnedNdkVersion not found under Android SDK ndk/ (and ANDROID_NDK_HOME is unset)."
        )
    }
    val prebuilt = File(ndkHome, "toolchains/llvm/prebuilt")
    val hostDir = prebuilt.listFiles()?.firstOrNull { it.isDirectory } ?: return null
    return File(hostDir, "bin/llvm-readelf").takeIf { it.canExecute() }
}

val engineDir = rootProject.file("engine")
val engineScratchDir = File(engineDir, ".build-android")

val fetchAndroidSqlite = tasks.register<Exec>("fetchAndroidSqlite") {
    group = "build"
    description = "Downloads and SHA-256-verifies official SQLite 3.55.0 amalgamation for Android builds."
    commandLine("bash", rootProject.file("scripts/fetch-sqlite.sh").absolutePath)
}

fun swiftBuildArgs(arch: SwiftAndroidArch, isDebug: Boolean): List<String> {
    val triple = "${arch.swiftTargetPrefix}$swiftAndroidApiLevel"
    return listOf(
        "run", "+$pinnedSwiftVersion",
        "swift", "build",
        "--scratch-path", engineScratchDir.absolutePath,
        "--swift-sdk", pinnedSwiftAndroidSdkId,
        "--triple", triple,
        "--product", "RaavuEngineJNI",
        "--static-swift-stdlib",
        "-c", if (isDebug) "debug" else "release"
    )
}

fun resolveSwiftProductBinDir(arch: SwiftAndroidArch, isDebug: Boolean): File {
    val cmd = listOf(resolveSwiftlyExecutable()) + swiftBuildArgs(arch, isDebug) + "--show-bin-path"
    val proc = ProcessBuilder(cmd)
        .directory(engineDir)
        .redirectErrorStream(false)
        .start()
    val stdout = proc.inputStream.bufferedReader().readText()
    val stderr = proc.errorStream.bufferedReader().readText()
    if (proc.waitFor() != 0) {
        throw GradleException("swift build --show-bin-path failed:\n$stderr")
    }
    val line = stdout.lines().map { it.trim() }.lastOrNull { it.isNotEmpty() }
        ?: throw GradleException("swift build --show-bin-path returned empty output")
    return File(line)
}

fun registerSwiftVariantTasks(buildTypeName: String, isDebug: Boolean, abis: Set<String>) {
    val capType = buildTypeName.replaceFirstChar { it.uppercaseChar() }
    val outRoot = layout.buildDirectory.dir("generated/swiftJniLibs/$buildTypeName")
    val copyTasks = mutableListOf<TaskProvider<Copy>>()

    for (abi in abis) {
        val arch = swiftAndroidArches[abi]
            ?: throw GradleException("Unsupported Swift Android ABI: $abi")

        val buildTask = tasks.register<Exec>("buildSwiftEngine${arch.taskSuffix}$capType") {
            group = "build"
            description = "Cross-compiles RaavuEngineJNI ($abi, $buildTypeName) with Swift $pinnedSwiftVersion."
            dependsOn(fetchAndroidSqlite)
            workingDir = engineDir
            doFirst {
                val sdkRoot = resolveSwiftAndroidSdkRoot()
                val sysroot = File(sdkRoot, "ndk-sysroot/usr/lib/${arch.ndkLibTriple}")
                if (!sysroot.isDirectory) {
                    throw GradleException(
                        "Android Swift SDK ndk-sysroot is not linked ($sysroot). " +
                            "Run ANDROID_NDK_HOME=<ndk> ${File(sdkRoot, "scripts/setup-android-sdk.sh")} first."
                    )
                }
                executable = resolveSwiftlyExecutable()
                args = swiftBuildArgs(arch, isDebug)
            }
        }

        val copyTask = tasks.register<Copy>("stageSwiftEngine${arch.taskSuffix}$capType") {
            group = "build"
            description = "Stages libRaavuEngineJNI.so and libc++_shared.so for $abi ($buildTypeName)."
            dependsOn(buildTask)
            from(Callable {
                File(resolveSwiftAndroidSdkRoot(), "ndk-sysroot/usr/lib/${arch.ndkLibTriple}")
            }) {
                include("libc++_shared.so")
            }
            from(Callable { resolveSwiftProductBinDir(arch, isDebug) }) {
                include("libRaavuEngineJNI.so")
            }
            into(outRoot.map { it.dir(arch.abi) })
            duplicatesStrategy = DuplicatesStrategy.INCLUDE
        }
        copyTasks.add(copyTask)
    }

    val verifyAlignmentTask = tasks.register("verify16KbPageAlignment$capType") {
        group = "verification"
        description = "Verifies every staged $buildTypeName .so has LOAD segment alignment >= 16 KB (0x4000)."
        dependsOn(copyTasks)
        doLast {
            val readelf = resolveReadelfExecutable()
                ?: throw GradleException("llvm-readelf not found under Android NDK; cannot verify 16 KB alignment.")
            val rootDir = outRoot.get().asFile
            val soFiles = rootDir.walkTopDown().filter { it.isFile && it.extension == "so" }.toList()
            if (soFiles.isEmpty()) {
                throw GradleException("No .so files staged under $rootDir")
            }
            for (so in soFiles) {
                val proc = ProcessBuilder(readelf.absolutePath, "-l", "-W", so.absolutePath)
                    .redirectErrorStream(true)
                    .start()
                val output = proc.inputStream.bufferedReader().readText()
                if (proc.waitFor() != 0) {
                    throw GradleException("llvm-readelf failed on ${so.name}:\n$output")
                }
                val loadLines = output.lines().filter { it.trimStart().startsWith("LOAD ") }
                if (loadLines.isEmpty()) {
                    throw GradleException("No LOAD program headers found in ${so.name}")
                }
                for (line in loadLines) {
                    val alignToken = line.trim().split(Regex("\\s+")).last()
                    val alignBytes = java.lang.Long.decode(alignToken)
                    if (alignBytes < 16384L) {
                        throw GradleException(
                            "${so.relativeTo(rootDir)} has LOAD alignment $alignToken ($alignBytes B) < 16384 B (16 KB)."
                        )
                    }
                }
            }
            logger.lifecycle("Verified 16 KB page alignment for ${soFiles.size} $buildTypeName native libraries.")
        }
    }
}

val debugAbisProp = (findProperty("raavu.debugAbis") as? String)?.trim()
val configuredDebugAbis = if (!debugAbisProp.isNullOrEmpty()) {
    debugAbisProp.split(",").map { it.trim() }.filter { it.isNotEmpty() }.toSet()
} else {
    setOf("arm64-v8a", "x86_64")
}

registerSwiftVariantTasks(buildTypeName = "debug", isDebug = true, abis = configuredDebugAbis)
registerSwiftVariantTasks(buildTypeName = "release", isDebug = false, abis = setOf("arm64-v8a"))
