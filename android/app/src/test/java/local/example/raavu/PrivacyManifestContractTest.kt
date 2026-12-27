package local.example.raavu

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import javax.xml.parsers.DocumentBuilderFactory

class PrivacyManifestContractTest {
    private val androidNs = "http://schemas.android.com/apk/res/android"

    // Explicit allowlist of permissions the app may declare in Part 1 (empty today).
    // Any permission not on this list fails the test so no dependency can add one unnoticed.
    private val allowedPermissions: Set<String> = emptySet()

    private fun appSrcDir(): File {
        val prop = System.getProperty("raavu.appSrcDir")
        val dir = if (!prop.isNullOrBlank()) File(prop) else File("src")
        assertTrue("Expected Android app src dir at $dir", dir.isDirectory)
        return dir
    }

    private fun checkManifest(manifestFile: File) {
        assertTrue("Manifest file missing: $manifestFile", manifestFile.isFile)
        val doc = DocumentBuilderFactory.newInstance().apply {
            isNamespaceAware = true
        }.newDocumentBuilder().parse(manifestFile)

        val unexpected = mutableListOf<String>()
        for (tag in listOf("uses-permission", "uses-permission-sdk-23")) {
            val permissions = doc.getElementsByTagName(tag)
            for (i in 0 until permissions.length) {
                val name = permissions.item(i).attributes?.getNamedItemNS(androidNs, "name")?.nodeValue
                    ?: "<unnamed>"
                if (name !in allowedPermissions) {
                    unexpected.add(name)
                }
            }
        }
        assertEquals(
            "Manifest ${manifestFile.name} declared unapproved permission(s): $unexpected (allowed: $allowedPermissions)",
            emptyList<String>(),
            unexpected
        )

        val app = doc.getElementsByTagName("application").item(0)
        assertNotNull("Expected <application> in ${manifestFile.name}", app)
        assertEquals(
            "false",
            app.attributes?.getNamedItemNS(androidNs, "allowBackup")?.nodeValue
        )
        assertNotNull(
            "Expected android:dataExtractionRules in ${manifestFile.name}",
            app.attributes?.getNamedItemNS(androidNs, "dataExtractionRules")?.nodeValue
        )
    }

    @Test
    fun sourceManifestAndBackupRulesDisableNetworkAndCloudBackup() {
        val src = appSrcDir()
        checkManifest(File(src, "main/AndroidManifest.xml"))

        val extractionRules = File(src, "main/res/xml/data_extraction_rules.xml")
        assertTrue(extractionRules.isFile)
        val doc = DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(extractionRules)
        for (section in listOf("cloud-backup", "device-transfer")) {
            val nodes = doc.getElementsByTagName(section)
            assertEquals("Expected <$section> in data_extraction_rules.xml", 1, nodes.length)
            val excludes = (0 until nodes.item(0).childNodes.length)
                .map { nodes.item(0).childNodes.item(it) }
                .filter { it.nodeName == "exclude" }
                .mapNotNull { it.attributes?.getNamedItem("domain")?.nodeValue }
                .toSet()
            assertTrue(
                "Expected <$section> to exclude root/file/database/sharedpref/external, found $excludes",
                excludes.containsAll(setOf("root", "file", "database", "sharedpref", "external"))
            )
        }
    }

    @Test
    fun mergedReleaseManifestHasNoUnapprovedPermissions() {
        val mergedPath = System.getProperty("raavu.mergedReleaseManifest")
        assertNotNull("Expected raavu.mergedReleaseManifest system property from Gradle", mergedPath)
        val merged = File(mergedPath!!)
        assertTrue("Merged release manifest must exist at $merged (run processReleaseManifest first)", merged.isFile)
        checkManifest(merged)
    }

    @Test
    fun releaseSourceSetContainsNoSampleDataSeeding() {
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
    }
}
