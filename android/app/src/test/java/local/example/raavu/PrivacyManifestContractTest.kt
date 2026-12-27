package local.example.raavu

import local.example.raavu.build.NdkToolLocator
import local.example.raavu.build.ReleaseArtifactVerifier
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.charset.StandardCharsets
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import javax.xml.parsers.DocumentBuilderFactory

class PrivacyManifestContractTest {
    @get:Rule
    val tempFolder = TemporaryFolder()

    private fun appSrcDir(): File {
        val prop = System.getProperty("raavu.appSrcDir")
        val dir = if (!prop.isNullOrBlank()) File(prop) else File("src")
        assertTrue("Expected Android app src dir at $dir", dir.isDirectory)
        return dir
    }

    private fun resXmlDir(): File = File(appSrcDir(), "main/res/xml")

    private fun makeFakeLlvmNm(symbolLines: List<String>): File {
        val script = File(tempFolder.newFolder("nm-${System.nanoTime()}"), "llvm-nm")
        val body = buildString {
            appendLine("#!/usr/bin/env bash")
            for (line in symbolLines) {
                appendLine("echo \"$line\"")
            }
        }
        script.writeText(body)
        script.setExecutable(true)
        return script
    }

    /**
     * Builds a syntactically valid minimal binary DEX file containing the given string table
     * and class type descriptors, used to exercise ReleaseArtifactVerifier.verifyDexBytes directly.
     */
    private fun buildSyntheticDex(strings: List<String>, typeDescriptorIndices: List<Int>): ByteArray {
        val headerSize = 112
        val stringIdsOff = headerSize
        val typeIdsOff = stringIdsOff + strings.size * 4
        val dataStart = typeIdsOff + typeDescriptorIndices.size * 4

        val dataOut = ByteArrayOutputStream()
        val stringDataOffsets = IntArray(strings.size)
        for ((idx, str) in strings.withIndex()) {
            stringDataOffsets[idx] = dataStart + dataOut.size()
            val utf8 = str.toByteArray(StandardCharsets.UTF_8)
            assertTrue("Synthetic DEX test string must be < 128 bytes", utf8.size < 128)
            dataOut.write(utf8.size) // single-byte ULEB128 length
            dataOut.write(utf8)
            dataOut.write(0)
        }

        val dataBytes = dataOut.toByteArray()
        val totalSize = dataStart + dataBytes.size
        val buf = ByteBuffer.allocate(totalSize).order(ByteOrder.LITTLE_ENDIAN)
        buf.put("dex\n039\u0000".toByteArray(StandardCharsets.US_ASCII))
        buf.putInt(32, totalSize)
        buf.putInt(36, headerSize)
        buf.putInt(56, strings.size)
        buf.putInt(60, stringIdsOff)
        buf.putInt(64, typeDescriptorIndices.size)
        buf.putInt(68, typeIdsOff)

        for ((idx, off) in stringDataOffsets.withIndex()) {
            buf.putInt(stringIdsOff + idx * 4, off)
        }
        for ((idx, descIdx) in typeDescriptorIndices.withIndex()) {
            buf.putInt(typeIdsOff + idx * 4, descIdx)
        }
        buf.position(dataStart)
        buf.put(dataBytes)
        return buf.array()
    }

    @Test
    fun sourceAndMergedReleaseManifestsAndBackupRulesPassVerifier() {
        val src = appSrcDir()
        ReleaseArtifactVerifier.verifyManifestAndBackupRules(
            File(src, "main/AndroidManifest.xml"),
            resXmlDir()
        )

        val mergedPath = System.getProperty("raavu.mergedReleaseManifest")
        assertNotNull("Expected raavu.mergedReleaseManifest system property from Gradle", mergedPath)
        val merged = File(mergedPath!!)
        assertTrue("Merged release manifest must exist at $merged", merged.isFile)
        ReleaseArtifactVerifier.verifyManifestAndBackupRules(merged, resXmlDir())
    }

