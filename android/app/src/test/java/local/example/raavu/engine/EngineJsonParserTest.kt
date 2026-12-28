package local.example.raavu.engine

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class EngineJsonParserTest {
    @Test
    fun parsesEngineInfoSuccessEnvelope() {
        val json = """
            {"ok":true,"data":{"engineVersion":"0.7.5-part3a","sqliteVersion":"3.55.0","sampleDataEnabled":true}}
        """.trimIndent()
        val result = EngineJsonParser.parseEngineInfo(json)
        assertTrue(result is EngineResult.Success)
        val info = (result as EngineResult.Success).data
        assertEquals("0.7.5-part3a", info.engineVersion)
        assertEquals("3.55.0", info.sqliteVersion)
        assertTrue(info.sampleDataEnabled)
    }

    @Test
    fun parsesSyncStatusEnvelopeWithCandidatesProgressAndWording() {
        val json = """
            {
              "ok": true,
              "data": {
                "revision": 7,
                "hasRing": true,
                "ringName": "R09 pretend (works)",
                "pairedToThisPhone": false,
                "isFinding": false,
                "connectingToName": null,
                "connectingMessage": null,
                "isSyncing": true,
                "syncFraction": 0.42,
                "syncStageLabel": "Reading sleep…",
                "syncProblemCode": null,
                "syncProblemText": null,
                "searched": true,
                "nothingFoundText": null,
                "tapYourRingText": "Tap only your own ring.",
                "candidates": [
                  {
                    "peripheralID": "00000000-0000-4000-8000-000000000101",
                    "displayName": "R09 pretend (works)",
                    "rssi": -50,
                    "pairedToThisPhone": false,
                    "subtitle": "The ring you chose before",
                    "isChosenRing": true,
                    "needsConfirmation": false,
                    "mustBeAlone": false
                  }
                ],
                "confirmingPeripheralID": null,
                "confirmTitle": null,
                "confirmMessage": null,
                "confirmActionLabel": null,
                "choiceMessage": null,
                "message": null,
                "lastSync": {
                  "atUnixSeconds": 1794841200.0,
                  "battery": 84,
                  "batteryAtUnixSeconds": 1794841200.0,
                  "rows": 312
                },
                "loggingSummary": "Heart rate every 30 min · SpO2 on · Stress on · HRV on · Temperature on",
                "loggingIsOn": true,
                "loggingPrefs": {
                  "hrIntervalMinutes": 30,
                  "spo2Enabled": true,
                  "stressEnabled": true
                },
                "hasData": true,
                "dataGeneration": 2,
                "pretendRingEnabled": true
              }
            }
        """.trimIndent()
        val parsed = EngineJsonParser.parseSyncStatus(json)
        assertTrue("Expected SyncStatus success: $parsed", parsed is EngineResult.Success)
        val status = (parsed as EngineResult.Success).data
        assertEquals(7L, status.revision)
        assertTrue(status.hasRing)
        assertEquals("R09 pretend (works)", status.ringName)
        assertTrue(status.isSyncing)
        assertEquals(0.42, status.syncFraction!!, 0.0001)
        assertEquals("Reading sleep…", status.syncStageLabel)
        assertEquals(1, status.candidates.size)
        assertEquals("R09 pretend (works)", status.candidates[0].displayName)
        assertEquals(84, status.lastSync?.battery)
        assertEquals(312, status.lastSync?.rows)
        assertEquals(30, status.loggingPrefs.hrIntervalMinutes)
        assertEquals(2, status.dataGeneration)
        assertTrue(status.pretendRingEnabled)
    }

    @Test
    fun parsesDayScoresIncludingNullScoresAndNonBreakingSpaces() {
        val fullJson = """
            {
              "ok": true,
              "data": {
                "day": "2026-11-16",
                "hasData": true,
                "sleep": 97,
                "readiness": 99,
                "activity": 92,
                "sleepInsight": "6\u00A0h\u00A050\u00A0m asleep. Solid on every contributor.",
                "readinessInsight": "Good to go. Weakest contributor: previous night's sleep (97).",
                "activityInsight": "8,745 steps. The Activity score's steps part is full at 10,000.",
                "calibrating": false,
                "nights": 14,
                "sqliteVersion": "3.55.0"
              }
            }
        """.trimIndent()
        val full = EngineJsonParser.parseDayScores(fullJson)
        assertTrue(full is EngineResult.Success)
        val scores = (full as EngineResult.Success).data
        assertEquals("2026-11-16", scores.day)
        assertTrue(scores.hasData)
        assertEquals(97, scores.sleep)
        assertEquals(99, scores.readiness)
        assertEquals(92, scores.activity)
        assertEquals("6\u00A0h\u00A050\u00A0m asleep. Solid on every contributor.", scores.sleepInsight)
        assertFalse(scores.calibrating)
        assertEquals(14, scores.nights)

        val emptyJson = """
            {
              "ok": true,
              "data": {
                "day": "2026-11-16",
                "hasData": false,
                "sleep": null,
                "readiness": null,
                "activity": null,
                "sleepInsight": "No sleep recorded.",
                "readinessInsight": "No overnight readings.",
                "activityInsight": "No step data.",
                "calibrating": true,
                "nights": 0,
                "sqliteVersion": "3.55.0"
              }
            }
        """.trimIndent()
        val empty = EngineJsonParser.parseDayScores(emptyJson)
        assertTrue(empty is EngineResult.Success)
        val emptyData = (empty as EngineResult.Success).data
        assertFalse(emptyData.hasData)
        assertNull(emptyData.sleep)
        assertNull(emptyData.readiness)
        assertNull(emptyData.activity)
        assertTrue(emptyData.calibrating)
    }

    @Test
    fun parsesRuntimeProbeAndSampleSeed() {
        val probeJson = """
            {
              "ok": true,
              "data": {
                "sqliteVersion": "3.55.0",
                "timeZoneIdentifier": "America/Chicago",
                "timeZoneOffsetSeconds": -21600,
                "temporaryDirectoryWritable": true,
                "storageDirectoryWritable": true,
                "userDefaultsRoundTrip": true,
                "userDefaultsSawPriorSentinel": false,
                "backgroundTaskCompleted": true,
                "backgroundRanOffCallerThread": true,
                "swiftConcurrencyActorCompleted": true,
                "swiftConcurrencyRanOffCallerThread": true
              }
            }
        """.trimIndent()
        val probe = EngineJsonParser.parseRuntimeProbe(probeJson)
        assertTrue(probe is EngineResult.Success)
        val p = (probe as EngineResult.Success).data
        assertEquals("3.55.0", p.sqliteVersion)
        assertEquals("America/Chicago", p.timeZoneIdentifier)
        assertEquals(-21600, p.timeZoneOffsetSeconds)
        assertTrue(p.temporaryDirectoryWritable)
        assertTrue(p.storageDirectoryWritable)
        assertTrue(p.userDefaultsRoundTrip)
        assertFalse(p.userDefaultsSawPriorSentinel)
        assertTrue(p.backgroundTaskCompleted)
        assertTrue(p.backgroundRanOffCallerThread)
        assertTrue(p.swiftConcurrencyActorCompleted)
        assertTrue(p.swiftConcurrencyRanOffCallerThread)

        val seedJson = """{"ok":true,"data":{"day":"2026-11-16","daysPopulated":30}}"""
        val seed = EngineJsonParser.parseSampleSeed(seedJson)
        assertTrue(seed is EngineResult.Success)
        assertEquals(SampleSeedResult("2026-11-16", 30), (seed as EngineResult.Success).data)
    }

    @Test
    fun parsesErrorEnvelopesAndMalformedJsonAsFailures() {
        val errJson = """{"ok":false,"error":{"code":"invalid_day","message":"Day must use YYYY-MM-DD format."}}"""
        val err = EngineJsonParser.parseDayScores(errJson)
        assertTrue(err is EngineResult.Failure)
        assertEquals(
            EngineError("invalid_day", "Day must use YYYY-MM-DD format."),
            (err as EngineResult.Failure).error
        )

        val empty = EngineJsonParser.parseEngineInfo("   ")
        assertTrue(empty is EngineResult.Failure)
        assertEquals("empty_response", (empty as EngineResult.Failure).error.code)

        val malformed = EngineJsonParser.parseDayScores("{not json")
        assertTrue(malformed is EngineResult.Failure)
        assertEquals("invalid_json", (malformed as EngineResult.Failure).error.code)

        val missingData = EngineJsonParser.parseSampleSeed("""{"ok":true}""")
        assertTrue(missingData is EngineResult.Failure)
        assertEquals("missing_data", (missingData as EngineResult.Failure).error.code)
    }
}
