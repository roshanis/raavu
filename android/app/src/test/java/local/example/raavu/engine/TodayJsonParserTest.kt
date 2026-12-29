package local.example.raavu.engine

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class TodayJsonParserTest {
    @Test
    fun parsesCardFoldResultEnvelope() {
        val json = """
            {"ok":true,"data":{"cardKey":"Readiness","isOpen":true,"openCards":["Readiness","night"]}}
        """.trimIndent()
        val parsed = TodayJsonParser.parseCardFold(json)
        assertTrue(parsed is EngineResult.Success)
        val data = (parsed as EngineResult.Success).data
        assertEquals("Readiness", data.cardKey)
        assertTrue(data.isOpen)
        assertEquals(listOf("Readiness", "night"), data.openCards)
    }

    @Test
    fun parsesFullTodayPageSnapshotWithMomentsChartsAndExplainers() {
        val json = """
            {
              "ok": true,
              "data": {
                "snapshotGeneration": 12,
                "emptyState": null,
                "emptyTitle": null,
                "emptyMessage": null,
                "emptyDetail": null,
                "emptySpinning": false,
                "emptyActionLabel": null,
                "sqliteVersion": "3.55.0",
                "calibrating": false,
                "readinessNights": 14,
                "use24HourClock": true,
                "momentSleepNeedMinutes": 480,
                "todayIso": "2026-11-16",
                "selectedIso": "2026-11-16",
                "selectedLongDay": "Mon, Nov 16",
                "isToday": true,
                "hasData": true,
                "availableDays": [
                  {"iso": "2026-11-15", "title": "Yesterday", "longDay": "Sun 15 Nov"},
                  {"iso": "2026-11-16", "title": "Today", "longDay": "Mon 16 Nov"}
                ],
                "headerTitle": "Good morning",
                "barTitle": "Today",
                "headerSubtitle": "Mon 16 Nov · synced 07:42",
                "canJumpToToday": false,
                "moment": "morning",
                "nightPageDefault": false,
                "momentSymbol": "sunrise",
                "momentGlow": "morning",
                "showUpdating": false,
                "syncProblemText": null,
                "heroFolds": false,
                "morningFoldTitle": "This morning",
                "morningFoldLine": "Readiness 99 · Sleep 97",
                "backToNightLabel": "Back to Good night",
                "slots": [
                  {
                    "key": "hero",
                    "title": "hero",
                    "foldable": false,
                    "isOpen": true,
                    "foldedSummary": null,
                    "foldedSpoken": null,
                    "showLessLabel": "Show less",
                    "openHint": "Opens the card."
                  },
                  {
                    "key": "night",
                    "title": "Last night",
                    "foldable": true,
                    "isOpen": true,
                    "foldedSummary": null,
                    "foldedSpoken": "Last night, folded",
                    "showLessLabel": "Show less",
                    "openHint": "Opens the card."
                  }
                ],
                "hero": {
                  "heading": "Today",
                  "scores": [
                    {
                      "title": "Readiness",
                      "score": 99,
                      "displayValue": "99",
                      "colorKey": "readiness",
                      "band": "Good",
                      "bandKind": "good",
                      "inProgress": false,
                      "stepsSoFarText": null,
                      "stepsSoFarCaption": null,
                      "leadLine": "Compared with you: 3 above your usual",
                      "shortUsualLine": "3 above usual",
                      "explainerId": "readiness",
                      "explainerCurrent": "Today: 99 out of 100 · Good",
                      "comparisonLines": ["Yesterday: 96", "7-day average: 95"],
                      "spokenLabel": "Readiness 99, Good"
                    }
                  ],
                  "ambientMood": "warm",
                  "isPersonalBest": true,
                  "personalBestLine": "Your highest Readiness in 4 weeks",
                  "dayLine": "You slept 20 minutes longer than your usual.",
                  "leadPoints": {
                    "title": "Readiness",
                    "colorKey": "readiness",
                    "score": 99,
                    "totalLine": "99 of 100 points",
                    "summary": "The missing point came from previous night.",
                    "usualDetail": "Your usual is 96.",
                    "notComparedDetail": null,
                    "insight": "Good to go.",
                    "footer": "For general wellness only. Not a medical device.",
                    "rows": [
                      {
                        "name": "sleep",
                        "label": "Previous night",
                        "value": 97,
                        "available": 25,
                        "earned": 24,
                        "line": "24 of 25 points",
                        "spoken": "Previous night, 24 of 25 points"
                      }
                    ]
                  },
                  "vitalsStrip": [],
                  "noteFirstSentence": "Good sleep last night.",
                  "noteFullText": "Good sleep last night. Ready for a full day.",
                  "noteAuthor": "From this phone",
                  "calibratingShort": null,
                  "calibratingFull": null,
                  "spokenLabel": "Today. Readiness 99, good."
                },
                "stepsNow": {
                  "title": "Steps so far",
                  "stepsValue": "5,072",
                  "hasReadToday": true,
                  "paceLine": "Usually 4,600 by 14:00",
                  "trackLine": "At your usual pace, about 9,100 by tonight.",
                  "emptyPaceLine": null,
                  "readLine": "Steps read at 13:30",
                  "activeHoursText": "8",
                  "activeHoursLabel": "hours with movement",
                  "ribbon": null
                },
                "yourDay": {
                  "title": "Your day",
                  "hasReadToday": true,
                  "stepsValue": "8,745",
                  "stepsUnit": "steps",
                  "emptyLine": null,
                  "paceLine": "Usually 8,200 by 19:00",
                  "activeHoursText": "15",
                  "activeHoursLabel": "hours with movement",
                  "activityValue": "…",
                  "activityLabel": "Activity, in progress",
                  "activityInProgress": true
                },
                "tonight": null,
                "tonightBattery": null,
                "nightPage": null,
                "nudges": [],
                "drift": {
                  "title": "Your last few nights",
                  "headline": "Two signals off for 4 nights.",
                  "whatChangedTitle": "What changed",
                  "signals": ["Resting heart rate up"],
                  "comparisonNote": "Compared with your own usual from the 4 weeks before. Not a medical device.",
                  "doctorLine": null,
                  "spoken": "Two signals off for 4 nights."
                },
                "scoreCards": {},
                "lastNight": null,
                "vitals": null,
                "activity": {
                  "title": "Activity",
                  "hasSteps": true,
                  "isWellPast": false,
                  "targetLine": "Heart rate raised for 40 m. Steady day target: 9,000 steps.",
                  "emptyMessage": "No step data for this day."
                },
                "throughTheDay": null,
                "explainers": {
                  "readiness": {
                    "id": "readiness",
                    "title": "Readiness",
                    "colorKey": "readiness",
                    "sections": [
                      {
                        "heading": "What it is",
                        "lines": [{"text": "A score from 0 to 100.", "isBullet": false}]
                      }
                    ],
                    "footer": "For general wellness only. Not a medical device."
                  }
                },
                "footerLines": [
                  "Scores are simple documented estimates.",
                  "For general wellness only. Not a medical device."
                ]
              }
            }
        """.trimIndent()

        val parsed = TodayJsonParser.parseTodayPage(json)
        assertTrue("Expected success: $parsed", parsed is EngineResult.Success)
        val snap = (parsed as EngineResult.Success).data
        assertEquals(12L, snap.snapshotGeneration)
        assertNull(snap.emptyState)
        assertEquals("Good morning", snap.headerTitle)
        assertEquals("morning", snap.moment)
        assertEquals(2, snap.availableDays.size)
        assertEquals(14, snap.readinessNights)
        assertEquals(14, snap.toDayScores().nights)
        assertEquals(2, snap.slots.size)
        assertNotNull(snap.hero)
        assertEquals(99, snap.hero!!.scores[0].score)
        assertEquals("99 of 100 points", snap.hero!!.leadPoints!!.totalLine)
        assertEquals("For general wellness only. Not a medical device.", snap.hero!!.leadPoints!!.footer)
        assertEquals("Readiness 99, Good", snap.hero!!.scores[0].spokenLabel)
        assertEquals("Mon, Nov 16", snap.selectedLongDay)
        assertEquals(480, snap.momentSleepNeedMinutes)
        assertEquals("3.55.0", snap.sqliteVersion)
        assertEquals("8", snap.stepsNow?.activeHoursText)
        assertEquals("hours with movement", snap.stepsNow?.activeHoursLabel)
        assertEquals("steps", snap.yourDay?.stepsUnit)
        assertEquals("…", snap.yourDay?.activityValue)
        assertEquals("Activity, in progress", snap.yourDay?.activityLabel)
        assertEquals("Your last few nights", snap.drift?.title)
        assertEquals("What changed", snap.drift?.whatChangedTitle)
        assertEquals("Heart rate raised for 40 m. Steady day target: 9,000 steps.", snap.activity?.targetLine)
        assertEquals(1, snap.explainers.size)
        assertEquals("Readiness", snap.explainers["readiness"]?.title)
        assertFalse(snap.nightPageDefault)

        // A page without an Activity card, as on a day with nothing to show.
        val without = TodayJsonParser.parseTodayPage(json.replace(Regex("\"activity\": \\{[^}]*\\}"), "\"activity\": null"))
        assertTrue("Expected success: $without", without is EngineResult.Success)
        assertNull((without as EngineResult.Success).data.activity)
    }

    @Test
    fun parsesEmptyStateAndRejectsMalformedJson() {
        val errJson = """{"ok":false,"error":{"code":"invalid_timezone","message":"Bad timezone"}}"""
        val err = TodayJsonParser.parseTodayPage(errJson)
        assertTrue(err is EngineResult.Failure)
        assertEquals("invalid_timezone", (err as EngineResult.Failure).error.code)

        val bad = TodayJsonParser.parseTodayPage("{broken")
        assertTrue(bad is EngineResult.Failure)
        assertEquals("invalid_json", (bad as EngineResult.Failure).error.code)
    }
}