    @Test
    fun backupRulesVerifierRejectsNarrowedExcludePathIncludeRuleAndMissingDomain() {
        val narrowedFull = tempFolder.newFile("narrowed_backup_rules.xml").apply {
            writeText(
                """
                <?xml version="1.0" encoding="utf-8"?>
                <full-backup-content>
                    <exclude domain="root" path="." />
                    <exclude domain="file" path="." />
                    <exclude domain="database" path="one-file" />
                    <exclude domain="sharedpref" path="." />
                    <exclude domain="external" path="." />
                </full-backup-content>
                """.trimIndent()
            )
        }
        val narrowedErr = assertThrows(IllegalStateException::class.java) {
            ReleaseArtifactVerifier.verifyFullBackupContentXml(narrowedFull)
        }
        assertTrue("Expected narrowed path failure: ${narrowedErr.message}", narrowedErr.message!!.contains("narrowed"))

        val withInclude = tempFolder.newFile("include_extraction_rules.xml").apply {
            writeText(
                """
                <?xml version="1.0" encoding="utf-8"?>
                <data-extraction-rules>
                    <cloud-backup>
                        <include domain="database" path="." />
                        <exclude domain="root" path="." />
                        <exclude domain="file" path="." />
                        <exclude domain="database" path="." />
                        <exclude domain="sharedpref" path="." />
                        <exclude domain="external" path="." />
                    </cloud-backup>
                    <device-transfer>
                        <exclude domain="root" path="." />
                        <exclude domain="file" path="." />
                        <exclude domain="database" path="." />
                        <exclude domain="sharedpref" path="." />
                        <exclude domain="external" path="." />
                    </device-transfer>
                </data-extraction-rules>
                """.trimIndent()
            )
        }
        val includeErr = assertThrows(IllegalStateException::class.java) {
            ReleaseArtifactVerifier.verifyDataExtractionRulesXml(withInclude)
        }
        assertTrue("Expected <include> refusal: ${includeErr.message}", includeErr.message!!.contains("<include>"))

        val missingDomain = tempFolder.newFile("missing_domain_backup_rules.xml").apply {
            writeText(
                """
                <?xml version="1.0" encoding="utf-8"?>
                <full-backup-content>
                    <exclude domain="root" path="." />
                    <exclude domain="file" path="." />
                    <exclude domain="sharedpref" path="." />
                    <exclude domain="external" path="." />
                </full-backup-content>
                """.trimIndent()
            )
        }
        val missingErr = assertThrows(IllegalStateException::class.java) {
            ReleaseArtifactVerifier.verifyFullBackupContentXml(missingDomain)
        }
        assertTrue("Expected missing database domain error: ${missingErr.message}", missingErr.message!!.contains("database"))
    }

    @Test
    fun manifestVerifierRejectsInjectedPermissionsAndDebuggableOrBackupEnabled() {
        val baseXml = File(appSrcDir(), "main/AndroidManifest.xml").readText()

        val withPerm = tempFolder.newFile("perm-manifest.xml").apply {
            writeText(
                baseXml.replace(
                    "<application",
                    "<uses-permission android:name=\"android.permission.INTERNET\" />\n    <application"
                )
            )
        }
        assertThrows(IllegalStateException::class.java) {
            ReleaseArtifactVerifier.verifyManifestAndBackupRules(withPerm, resXmlDir())
        }

        val withSdk23Perm = tempFolder.newFile("perm23-manifest.xml").apply {
            writeText(
                baseXml.replace(
                    "<application",
                    "<uses-permission-sdk-23 android:name=\"android.permission.BLUETOOTH_SCAN\" />\n    <application"
                )
            )
        }
        assertThrows(IllegalStateException::class.java) {
            ReleaseArtifactVerifier.verifyManifestAndBackupRules(withSdk23Perm, resXmlDir())
        }

        val withBackupTrue = tempFolder.newFile("backup-true-manifest.xml").apply {
            writeText(baseXml.replace("android:allowBackup=\"false\"", "android:allowBackup=\"true\""))
        }
        assertThrows(IllegalStateException::class.java) {
            ReleaseArtifactVerifier.verifyManifestAndBackupRules(withBackupTrue, resXmlDir())
        }

        val withDebuggable = tempFolder.newFile("debuggable-manifest.xml").apply {
            writeText(
                baseXml.replace(
                    "android:allowBackup=\"false\"",
                    "android:allowBackup=\"false\"\n        android:debuggable=\"true\""
                )
            )
        }
        assertThrows(IllegalStateException::class.java) {
            ReleaseArtifactVerifier.verifyManifestAndBackupRules(withDebuggable, resXmlDir())
        }
    }

