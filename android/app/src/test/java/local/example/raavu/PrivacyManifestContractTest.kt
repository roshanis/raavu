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
import java.util.zip.ZipFile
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

    private fun androidSdkDir(): File {
        val sdkProp = System.getProperty("raavu.androidSdkDir")
        assertFalse("Expected raavu.androidSdkDir system property", sdkProp.isNullOrBlank())
        val dir = File(sdkProp!!)
        assertTrue("Expected Android SDK directory at $dir", dir.isDirectory)
        return dir
    }

    private fun pinnedAapt2(): File {
        val version = System.getProperty("raavu.pinnedBuildToolsVersion")
        assertFalse("Expected raavu.pinnedBuildToolsVersion system property", version.isNullOrBlank())
        return NdkToolLocator.resolvePinnedBuildToolsTool(androidSdkDir(), version!!, "aapt2")
    }

    private fun pinnedLlvmNm(): File {
        val pinnedNdk = System.getProperty("raavu.pinnedNdkVersion")
        assertFalse("Expected raavu.pinnedNdkVersion system property", pinnedNdk.isNullOrBlank())
        val ndkDir = NdkToolLocator.resolvePinnedNdkDir(androidSdkDir(), System.getenv("ANDROID_NDK_HOME"), pinnedNdk!!)
        return NdkToolLocator.resolveTool(ndkDir, "llvm-nm")
    }

    private fun androidPlatformJar(): File {
        val jar = File(androidSdkDir(), "platforms/android-36/android.jar")
        assertTrue("Expected compileSdk 36 android.jar at $jar", jar.isFile)
        return jar
    }

    private fun runTool(cmd: List<String>) {
        val proc = ProcessBuilder(cmd).redirectErrorStream(true).start()
        val output = proc.inputStream.bufferedReader().readText()
        val rc = proc.waitFor()
        assertEquals("Command failed (exit $rc): ${cmd.joinToString(" ")}\n$output", 0, rc)
    }

    private fun makeFakeLlvmNm(symbolLines: List<String>): File {
        val script = File(tempFolder.newFolder("nm-${System.nanoTime()}"), "llvm-nm")
        val body = buildString {
            appendLine("#!/usr/bin/env bash")
            for (line in symbolLines) {
                val escaped = line.replace("'", "'\"'\"'")
                appendLine("printf '%s\\n' '$escaped'")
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

    private fun makeCleanReleaseLlvmNm(): File = makeFakeLlvmNm(
        ReleaseArtifactVerifier.ALLOWED_RELEASE_JNI_EXPORTS.sorted().mapIndexed { idx, sym ->
            "000000000001%04x T %s".format(idx, sym)
        }
    )

    private fun minimalCleanManifestXml(extraAppAttrs: String = ""): String =
        """
        <?xml version="1.0" encoding="utf-8"?>
        <manifest xmlns:android="http://schemas.android.com/apk/res/android"
            package="local.example.raavu">
            <uses-sdk android:minSdkVersion="31" android:targetSdkVersion="36" />
            <uses-permission
                android:name="android.permission.BLUETOOTH_SCAN"
                android:usesPermissionFlags="neverForLocation" />
            <uses-permission android:name="android.permission.BLUETOOTH_CONNECT" />
            <uses-permission android:name="android.permission.USE_BIOMETRIC" />
            <application
                android:allowBackup="false"
                android:dataExtractionRules="@xml/data_extraction_rules"
                android:fullBackupContent="@xml/backup_rules"
                android:label="Raavu"
                $extraAppAttrs />
        </manifest>
        """.trimIndent()

    /**
     * Compiles and links a real APK with the pinned `aapt2` (including optional overlay resources
     * and qualified resource folders), then appends DEX and native `.so` entries.
     */
    private fun buildPackagedApkWithAapt2(
        name: String,
        manifestXml: String = minimalCleanManifestXml(),
        baseResFiles: Map<String, String> = mapOf(
            "xml/backup_rules.xml" to File(resXmlDir(), "backup_rules.xml").readText(),
            "xml/data_extraction_rules.xml" to File(resXmlDir(), "data_extraction_rules.xml").readText()
        ),
        overlayResFiles: Map<String, String> = emptyMap(),
        dexBytes: ByteArray = buildSyntheticDex(
            strings = listOf(
                "Llocal/example/raavu/engine/NativeEngine;",
                "nativeEngineInfo",
                "nativeDayScores"
            ),
            typeDescriptorIndices = listOf(0)
        ),
        engineSoBytes: ByteArray = ByteArray(16)
    ): File {
        val aapt2 = pinnedAapt2()
        val work = tempFolder.newFolder("apk-$name-${System.nanoTime()}")
        val manifestFile = File(work, "AndroidManifest.xml").apply { writeText(manifestXml) }

        val baseResDir = File(work, "base-res").apply { mkdirs() }
        for ((rel, content) in baseResFiles) {
            File(baseResDir, rel).apply {
                checkNotNull(parentFile).mkdirs()
                writeText(content)
            }
        }
        val baseFlat = File(work, "base.flata")
        runTool(listOf(aapt2.absolutePath, "compile", "--dir", baseResDir.absolutePath, "-o", baseFlat.absolutePath))

        val linkedApk = File(work, "linked.apk")
        val linkCmd = mutableListOf(
            aapt2.absolutePath, "link",
            "--auto-add-overlay",
            "-I", androidPlatformJar().absolutePath,
            "--manifest", manifestFile.absolutePath,
            "-o", linkedApk.absolutePath
        )
        if (overlayResFiles.isNotEmpty()) {
            val overlayResDir = File(work, "overlay-res").apply { mkdirs() }
            for ((rel, content) in overlayResFiles) {
                File(overlayResDir, rel).apply {
                    checkNotNull(parentFile).mkdirs()
                    writeText(content)
                }
            }
            val overlayFlat = File(work, "overlay.flata")
            runTool(listOf(aapt2.absolutePath, "compile", "--dir", overlayResDir.absolutePath, "-o", overlayFlat.absolutePath))
            // Base resources first, overlay via -R so aapt2 overrides matching resources just like AGP build-type overlays.
            linkCmd.add(baseFlat.absolutePath)
            linkCmd.add("-R")
            linkCmd.add(overlayFlat.absolutePath)
        } else {
            linkCmd.add(baseFlat.absolutePath)
        }
        runTool(linkCmd)

        val finalApk = File(work, "$name.apk")
        ZipFile(linkedApk).use { inZip ->
            ZipOutputStream(finalApk.outputStream()).use { zos ->
                val entries = inZip.entries()
                while (entries.hasMoreElements()) {
                    val entry = entries.nextElement()
                    zos.putNextEntry(ZipEntry(entry.name))
                    inZip.getInputStream(entry).use { it.copyTo(zos) }
                    zos.closeEntry()
                }
                zos.putNextEntry(ZipEntry("classes.dex"))
                zos.write(dexBytes)
                zos.closeEntry()
                zos.putNextEntry(ZipEntry("lib/arm64-v8a/libRaavuEngineJNI.so"))
                zos.write(engineSoBytes)
                zos.closeEntry()
                zos.putNextEntry(ZipEntry("lib/arm64-v8a/libc++_shared.so"))
                zos.write(ByteArray(16))
                zos.closeEntry()
            }
        }
        return finalApk
    }

    private fun buildSyntheticBundle(
        name: String,
        dexBytes: ByteArray = buildSyntheticDex(
            strings = listOf(
                "Llocal/example/raavu/engine/NativeEngine;",
                "nativeEngineInfo",
                "nativeDayScores"
            ),
            typeDescriptorIndices = listOf(0)
        ),
        engineSoBytes: ByteArray = ByteArray(16)
    ): File {
        val aab = tempFolder.newFile("$name-${System.nanoTime()}.aab")
        ZipOutputStream(aab.outputStream()).use { zos ->
            zos.putNextEntry(ZipEntry("base/res/xml/backup_rules.xml"))
            zos.write(ByteArray(16))
            zos.closeEntry()
            zos.putNextEntry(ZipEntry("base/res/xml/data_extraction_rules.xml"))
            zos.write(ByteArray(16))
            zos.closeEntry()
            zos.putNextEntry(ZipEntry("base/lib/arm64-v8a/libRaavuEngineJNI.so"))
            zos.write(engineSoBytes)
            zos.closeEntry()
            zos.putNextEntry(ZipEntry("base/lib/arm64-v8a/libc++_shared.so"))
            zos.write(ByteArray(16))
            zos.closeEntry()
            zos.putNextEntry(ZipEntry("base/dex/classes.dex"))
            zos.write(dexBytes)
            zos.closeEntry()
        }
        return aab
    }

    private fun makeCleanTempAppSrcTree(name: String): File {
        val root = tempFolder.newFolder("src-$name-${System.nanoTime()}")
        val mainXml = File(root, "main/res/xml").apply { mkdirs() }
        File(resXmlDir(), "backup_rules.xml").copyTo(File(mainXml, "backup_rules.xml"))
        File(resXmlDir(), "data_extraction_rules.xml").copyTo(File(mainXml, "data_extraction_rules.xml"))
        File(root, "release/java").mkdirs()
        return root
    }

    @Test
    fun sourceAndMergedReleaseManifestsAndBackupRulesPassVerifier() {
        val src = appSrcDir()
        val names = ReleaseArtifactVerifier.verifyManifestAndBackupRules(
            File(src, "main/AndroidManifest.xml"),
            resXmlDir()
        )
        ReleaseArtifactVerifier.verifyNoShadowBackupRulesOutsideMain(src, names)

        val mergedPath = System.getProperty("raavu.mergedReleaseManifest")
        assertNotNull("Expected raavu.mergedReleaseManifest system property from Gradle", mergedPath)
        val merged = File(mergedPath!!)
        assertTrue("Merged release manifest must exist at $merged", merged.isFile)
        val mergedNames = ReleaseArtifactVerifier.verifyManifestAndBackupRules(merged, resXmlDir())
        ReleaseArtifactVerifier.verifyNoShadowBackupRulesOutsideMain(src, mergedNames)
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

        val withLocationPerm = tempFolder.newFile("location-manifest.xml").apply {
            writeText(
                baseXml.replace(
                    "<application",
                    "<uses-permission android:name=\"android.permission.ACCESS_FINE_LOCATION\" />\n    <application"
                )
            )
        }
        assertThrows(IllegalStateException::class.java) {
            ReleaseArtifactVerifier.verifyManifestAndBackupRules(withLocationPerm, resXmlDir())
        }

        val withSdk23Perm = tempFolder.newFile("perm23-manifest.xml").apply {
            writeText(
                baseXml.replace(
                    "<application",
                    "<uses-permission-sdk-23 android:name=\"android.permission.ACCESS_COARSE_LOCATION\" />\n    <application"
                )
            )
        }
        assertThrows(IllegalStateException::class.java) {
            ReleaseArtifactVerifier.verifyManifestAndBackupRules(withSdk23Perm, resXmlDir())
        }

        // tools:node="remove" is accepted only for AndroidX Core's synthetic API < 33 broadcast
        // permission, never for INTERNET or any other permission, and never without tools:node="remove".
        val internetWithRemove = tempFolder.newFile("internet-remove-manifest.xml").apply {
            writeText(
                baseXml.replace(
                    "<application",
                    "<uses-permission android:name=\"android.permission.INTERNET\" tools:node=\"remove\" />\n    <application"
                )
            )
        }
        assertThrows(IllegalStateException::class.java) {
            ReleaseArtifactVerifier.verifyManifestAndBackupRules(internetWithRemove, resXmlDir())
        }

        val androidxPermWithoutRemove = tempFolder.newFile("androidx-perm-no-remove-manifest.xml").apply {
            writeText(
                baseXml.replace(
                    "tools:node=\"remove\"",
                    ""
                )
            )
        }
        assertThrows(IllegalStateException::class.java) {
            ReleaseArtifactVerifier.verifyManifestAndBackupRules(androidxPermWithoutRemove, resXmlDir())
        }

        // Dropping neverForLocation from BLUETOOTH_SCAN must fail the manifest verifier.
        val scanWithoutFlag = tempFolder.newFile("scan-no-flag-manifest.xml").apply {
            writeText(baseXml.replace("android:usesPermissionFlags=\"neverForLocation\"", ""))
        }
        val flagErr = assertThrows(IllegalStateException::class.java) {
            ReleaseArtifactVerifier.verifyManifestAndBackupRules(scanWithoutFlag, resXmlDir())
        }
        assertTrue("Expected neverForLocation refusal: ${flagErr.message}", flagErr.message!!.contains("neverForLocation"))

        val withBackupTrue = tempFolder.newFile("backup-true-manifest.xml").apply {
            writeText(baseXml.replace("android:allowBackup=\"false\"", "android:allowBackup=\"true\""))
        }
        assertThrows(IllegalStateException::class.java) {
            ReleaseArtifactVerifier.verifyManifestAndBackupRules(withBackupTrue, resXmlDir())
        }

        // Both lowercase "true" and mixed-case "True" must fail; explicit "false" passes.
        for ((idx, badDebuggable) in listOf("true", "True", "TRUE", "1").withIndex()) {
            val badManifest = tempFolder.newFile("debuggable-$idx-manifest.xml").apply {
                writeText(
                    baseXml.replace(
                        "android:allowBackup=\"false\"",
                        "android:allowBackup=\"false\"\n        android:debuggable=\"$badDebuggable\""
                    )
                )
            }
            val err = assertThrows(IllegalStateException::class.java) {
                ReleaseArtifactVerifier.verifyManifestAndBackupRules(badManifest, resXmlDir())
            }
            assertTrue("Expected debuggable refusal for '$badDebuggable': ${err.message}", err.message!!.contains("debuggable"))
        }

        val explicitFalse = tempFolder.newFile("debuggable-false-manifest.xml").apply {
            writeText(
                baseXml.replace(
                    "android:allowBackup=\"false\"",
                    "android:allowBackup=\"false\"\n        android:debuggable=\"false\""
                )
            )
        }
        ReleaseArtifactVerifier.verifyManifestAndBackupRules(explicitFalse, resXmlDir())

        // USE_BIOMETRIC is allowed for platform BiometricPrompt, while deprecated USE_FINGERPRINT is rejected.
        assertTrue(
            "Expected merged release manifest to declare USE_BIOMETRIC",
            baseXml.contains("android.permission.USE_BIOMETRIC")
        )
        val withFingerprint = tempFolder.newFile("fingerprint-manifest.xml").apply {
            writeText(
                baseXml.replace(
                    "<application",
                    "<uses-permission android:name=\"android.permission.USE_FINGERPRINT\" />\n    <application"
                )
            )
        }
        assertThrows(IllegalStateException::class.java) {
            ReleaseArtifactVerifier.verifyManifestAndBackupRules(withFingerprint, resXmlDir())
        }
    }

    @Test
    fun packagedApkVerifierReadsFinishedApkRejectsReleaseOverlayQualifiedVariantDebuggableTrueAndShadows() {
        val aapt2 = pinnedAapt2()
        val cleanSrcTree = makeCleanTempAppSrcTree("clean-apk")
        val releaseNm = makeCleanReleaseLlvmNm()

        // 1. Clean packaged APK passes.
        val cleanApk = buildPackagedApkWithAapt2("clean")
        ReleaseArtifactVerifier.verifyShippedApk(cleanApk, aapt2, releaseNm, cleanSrcTree)

        // 1b. Packaged APK with BLUETOOTH_SCAN missing neverForLocation fails aapt2 check.
        val missingNeverForLocationManifest = minimalCleanManifestXml()
            .replace("""android:usesPermissionFlags="neverForLocation"""", "")
        val noFlagApk = buildPackagedApkWithAapt2("scan-no-flag", manifestXml = missingNeverForLocationManifest)
        val apkFlagErr = assertThrows(IllegalStateException::class.java) {
            ReleaseArtifactVerifier.verifyShippedApk(noFlagApk, aapt2, releaseNm, cleanSrcTree)
        }
        assertTrue(
            "Expected packaged APK verifier to require neverForLocation on BLUETOOTH_SCAN: ${apkFlagErr.message}",
            apkFlagErr.message!!.contains("neverForLocation")
        )

        // 2. Release overlay narrows device-transfer file exclusion from "." to "one-file" while src/main stays intact.
        val narrowedExtractionXml = File(resXmlDir(), "data_extraction_rules.xml").readText()
            .replace(
                """
                |    <device-transfer>
                |        <exclude domain="root" path="." />
                |        <exclude domain="file" path="." />
                """.trimMargin(),
                """
                |    <device-transfer>
                |        <exclude domain="root" path="." />
                |        <exclude domain="file" path="one-file" />
                """.trimMargin()
            )
        assertTrue("Expected replacement to change device-transfer file path", narrowedExtractionXml.contains("one-file"))
        val overlayApk = buildPackagedApkWithAapt2(
            name = "overlay-narrowed",
            overlayResFiles = mapOf("xml/data_extraction_rules.xml" to narrowedExtractionXml)
        )
        val overlayErr = assertThrows(IllegalStateException::class.java) {
            ReleaseArtifactVerifier.verifyShippedApk(overlayApk, aapt2, releaseNm, cleanSrcTree)
        }
        assertTrue(
            "Expected packaged APK verifier to reject narrowed Release overlay: ${overlayErr.message}",
            overlayErr.message!!.contains("narrowed") && overlayErr.message!!.contains("one-file")
        )

        // 3. Qualified variant (xml-v31/data_extraction_rules.xml) narrows a rule alongside an intact default xml/.
        val qualifiedApk = buildPackagedApkWithAapt2(
            name = "qualified-v31-narrowed",
            baseResFiles = mapOf(
                "xml/backup_rules.xml" to File(resXmlDir(), "backup_rules.xml").readText(),
                "xml/data_extraction_rules.xml" to File(resXmlDir(), "data_extraction_rules.xml").readText(),
                "xml-v31/data_extraction_rules.xml" to narrowedExtractionXml
            )
        )
        val qualErr = assertThrows(IllegalStateException::class.java) {
            ReleaseArtifactVerifier.verifyShippedApk(qualifiedApk, aapt2, releaseNm, cleanSrcTree)
        }
        assertTrue(
            "Expected packaged APK verifier to check every variant and reject v31 narrowing: ${qualErr.message}",
            qualErr.message!!.contains("v31") && qualErr.message!!.contains("one-file")
        )

        // 4. Packaged APK with android:debuggable="True" must fail loudly.
        val debuggableTrueApk = buildPackagedApkWithAapt2(
            name = "debuggable-true",
            manifestXml = minimalCleanManifestXml(extraAppAttrs = """android:debuggable="True"""")
        )
        val dbgErr = assertThrows(IllegalStateException::class.java) {
            ReleaseArtifactVerifier.verifyShippedApk(debuggableTrueApk, aapt2, releaseNm, cleanSrcTree)
        }
        assertTrue(
            "Expected packaged APK verifier to reject android:debuggable=\"True\": ${dbgErr.message}",
            dbgErr.message!!.contains("debuggable")
        )

        // 5. Any source folder outside src/main containing a backup rules filename stops BOTH APK and bundle checks.
        val shadowSrcTree = makeCleanTempAppSrcTree("shadow-release")
        val shadowFile = File(shadowSrcTree, "release/res/xml/data_extraction_rules.xml").apply {
            checkNotNull(parentFile).mkdirs()
            writeText(File(resXmlDir(), "data_extraction_rules.xml").readText())
        }
        assertTrue(shadowFile.isFile)
        val apkShadowErr = assertThrows(IllegalStateException::class.java) {
            ReleaseArtifactVerifier.verifyShippedApk(cleanApk, aapt2, releaseNm, shadowSrcTree)
        }
        assertTrue(
            "Expected APK check to stop on shadow file outside src/main: ${apkShadowErr.message}",
            apkShadowErr.message!!.contains("outside src/main")
        )

        val cleanAab = buildSyntheticBundle("clean-shadow")
        val manifest = File(appSrcDir(), "main/AndroidManifest.xml")
        val aabShadowErr = assertThrows(IllegalStateException::class.java) {
            ReleaseArtifactVerifier.verifyShippedBundle(cleanAab, releaseNm, manifest, shadowSrcTree)
        }
        assertTrue(
            "Expected bundle check to stop on shadow file outside src/main: ${aabShadowErr.message}",
            aabShadowErr.message!!.contains("outside src/main")
        )
    }

    @Test
    fun rejectsTrailingSpacesInBackupRulesAndAllowBackup() {
        val aapt2 = pinnedAapt2()
        val cleanSrcTree = makeCleanTempAppSrcTree("trailing-spaces")
        val releaseNm = makeCleanReleaseLlvmNm()
        val baseExtractionXml = File(resXmlDir(), "data_extraction_rules.xml").readText()

        val trailingPathXml = baseExtractionXml.replace(
            """
            |    <device-transfer>
            |        <exclude domain="root" path="." />
            |        <exclude domain="file" path="." />
            """.trimMargin(),
            """
            |    <device-transfer>
            |        <exclude domain="root" path="." />
            |        <exclude domain="file" path=". " />
            """.trimMargin()
        )
        assertTrue(trailingPathXml.contains("""path=". """"))

        val trailingDomainXml = baseExtractionXml.replace(
            """
            |    <device-transfer>
            |        <exclude domain="root" path="." />
            |        <exclude domain="file" path="." />
            """.trimMargin(),
            """
            |    <device-transfer>
            |        <exclude domain="root" path="." />
            |        <exclude domain="file " path="." />
            """.trimMargin()
        )
        assertTrue(trailingDomainXml.contains("""domain="file """"))

        // Source XML files with trailing space in path or domain must fail.
        val srcTrailingPath = tempFolder.newFile("trailing-path-extraction.xml").apply { writeText(trailingPathXml) }
        val srcPathErr = assertThrows(IllegalStateException::class.java) {
            ReleaseArtifactVerifier.verifyDataExtractionRulesXml(srcTrailingPath)
        }
        assertTrue("Expected narrowed path refusal for path=\". \": ${srcPathErr.message}", srcPathErr.message!!.contains("narrowed"))

        val srcTrailingDomain = tempFolder.newFile("trailing-domain-extraction.xml").apply { writeText(trailingDomainXml) }
        val srcDomainErr = assertThrows(IllegalStateException::class.java) {
            ReleaseArtifactVerifier.verifyDataExtractionRulesXml(srcTrailingDomain)
        }
        assertTrue("Expected missing file domain refusal for domain=\"file \": ${srcDomainErr.message}", srcDomainErr.message!!.contains("file"))

        // Linked APKs with trailing space in path or domain must fail.
        val apkTrailingPath = buildPackagedApkWithAapt2(
            name = "trailing-path",
            overlayResFiles = mapOf("xml/data_extraction_rules.xml" to trailingPathXml)
        )
        val apkPathErr = assertThrows(IllegalStateException::class.java) {
            ReleaseArtifactVerifier.verifyShippedApk(apkTrailingPath, aapt2, releaseNm, cleanSrcTree)
        }
        assertTrue("Expected APK verifier to reject path=\". \": ${apkPathErr.message}", apkPathErr.message!!.contains("narrowed"))

        val apkTrailingDomain = buildPackagedApkWithAapt2(
            name = "trailing-domain",
            overlayResFiles = mapOf("xml/data_extraction_rules.xml" to trailingDomainXml)
        )
        val apkDomainErr = assertThrows(IllegalStateException::class.java) {
            ReleaseArtifactVerifier.verifyShippedApk(apkTrailingDomain, aapt2, releaseNm, cleanSrcTree)
        }
        assertTrue("Expected APK verifier to reject domain=\"file \": ${apkDomainErr.message}", apkDomainErr.message!!.contains("file"))

        // Source manifest with trailing space in allowBackup="false " must fail.
        val baseManifestXml = File(appSrcDir(), "main/AndroidManifest.xml").readText()
        val trailingAllowBackup = tempFolder.newFile("trailing-allow-backup-manifest.xml").apply {
            writeText(baseManifestXml.replace("android:allowBackup=\"false\"", "android:allowBackup=\"false \""))
        }
        val manifestErr = assertThrows(IllegalStateException::class.java) {
            ReleaseArtifactVerifier.verifyManifestAndBackupRules(trailingAllowBackup, resXmlDir())
        }
        assertTrue(
            "Expected manifest verifier to reject allowBackup=\"false \": ${manifestErr.message}",
            manifestErr.message!!.contains("allowBackup")
        )
    }

    @Test
    fun nativeLibraryVerifierChecksExactReleaseJniExportsAndRejectsDebugLibrary() {
        val dummySo = tempFolder.newFile("libRaavuEngineJNI.so").apply { writeBytes(ByteArray(16)) }

        val releaseNm = makeCleanReleaseLlvmNm()
        ReleaseArtifactVerifier.verifyNativeLibrary(dummySo, releaseNm)

        val debugNm = makeFakeLlvmNm(
            ReleaseArtifactVerifier.ALLOWED_RELEASE_JNI_EXPORTS.sorted().mapIndexed { idx, sym ->
                "000000000001%04x T %s".format(idx, sym)
            } + listOf(
                "0000000000011000 T Java_local_example_raavu_engine_DebugNativeEngine_nativeSeedSampleDatabase",
                "0000000000011100 T Java_local_example_raavu_engine_DebugNativeEngine_nativeProbeRuntime",
                "0000000000011200 T Java_local_example_raavu_engine_DebugNativeEngine_nativeSetPretendRingMode",
                "0000000000011300 T Java_local_example_raavu_engine_DebugNativeEngine_nativeResetPretendRing"
            )
        )
        val debugErr = assertThrows(IllegalStateException::class.java) {
            ReleaseArtifactVerifier.verifyNativeLibrary(dummySo, debugNm)
        }
        assertTrue("Expected DebugNativeEngine export rejection: ${debugErr.message}", debugErr.message!!.contains("DebugNativeEngine"))

        // Exact allowed Release Java_* exports PLUS a non-Java_* forbidden debug/pretend symbol proves
        // the forbidden-words scan itself runs and fails if pretend ring or sample data leaks into Release.
        for (forbiddenSymbol in listOf(
            "0000000000020000 T _\$s11RaavuEngine14SampleDatabaseO4seed6atPath10throughDayAA14EngineEnvelopeVyAA16SampleSeedResultVGSS_SStFZ",
            "0000000000020100 T _\$s11RaavuEngine0A6BridgeO21ConcurrencyProbeActor33_ABCDLLC9incrementSiyYaF",
            "0000000000020200 T _\$s8RingSync15PretendRingLinkC7connect7timeoutys8DurationV_tYaKF",
            "0000000000020300 T _\$s8RingSync8FakeRingC5write_6onlyIfSb0A5Guard12GuardedWriteV_SbyYbctYaKF"
        )) {
            val forbiddenNm = makeFakeLlvmNm(
                ReleaseArtifactVerifier.ALLOWED_RELEASE_JNI_EXPORTS.mapIndexed { idx, sym ->
                    "000000000001%04x T %s".format(idx, sym)
                } + forbiddenSymbol
            )
            val forbiddenErr = assertThrows(IllegalStateException::class.java) {
                ReleaseArtifactVerifier.verifyNativeLibrary(dummySo, forbiddenNm)
            }
            assertTrue(
                "Expected forbidden debug symbol failure (not JNI export mismatch): ${forbiddenErr.message}",
                forbiddenErr.message!!.contains("forbidden debug symbol")
            )
        }

        // Omitting each required Release export individually must fail the JNI export check.
        val allAllowed = ReleaseArtifactVerifier.ALLOWED_RELEASE_JNI_EXPORTS.sorted()
        assertEquals("Expected exact 30 Release JNI exports", 30, allAllowed.size)
        for (omitted in allAllowed) {
            val remaining = allAllowed.filter { it != omitted }
            val missingNm = makeFakeLlvmNm(
                remaining.mapIndexed { idx, sym -> "000000000001%04x T %s".format(idx, sym) }
            )
            val missingErr = assertThrows(IllegalStateException::class.java) {
                ReleaseArtifactVerifier.verifyNativeLibrary(dummySo, missingNm)
            }
            assertTrue(
                "Expected JNI exports mismatch when omitting $omitted: ${missingErr.message}",
                missingErr.message!!.contains("JNI exports mismatch")
            )
        }

        // Debug-only Delete All step hook must also be rejected if leaked into Release.
        val stepHookNm = makeFakeLlvmNm(
            allAllowed.mapIndexed { idx, sym -> "000000000001%04x T %s".format(idx, sym) } +
                "0000000000020400 T Java_local_example_raavu_engine_DebugNativeEngine_nativeSetDeleteAllStepHook"
        )
        val stepHookErr = assertThrows(IllegalStateException::class.java) {
            ReleaseArtifactVerifier.verifyNativeLibrary(dummySo, stepHookNm)
        }
        assertTrue(
            "Expected debug step hook export rejection: ${stepHookErr.message}",
            stepHookErr.message!!.contains("DebugNativeEngine") || stepHookErr.message!!.contains("nativeSetDeleteAllStepHook")
        )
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

        // Pretend ring leaking into Release DEX (class or string) must fail loudly.
        for (pretendToken in listOf("PretendRingLink", "FakeRing", "nativeSetPretendRingMode")) {
            val leakedDex = buildSyntheticDex(
                strings = listOf(
                    "Llocal/example/raavu/MainActivity;",
                    pretendToken,
                    "nativeEngineInfo",
                    "nativeDayScores"
                ),
                typeDescriptorIndices = listOf(0)
            )
            val err = assertThrows(IllegalStateException::class.java) {
                ReleaseArtifactVerifier.verifyDexBytes("classes.dex", leakedDex)
            }
            assertTrue("Expected pretend ring token '$pretendToken' rejection: ${err.message}", err.message!!.contains(pretendToken))
        }
    }

    @Test
    fun archiveVerifierChecksBothApkAndAabLayoutsAndFailsOnDebugLibrary() {
        val aapt2 = pinnedAapt2()
        val manifest = File(appSrcDir(), "main/AndroidManifest.xml")
        val cleanSrcTree = makeCleanTempAppSrcTree("archive-layouts")
        val releaseNm = makeCleanReleaseLlvmNm()
        val debugNm = makeFakeLlvmNm(
            ReleaseArtifactVerifier.ALLOWED_RELEASE_JNI_EXPORTS.sorted().mapIndexed { idx, sym ->
                "000000000001%04x T %s".format(idx, sym)
            } + listOf(
                "0000000000011000 T Java_local_example_raavu_engine_DebugNativeEngine_nativeSeedSampleDatabase",
                "0000000000011100 T Java_local_example_raavu_engine_DebugNativeEngine_nativeProbeRuntime",
                "0000000000011200 T Java_local_example_raavu_engine_DebugNativeEngine_nativeSetPretendRingMode"
            )
        )

        val synthApk = buildPackagedApkWithAapt2("synth-release")
        val synthAab = buildSyntheticBundle("synth-release")

        ReleaseArtifactVerifier.verifyShippedApk(synthApk, aapt2, releaseNm, cleanSrcTree)
        ReleaseArtifactVerifier.verifyShippedBundle(synthAab, releaseNm, manifest, cleanSrcTree)

        val apkErr = assertThrows(IllegalStateException::class.java) {
            ReleaseArtifactVerifier.verifyShippedApk(synthApk, aapt2, debugNm, cleanSrcTree)
        }
        assertTrue("Expected APK verifier to fail on Debug JNI exports: ${apkErr.message}", apkErr.message!!.contains("DebugNativeEngine"))

        val aabErr = assertThrows(IllegalStateException::class.java) {
            ReleaseArtifactVerifier.verifyShippedBundle(synthAab, debugNm, manifest, cleanSrcTree)
        }
        assertTrue("Expected AAB verifier to fail on Debug JNI exports: ${aabErr.message}", aabErr.message!!.contains("DebugNativeEngine"))

        // Bundle containing an unexpected qualified backup rule variant must fail loudly.
        val qualifiedVariantAab = tempFolder.newFile("qualified-variant-${System.nanoTime()}.aab")
        ZipOutputStream(qualifiedVariantAab.outputStream()).use { zos ->
            ZipFile(synthAab).use { inZip ->
                val entries = inZip.entries()
                while (entries.hasMoreElements()) {
                    val entry = entries.nextElement()
                    zos.putNextEntry(ZipEntry(entry.name))
                    inZip.getInputStream(entry).use { it.copyTo(zos) }
                    zos.closeEntry()
                }
            }
            zos.putNextEntry(ZipEntry("base/res/xml-v31/data_extraction_rules.xml"))
            zos.write(ByteArray(16))
            zos.closeEntry()
        }
        val qualAabErr = assertThrows(IllegalStateException::class.java) {
            ReleaseArtifactVerifier.verifyShippedBundle(qualifiedVariantAab, releaseNm, manifest, cleanSrcTree)
        }
        assertTrue(
            "Expected AAB verifier to reject qualified backup rule variant: ${qualAabErr.message}",
            qualAabErr.message!!.contains("qualified backup rule variant")
        )

        // Compose's 16 KB-aligned libandroidx.graphics.path.so is explicitly allowed when its
        // ELF64 PT_LOAD alignment is >= 16 KB, while a 4 KB-aligned copy or an unexpected .so fails loudly.
        fun makeMinimalElf64(pAlign: Long): ByteArray {
            val buf = ByteArray(128)
            buf[0] = 0x7F; buf[1] = 'E'.code.toByte(); buf[2] = 'L'.code.toByte(); buf[3] = 'F'.code.toByte()
            buf[4] = 2 // ELFCLASS64
            buf[5] = 1 // ELFDATA2LSB
            // e_phoff = 64 (at offset 32)
            buf[32] = 64
            // e_phentsize = 56 (at offset 54)
            buf[54] = 56
            // e_phnum = 1 (at offset 56)
            buf[56] = 1
            // PT_LOAD = 1 (at offset 64)
            buf[64] = 1
            // p_align (at offset 64 + 48 = 112, 8 bytes little-endian)
            for (i in 0 until 8) {
                buf[112 + i] = ((pAlign ushr (i * 8)) and 0xFFL).toByte()
            }
            return buf
        }

        val composePathAab = tempFolder.newFile("compose-path-${System.nanoTime()}.aab")
        ZipOutputStream(composePathAab.outputStream()).use { zos ->
            ZipFile(synthAab).use { inZip ->
                val entries = inZip.entries()
                while (entries.hasMoreElements()) {
                    val entry = entries.nextElement()
                    zos.putNextEntry(ZipEntry(entry.name))
                    inZip.getInputStream(entry).use { it.copyTo(zos) }
                    zos.closeEntry()
                }
            }
            zos.putNextEntry(ZipEntry("base/lib/arm64-v8a/libandroidx.graphics.path.so"))
            zos.write(makeMinimalElf64(0x4000L))
            zos.closeEntry()
        }
        ReleaseArtifactVerifier.verifyShippedBundle(composePathAab, releaseNm, manifest, cleanSrcTree)

        val unalignedComposeAab = tempFolder.newFile("compose-path-4k-${System.nanoTime()}.aab")
        ZipOutputStream(unalignedComposeAab.outputStream()).use { zos ->
            ZipFile(synthAab).use { inZip ->
                val entries = inZip.entries()
                while (entries.hasMoreElements()) {
                    val entry = entries.nextElement()
                    zos.putNextEntry(ZipEntry(entry.name))
                    inZip.getInputStream(entry).use { it.copyTo(zos) }
                    zos.closeEntry()
                }
            }
            zos.putNextEntry(ZipEntry("base/lib/arm64-v8a/libandroidx.graphics.path.so"))
            zos.write(makeMinimalElf64(0x1000L))
            zos.closeEntry()
        }
        val unalignedErr = assertThrows(IllegalStateException::class.java) {
            ReleaseArtifactVerifier.verifyShippedBundle(unalignedComposeAab, releaseNm, manifest, cleanSrcTree)
        }
        assertTrue(
            "Expected AAB verifier to reject 4 KB-aligned libandroidx.graphics.path.so: ${unalignedErr.message}",
            unalignedErr.message!!.contains("not 16 KB aligned")
        )

        val unexpectedSoAab = tempFolder.newFile("unexpected-so-${System.nanoTime()}.aab")
        ZipOutputStream(unexpectedSoAab.outputStream()).use { zos ->
            ZipFile(synthAab).use { inZip ->
                val entries = inZip.entries()
                while (entries.hasMoreElements()) {
                    val entry = entries.nextElement()
                    zos.putNextEntry(ZipEntry(entry.name))
                    inZip.getInputStream(entry).use { it.copyTo(zos) }
                    zos.closeEntry()
                }
            }
            zos.putNextEntry(ZipEntry("base/lib/arm64-v8a/libunexpected.so"))
            zos.write(ByteArray(16))
            zos.closeEntry()
        }
        val unexpectedSoErr = assertThrows(IllegalStateException::class.java) {
            ReleaseArtifactVerifier.verifyShippedBundle(unexpectedSoAab, releaseNm, manifest, cleanSrcTree)
        }
        assertTrue(
            "Expected AAB verifier to reject unexpected .so: ${unexpectedSoErr.message}",
            unexpectedSoErr.message!!.contains("native libraries mismatch")
        )
    }

    @Test
    fun realDebugLibraryFailsReleaseJniAndArchiveChecks() {
        val appDir = checkNotNull(appSrcDir().parentFile)
        val realDebugSo = File(appDir, "build/generated/swiftJniLibs/debug/arm64-v8a/libRaavuEngineJNI.so")
        assertTrue(
            "Real Debug libRaavuEngineJNI.so is missing at $realDebugSo (run :app:stageSwiftEngineArm64Debug first); refusing to pass silently.",
            realDebugSo.isFile
        )

        val realLlvmNm = pinnedLlvmNm()
        val realAapt2 = pinnedAapt2()
        val cleanSrcTree = makeCleanTempAppSrcTree("real-debug-so")
        val manifest = File(appSrcDir(), "main/AndroidManifest.xml")

        val directErr = assertThrows(IllegalStateException::class.java) {
            ReleaseArtifactVerifier.verifyNativeLibrary(realDebugSo, realLlvmNm)
        }
        assertTrue(
            "Expected real Debug libRaavuEngineJNI.so to fail direct Release JNI check: ${directErr.message}",
            directErr.message!!.contains("DebugNativeEngine")
        )

        val realDebugBytes = realDebugSo.readBytes()
        val apkWithRealDebugSo = buildPackagedApkWithAapt2("real-debug-so", engineSoBytes = realDebugBytes)
        val realApkErr = assertThrows(IllegalStateException::class.java) {
            ReleaseArtifactVerifier.verifyShippedApk(apkWithRealDebugSo, realAapt2, realLlvmNm, cleanSrcTree)
        }
        assertTrue(
            "Expected Release APK verifier to reject real Debug libRaavuEngineJNI.so: ${realApkErr.message}",
            realApkErr.message!!.contains("DebugNativeEngine")
        )

        val aabWithRealDebugSo = buildSyntheticBundle("real-debug-so", engineSoBytes = realDebugBytes)
        val realAabErr = assertThrows(IllegalStateException::class.java) {
            ReleaseArtifactVerifier.verifyShippedBundle(aabWithRealDebugSo, realLlvmNm, manifest, cleanSrcTree)
        }
        assertTrue(
            "Expected Release AAB verifier to reject real Debug libRaavuEngineJNI.so: ${realAabErr.message}",
            realAabErr.message!!.contains("DebugNativeEngine")
        )

        // Point 11: even when a stripped native library exports ONLY the exact 12 allowed Release
        // Java_* symbols, compiling pretend-ring code into the .so must STILL fail on its binary markers!
        val clean12ExportNm = makeCleanReleaseLlvmNm()
        val fakeStrippedPretendSo = tempFolder.newFile("stripped-pretend.so").apply {
            writeBytes("\u007fELF\u0000\u0001R09 pretend (works)\u0000pretend-ring.stopped\u0000".toByteArray())
        }
        val markerErr = assertThrows(IllegalStateException::class.java) {
            ReleaseArtifactVerifier.verifyNativeLibrary(fakeStrippedPretendSo, clean12ExportNm)
        }
        assertTrue(
            "Expected stripped native pretend-ring marker rejection: ${markerErr.message}",
            markerErr.message!!.contains("R09 pretend (works)")
        )

        // Also strip the REAL Debug libRaavuEngineJNI.so with pinned NDK llvm-strip and pair it
        // with a clean 12-export llvm-nm stub: binary marker scan must STILL reject it in direct, APK, and AAB checks!
        val realStrip = NdkToolLocator.resolveTool(
            NdkToolLocator.resolvePinnedNdkDir(File(System.getenv("ANDROID_HOME") ?: "${System.getProperty("user.home")}/Library/Android/sdk"), System.getenv("ANDROID_NDK_HOME"), "30.0.16248370"),
            "llvm-strip"
        )
        val strippedRealDebugSo = tempFolder.newFile("stripped-real-debug.so")
        val stripProc = ProcessBuilder(
            realStrip.absolutePath, "--strip-unneeded", "-o", strippedRealDebugSo.absolutePath, realDebugSo.absolutePath
        ).redirectErrorStream(true).start()
        assertEquals("llvm-strip failed: ${stripProc.inputStream.bufferedReader().readText()}", 0, stripProc.waitFor())

        val realStrippedErr = assertThrows(IllegalStateException::class.java) {
            ReleaseArtifactVerifier.verifyNativeLibrary(strippedRealDebugSo, clean12ExportNm)
        }
        assertTrue(
            "Expected stripped real Debug .so with clean 12-export table to fail marker scan: ${realStrippedErr.message}",
            realStrippedErr.message!!.contains("forbidden debug/pretend-ring marker")
        )
        val apkWithStrippedPretend = buildPackagedApkWithAapt2("stripped-pretend", engineSoBytes = strippedRealDebugSo.readBytes())
        val apkStrippedErr = assertThrows(IllegalStateException::class.java) {
            ReleaseArtifactVerifier.verifyShippedApk(apkWithStrippedPretend, realAapt2, clean12ExportNm, cleanSrcTree)
        }
        assertTrue(apkStrippedErr.message!!.contains("forbidden debug/pretend-ring marker"))
    }

    @Test
    fun ndkAndBuildToolsLocatorChecksPinnedRevisions() {
        val pinnedNdk = "30.0.16248370"
        val emptySdk = tempFolder.newFolder("empty-sdk")

        val wrongNdk = tempFolder.newFolder("wrong-ndk")
        File(wrongNdk, "source.properties").writeText("Pkg.Desc = Android NDK\nPkg.Revision = 29.0.123456\n")
        val wrongErr = assertThrows(IllegalStateException::class.java) {
            NdkToolLocator.resolvePinnedNdkDir(emptySdk, wrongNdk.absolutePath, pinnedNdk)
        }
        assertTrue("Expected revision mismatch error: ${wrongErr.message}", wrongErr.message!!.contains("29.0.123456"))

        val missingPropsNdk = tempFolder.newFolder("missing-props-ndk")
        assertThrows(IllegalStateException::class.java) {
            NdkToolLocator.resolvePinnedNdkDir(emptySdk, missingPropsNdk.absolutePath, pinnedNdk)
        }

        val matchingNdk = tempFolder.newFolder("matching-ndk")
        File(matchingNdk, "source.properties").writeText("Pkg.Desc = Android NDK\nPkg.Revision = $pinnedNdk\n")
        assertEquals(matchingNdk, NdkToolLocator.resolvePinnedNdkDir(emptySdk, matchingNdk.absolutePath, pinnedNdk))

        // Build-tools revision check: reject mismatched source.properties, accept exact 36.0.0.
        val fakeSdk = tempFolder.newFolder("fake-sdk-bt")
        val btDir = File(fakeSdk, "build-tools/36.0.0").apply { mkdirs() }
        val fakeAapt2 = File(btDir, "aapt2").apply {
            writeText("#!/usr/bin/env bash\nexit 0\n")
            setExecutable(true)
        }
        File(btDir, "source.properties").writeText("Pkg.Revision=35.0.0\n")
        val wrongBtErr = assertThrows(IllegalStateException::class.java) {
            NdkToolLocator.resolvePinnedBuildToolsTool(fakeSdk, "36.0.0", "aapt2")
        }
        assertTrue("Expected build-tools revision mismatch error: ${wrongBtErr.message}", wrongBtErr.message!!.contains("35.0.0"))

        File(btDir, "source.properties").writeText("Pkg.Revision=36.0.0\n")
        assertEquals(fakeAapt2, NdkToolLocator.resolvePinnedBuildToolsTool(fakeSdk, "36.0.0", "aapt2"))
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
