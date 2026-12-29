package local.example.raavu

import local.example.raavu.engine.EarlyPrivacyModeReader
import local.example.raavu.engine.EngineError
import local.example.raavu.engine.EngineResult
import local.example.raavu.engine.SettingsJsonParser
import local.example.raavu.engine.SettingsSnapshot
import local.example.raavu.engine.SleepTimeChoicesInfo
import local.example.raavu.engine.SleepTimeCorrectionResult
import local.example.raavu.engine.SleepTimeOption
import local.example.raavu.ui.SettingsPersistence
import local.example.raavu.ui.SleepTimesPersistence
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
        val marker = File(dir, EarlyPrivacyModeReader.PRIVACY_MARKER_FILE_NAME)

        // Round 2 Point 1 shared truth table (identical to Swift AndroidSettingsStore.read):
        // 0. Missing settings file + present privacy marker -> covered (true)!
        marker.writeText("")
        assertTrue("Missing settings with privacy marker MUST stay covered", EarlyPrivacyModeReader.readPrivacyModeSync(dir))
        // 0b. Missing settings file + absent privacy marker -> first start (false).
        assertTrue(marker.delete())
        assertFalse(EarlyPrivacyModeReader.readPrivacyModeSync(dir))

        // 1. One bad field ("look":"oops") with readable boolean privacyMode wins (with or without marker).
        file.writeText("""{"kind":"raavu-android-settings","schema":1,"privacyMode":true,"look":"oops"}""")
        assertTrue(EarlyPrivacyModeReader.readPrivacyModeSync(dir))
        marker.writeText("")
        file.writeText("""{"kind":"raavu-android-settings","schema":1,"privacyMode":false,"look":"oops"}""")
        assertFalse("Readable privacyMode:false in settings wins even if marker exists", EarlyPrivacyModeReader.readPrivacyModeSync(dir))
        marker.delete()

        // 2. Existing schema-1 file omitting privacyMode or misspelling it ("privacyModf":true) -> covered even without marker!
        file.writeText("""{"kind":"raavu-android-settings","schema":1,"compactDashboard":true}""")
        assertTrue("Missing privacyMode flag is damage -> MUST stay covered", EarlyPrivacyModeReader.readPrivacyModeSync(dir))
        file.writeText("""{"kind":"raavu-android-settings","schema":1,"privacyModf":true}""")
        assertTrue("Misspelled privacyModf flag is damage -> MUST stay covered", EarlyPrivacyModeReader.readPrivacyModeSync(dir))

        // 2b. Float schema (1.0): missing flag -> covered; explicit false -> uncovered (matches Swift).
        file.writeText("""{"kind":"raavu-android-settings","schema":1.0,"look":"oops"}""")
        assertTrue("schema:1.0 without privacyMode MUST stay covered", EarlyPrivacyModeReader.readPrivacyModeSync(dir))
        file.writeText("""{"kind":"raavu-android-settings","schema":1.0,"privacyMode":false,"look":"oops"}""")
        assertFalse("schema:1.0 with explicit privacyMode:false wins", EarlyPrivacyModeReader.readPrivacyModeSync(dir))

        // 3. Wrong type for privacyMode -> fail closed (true).
        file.writeText("""{"kind":"raavu-android-settings","schema":1,"privacyMode":"false"}""")
        assertTrue(EarlyPrivacyModeReader.readPrivacyModeSync(dir))
        file.writeText("""{"kind":"raavu-android-settings","schema":1,"privacyMode":0}""")
        assertTrue(EarlyPrivacyModeReader.readPrivacyModeSync(dir))
        file.writeText("""{"kind":"raavu-android-settings","schema":1,"privacyMode":null}""")
        assertTrue(EarlyPrivacyModeReader.readPrivacyModeSync(dir))

        // 4. Malformed JSON, trailing commas, non-standard JSON, or trailing garbage -> fail closed (true, Addition D).
        file.writeText("{not valid json")
        assertTrue(EarlyPrivacyModeReader.readPrivacyModeSync(dir))
        file.writeText("""{"kind":"raavu-android-settings","schema":1,"privacyMode":false} trailing""")
        assertTrue(EarlyPrivacyModeReader.readPrivacyModeSync(dir))
        file.writeText("""{"kind":"raavu-android-settings","schema":1,"privacyMode":false,}""")
        assertTrue("Trailing comma in root object MUST fail closed to match Swift JSONDecoder", EarlyPrivacyModeReader.readPrivacyModeSync(dir))
        file.writeText("""{"kind":"raavu-android-settings","schema":1,"privacyMode":false,"seenFeatures":["a",]}""")
        assertTrue("Trailing comma in array MUST fail closed to match Swift JSONDecoder", EarlyPrivacyModeReader.readPrivacyModeSync(dir))
        file.writeText("{'kind':'raavu-android-settings','schema':1,'privacyMode':false}")
        assertTrue("Single-quoted JSON MUST fail closed to match Swift JSONDecoder", EarlyPrivacyModeReader.readPrivacyModeSync(dir))
        file.writeText("""{kind:"raavu-android-settings",schema:1,privacyMode:false}""")
        assertTrue("Unquoted keys MUST fail closed to match Swift JSONDecoder", EarlyPrivacyModeReader.readPrivacyModeSync(dir))
        file.writeText("""{"kind":"raavu-android-settings","schema":1,"privacyMode":false /* c */}""")
        assertTrue("Comments in JSON MUST fail closed to match Swift JSONDecoder", EarlyPrivacyModeReader.readPrivacyModeSync(dir))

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
            SettingsPersistence.clearFailure()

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

            // Point 27: Two quick changes where the first fails and the second succeeds MUST retain
            // the first failure until a live Activity marks it shown!
            delivered.clear()
            val burstLatch = CountDownLatch(1)
            val gateFail = CountDownLatch(1)
            val listener3: (SettingsPersistence.Outcome) -> Unit = { outcome ->
                delivered.add(outcome)
                burstLatch.countDown()
            }
            SettingsPersistence.addListener(listener3)
            try {
                SettingsPersistence.submitUpdate(
                    activatingPrivacy = false,
                    reloadPages = true,
                    resetHeldMoment = true
                ) {
                    gateFail.await(5, TimeUnit.SECONDS)
                    EngineResult.Failure(EngineError("wake_sync_save_failed", "Wake-up save failed"))
                }
                SettingsPersistence.submitUpdate(
                    activatingPrivacy = false,
                    reloadPages = true,
                    resetHeldMoment = false
                ) {
                    EngineResult.Success(okSnap)
                }
                gateFail.countDown()
                assertTrue(burstLatch.await(5, TimeUnit.SECONDS))
                assertEquals(1, delivered.size)
                assertTrue("Second edit succeeded", delivered[0].result is EngineResult.Success)
                val retained = delivered[0].retainedFailure
                assertNotNull("Point 27: Earlier failure MUST NOT be dropped when follow-up succeeds", retained)
                assertEquals("wake_sync_save_failed", retained!!.error.code)
                assertEquals("Wake-up save failed", retained.error.message)

                // Until markFailureShown is called (e.g. if Activity rotated mid-burst), the failure
                // stays retained even across a third succeeding edit!
                assertEquals(retained, SettingsPersistence.peekUnshownFailure())
                delivered.clear()
                val thirdLatch = CountDownLatch(1)
                val listener4: (SettingsPersistence.Outcome) -> Unit = { outcome ->
                    delivered.add(outcome)
                    thirdLatch.countDown()
                }
                SettingsPersistence.removeListener(listener3)
                SettingsPersistence.addListener(listener4)
                try {
                    SettingsPersistence.submitUpdate(
                        activatingPrivacy = false,
                        reloadPages = false,
                        resetHeldMoment = false
                    ) { EngineResult.Success(okSnap) }
                    assertTrue(thirdLatch.await(5, TimeUnit.SECONDS))
                    assertEquals(
                        "Unshown failure must stay retained until shown",
                        "wake_sync_save_failed",
                        delivered[0].retainedFailure?.error?.code
                    )

                    // Once marked shown, subsequent succeeding edit clears retainedFailure cleanly.
                    SettingsPersistence.markFailureShown(retained.failureSeq)
                    assertNull(SettingsPersistence.peekUnshownFailure())
                    delivered.clear()
                    val fourthLatch = CountDownLatch(1)
                    val listener5: (SettingsPersistence.Outcome) -> Unit = { outcome ->
                        delivered.add(outcome)
                        fourthLatch.countDown()
                    }
                    SettingsPersistence.removeListener(listener4)
                    SettingsPersistence.addListener(listener5)
                    try {
                        SettingsPersistence.submitUpdate(
                            activatingPrivacy = false,
                            reloadPages = false,
                            resetHeldMoment = false
                        ) { EngineResult.Success(okSnap) }
                        assertTrue(fourthLatch.await(5, TimeUnit.SECONDS))
                        assertNull(delivered[0].retainedFailure)

                        // Also verify reverse order: first edit succeeds with resetHeldMoment, second fails!
                        delivered.clear()
                        val revLatch = CountDownLatch(1)
                        val gateRev = CountDownLatch(1)
                        val listener6: (SettingsPersistence.Outcome) -> Unit = { outcome ->
                            delivered.add(outcome)
                            revLatch.countDown()
                        }
                        SettingsPersistence.removeListener(listener5)
                        SettingsPersistence.addListener(listener6)
                        try {
                            SettingsPersistence.submitUpdate(
                                activatingPrivacy = false,
                                reloadPages = true,
                                resetHeldMoment = true
                            ) {
                                gateRev.await(5, TimeUnit.SECONDS)
                                EngineResult.Success(okSnap)
                            }
                            SettingsPersistence.submitUpdate(
                                activatingPrivacy = false,
                                reloadPages = false,
                                resetHeldMoment = false
                            ) {
                                EngineResult.Failure(EngineError("second_failed", "Second edit failed"))
                            }
                            gateRev.countDown()
                            assertTrue(revLatch.await(5, TimeUnit.SECONDS))
                            assertTrue(delivered[0].result is EngineResult.Failure)
                            assertEquals(okSnap, delivered[0].latestSuccessSnapshot)
                            assertTrue(delivered[0].resetHeldMoment)
                            assertEquals("second_failed", delivered[0].retainedFailure?.error?.code)

                            // Round 2 Point 3: Two failures in one burst MUST combine into ONE message
                            // covering both, and a failed Privacy-ON write keeps effectiveInitialPrivacyMode=true
                            // AND never lets an older failure lift a newer pending Privacy-ON activation!
                            SettingsPersistence.clearFailure()
                            delivered.clear()
                            val twoFailLatch = CountDownLatch(1)
                            val gateTwo = CountDownLatch(1)
                            val listener7: (SettingsPersistence.Outcome) -> Unit = { outcome ->
                                delivered.add(outcome)
                                twoFailLatch.countDown()
                            }
                            SettingsPersistence.removeListener(listener6)
                            SettingsPersistence.addListener(listener7)
                            try {
                                SettingsPersistence.submitUpdate(
                                    activatingPrivacy = false,
                                    reloadPages = false,
                                    resetHeldMoment = false
                                ) {
                                    gateTwo.await(5, TimeUnit.SECONDS)
                                    EngineResult.Failure(EngineError("first_err", "First setting failed."))
                                }
                                SettingsPersistence.submitUpdate(
                                    activatingPrivacy = true,
                                    reloadPages = true,
                                    resetHeldMoment = false
                                ) {
                                    EngineResult.Failure(EngineError("second_err", "Privacy mode couldn't be saved."))
                                }
                                // While write #1 is blocked and write #2 (activatingPrivacy=true) is waiting,
                                // isPrivacyActivationPending MUST stay true!
                                assertTrue(SettingsPersistence.isPrivacyActivationPending())
                                assertTrue(SettingsPersistence.effectiveInitialPrivacyMode(dir))
                                gateTwo.countDown()
                                assertTrue(twoFailLatch.await(5, TimeUnit.SECONDS))
                                val combined = delivered[0].retainedFailure
                                assertNotNull(combined)
                                assertEquals(2, combined!!.failureCount)
                                assertTrue(
                                    "Combined message must mention both failures: ${combined.error.message}",
                                    combined.error.message.contains("First setting failed.") &&
                                        combined.error.message.contains("Privacy mode couldn't be saved.")
                                )
                                assertTrue(combined.privacyActivationFailed)
                                assertTrue(
                                    "Failed Privacy-ON activation MUST keep effectiveInitialPrivacyMode=true until resolved",
                                    SettingsPersistence.effectiveInitialPrivacyMode(dir)
                                )
                            } finally {
                                SettingsPersistence.removeListener(listener7)
                            }
                        } finally {
                            SettingsPersistence.removeListener(listener6)
                        }
                    } finally {
                        SettingsPersistence.removeListener(listener5)
                    }
                } finally {
                    SettingsPersistence.removeListener(listener4)
                }
            } finally {
                SettingsPersistence.removeListener(listener3)
            }
        } finally {
            SettingsPersistence.removeListener(listener)
            SettingsPersistence.resetForTest()
        }
    }

    @Test
    fun sleepTimesPersistenceRunsOffWorkerAndBlocksReadersUntilSaveCompletes() {
        SleepTimesPersistence.resetForTest()
        val started = CountDownLatch(1)
        val allowFinish = CountDownLatch(1)
        val delivered = mutableListOf<SleepTimesPersistence.Outcome>()
        val deliveredLatch = CountDownLatch(1)
        val listener: (SleepTimesPersistence.Outcome) -> Unit = { outcome ->
            delivered.add(outcome)
            deliveredLatch.countDown()
        }
        SleepTimesPersistence.addListener(listener)
        try {
            val seq = SleepTimesPersistence.submitCorrection(dayIso = "2026-11-16", resetToRing = false) {
                started.countDown()
                allowFinish.await(5, TimeUnit.SECONDS)
                EngineResult.Success(SleepTimeCorrectionResult(saved = true, errorMessage = null, refreshedChoices = null))
            }
            assertTrue(started.await(5, TimeUnit.SECONDS))
            assertTrue(SleepTimesPersistence.hasPendingWrites())
            assertNull(SleepTimesPersistence.completedOutcomeFor(seq))

            val waiterDone = CountDownLatch(1)
            val waiterThread = Thread {
                SleepTimesPersistence.awaitPending()
                waiterDone.countDown()
            }
            waiterThread.start()
            assertFalse("awaitPending must wait while save is in flight", waiterDone.await(150, TimeUnit.MILLISECONDS))

            allowFinish.countDown()
            assertTrue(waiterDone.await(5, TimeUnit.SECONDS))
            assertTrue(deliveredLatch.await(5, TimeUnit.SECONDS))
            assertFalse(SleepTimesPersistence.hasPendingWrites())
            val completed = SleepTimesPersistence.completedOutcomeFor(seq)
            assertNotNull(completed)
            assertEquals("2026-11-16", completed!!.dayIso)
            assertTrue((completed.result as EngineResult.Success).data.saved)
            assertEquals(1, delivered.size)
        } finally {
            SleepTimesPersistence.removeListener(listener)
            SleepTimesPersistence.resetForTest()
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

    @Test
    fun settingsPersistenceRestoresPrivacyFailureAfterProcessDeathAndClearsAllEarlierFailuresOnReset() {
        SettingsPersistence.resetForTest()
        val dir = tempFolder.newFolder("proc-death-and-reset")
        val file = File(dir, "raavu-settings.json")
        file.writeText("""{"kind":"raavu-android-settings","schema":1,"privacyMode":false}""")

        // Point 2: After process death (resetForTest), restoring savedInstanceState flags must keep
        // effectiveInitialPrivacyMode=true from Frame 1 even while disk still says privacyMode:false!
        assertFalse(SettingsPersistence.effectiveInitialPrivacyMode(dir))
        SettingsPersistence.restoreFailureAfterProcessDeath(
            message = "Privacy mode couldn't be saved.",
            offersReset = true,
            privacyActivationFailed = true
        )
        assertTrue(SettingsPersistence.isPrivacyActivationFailed())
        assertTrue(
            "Restored failed Privacy-ON must keep Frame 1 covered even when file says false",
            SettingsPersistence.effectiveInitialPrivacyMode(dir)
        )
        assertEquals("Privacy mode couldn't be saved.", SettingsPersistence.peekUnshownFailure()?.error?.message)

        // Point 3: A successful "Start with fresh settings" (isResetAction=true) must clear EVERY
        // earlier failure (even multiple joined failures + failed Privacy-ON), while a failure
        // arriving AFTER the reset stays (without the cleared pre-reset messages)!
        val dummySnapJson = """
            {
              "ok": true,
              "data": {
                "settingsTitle": "Settings", "settingsProblemCode": null, "settingsProblemMessage": null,
                "canSaveSettings": true, "privacyMode": false, "compactDashboard": false,
                "foldCards": true, "sameOrderAllDay": false, "hideStress": false, "hideCalories": false,
                "effectiveUnits": "metric", "effectiveLook": "ambient", "wakeMinute": 450,
                "ownSleepNeedMinutes": null, "tourSeen": true,
                "mornings": {
                  "title": "Mornings", "wakeTitle": "Wake-up time", "wakeMinute": 450,
                  "wakeValueLabel": "07:30", "wakeNote": "note", "wakeChoices": [],
                  "sleepNeedTitle": "Sleep need", "sleepNeedMinutes": null,
                  "sleepNeedValueLabel": "Default", "sleepNeedFooter": "footer", "sleepNeedChoices": []
                },
                "display": {
                  "title": "Display", "unitsTitle": "Units", "effectiveUnits": "metric", "unitsChoices": [],
                  "lookTitle": "Look", "effectiveLook": "ambient", "lookNote": "note", "lookChoices": [],
                  "compactTitle": "Compact", "compactDashboard": false,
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

        val delivered = mutableListOf<SettingsPersistence.Outcome>()
        var latch = CountDownLatch(1)
        val listener: (SettingsPersistence.Outcome) -> Unit = { out ->
            delivered.add(out)
            latch.countDown()
        }
        SettingsPersistence.addListener(listener)
        try {
            // Join a second failure onto the restored Privacy-ON failure, then succeed with isResetAction=true!
            val gate1 = CountDownLatch(1)
            SettingsPersistence.submitUpdate(
                activatingPrivacy = false,
                reloadPages = false,
                resetHeldMoment = false
            ) {
                gate1.await(5, TimeUnit.SECONDS)
                EngineResult.Failure(EngineError("settings_damaged_reset_required", "Earlier settings couldn't be read."))
            }
            SettingsPersistence.submitUpdate(
                activatingPrivacy = false,
                reloadPages = true,
                resetHeldMoment = true,
                isResetAction = true
            ) {
                EngineResult.Success(okSnap)
            }
            gate1.countDown()
            assertTrue(latch.await(5, TimeUnit.SECONDS))
            assertEquals(1, delivered.size)
            assertTrue(delivered[0].resetSucceeded)
            assertNull("Successful Start fresh must clear all earlier joined failures", delivered[0].retainedFailure)
            assertNull(SettingsPersistence.peekUnshownFailure())
            assertFalse(SettingsPersistence.isPrivacyActivationFailed())
            assertFalse(SettingsPersistence.effectiveInitialPrivacyMode(dir))

            // Now verify a failure arriving AFTER a successful reset in the same burst stays,
            // containing ONLY the post-reset failure (not any pre-reset failures)!
            delivered.clear()
            latch = CountDownLatch(1)
            SettingsPersistence.restoreFailureAfterProcessDeath(
                message = "Old pre-reset error.",
                offersReset = true,
                privacyActivationFailed = true
            )
            val gate2 = CountDownLatch(1)
            SettingsPersistence.submitUpdate(
                activatingPrivacy = false,
                reloadPages = true,
                resetHeldMoment = true,
                isResetAction = true
            ) {
                gate2.await(5, TimeUnit.SECONDS)
                EngineResult.Success(okSnap)
            }
            SettingsPersistence.submitUpdate(
                activatingPrivacy = false,
                reloadPages = false,
                resetHeldMoment = false
            ) {
                EngineResult.Failure(EngineError("settings_save_failed", "Post-reset edit failed."))
            }
            gate2.countDown()
            assertTrue(latch.await(5, TimeUnit.SECONDS))
            val postFail = delivered[0].retainedFailure
            assertNotNull("Post-reset failure must stay", postFail)
            assertEquals(1, postFail!!.failureCount)
            assertEquals("Post-reset edit failed.", postFail.error.message)
            assertFalse(postFail.error.message.contains("Old pre-reset error."))
            assertFalse(postFail.privacyActivationFailed)
        } finally {
            SettingsPersistence.removeListener(listener)
            SettingsPersistence.resetForTest()
        }
    }
}
