import com.android.build.api.artifact.SingleArtifact
import local.example.raavu.build.PublishSwiftJniLibsTask
import local.example.raavu.build.VerifyReleaseManifestPrivacyTask
import org.gradle.process.CommandLineArgumentProvider
import java.util.Properties

plugins {
    alias(libs.plugins.android.application)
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

android {
    namespace = "local.example.raavu"
    compileSdk = 36
    ndkVersion = libs.versions.ndk.get()

    defaultConfig {
        applicationId = loadLocalApplicationId()
        minSdk = 31
        targetSdk = 36
        versionCode = 1
        versionName = "0.7.3"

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

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    testOptions {
        unitTests.all {
            it.systemProperty("raavu.appSrcDir", project.file("src").absolutePath)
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
        val verifyTask = tasks.register<VerifyReleaseManifestPrivacyTask>("verifyReleaseManifestPrivacy") {
            group = "verification"
            description = "Checks merged release AndroidManifest.xml has no INTERNET permission and backup disabled."
            mergedManifest.set(mergedReleaseManifest)
        }
        tasks.configureEach {
            if (name == "check" || name == "testDebugUnitTest") {
                dependsOn(verifyTask)
            }
        }
        tasks.withType<org.gradle.api.tasks.testing.Test>().configureEach {
            jvmArgumentProviders.add(
                CommandLineArgumentProvider {
                    listOf("-Draavu.mergedReleaseManifest=${mergedReleaseManifest.get().asFile.absolutePath}")
                }
            )
        }
    }
}

dependencies {
    // Zero runtime third-party dependencies in Part 1.

    // JVM unit tests only (never packaged into the app)
    testImplementation(libs.junit)
    testImplementation(libs.org.json)

    // Android emulator instrumentation tests only (never packaged into the app)
    androidTestImplementation(libs.androidx.test.runner)
    androidTestImplementation(libs.androidx.test.ext.junit)
    androidTestImplementation(libs.androidx.test.core)
}