    @Test
    fun nativeLibraryVerifierChecksExactReleaseJniExportsAndRejectsDebugLibrary() {
        val dummySo = tempFolder.newFile("libRaavuEngineJNI.so").apply { writeBytes(ByteArray(16)) }

        val releaseNm = makeFakeLlvmNm(
            listOf(
                "0000000000010000 T Java_local_example_raavu_engine_NativeEngine_nativeEngineInfo",
                "0000000000010100 T Java_local_example_raavu_engine_NativeEngine_nativeDayScores"
            )
        )
        ReleaseArtifactVerifier.verifyNativeLibrary(dummySo, releaseNm)

        val debugNm = makeFakeLlvmNm(
            listOf(
                "0000000000010000 T Java_local_example_raavu_engine_NativeEngine_nativeEngineInfo",
                "0000000000010100 T Java_local_example_raavu_engine_NativeEngine_nativeDayScores",
                "0000000000010200 T Java_local_example_raavu_engine_DebugNativeEngine_nativeSeedSampleDatabase",
                "0000000000010300 T Java_local_example_raavu_engine_DebugNativeEngine_nativeProbeRuntime"
            )
        )
        val debugErr = assertThrows(IllegalStateException::class.java) {
            ReleaseArtifactVerifier.verifyNativeLibrary(dummySo, debugNm)
        }
        assertTrue("Expected DebugNativeEngine export rejection: ${debugErr.message}", debugErr.message!!.contains("DebugNativeEngine"))

        val missingExportNm = makeFakeLlvmNm(
            listOf("0000000000010000 T Java_local_example_raavu_engine_NativeEngine_nativeEngineInfo")
        )
        assertThrows(IllegalStateException::class.java) {
            ReleaseArtifactVerifier.verifyNativeLibrary(dummySo, missingExportNm)
        }

        // If the real cross-compiled Debug .so exists on disk alongside the pinned NDK, verify it ALSO fails loudly.
        val appDir = checkNotNull(appSrcDir().parentFile)
        val realDebugSo = File(appDir, "build/generated/swiftJniLibs/debug/arm64-v8a/libRaavuEngineJNI.so")
        val pinnedNdk = System.getProperty("raavu.pinnedNdkVersion")
        val sdkPath = System.getProperty("raavu.androidSdkDir")
        if (realDebugSo.isFile && !pinnedNdk.isNullOrBlank()) {
            val ndkDir = NdkToolLocator.resolvePinnedNdkDir(
                sdkPath?.takeIf { it.isNotBlank() }?.let { File(it) },
                System.getenv("ANDROID_NDK_HOME"),
                pinnedNdk
            )
            val realLlvmNm = NdkToolLocator.resolveTool(ndkDir, "llvm-nm")
            val realErr = assertThrows(IllegalStateException::class.java) {
                ReleaseArtifactVerifier.verifyNativeLibrary(realDebugSo, realLlvmNm)
            }
            assertTrue(
                "Expected real Debug libRaavuEngineJNI.so to fail Release JNI check: ${realErr.message}",
                realErr.message!!.contains("DebugNativeEngine")
            )
        }
    }

    @Test
    fun dexVerifierAcceptsCleanReleaseDexAndRejectsDebugClassesOrStrings() {
        val cleanDex = buildSyntheticDex(
            strings = listOf(
                "Llocal/example/raavu/engine/NativeEngine;",
                "nativeEngineInfo",
                "nativeDayScores"
            ),
            typeDescriptorIndices = listOf(0)
        )
        assertTrue(
            "Expected clean DEX with Release JNI methods to pass and report native methods present",
            ReleaseArtifactVerifier.verifyDexBytes("classes.dex", cleanDex)
        )

        val debugClassDex = buildSyntheticDex(
            strings = listOf(
                "Llocal/example/raavu/engine/DebugNativeEngine;",
                "nativeEngineInfo",
                "nativeDayScores"
            ),
            typeDescriptorIndices = listOf(0)
        )
        val classErr = assertThrows(IllegalStateException::class.java) {
            ReleaseArtifactVerifier.verifyDexBytes("classes.dex", debugClassDex)
        }
        assertTrue("Expected forbidden debug class error: ${classErr.message}", classErr.message!!.contains("DebugNativeEngine"))

        val debugStringDex = buildSyntheticDex(
            strings = listOf(
                "Llocal/example/raavu/MainActivity;",
                "sample-raavu-part1.db",
                "nativeEngineInfo",
                "nativeDayScores"
            ),
            typeDescriptorIndices = listOf(0)
        )
        val strErr = assertThrows(IllegalStateException::class.java) {
            ReleaseArtifactVerifier.verifyDexBytes("classes.dex", debugStringDex)
        }
        assertTrue("Expected forbidden debug string error: ${strErr.message}", strErr.message!!.contains("sample-raavu-part1.db"))
    }

