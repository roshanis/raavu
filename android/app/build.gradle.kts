import com.android.build.api.artifact.SingleArtifact
import local.example.raavu.build.PublishSwiftJniLibsTask
import local.example.raavu.build.VerifyReleaseArtifactsTask
import local.example.raavu.build.VerifyReleaseManifestPrivacyTask
import org.gradle.process.CommandLineArgumentProvider
import java.io.File
import java.util.Properties

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.compose)
}

// Local, untracked applicationId override (mirrors ios/RingDiary/Config/Local.xcconfig).
// Defaults to the placeholder `local.example.raavu` without changing `namespace` (which JNI binds to).
fun loadLocalApplicationId(): String {
    val localFile = rootProject.file("local-app-id.properties")
    if (!localFile.isFile) return "local.example.raavu"
    val props = Properties()
    localFile.inputStream().use { props.load(it) }
    val value = props.getProperty("applicationId")?.trim()
    return if (!value.isNullOrEmpty()) value else "local.example.raavu"
}

fun resolveAndroidSdkPath(): String {
    System.getenv("ANDROID_HOME")?.takeIf { it.isNotBlank() }?.let { return it }
    System.getenv("ANDROID_SDK_ROOT")?.takeIf { it.isNotBlank() }?.let { return it }
    val localProps = rootProject.file("local.properties")
    if (localProps.isFile) {
        val props = Properties()
        localProps.inputStream().use { props.load(it) }
        props.getProperty("sdk.dir")?.takeIf { it.isNotBlank() }?.let { return it }
    }
    val defaultMacSdk = File(System.getProperty("user.home"), "Library/Android/sdk")
    return if (defaultMacSdk.isDirectory) defaultMacSdk.absolutePath else ""
}

android {
    namespace = "local.example.raavu"
    compileSdk = 36
    buildToolsVersion = libs.versions.buildTools.get()
    ndkVersion = libs.versions.ndk.get()

    defaultConfig {
        applicationId = loadLocalApplicationId()
        minSdk = 31
        targetSdk = 36
        versionCode = 1
        versionName = "0.7.5"

        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }

    buildTypes {
        debug {
            // Keep debug/sample installs isolated from a real installation's app data sandbox.
            applicationIdSuffix = ".debug"
            isJniDebuggable = true
            ndk {
                abiFilters += listOf("arm64-v8a", "x86_64")
            }
        }
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            isJniDebuggable = false
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
            ndk {
                abiFilters += listOf("arm64-v8a")
            }
        }
    }

    packaging {
        jniLibs {
            // Uncompressed page-aligned native libraries for Android 15+/16 KB memory page support.
            useLegacyPackaging = false
        }
    }

    buildFeatures {
        compose = true
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    testOptions {
        unitTests.all {
            it.systemProperty("raavu.appSrcDir", project.file("src").absolutePath)
            it.systemProperty("raavu.pinnedNdkVersion", libs.versions.ndk.get())
            it.systemProperty("raavu.pinnedBuildToolsVersion", libs.versions.buildTools.get())
            it.systemProperty("raavu.androidSdkDir", resolveAndroidSdkPath())
        }
    }
}

apply(from = "../swift-engine.gradle.kts")

