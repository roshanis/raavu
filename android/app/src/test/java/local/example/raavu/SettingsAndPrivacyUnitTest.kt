package local.example.raavu

import local.example.raavu.engine.EarlyPrivacyModeReader
import local.example.raavu.engine.EngineError
import local.example.raavu.engine.EngineResult
import local.example.raavu.engine.SettingsJsonParser
import local.example.raavu.engine.SettingsSnapshot
import local.example.raavu.engine.SleepTimeChoicesInfo
import local.example.raavu.engine.SleepTimeOption
import local.example.raavu.ui.SettingsPersistence
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.nio.file.Files
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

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
    fun earlyPrivacyReaderMatchesSwiftFailClosedRuleAcrossAllUntrustedFiles() {
        val dir = tempFolder.newFolder("edge")
        val file = File(dir, "raavu-settings.json")

        // 1. One bad field ("look":"oops") with privacyMode:true -> stays true; with false -> stays false.
        file.writeText("""{"kind":"raavu-android-settings","schema":1,"privacyMode":true,"look":"oops"}""")
        assertTrue(EarlyPrivacyModeReader.readPrivacyModeSync(dir))
        file.writeText("""{"kind":"raavu-android-settings","schema":1,"privacyMode":false,"look":"oops"}""")
        assertFalse(EarlyPrivacyModeReader.readPrivacyModeSync(dir))

        // 2. Trusted schema 1 omitting privacyMode -> false.
        file.writeText("""{"kind":"raavu-android-settings","schema":1,"compactDashboard":true}""")
        assertFalse(EarlyPrivacyModeReader.readPrivacyModeSync(dir))

        // 3. Wrong type for privacyMode -> fail closed (true).
        file.writeText("""{"kind":"raavu-android-settings","schema":1,"privacyMode":"false"}""")
        assertTrue(EarlyPrivacyModeReader.readPrivacyModeSync(dir))
        file.writeText("""{"kind":"raavu-android-settings","schema":1,"privacyMode":0}""")
        assertTrue(EarlyPrivacyModeReader.readPrivacyModeSync(dir))
        file.writeText("""{"kind":"raavu-android-settings","schema":1,"privacyMode":null}""")
        assertTrue(EarlyPrivacyModeReader.readPrivacyModeSync(dir))

        // 4. Malformed JSON or trailing garbage -> fail closed (true).
        file.writeText("{not valid json")
        assertTrue(EarlyPrivacyModeReader.readPrivacyModeSync(dir))
        file.writeText("""{"kind":"raavu-android-settings","schema":1,"privacyMode":false} trailing""")
        assertTrue(EarlyPrivacyModeReader.readPrivacyModeSync(dir))

        // 5. Wrong kind: readable boolean privacyMode is honored; absent privacyMode fails closed (true).
        file.writeText("""{"kind":"something-else","schema":1,"privacyMode":true}""")
        assertTrue(EarlyPrivacyModeReader.readPrivacyModeSync(dir))
        file.writeText("""{"kind":"something-else","schema":1,"privacyMode":false}""")
        assertFalse(EarlyPrivacyModeReader.readPrivacyModeSync(dir))
        file.writeText("""{"kind":"something-else","schema":1}""")
        assertTrue(EarlyPrivacyModeReader.readPrivacyModeSync(dir))

        // 6. Newer schema (> 1): readable boolean privacyMode is honored; absent fails closed (true).
        file.writeText("""{"kind":"raavu-android-settings","schema":99,"privacyMode":true}""")
        assertTrue(EarlyPrivacyModeReader.readPrivacyModeSync(dir))
        file.writeText("""{"kind":"raavu-android-settings","schema":99,"privacyMode":false}""")
        assertFalse(EarlyPrivacyModeReader.readPrivacyModeSync(dir))
        file.writeText("""{"kind":"raavu-android-settings","schema":99,"compactDashboard":true}""")
        assertTrue(EarlyPrivacyModeReader.readPrivacyModeSync(dir))

        // 7. Non-regular entry (directory in place of file) -> fail closed (true).
        val dirCase = tempFolder.newFolder("dir-entry")
        assertTrue(File(dirCase, "raavu-settings.json").mkdir())
        assertTrue(EarlyPrivacyModeReader.readPrivacyModeSync(dirCase))

        // 8. Symlink in place of file -> fail closed (true).
        val symlinkCase = tempFolder.newFolder("symlink-entry")
        val target = File(symlinkCase, "target.json").apply {
            writeText("""{"kind":"raavu-android-settings","schema":1,"privacyMode":false}""")
        }
        Files.createSymbolicLink(File(symlinkCase, "raavu-settings.json").toPath(), target.toPath())
        assertTrue(EarlyPrivacyModeReader.readPrivacyModeSync(symlinkCase))
    }

    @Test
    fun settingsPersistenceExposesPendingPrivacyBeforeDiskWriteAndPreservesStickyResetHeldMoment() {
        SettingsPersistence.resetForTest()
        val dir = tempFolder.newFolder("persist-race")
        val file = File(dir, "raavu-settings.json")
        file.writeText("""{"kind":"raavu-android-settings","schema":1,"privacyMode":false}""")

        val writeStarted = CountDownLatch(1)
        val allowFinish = CountDownLatch(1)
        val delivered = mutableListOf<SettingsPersistence.Outcome>()
        val deliveredLatch = CountDownLatch(1)
        val listener: (SettingsPersistence.Outcome) -> Unit = { outcome ->
            delivered.add(outcome)
            deliveredLatch.countDown()
        }
        SettingsPersistence.addListener(listener)
        try {
            // Point 2: Turning Privacy mode ON while disk still has false immediately reports true
            // via effectiveInitialPrivacyMode so a recreated Activity arms FLAG_SECURE on Frame 1!
            SettingsPersistence.submitUpdate(
                activatingPrivacy = true,
                reloadPages = true,
                resetHeldMoment = false
            ) {
                writeStarted.countDown()
                allowFinish.await(5, TimeUnit.SECONDS)
                file.writeText("""{"kind":"raavu-android-settings","schema":1,"privacyMode":true}""")
                EngineResult.Failure(EngineError("simulated", "simulated"))
            }
            assertTrue(writeStarted.await(5, TimeUnit.SECONDS))
            assertFalse("Disk file is still false mid-write", EarlyPrivacyModeReader.readPrivacyModeSync(dir))
            assertTrue(
                "Recreated Activity MUST see pending Privacy mode ON before disk write finishes",
                SettingsPersistence.effectiveInitialPrivacyMode(dir)
            )
            allowFinish.countDown()
            assertTrue(deliveredLatch.await(5, TimeUnit.SECONDS))
            assertEquals(1, delivered.size)
            assertTrue(EarlyPrivacyModeReader.readPrivacyModeSync(dir))

            // Point 14: Wake-up time change (resetHeldMoment=true) rapidly followed by a second
            // edit (resetHeldMoment=false) must NOT drop resetHeldMoment when the second write wins!
            val dummySnapJson = """
                {
                  "ok": true,
                  "data": {
                    "settingsTitle": "Settings",
                    "settingsProblemCode": null,
                    "settingsProblemMessage": null,
                    "canSaveSettings": true,
                    "privacyMode": false,
                    "compactDashboard": true,
                    "foldCards": true,
                    "sameOrderAllDay": false,
                    "hideStress": false,
                    "hideCalories": false,
                    "effectiveUnits": "metric",
                    "effectiveLook": "ambient",
                    "wakeMinute": 480,
                    "ownSleepNeedMinutes": null,
                    "tourSeen": true,
                    "mornings": {
                      "title": "Mornings", "wakeTitle": "Wake-up time", "wakeMinute": 480,
                      "wakeValueLabel": "08:00", "wakeNote": "note", "wakeChoices": [],
                      "sleepNeedTitle": "Sleep need", "sleepNeedMinutes": null,
                      "sleepNeedValueLabel": "Default", "sleepNeedFooter": "footer", "sleepNeedChoices": []
                    },
                    "display": {
                      "title": "Display", "unitsTitle": "Units", "effectiveUnits": "metric", "unitsChoices": [],
                      "lookTitle": "Look", "effectiveLook": "ambient", "lookNote": "note", "lookChoices": [],
                      "compactTitle": "Compact", "compactDashboard": true,
                      "foldCardsTitle": "Fold", "foldCards": true,
                      "sameOrderTitle": "Same order", "sameOrderNote": "note", "sameOrderAllDay": false,
                      "hideStressTitle": "Hide stress", "hideStress": false,
                      "hideCaloriesTitle": "Hide cal", "hideCalories": false,
                      "privacyModeTitle": "Privacy", "privacyModeNote": "note", "privacyMode": false,
                      "footer": "footer"
                    },
                    "about": { "title": "About", "versionLabel": "Version", "versionText": "0.7.5", "whatRaavuCanDoLabel": "What Raavu can do", "paragraphs": [] },
                    "setup": {
                      "isShown": false, "step": null, "phase": "ready", "title": "", "promise": "",
                      "notMedical": "", "question": "", "supported": "", "yesLabel": "", "noLabel": "",
                      "backLabel": "", "laterLabel": "", "chooseAnotherLabel": "", "chooseAnotherTitle": "",
                      "chooseAnotherNote": "", "keepSavedLabel": "", "pairedFirstNote": "", "steps": [],
                      "beforeTheSearch": "", "changesTitle": "", "changes": [], "exactChangesLabel": "",
                      "exactChangesLines": [], "onlyYours": "", "keepClose": "", "searchButtonLabel": null,
                      "allowBluetoothTitle": "", "allowBluetoothHow": "", "openSettingsLabel": "",
                      "bluetoothRefused": false, "ringSavedLabel": "", "firstSyncRunning": false,
                      "firstSyncDone": false, "firstSyncOffersSync": false, "firstSyncReadInWhole": false,
                      "firstSyncUnfinishedLine": "", "firstSyncDetailsLabel": "", "firstSyncResultLines": [],
                      "firstSyncRunningNote": "", "firstSyncProblemText": null, "firstSyncNeedsSettingsButton": false,
                      "nextLines": [], "goOnLabel": "", "syncAgainLabel": "", "doneLabel": "",
                      "openWithoutRingLabel": "", "haveRingLabel": ""
                    },
                    "exampleMorning": {
                      "title": "Example", "label": "Made up", "openLabel": "See", "readiness": 84,
                      "readinessBand": "Good", "sleep": 88, "sleepBand": "Good", "activity": 32,
                      "activityBand": "In progress", "comparedWithYou": "", "note": "", "nightTitle": "Last night",
                      "night": [], "usual": ""
                    },
                    "tour": {
                      "title": "Tour", "staysIn": "", "nextLabel": "Next", "skipLabel": "Skip",
                      "newsTitle": "New", "seeAllLabel": "See all", "currentPage": 0, "positionLabel": "1 of 4",
                      "pages": [], "unseenFeatures": []
                    },
                    "privacyCover": { "title": "Readings hidden", "detail": "Privacy mode is on.", "symbol": "eye.slash" }
                  }
                }
            """.trimIndent()
            val okSnap = (SettingsJsonParser.parseSettingsSnapshot(dummySnapJson) as EngineResult.Success).data

            delivered.clear()
            val secondLatch = CountDownLatch(1)
            val gateFirst = CountDownLatch(1)
            val listener2: (SettingsPersistence.Outcome) -> Unit = { outcome ->
                delivered.add(outcome)
                secondLatch.countDown()
            }
            SettingsPersistence.removeListener(listener)
            SettingsPersistence.addListener(listener2)
            try {
                SettingsPersistence.submitUpdate(
                    activatingPrivacy = false,
                    reloadPages = true,
                    resetHeldMoment = true
                ) {
                    gateFirst.await(5, TimeUnit.SECONDS)
                    EngineResult.Success(okSnap)
                }
                SettingsPersistence.submitUpdate(
                    activatingPrivacy = false,
                    reloadPages = true,
                    resetHeldMoment = false
                ) {
                    EngineResult.Success(okSnap)
                }
                gateFirst.countDown()
                assertTrue(secondLatch.await(5, TimeUnit.SECONDS))
                assertEquals("Only the latest edit's outcome should fire once both settle", 1, delivered.size)
                assertTrue(
                    "Point 14: Follow-up edit must NOT drop resetHeldMoment from preceding wake-up edit",
                    delivered[0].resetHeldMoment
                )
            } finally {
                SettingsPersistence.removeListener(listener2)
            }
        } finally {
            SettingsPersistence.removeListener(listener)
            SettingsPersistence.resetForTest()
        }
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