    @Test
    fun archiveVerifierChecksBothApkAndAabLayoutsAndFailsOnDebugLibrary() {
        val manifest = File(appSrcDir(), "main/AndroidManifest.xml")
        val cleanDex = buildSyntheticDex(
            strings = listOf(
                "Llocal/example/raavu/engine/NativeEngine;",
                "nativeEngineInfo",
                "nativeDayScores"
            ),
            typeDescriptorIndices = listOf(0)
        )
        val releaseNm = makeFakeLlvmNm(
            listOf(
                "0000000000010000 T Java_local_example_raavu_engine_NativeEngine_nativeEngineInfo",
                "0000000000010100 T Java_local_example_raavu_engine_NativeEngine_nativeDayScores"
            )
        )
        val debugNm = makeFakeLlvmNm(
            listOf(
                "0000000000010000 T Java_local_example_raavu_engine_NativeEngine_nativeEngineInfo",
                "0000000000010100 T Java_local_example_raavu_engine_NativeEngine_nativeDayScores",
                "0000000000010200 T Java_local_example_raavu_engine_DebugNativeEngine_nativeSeedSampleDatabase",
                "0000000000010300 T Java_local_example_raavu_engine_DebugNativeEngine_nativeProbeRuntime"
            )
        )

        fun writeArchive(name: String, libPrefix: String, dexPrefix: String, soBytes: ByteArray = ByteArray(16)): File {
            val zipFile = tempFolder.newFile(name)
            ZipOutputStream(zipFile.outputStream()).use { zos ->
                zos.putNextEntry(ZipEntry("${libPrefix}arm64-v8a/libRaavuEngineJNI.so"))
                zos.write(soBytes)
                zos.closeEntry()
                zos.putNextEntry(ZipEntry("${libPrefix}arm64-v8a/libc++_shared.so"))
                zos.write(ByteArray(16))
                zos.closeEntry()
                zos.putNextEntry(ZipEntry("${dexPrefix}classes.dex"))
                zos.write(cleanDex)
                zos.closeEntry()
            }
            return zipFile
        }

        val synthApk = writeArchive("synth-release.apk", "lib/", "")
        val synthAab = writeArchive("synth-release.aab", "base/lib/", "base/dex/")

        // Both APK and AAB layouts pass with clean Release JNI exports.
        ReleaseArtifactVerifier.verifyShippedArchive(synthApk, "lib/", "", releaseNm, manifest, resXmlDir())
        ReleaseArtifactVerifier.verifyShippedArchive(synthAab, "base/lib/", "base/dex/", releaseNm, manifest, resXmlDir())

        // Both APK and AAB layouts fail loudly when libRaavuEngineJNI.so exports Debug JNI symbols.
        val apkErr = assertThrows(IllegalStateException::class.java) {
            ReleaseArtifactVerifier.verifyShippedArchive(synthApk, "lib/", "", debugNm, manifest, resXmlDir())
        }
        assertTrue("Expected APK verifier to fail on Debug JNI exports: ${apkErr.message}", apkErr.message!!.contains("DebugNativeEngine"))

        val aabErr = assertThrows(IllegalStateException::class.java) {
            ReleaseArtifactVerifier.verifyShippedArchive(synthAab, "base/lib/", "base/dex/", debugNm, manifest, resXmlDir())
        }
        assertTrue("Expected AAB verifier to fail on Debug JNI exports: ${aabErr.message}", aabErr.message!!.contains("DebugNativeEngine"))

        // If the real cross-compiled Debug .so exists on disk, prove verifyShippedArchive fails on it with the real pinned llvm-nm.
        val appDir = checkNotNull(appSrcDir().parentFile)
        val realDebugSo = File(appDir, "build/generated/swiftJniLibs/debug/arm64-v8a/libRaavuEngineJNI.so")
        val pinnedNdk = System.getProperty("raavu.pinnedNdkVersion")
        val sdkPath = System.getProperty("raavu.androidSdkDir")
        if (realDebugSo.isFile && !pinnedNdk.isNullOrBlank()) {
            val ndkDir = NdkToolLocator.resolvePinnedNdkDir(
                sdkPath?.takeIf { it.isNotBlank() }?.let { File(it) },
                System.getenv("ANDROID_NDK_HOME"),
                pinnedNdk
            )
            val realLlvmNm = NdkToolLocator.resolveTool(ndkDir, "llvm-nm")
            val apkWithRealDebugSo = writeArchive("real-debug-so.apk", "lib/", "", realDebugSo.readBytes())
            val realApkErr = assertThrows(IllegalStateException::class.java) {
                ReleaseArtifactVerifier.verifyShippedArchive(apkWithRealDebugSo, "lib/", "", realLlvmNm, manifest, resXmlDir())
            }
            assertTrue(
                "Expected archive verifier to reject real Debug libRaavuEngineJNI.so: ${realApkErr.message}",
                realApkErr.message!!.contains("DebugNativeEngine")
            )
        }
    }

