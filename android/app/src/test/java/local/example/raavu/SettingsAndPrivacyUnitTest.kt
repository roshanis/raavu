package local.example.raavu

import local.example.raavu.engine.EarlyPrivacyModeReader
import local.example.raavu.engine.EngineError
import local.example.raavu.engine.EngineResult
import local.example.raavu.engine.PrivacyCoverInfo
import local.example.raavu.engine.PrivacyCoverReason
import local.example.raavu.engine.SettingsJsonParser
import local.example.raavu.engine.SettingsSnapshot
import local.example.raavu.engine.SleepTimeChoicesInfo
import local.example.raavu.engine.SleepTimeCorrectionResult
import local.example.raavu.engine.SleepTimeOption
import local.example.raavu.ui.SettingsPersistence
import local.example.raavu.ui.SleepTimesPersistence
import local.example.raavu.ui.resolvePrivacyCover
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

        // 4b. Round 3 Point 6: Duplicate top-level "privacyMode" keys (including unicode-escaped
        //     duplicates) MUST fail closed (covered) in both Kotlin and Swift!
        file.writeText("""{"kind":"raavu-android-settings","schema":1,"privacyMode":true,"privacyMode":false}""")
        assertTrue("Duplicate privacyMode (true then false) MUST fail closed", EarlyPrivacyModeReader.readPrivacyModeSync(dir))
        assertNull(EarlyPrivacyModeReader.readExplicitPrivacyBooleanOrNull(dir))
        file.writeText("""{"kind":"raavu-android-settings","schema":1,"privacyMode":false,"privacyMode":true}""")
        assertTrue("Duplicate privacyMode (false then true) MUST fail closed", EarlyPrivacyModeReader.readPrivacyModeSync(dir))
        assertNull(EarlyPrivacyModeReader.readExplicitPrivacyBooleanOrNull(dir))
        file.writeText("""{"kind":"raavu-android-settings","schema":1,"privacyMode":true,"privacy\u004dode":false}""")
        assertTrue("Escaped duplicate privacyMode MUST fail closed", EarlyPrivacyModeReader.readPrivacyModeSync(dir))
        assertNull(EarlyPrivacyModeReader.readExplicitPrivacyBooleanOrNull(dir))

        // 4c. Round 3 Point 3 & Addition: hasSettingsEntry and exact PrivacyCoverReason classification.
        assertTrue(EarlyPrivacyModeReader.hasSettingsEntry(dir))
        val markerOnlyDir = tempFolder.newFolder("marker-only")
        File(markerOnlyDir, EarlyPrivacyModeReader.PRIVACY_MARKER_FILE_NAME).writeText("")
        assertFalse(EarlyPrivacyModeReader.hasSettingsEntry(markerOnlyDir))
        assertTrue(EarlyPrivacyModeReader.readPrivacyModeSync(markerOnlyDir))
        assertEquals(PrivacyCoverReason.FILE_UNREADABLE, EarlyPrivacyModeReader.readPrivacyCoverReasonSync(markerOnlyDir))

        val reasonDir = tempFolder.newFolder("privacy-reasons")
        val reasonFile = File(reasonDir, "raavu-settings.json")
        assertEquals(PrivacyCoverReason.NONE, EarlyPrivacyModeReader.readPrivacyCoverReasonSync(reasonDir))
        reasonFile.writeText("""{"kind":"raavu-android-settings","schema":1,"privacyMode":true}""")
        assertEquals(PrivacyCoverReason.ENABLED, EarlyPrivacyModeReader.readPrivacyCoverReasonSync(reasonDir))
        reasonFile.writeText("""{"kind":"raavu-android-settings","schema":1,"privacyMode":false}""")
        assertEquals(PrivacyCoverReason.NONE, EarlyPrivacyModeReader.readPrivacyCoverReasonSync(reasonDir))
        reasonFile.writeText("{broken json")
        assertEquals(PrivacyCoverReason.FILE_UNREADABLE, EarlyPrivacyModeReader.readPrivacyCoverReasonSync(reasonDir))

        // SettingsPersistence.effectiveInitialPrivacyReason distinguishes SAVING, SAVE_FAILED, ENABLED, FILE_UNREADABLE, NONE.
        SettingsPersistence.resetForTest()
        reasonFile.writeText("""{"kind":"raavu-android-settings","schema":1,"privacyMode":false}""")
        val startGate = CountDownLatch(1)
        val finishGate = CountDownLatch(1)
        val doneGate = CountDownLatch(1)
        val reasonListener: (SettingsPersistence.Outcome) -> Unit = { doneGate.countDown() }
        SettingsPersistence.addListener(reasonListener)
        try {
            SettingsPersistence.submitUpdate(
                activatingPrivacy = true,
                reloadPages = true,
                resetHeldMoment = false,
                changeKind = SettingsPersistence.ChangeKind.PRIVACY_ON
            ) {
                startGate.countDown()
                finishGate.await(5, TimeUnit.SECONDS)
                EngineResult.Failure(EngineError("settings_save_failed", "Could not save."))
            }
            assertTrue(startGate.await(5, TimeUnit.SECONDS))
            assertEquals(
                "Pending Privacy-ON save must report SAVING, not FILE_UNREADABLE",
                PrivacyCoverReason.SAVING,
                SettingsPersistence.effectiveInitialPrivacyReason(reasonDir)
            )
            finishGate.countDown()
            assertTrue(doneGate.await(5, TimeUnit.SECONDS))
            assertEquals(
                "Failed Privacy-ON save must report SAVE_FAILED",
                PrivacyCoverReason.SAVE_FAILED,
                SettingsPersistence.effectiveInitialPrivacyReason(reasonDir)
            )
        } finally {
            SettingsPersistence.removeListener(reasonListener)
            SettingsPersistence.resetForTest()
        }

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
            SettingsPersistence.clearAllFailures()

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
                    "backups": {
                    "title": "Your backups", "hasFolder": false, "folderUri": null, "folderName": null,
                    "folderLabel": "Folder", "lastBackupLabel": "Last backup", "lastBackupText": "Not yet",
                    "databaseBytes": 0, "canBackUp": true, "hasRingData": true,
                    "chooseFolderLabel": "Choose a folder for backups", "chooseAnotherLabel": "Choose another folder",
                    "backUpNowLabel": "Back up now", "savingLabel": "Saving a backup…", "stopLabel": "Stop backups",
                    "stopTitle": "Stop backups?", "stopMessage": "Copies stay there.", "stopConfirmLabel": "Stop backups", "stopCancelLabel": "Cancel",
                    "alertTitle": "Keep backups in a folder?", "alertMessage": "Copies are locked.", "alertChooseLabel": "Choose a folder", "alertCancelLabel": "Cancel",
                    "footer": "Footer", "passwordCreateTitle": "Choose a backup password", "passwordCreateBody": "Keep it safe.",
                    "passwordLabel": "Backup password", "passwordConfirmLabel": "Enter the password again",
                    "passwordSaveButton": "Save password and back up", "passwordTooShort": "Too short.", "passwordMismatch": "Mismatch.", "passwordSaveFailed": "Failed.",
                    "passwordReenterTitle": "Enter again", "passwordReenterBody": "Reenter.", "passwordReenterButton": "Unlock", "passwordReenterWrong": "Wrong.", "passwordUseNewButton": "New",
                    "restoreButtonTitle": "Restore from a backup", "restoreWorkingLabel": "Restoring…",
                    "restoreConfirmTitle": "Restore?", "restoreConfirmMessage": "Adds missing history.", "restoreConfirmChooseLabel": "Choose a backup file", "restoreConfirmCancelLabel": "Cancel",
                    "restoreUnlockReason": "Confirm restore.", "restoreNoScreenLockNote": "No screen lock.", "restoreNotConfirmed": "Not confirmed.",
                    "restorePasswordTitle": "Password", "restorePasswordBody": "Enter password.", "restorePasswordButton": "Restore", "restoreCopyFailed": "Copy failed."
                },
                "deleteAll": {
                    "title": "Delete all my data", "intro": "Deletes everything on this phone.",
                    "staysHeader": "What this doesn't delete", "stays": [],
                    "buttonLabel": "Delete all my data", "confirmTitle": "Delete all your data?", "confirmMessage": "Can't be undone.",
                    "confirmButtonLabel": "Delete everything", "cancelLabel": "Cancel",
                    "unlockReason": "Confirm delete.", "noScreenLockNote": "No screen lock.", "workingLabel": "Deleting…"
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

            // Point 27 + Round 3 Point 5: Two quick changes where the first fails (wake_sync_save_failed)
            // and the second succeeds MUST retain the first failure in openFailures AND preserve
            // wakeSyncReloadNeeded until dismissed!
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
                    resetHeldMoment = true,
                    changeKind = SettingsPersistence.ChangeKind.WAKE_TIME
                ) {
                    gateFail.await(5, TimeUnit.SECONDS)
                    EngineResult.Failure(EngineError("wake_sync_save_failed", "Wake-up save failed"))
                }
                SettingsPersistence.submitUpdate(
                    activatingPrivacy = false,
                    reloadPages = true,
                    resetHeldMoment = false,
                    changeKind = SettingsPersistence.ChangeKind.COMPACT_DASHBOARD
                ) {
                    EngineResult.Success(okSnap)
                }
                gateFail.countDown()
                assertTrue(burstLatch.await(5, TimeUnit.SECONDS))
                assertEquals(1, delivered.size)
                assertTrue("Second edit succeeded", delivered[0].result is EngineResult.Success)
                assertTrue("Round 3 Point 5: wakeSyncReloadNeeded must stay sticky across follow-up edit", delivered[0].wakeSyncReloadNeeded)
                val stateAfterBurst = delivered[0].persistenceState
                assertEquals(1, stateAfterBurst.openFailures.size)
                assertEquals("wake_sync_save_failed", stateAfterBurst.openFailures[0].code)
                assertEquals("Wake-up save failed", stateAfterBurst.displayMessage)

                // Failure stays open across a third unrelated succeeding edit until explicitly dismissed!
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
                        resetHeldMoment = false,
                        changeKind = SettingsPersistence.ChangeKind.HIDE_STRESS
                    ) { EngineResult.Success(okSnap) }
                    assertTrue(thirdLatch.await(5, TimeUnit.SECONDS))
                    assertEquals(
                        "Unrelated succeeding edit must keep earlier open failure visible",
                        "wake_sync_save_failed",
                        delivered[0].persistenceState.openFailures.firstOrNull()?.code
                    )

                    // Once dismissed, openFailures clears cleanly.
                    SettingsPersistence.clearDismissibleFailures(stateAfterBurst.latestFailureSeq)
                    assertTrue(SettingsPersistence.currentState().openFailures.isEmpty())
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
                            resetHeldMoment = false,
                            changeKind = SettingsPersistence.ChangeKind.HIDE_STRESS
                        ) { EngineResult.Success(okSnap) }
                        assertTrue(fourthLatch.await(5, TimeUnit.SECONDS))
                        assertTrue(delivered[0].persistenceState.openFailures.isEmpty())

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
                                resetHeldMoment = true,
                                changeKind = SettingsPersistence.ChangeKind.WAKE_TIME
                            ) {
                                gateRev.await(5, TimeUnit.SECONDS)
                                EngineResult.Success(okSnap)
                            }
                            SettingsPersistence.submitUpdate(
                                activatingPrivacy = false,
                                reloadPages = false,
                                resetHeldMoment = false,
                                changeKind = SettingsPersistence.ChangeKind.COMPACT_DASHBOARD
                            ) {
                                EngineResult.Failure(EngineError("second_failed", "Second edit failed"))
                            }
                            gateRev.countDown()
                            assertTrue(revLatch.await(5, TimeUnit.SECONDS))
                            assertTrue(delivered[0].result is EngineResult.Failure)
                            assertEquals(okSnap, delivered[0].latestSuccessSnapshot)
                            assertTrue(delivered[0].resetHeldMoment)
                            assertEquals("second_failed", delivered[0].persistenceState.openFailures.firstOrNull()?.code)

                            // Round 2 Point 3 + Round 3 Points 5 & 10:
                            // - Two failures of different ChangeKinds stay as 2 entries in openFailures.
                            // - A second Privacy-ON failure replaces the earlier Privacy-ON entry (never duplicates)
                            //   and prefixes "Privacy mode couldn't be saved." when missing!
                            // - A succeeding Privacy-ON retry clears every Privacy-ON failure while keeping
                            //   the unrelated WAKE_TIME failure open!
                            SettingsPersistence.clearAllFailures()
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
                                    resetHeldMoment = false,
                                    changeKind = SettingsPersistence.ChangeKind.WAKE_TIME
                                ) {
                                    gateTwo.await(5, TimeUnit.SECONDS)
                                    EngineResult.Failure(EngineError("wake_sync_save_failed", "First setting failed."))
                                }
                                SettingsPersistence.submitUpdate(
                                    activatingPrivacy = true,
                                    reloadPages = true,
                                    resetHeldMoment = false,
                                    changeKind = SettingsPersistence.ChangeKind.PRIVACY_ON
                                ) {
                                    EngineResult.Failure(EngineError("settings_damaged_reset_required", "Earlier settings couldn't be read."))
                                }
                                // While write #1 is blocked and write #2 (activatingPrivacy=true) is waiting,
                                // privacyUnsettled & effectiveInitialPrivacyMode MUST be true!
                                assertTrue(SettingsPersistence.isPrivacyActivationPending())
                                assertTrue(SettingsPersistence.currentState().privacyUnsettled)
                                assertTrue(SettingsPersistence.effectiveInitialPrivacyMode(dir))
                                gateTwo.countDown()
                                assertTrue(twoFailLatch.await(5, TimeUnit.SECONDS))
                                assertTrue("wakeSyncReloadNeeded must stay true when second failure has another code", delivered[0].wakeSyncReloadNeeded)
                                val stateTwo = delivered[0].persistenceState
                                assertEquals(2, stateTwo.openFailures.size)
                                val combinedMsg = stateTwo.displayMessage!!
                                assertTrue(
                                    "Combined message must mention both failures and Privacy mode: $combinedMsg",
                                    combinedMsg.contains("First setting failed.") &&
                                        combinedMsg.contains("Privacy mode couldn't be saved.") &&
                                        combinedMsg.contains("Earlier settings couldn't be read.")
                                )
                                assertTrue(stateTwo.privacyActivationFailed)
                                assertTrue(stateTwo.privacyUnsettled)
                                assertTrue(SettingsPersistence.effectiveInitialPrivacyMode(dir))

                                // Repeating a failed Privacy-ON replaces the PRIVACY_ON entry (stays size 2),
                                // then a succeeding Privacy-ON retry clears PRIVACY_ON and leaves only WAKE_TIME!
                                delivered.clear()
                                val retryFailLatch = CountDownLatch(1)
                                SettingsPersistence.removeListener(listener7)
                                val listener8: (SettingsPersistence.Outcome) -> Unit = { outcome ->
                                    delivered.add(outcome)
                                    retryFailLatch.countDown()
                                }
                                SettingsPersistence.addListener(listener8)
                                try {
                                    SettingsPersistence.submitUpdate(
                                        activatingPrivacy = true,
                                        reloadPages = true,
                                        resetHeldMoment = false,
                                        changeKind = SettingsPersistence.ChangeKind.PRIVACY_ON
                                    ) {
                                        EngineResult.Failure(EngineError("settings_save_failed", "Still unreadable."))
                                    }
                                    assertTrue(retryFailLatch.await(5, TimeUnit.SECONDS))
                                    assertEquals(2, delivered[0].persistenceState.openFailures.size)

                                    delivered.clear()
                                    val retryOkLatch = CountDownLatch(1)
                                    SettingsPersistence.removeListener(listener8)
                                    val listener9: (SettingsPersistence.Outcome) -> Unit = { outcome ->
                                        delivered.add(outcome)
                                        retryOkLatch.countDown()
                                    }
                                    SettingsPersistence.addListener(listener9)
                                    try {
                                        SettingsPersistence.submitUpdate(
                                            activatingPrivacy = true,
                                            reloadPages = true,
                                            resetHeldMoment = false,
                                            changeKind = SettingsPersistence.ChangeKind.PRIVACY_ON
                                        ) {
                                            EngineResult.Success(okSnap)
                                        }
                                        assertTrue(retryOkLatch.await(5, TimeUnit.SECONDS))
                                        val afterRetry = delivered[0].persistenceState
                                        assertFalse(afterRetry.privacyActivationFailed)
                                        assertEquals(1, afterRetry.openFailures.size)
                                        assertEquals(SettingsPersistence.ChangeKind.WAKE_TIME, afterRetry.openFailures[0].kind)
                                    } finally {
                                        SettingsPersistence.removeListener(listener9)
                                    }
                                } finally {
                                    SettingsPersistence.removeListener(listener8)
                                }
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
    fun resolvePrivacyCoverUsesCurrentReasonAndSettingsAheadOfOlderPageInBothDirections() {
        // Round 4 Point 3 (Codex 3):
        val baseSnapJson = """
            {
              "ok": true,
              "data": {
                "settingsTitle": "Settings", "settingsProblemCode": "damaged",
                "settingsProblemMessage": "Damaged", "canSaveSettings": false,
                "privacyMode": true, "compactDashboard": false, "foldCards": true,
                "sameOrderAllDay": false, "hideStress": false, "hideCalories": false,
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
                  "privacyModeTitle": "Privacy", "privacyModeNote": "note", "privacyMode": true,
                  "footer": "footer"
                },
                "backups": {
                    "title": "Your backups", "hasFolder": false, "folderUri": null, "folderName": null,
                    "folderLabel": "Folder", "lastBackupLabel": "Last backup", "lastBackupText": "Not yet",
                    "databaseBytes": 0, "canBackUp": true, "hasRingData": true,
                    "chooseFolderLabel": "Choose a folder for backups", "chooseAnotherLabel": "Choose another folder",
                    "backUpNowLabel": "Back up now", "savingLabel": "Saving a backup…", "stopLabel": "Stop backups",
                    "stopTitle": "Stop backups?", "stopMessage": "Copies stay there.", "stopConfirmLabel": "Stop backups", "stopCancelLabel": "Cancel",
                    "alertTitle": "Keep backups in a folder?", "alertMessage": "Copies are locked.", "alertChooseLabel": "Choose a folder", "alertCancelLabel": "Cancel",
                    "footer": "Footer", "passwordCreateTitle": "Choose a backup password", "passwordCreateBody": "Keep it safe.",
                    "passwordLabel": "Backup password", "passwordConfirmLabel": "Enter the password again",
                    "passwordSaveButton": "Save password and back up", "passwordTooShort": "Too short.", "passwordMismatch": "Mismatch.", "passwordSaveFailed": "Failed.",
                    "passwordReenterTitle": "Enter again", "passwordReenterBody": "Reenter.", "passwordReenterButton": "Unlock", "passwordReenterWrong": "Wrong.", "passwordUseNewButton": "New",
                    "restoreButtonTitle": "Restore from a backup", "restoreWorkingLabel": "Restoring…",
                    "restoreConfirmTitle": "Restore?", "restoreConfirmMessage": "Adds missing history.", "restoreConfirmChooseLabel": "Choose a backup file", "restoreConfirmCancelLabel": "Cancel",
                    "restoreUnlockReason": "Confirm restore.", "restoreNoScreenLockNote": "No screen lock.", "restoreNotConfirmed": "Not confirmed.",
                    "restorePasswordTitle": "Password", "restorePasswordBody": "Enter password.", "restorePasswordButton": "Restore", "restoreCopyFailed": "Copy failed."
                },
                "deleteAll": {
                    "title": "Delete all my data", "intro": "Deletes everything on this phone.",
                    "staysHeader": "What this doesn't delete", "stays": [],
                    "buttonLabel": "Delete all my data", "confirmTitle": "Delete all your data?", "confirmMessage": "Can't be undone.",
                    "confirmButtonLabel": "Delete everything", "cancelLabel": "Cancel",
                    "unlockReason": "Confirm delete.", "noScreenLockNote": "No screen lock.", "workingLabel": "Deleting…"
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
                "privacyCover": {
                  "title": "Readings hidden",
                  "detail": "Your settings file is missing while Privacy mode was on, so Raavu is keeping your readings hidden to be safe.",
                  "symbol": "eye.slash"
                }
              }
            }
        """.trimIndent()
        val damagedSnap = (SettingsJsonParser.parseSettingsSnapshot(baseSnapJson) as EngineResult.Success).data
        val healthySnap = damagedSnap.copy(
            settingsProblemCode = null,
            canSaveSettings = true,
            privacyCover = PrivacyCoverInfo()
        )
        val partialSnap = damagedSnap.copy(
            canSaveSettings = true,
            privacyCover = PrivacyCoverInfo(
                title = "Readings hidden",
                detail = "Privacy mode is on, and part of your settings file couldn't be read.",
                symbol = "eye.slash"
            )
        )

        val newerVersionSnap = damagedSnap.copy(
            settingsProblemCode = "newer_version",
            canSaveSettings = false,
            privacyCover = PrivacyCoverInfo(
                title = "Readings hidden",
                detail = "Privacy mode is on in settings saved by a newer version of Raavu. Update Raavu, or open Ring tab > Settings to start with fresh settings.",
                symbol = "eye.slash"
            )
        )
        val missingMarkerSnap = damagedSnap.copy(
            settingsProblemCode = "privacy_marker_only",
            canSaveSettings = true,
            privacyCover = PrivacyCoverInfo(
                title = "Readings hidden",
                detail = "Your settings file is missing while Privacy mode was on, so Raavu is keeping your readings hidden to be safe.",
                symbol = "eye.slash"
            )
        )

        // Direction A: FILE_UNREADABLE uses settings' file-problem text when present, and falls back
        // to "couldn't be read" when settings still says "Privacy mode is on" or has no problem.
        assertEquals(
            damagedSnap.privacyCover.detail,
            resolvePrivacyCover(PrivacyCoverReason.FILE_UNREADABLE, damagedSnap).detail
        )
        assertTrue(
            resolvePrivacyCover(PrivacyCoverReason.FILE_UNREADABLE, healthySnap).detail.contains("couldn't be read")
        )
        assertTrue(
            resolvePrivacyCover(PrivacyCoverReason.FILE_UNREADABLE, partialSnap).detail.contains("couldn't be read")
        )

        // Round 5 Point 3 (Codex 3) + Direction B:
        // - ENABLED before settings load (null) or while holding a stale missing/unreadable snapshot
        //   says ONLY "Privacy mode is on, so your readings are hidden." (never points to the switch).
        assertEquals(
            "Privacy mode is on, so your readings are hidden.",
            resolvePrivacyCover(PrivacyCoverReason.ENABLED, null).detail
        )
        assertEquals(
            "Privacy mode is on, so your readings are hidden.",
            resolvePrivacyCover(PrivacyCoverReason.ENABLED, missingMarkerSnap).detail
        )
        // - ENABLED with newer_version or damaged/read-only settings uses Settings' own text
        //   (update Raavu or start fresh), NEVER pointing to a disabled switch!
        assertEquals(
            newerVersionSnap.privacyCover.detail,
            resolvePrivacyCover(PrivacyCoverReason.ENABLED, newerVersionSnap).detail
        )
        assertEquals(
            damagedSnap.privacyCover.detail,
            resolvePrivacyCover(PrivacyCoverReason.ENABLED, damagedSnap).detail
        )
        // - ENABLED with healthy editable settings shows the full turn-it-off guidance.
        assertEquals(
            PrivacyCoverInfo().detail,
            resolvePrivacyCover(PrivacyCoverReason.ENABLED, healthySnap).detail
        )
        // - SAVING keeps the usual Privacy-on text when editable settings are loaded, and stays
        //   neutral (never pointing to a disabled switch) when settings are missing, damaged,
        //   unreadable, or from a newer version.
        assertEquals(
            PrivacyCoverInfo().detail,
            resolvePrivacyCover(PrivacyCoverReason.SAVING, healthySnap).detail
        )
        assertEquals(
            "Privacy mode is on, so your readings are hidden.",
            resolvePrivacyCover(PrivacyCoverReason.SAVING, damagedSnap).detail
        )
        assertEquals(
            "Privacy mode is on, so your readings are hidden.",
            resolvePrivacyCover(PrivacyCoverReason.SAVING, newerVersionSnap).detail
        )
        assertEquals(
            "Privacy mode is on, so your readings are hidden.",
            resolvePrivacyCover(PrivacyCoverReason.SAVING, null).detail
        )
        assertFalse(
            resolvePrivacyCover(PrivacyCoverReason.SAVING, damagedSnap).detail.contains("Ring tab > Settings > Display")
        )

        // SAVE_FAILED always explains saving failed.
        assertTrue(
            resolvePrivacyCover(PrivacyCoverReason.SAVE_FAILED, healthySnap).detail.contains("couldn't be saved")
        )
    }

    @Test
    fun clearWakeSyncSaveFailureRemovesOnlyWakeSyncCodeAndKeepsUnrelatedFailures() {
        SettingsPersistence.resetForTest()
        val dir = tempFolder.newFolder("wake-sync-clear")
        try {
            // Seed wake_sync_save_failed alongside an unrelated failure.
            SettingsPersistence.restoreAfterProcessDeath(
                storageDir = dir,
                privacyUnsettled = false,
                failuresJson = SettingsPersistence.encodeFailuresJson(
                    listOf(
                        SettingsPersistence.OpenFailure(
                            kind = SettingsPersistence.ChangeKind.WAKE_TIME,
                            code = "wake_sync_save_failed",
                            message = "Wake-up time will try again at the next sync.",
                            offersReset = false,
                            seq = 1L
                        ),
                        SettingsPersistence.OpenFailure(
                            kind = SettingsPersistence.ChangeKind.HIDE_STRESS,
                            code = "settings_save_failed",
                            message = "Hide stress couldn't be saved.",
                            offersReset = false,
                            seq = 2L
                        )
                    )
                )
            )
            assertEquals(2, SettingsPersistence.currentState().openFailures.size)
            assertTrue(SettingsPersistence.clearWakeSyncSaveFailure())
            val remaining = SettingsPersistence.currentState().openFailures
            assertEquals(1, remaining.size)
            assertEquals(SettingsPersistence.ChangeKind.HIDE_STRESS, remaining[0].kind)
            assertEquals("settings_save_failed", remaining[0].code)
            assertFalse("Second clear with no wake_sync_save_failed left returns false", SettingsPersistence.clearWakeSyncSaveFailure())

            // A WAKE_TIME failure with a DIFFERENT code must NOT be removed!
            SettingsPersistence.restoreAfterProcessDeath(
                storageDir = dir,
                privacyUnsettled = false,
                failuresJson = SettingsPersistence.encodeFailuresJson(
                    listOf(
                        SettingsPersistence.OpenFailure(
                            kind = SettingsPersistence.ChangeKind.WAKE_TIME,
                            code = "settings_save_failed",
                            message = "Wake-up settings write failed.",
                            offersReset = false,
                            seq = 3L
                        )
                    )
                )
            )
            assertFalse(SettingsPersistence.clearWakeSyncSaveFailure())
            assertEquals(2, SettingsPersistence.currentState().openFailures.size)
        } finally {
            SettingsPersistence.resetForTest()
        }
    }

    @Test
    fun settingsPersistenceRestoresUnsettledPrivacyAfterProcessDeathAndClearsAllEarlierFailuresOnReset() {
        SettingsPersistence.resetForTest()
        val dir = tempFolder.newFolder("proc-death-and-reset")
        val file = File(dir, "raavu-settings.json")
        file.writeText("""{"kind":"raavu-android-settings","schema":1,"privacyMode":false}""")

        // Round 3 Point 1 (Codex #1):
        // Case A: Privacy-ON was WAITING when state was saved (privacyUnsettled=true, failuresJson="[]"),
        // write failed (disk still says privacyMode:false), and process died -> restore MUST cover
        // Frame 1 and offer "Try again" / "Leave it off" with a plain Privacy-mode message!
        assertFalse(SettingsPersistence.effectiveInitialPrivacyMode(dir))
        val proc1 = SettingsPersistence.currentProcessId()
        SettingsPersistence.simulateProcessDeathForTest()
        val proc2 = SettingsPersistence.currentProcessId()
        assertTrue("Process death must mint a new processId", proc1 != proc2)
        SettingsPersistence.restoreAfterProcessDeath(
            storageDir = dir,
            privacyUnsettled = true,
            failuresJson = "[]"
        )
        assertTrue(SettingsPersistence.isPrivacyActivationFailed())
        assertTrue(
            "Restored unsettled Privacy-ON must keep Frame 1 covered even when file says false",
            SettingsPersistence.effectiveInitialPrivacyMode(dir)
        )
        val unsettledState = SettingsPersistence.currentState()
        assertTrue(unsettledState.displayMessage?.contains("Privacy mode couldn't be saved") == true)
        assertEquals(1, unsettledState.openFailures.size)

        // Case B: Privacy-ON was WAITING when state was saved, write SUCCEEDED (disk now explicitly
        // says privacyMode:true), and process died -> restore MUST settle Privacy with NO error bar!
        file.writeText("""{"kind":"raavu-android-settings","schema":1,"privacyMode":true}""")
        SettingsPersistence.simulateProcessDeathForTest()
        SettingsPersistence.restoreAfterProcessDeath(
            storageDir = dir,
            privacyUnsettled = true,
            failuresJson = "[]"
        )
        assertFalse("Explicit privacyMode:true on disk settles pending Privacy request", SettingsPersistence.isPrivacyActivationFailed())
        assertTrue(SettingsPersistence.currentState().openFailures.isEmpty())
        assertTrue("Disk privacyMode:true still covers Frame 1", SettingsPersistence.effectiveInitialPrivacyMode(dir))

        // Restore a real failure for the reset test below.
        file.writeText("""{"kind":"raavu-android-settings","schema":1,"privacyMode":false}""")
        val encodedPrivacyFail = SettingsPersistence.encodeFailuresJson(
            listOf(
                SettingsPersistence.OpenFailure(
                    kind = SettingsPersistence.ChangeKind.PRIVACY_ON,
                    code = "settings_damaged_reset_required",
                    message = "Privacy mode couldn't be saved.",
                    offersReset = true,
                    seq = 1L
                )
            )
        )
        SettingsPersistence.simulateProcessDeathForTest()
        SettingsPersistence.restoreAfterProcessDeath(
            storageDir = dir,
            privacyUnsettled = true,
            failuresJson = encodedPrivacyFail
        )
        assertTrue(SettingsPersistence.isPrivacyActivationFailed())
        assertEquals("Privacy mode couldn't be saved.", SettingsPersistence.currentState().displayMessage)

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
                "backups": {
                    "title": "Your backups", "hasFolder": false, "folderUri": null, "folderName": null,
                    "folderLabel": "Folder", "lastBackupLabel": "Last backup", "lastBackupText": "Not yet",
                    "databaseBytes": 0, "canBackUp": true, "hasRingData": true,
                    "chooseFolderLabel": "Choose a folder for backups", "chooseAnotherLabel": "Choose another folder",
                    "backUpNowLabel": "Back up now", "savingLabel": "Saving a backup…", "stopLabel": "Stop backups",
                    "stopTitle": "Stop backups?", "stopMessage": "Copies stay there.", "stopConfirmLabel": "Stop backups", "stopCancelLabel": "Cancel",
                    "alertTitle": "Keep backups in a folder?", "alertMessage": "Copies are locked.", "alertChooseLabel": "Choose a folder", "alertCancelLabel": "Cancel",
                    "footer": "Footer", "passwordCreateTitle": "Choose a backup password", "passwordCreateBody": "Keep it safe.",
                    "passwordLabel": "Backup password", "passwordConfirmLabel": "Enter the password again",
                    "passwordSaveButton": "Save password and back up", "passwordTooShort": "Too short.", "passwordMismatch": "Mismatch.", "passwordSaveFailed": "Failed.",
                    "passwordReenterTitle": "Enter again", "passwordReenterBody": "Reenter.", "passwordReenterButton": "Unlock", "passwordReenterWrong": "Wrong.", "passwordUseNewButton": "New",
                    "restoreButtonTitle": "Restore from a backup", "restoreWorkingLabel": "Restoring…",
                    "restoreConfirmTitle": "Restore?", "restoreConfirmMessage": "Adds missing history.", "restoreConfirmChooseLabel": "Choose a backup file", "restoreConfirmCancelLabel": "Cancel",
                    "restoreUnlockReason": "Confirm restore.", "restoreNoScreenLockNote": "No screen lock.", "restoreNotConfirmed": "Not confirmed.",
                    "restorePasswordTitle": "Password", "restorePasswordBody": "Enter password.", "restorePasswordButton": "Restore", "restoreCopyFailed": "Copy failed."
                },
                "deleteAll": {
                    "title": "Delete all my data", "intro": "Deletes everything on this phone.",
                    "staysHeader": "What this doesn't delete", "stays": [],
                    "buttonLabel": "Delete all my data", "confirmTitle": "Delete all your data?", "confirmMessage": "Can't be undone.",
                    "confirmButtonLabel": "Delete everything", "cancelLabel": "Cancel",
                    "unlockReason": "Confirm delete.", "noScreenLockNote": "No screen lock.", "workingLabel": "Deleting…"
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
                resetHeldMoment = false,
                changeKind = SettingsPersistence.ChangeKind.COMPACT_DASHBOARD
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
            assertTrue("Successful Start fresh must clear all earlier joined failures", delivered[0].persistenceState.openFailures.isEmpty())
            assertTrue(SettingsPersistence.currentState().openFailures.isEmpty())
            assertFalse(SettingsPersistence.isPrivacyActivationFailed())
            assertFalse(SettingsPersistence.effectiveInitialPrivacyMode(dir))

            // Now verify a failure arriving AFTER a successful reset in the same burst stays,
            // containing ONLY the post-reset failure (not any pre-reset failures)!
            delivered.clear()
            latch = CountDownLatch(1)
            SettingsPersistence.restoreAfterProcessDeath(
                storageDir = dir,
                privacyUnsettled = true,
                failuresJson = SettingsPersistence.encodeFailuresJson(
                    listOf(
                        SettingsPersistence.OpenFailure(
                            kind = SettingsPersistence.ChangeKind.PRIVACY_ON,
                            code = "settings_damaged_reset_required",
                            message = "Old pre-reset error.",
                            offersReset = true,
                            seq = 1L
                        )
                    )
                )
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
                resetHeldMoment = false,
                changeKind = SettingsPersistence.ChangeKind.HIDE_STRESS
            ) {
                EngineResult.Failure(EngineError("settings_save_failed", "Post-reset edit failed."))
            }
            gate2.countDown()
            assertTrue(latch.await(5, TimeUnit.SECONDS))
            val postState = delivered[0].persistenceState
            assertEquals("Post-reset failure must stay", 1, postState.openFailures.size)
            assertEquals("Post-reset edit failed.", postState.displayMessage)
            assertFalse(postState.displayMessage!!.contains("Old pre-reset error."))
            assertFalse(postState.privacyActivationFailed)
        } finally {
            SettingsPersistence.removeListener(listener)
            SettingsPersistence.resetForTest()
        }
    }

    @Test
    fun formatPrivacyActivationFailureMessageSaysNotSavedOnlyOnce() {
        val newer = SettingsPersistence.formatPrivacyActivationFailureMessage(
            "Your settings were saved by a newer version of Raavu (version 99), so that change wasn't saved."
        )
        assertEquals(
            "Your settings were saved by a newer version of Raavu (version 99), so Privacy mode couldn't be saved.",
            newer
        )
        assertFalse(newer.contains("that change wasn't saved", ignoreCase = true))

        val damaged = SettingsPersistence.formatPrivacyActivationFailureMessage(
            "Earlier settings couldn't be read, so that change wasn't saved. Start with fresh settings first."
        )
        assertEquals(
            "Earlier settings couldn't be read, so Privacy mode couldn't be saved. Start with fresh settings first.",
            damaged
        )
        assertFalse(damaged.contains("that change wasn't saved", ignoreCase = true))

        val unreadable = SettingsPersistence.formatPrivacyActivationFailureMessage(
            "Raavu couldn't open its settings file, so that change wasn't saved."
        )
        assertEquals(
            "Raavu couldn't open its settings file, so Privacy mode couldn't be saved.",
            unreadable
        )

        val noRoom = SettingsPersistence.formatPrivacyActivationFailureMessage(
            "Raavu couldn't keep a copy of the earlier settings file, so nothing was changed."
        )
        assertEquals(
            "Raavu couldn't keep a copy of the earlier settings file, so Privacy mode couldn't be saved.",
            noRoom
        )

        val fallback = SettingsPersistence.formatPrivacyActivationFailureMessage(
            "That change couldn't be saved. Try again."
        )
        assertEquals("Privacy mode couldn't be saved. Try again.", fallback)

        val plainReason = SettingsPersistence.formatPrivacyActivationFailureMessage(
            "Earlier settings couldn't be read."
        )
        assertEquals("Privacy mode couldn't be saved. Earlier settings couldn't be read.", plainReason)
    }
}