// Register generated Swift jniLibs through AGP 9's Variant API (addGeneratedSourceDirectory)
// so Gradle tracks task dependencies automatically without touching SourceSets.
androidComponents {
    onVariants { variant ->
        val buildType = variant.buildType ?: return@onVariants
        val capType = buildType.replaceFirstChar { it.uppercaseChar() }
        val publishTask = tasks.register<PublishSwiftJniLibsTask>(
            "publishSwiftJniLibs${variant.name.replaceFirstChar { it.uppercaseChar() }}"
        ) {
            group = "build"
            description = "Publishes 16 KB-verified Swift native libraries into AGP jniLibs for ${variant.name}."
            dependsOn("verify16KbPageAlignment$capType")
            stagedJniLibsDir.set(layout.buildDirectory.dir("generated/swiftJniLibs/$buildType"))
        }
        variant.sources.jniLibs?.addGeneratedSourceDirectory(
            publishTask,
            PublishSwiftJniLibsTask::getOutputDir
        )
    }

    onVariants(selector().withBuildType("release")) { variant ->
        val mergedReleaseManifest = variant.artifacts.get(SingleArtifact.MERGED_MANIFEST)
        val releaseApkDir = variant.artifacts.get(SingleArtifact.APK)
        val releaseBundleFile = variant.artifacts.get(SingleArtifact.BUNDLE)
        val appSrcDir = layout.projectDirectory.dir("src")
        val pinnedNdk = libs.versions.ndk.get()
        val pinnedBuildTools = libs.versions.buildTools.get()
        val sdkPath = resolveAndroidSdkPath()

        val verifyManifestTask = tasks.register<VerifyReleaseManifestPrivacyTask>("verifyReleaseManifestPrivacy") {
            group = "verification"
            description = "Checks merged release AndroidManifest.xml, referenced backup rules, and source tree."
            mergedManifest.set(mergedReleaseManifest)
            this.appSrcDir.set(appSrcDir)
        }

        val verifyApkTask = tasks.register<VerifyReleaseArtifactsTask>("verifyReleaseApkArtifacts") {
            group = "verification"
            description = "Reads the finished Release APK with pinned aapt2 + llvm-nm to verify manifest, all packaged backup rule variants, JNI exports, and DEX."
            bundleMode.set(false)
            apkDirectory.set(releaseApkDir)
            this.appSrcDir.set(appSrcDir)
            pinnedNdkVersion.set(pinnedNdk)
            pinnedBuildToolsVersion.set(pinnedBuildTools)
            androidSdkDirPath.set(sdkPath)
        }

        val verifyBundleTask = tasks.register<VerifyReleaseArtifactsTask>("verifyReleaseBundleArtifacts") {
            group = "verification"
            description = "Verifies shipped Release AAB JNI exports, DEX, manifest, and backup rules (depends on verifyReleaseApkArtifacts)."
            dependsOn(verifyApkTask)
            bundleMode.set(true)
            archiveFile.set(releaseBundleFile)
            mergedManifest.set(mergedReleaseManifest)
            this.appSrcDir.set(appSrcDir)
            pinnedNdkVersion.set(pinnedNdk)
            androidSdkDirPath.set(sdkPath)
        }

        tasks.configureEach {
            if (name == "check") {
                dependsOn(verifyManifestTask)
            }
            if (name == "assembleRelease") {
                finalizedBy(verifyApkTask)
            }
            if (name == "bundleRelease") {
                finalizedBy(verifyBundleTask)
            }
        }
        tasks.withType<org.gradle.api.tasks.testing.Test>().configureEach {
            dependsOn(verifyManifestTask)
            tasks.findByName("stageSwiftEngineArm64Debug")?.let { dependsOn(it) }
            jvmArgumentProviders.add(
                CommandLineArgumentProvider {
                    listOf("-Draavu.mergedReleaseManifest=${mergedReleaseManifest.get().asFile.absolutePath}")
                }
            )
        }
    }
}

dependencies {
    // Minimal pinned Jetpack Compose dependencies for Part 3a (no chart library, no icon pack, no network).
    implementation(platform(libs.androidx.compose.bom))
    implementation(libs.androidx.activity.compose)
    implementation(libs.androidx.compose.ui)
    implementation(libs.androidx.compose.foundation)
    implementation(libs.androidx.compose.material3)

    // JVM unit tests only (never packaged into the app)
    testImplementation(libs.junit)
    testImplementation(libs.org.json)
    // Allows unit tests to exercise the exact buildSrc ReleaseArtifactVerifier & NdkToolLocator directly.
    testImplementation(files(rootProject.file("buildSrc/build/libs/buildSrc.jar")))

    // Android emulator instrumentation tests only (never packaged into the app)
    androidTestImplementation(platform(libs.androidx.compose.bom))
    androidTestImplementation(libs.androidx.test.runner)
    androidTestImplementation(libs.androidx.test.ext.junit)
    androidTestImplementation(libs.androidx.test.core)
    androidTestImplementation(libs.androidx.compose.ui.test.junit4)
    debugImplementation(platform(libs.androidx.compose.bom))
    debugImplementation(libs.androidx.compose.ui.test.manifest)
}