    @Test
    fun ndkLocatorChecksPinnedRevisionOnAndroidNdkHome() {
        val pinned = "30.0.16248370"
        val emptySdk = tempFolder.newFolder("empty-sdk")

        val wrongNdk = tempFolder.newFolder("wrong-ndk")
        File(wrongNdk, "source.properties").writeText("Pkg.Desc = Android NDK\nPkg.Revision = 29.0.123456\n")
        val wrongErr = assertThrows(IllegalStateException::class.java) {
            NdkToolLocator.resolvePinnedNdkDir(emptySdk, wrongNdk.absolutePath, pinned)
        }
        assertTrue("Expected revision mismatch error: ${wrongErr.message}", wrongErr.message!!.contains("29.0.123456"))

        val missingPropsNdk = tempFolder.newFolder("missing-props-ndk")
        assertThrows(IllegalStateException::class.java) {
            NdkToolLocator.resolvePinnedNdkDir(emptySdk, missingPropsNdk.absolutePath, pinned)
        }

        val matchingNdk = tempFolder.newFolder("matching-ndk")
        File(matchingNdk, "source.properties").writeText("Pkg.Desc = Android NDK\nPkg.Revision = $pinned\n")
        val resolved = NdkToolLocator.resolvePinnedNdkDir(emptySdk, matchingNdk.absolutePath, pinned)
        assertEquals(matchingNdk, resolved)
    }

    @Test
    fun releaseSourceSetAndStringsMatchContract() {
        val releaseDir = File(appSrcDir(), "release")
        assertTrue("Expected release source directory at $releaseDir", releaseDir.isDirectory)
        val kotlinFiles = releaseDir.walkTopDown().filter { it.isFile && it.extension == "kt" }.toList()
        assertTrue("Expected at least one Kotlin source file in src/release", kotlinFiles.isNotEmpty())
        for (file in kotlinFiles) {
            val text = file.readText()
            assertFalse("${file.name} must not call seedSampleDatabase", text.contains("seedSampleDatabase"))
            assertFalse("${file.name} must not reference sample- database files", text.contains("sample-"))
            assertFalse("${file.name} must not declare DebugNativeEngine", text.contains("DebugNativeEngine"))
        }

        val mainNativeEngine = File(appSrcDir(), "main/java/local/example/raavu/engine/NativeEngine.kt").readText()
        assertFalse(
            "NativeEngine.kt (main/release) must not declare nativeSeedSampleDatabase",
            mainNativeEngine.contains("nativeSeedSampleDatabase")
        )
        assertFalse(
            "NativeEngine.kt (main/release) must not declare nativeProbeRuntime",
            mainNativeEngine.contains("nativeProbeRuntime")
        )

        val stringsXml = File(appSrcDir(), "main/res/values/strings.xml")
        val doc = DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(stringsXml)
        val nodes = doc.getElementsByTagName("string")
        var statusNoData: String? = null
        for (i in 0 until nodes.length) {
            val item = nodes.item(i)
            if (item.attributes?.getNamedItem("name")?.nodeValue == "status_no_data") {
                statusNoData = item.textContent
            }
        }
        assertEquals("No readings for this day.", statusNoData)
    }

    @Test
    fun mainActivityStopsAndSurfacesErrorWhenTempDirConfigurationFails() {
        var loaderCalled = false
        val expectedError = local.example.raavu.engine.EngineError("temp_dir_failed", "Cache directory does not exist.")
        val result = MainActivity.loadScoresAfterConfiguringTempDir(
            configureTempDir = { expectedError },
            loadScores = {
                loaderCalled = true
                error("loadScores must not be called when configureTempDirectory fails")
            }
        )
        assertFalse("loadScores must not run after configureTempDirectory failure", loaderCalled)
        assertTrue(result is local.example.raavu.engine.EngineResult.Failure)
        assertEquals(expectedError, (result as local.example.raavu.engine.EngineResult.Failure).error)
    }
}
