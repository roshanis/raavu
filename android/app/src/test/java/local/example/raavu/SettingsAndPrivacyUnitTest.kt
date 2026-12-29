package local.example.raavu

import local.example.raavu.engine.EarlyPrivacyModeReader
import local.example.raavu.engine.EngineResult
import local.example.raavu.engine.SettingsJsonParser
import local.example.raavu.engine.SleepTimeChoicesInfo
import local.example.raavu.engine.SleepTimeOption
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

class SettingsAndPrivacyUnitTest {
    @get:Rule
    val tempFolder = TemporaryFolder()

    @Test
    fun earlyPrivacyReaderReturnsFalseWhenFileMissing() {
        val dir = tempFolder.newFolder("missing")
        assertFalse(EarlyPrivacyModeReader.readPrivacyModeSync(dir))
    }

    @Test
    fun earlyPrivacyReaderReadsTrueAndFalseFromSchemaOneFile() {
        val dir = tempFolder.newFolder("valid")
        val file = File(dir, "raavu-settings.json")

        file.writeText("""{"kind":"raavu-android-settings","schema":1,"privacyMode":true}""")
        assertTrue(EarlyPrivacyModeReader.readPrivacyModeSync(dir))

        file.writeText("""{"kind":"raavu-android-settings","schema":1,"privacyMode":false}""")
        assertFalse(EarlyPrivacyModeReader.readPrivacyModeSync(dir))
    }

    @Test
    fun earlyPrivacyReaderDefaultsFalseOnCorruptWrongKindOrNewerSchema() {
        val dir = tempFolder.newFolder("edge")
        val file = File(dir, "raavu-settings.json")

        // Malformed JSON
        file.writeText("{not valid json")
        assertFalse(EarlyPrivacyModeReader.readPrivacyModeSync(dir))

        // Wrong kind
        file.writeText("""{"kind":"something-else","schema":1,"privacyMode":true}""")
        assertFalse(EarlyPrivacyModeReader.readPrivacyModeSync(dir))

        // Newer schema (> 1) uses defaults just like Swift AndroidSettingsStore.read
        file.writeText("""{"kind":"raavu-android-settings","schema":99,"privacyMode":true}""")
        assertFalse(EarlyPrivacyModeReader.readPrivacyModeSync(dir))
    }

    @Test
    fun sleepTimeChoicesFooterFollowsFitsAndShortMatrices() {
        val choices = SleepTimeChoicesInfo(
            dayIso = "2026-11-16",
            available = true,
            sheetTitle = "Sleep times",
            fellAsleepLabel = "Fell asleep",
            wokeUpLabel = "Woke up",
            useRingsLabel = "Use the ring's times",
            notNowMessage = "Not now",
            notSavedMessage = "Not saved",
            nothingToChooseMessage = "Only one pair",
            tooShortMessage = "Too short",
            shortNightMessage = "Short night warning",
            defaultFooterMessage = "Default footer",
            earlierLost = false,
            earlierLostMessage = "Earlier lost",
            corrected = false,
            currentStartIso = "2026-11-15T23:00",
            currentEndIso = "2026-11-16T06:30",
            starts = listOf(
                SleepTimeOption("2026-11-15T23:00", "23:00"),
                SleepTimeOption("2026-11-16T05:00", "05:00")
            ),
            ends = listOf(
                SleepTimeOption("2026-11-16T04:00", "04:00"),
                SleepTimeOption("2026-11-16T06:30", "06:30")
            ),
            fitsMatrix = listOf(
                listOf(true, true),
                listOf(false, true)
            ),
            shortMatrix = listOf(
                listOf(true, false),
                listOf(false, true)
            )
        )

        assertTrue(choices.fits(0, 1))
        assertFalse(choices.isShort(0, 1))
        assertEquals("Default footer", choices.footerFor(0, 1))

        assertTrue(choices.fits(0, 0))
        assertTrue(choices.isShort(0, 0))
        assertEquals("Short night warning", choices.footerFor(0, 0))

        assertFalse(choices.fits(1, 0))
        assertEquals("Too short", choices.footerFor(1, 0))
    }

    @Test
    fun settingsJsonParserHandlesFailureAndMalformedJsonCleanly() {
        val errRes = SettingsJsonParser.parseSettingsSnapshot(
            """{"ok":false,"error":{"code":"settings_newer_version","message":"Newer settings"}}"""
        )
        assertTrue(errRes is EngineResult.Failure)
        assertEquals("settings_newer_version", (errRes as EngineResult.Failure).error.code)

        val badJson = SettingsJsonParser.parseSettingsSnapshot("{broken")
        assertTrue(badJson is EngineResult.Failure)
        assertEquals("invalid_json", (badJson as EngineResult.Failure).error.code)

        val corrRes = SettingsJsonParser.parseSleepTimeCorrectionResult(
            """{"ok":true,"data":{"saved":true,"errorMessage":null,"refreshedChoices":null}}"""
        )
        assertTrue(corrRes is EngineResult.Success)
        val payload = (corrRes as EngineResult.Success).data
        assertTrue(payload.saved)
        assertNull(payload.errorMessage)
        assertNull(payload.refreshedChoices)
    }

    @Test
    fun sleepTimeChoicesParserRoundTripsValidEnvelope() {
        val json = """
            {
              "ok": true,
              "data": {
                "dayIso": "2026-11-16",
                "available": true,
                "sheetTitle": "Sleep times",
                "fellAsleepLabel": "Fell asleep",
                "wokeUpLabel": "Woke up",
                "useRingsLabel": "Use the ring's times",
                "notNowMessage": "Not now",
                "notSavedMessage": "Not saved",
                "nothingToChooseMessage": "Nothing",
                "tooShortMessage": "Too short",
                "shortNightMessage": "Short",
                "defaultFooterMessage": "Default",
                "earlierLost": true,
                "earlierLostMessage": "Earlier correction could not be read",
                "corrected": false,
                "currentStartIso": "2026-11-15T23:00",
                "currentEndIso": "2026-11-16T06:00",
                "starts": [{"iso":"2026-11-15T23:00","label":"23:00"}],
                "ends": [{"iso":"2026-11-16T06:00","label":"06:00"}],
                "fitsMatrix": [[true]],
                "shortMatrix": [[false]]
              }
            }
        """.trimIndent()
        val parsed = SettingsJsonParser.parseSleepTimeChoices(json)
        assertTrue(parsed is EngineResult.Success)
        val info = (parsed as EngineResult.Success).data
        assertEquals("2026-11-16", info.dayIso)
        assertTrue(info.earlierLost)
        assertEquals("Nothing", info.footerFor(0, 0))
        assertNotNull(info.currentStartIso)
    }
}
