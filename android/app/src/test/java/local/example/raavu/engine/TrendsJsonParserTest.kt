package local.example.raavu.engine

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class TrendsJsonParserTest {
    @Test
    fun parsesMarkWeekSeenEnvelope() {
        val json = """{"ok":true,"data":{"weekEnd":"2026-11-15","saved":true}}"""
        val res = TrendsJsonParser.parseMarkWeekSeen(json)
        assertTrue(res is EngineResult.Success)
        val data = (res as EngineResult.Success).data
        assertEquals("2026-11-15", data.weekEnd)
        assertTrue(data.saved)
    }

    @Test
    fun parsesFullTrendsPageSnapshotWithWeekReviewChartsWeekendCoverageAndBattery() {
        val json = """
            {
              "ok": true,
              "data": {
                "snapshotGeneration": 9,
                "emptyState": null,
                "emptyTitle": null,
                "emptyMessage": null,
                "emptyDetail": null,
                "emptySpinning": false,
                "todayIso": "2026-11-16",
                "rangeDays": 7,
                "hasData": true,
                "headerTitle": "Trends",
                "headerSubtitle": "The last 7 days with data",
                "showUpdating": false,
                "syncProblemText": null,
                "weekReview": {
                  "title": "Last week",
                  "rangeLabel": "Nov 9–Nov 15",
                  "weekStart": "2026-11-09",
                  "weekEnd": "2026-11-15",
                  "settled": true,
                  "enoughDays": true,
                  "waitingText": "Last week's summary appears after the next sync, once Sunday's steps are in.",
                  "notEnoughText": "The ring recorded 7 of 7 days last week. A summary needs at least 4.",
                  "headline": "A steady week: Readiness, Sleep and Activity stayed close to the 4 weeks before.",
                  "mainRows": [
                    {"id": "readiness", "title": "Readiness", "value": "88", "caption": "About the same.", "spoken": "Readiness, 88. About the same."}
                  ],
                  "moreTitle": "More about last week",
                  "moreRows": [
                    {"id": "asleep", "title": "Time asleep", "value": "7 h 15 m", "caption": "From stages.", "spoken": "Time asleep, 7 h 15 m."}
                  ],
                  "coverage": "Based on 7 of 7 days with data.",
                  "caption": "Each number is an average.",
                  "shouldMarkSeen": true
                },
                "dayLabels": ["10 Nov", "11 Nov"],
                "scores": {
                  "title": "Scores",
                  "allEmpty": false,
                  "emptyMessage": "No scores in these days.",
                  "rows": [
                    {
                      "title": "Activity",
                      "colorKey": "activity",
                      "explainerId": "activity",
                      "showsXAxis": true,
                      "inProgress": true,
                      "points": [{"dayIndex": 0, "label": "10 Nov", "value": 82.0, "segment": 0}],
                      "todayDotIndex": 1,
                      "todayDotValue": 35.0,
                      "yMin": 30.0,
                      "yMax": 104.0,
                      "yTicks": [{"position": 30.0, "label": "30"}, {"position": 100.0, "label": "100"}],
                      "defaultValueText": "35 so far",
                      "scrubValueTexts": ["10 Nov · 82", "11 Nov · 35 so far"],
                      "emptyMessage": "No scores in these days.",
                      "spokenLabel": "Activity over 2 days",
                      "spokenSummary": "Lowest 82, highest 82, latest 82. Today 35 so far."
                    }
                  ],
                  "caption": "Scores caption"
                },
                "recovery": [
                  {
                    "title": "Resting heart rate",
                    "colorKey": "heart_rate",
                    "explainerId": "resting-heart-rate",
                    "points": [{"dayIndex": 0, "label": "10 Nov", "value": 54.0, "segment": 0}],
                    "bands": [{"dayIndex": 0, "label": "10 Nov", "low": 52.0, "high": 56.0, "segment": 0}],
                    "yMin": 45.0,
                    "yMax": 65.0,
                    "yTicks": [{"position": 45.0, "label": "45"}, {"position": 55.0, "label": "55"}, {"position": 65.0, "label": "65"}],
                    "defaultValueText": "10 Nov · 54 bpm",
                    "scrubValueTexts": ["10 Nov · 54 bpm", "11 Nov · no data"],
                    "caption": "RHR caption",
                    "emptyMessage": "No data in these days.",
                    "spokenLabel": "Resting heart rate over 2 days",
                    "spokenSummary": "Lowest 54 bpm, highest 54 bpm, latest 54 bpm"
                  }
                ],
                "stress": {
                  "title": "Stress",
                  "colorKey": "stress",
                  "explainerId": "stress",
                  "points": [{"dayIndex": 0, "label": "10 Nov", "value": 30.0, "segment": 0}],
                  "bands": [],
                  "yMin": 0.0,
                  "yMax": 100.0,
                  "yTicks": [{"position": 0.0, "label": "0"}, {"position": 50.0, "label": "50"}, {"position": 100.0, "label": "100"}],
                  "defaultValueText": "10 Nov · 30",
                  "scrubValueTexts": ["10 Nov · 30", "11 Nov · no data"],
                  "caption": "Stress caption",
                  "emptyMessage": "No data in these days.",
                  "spokenLabel": "Stress over 2 days",
                  "spokenSummary": "Lowest 30, highest 30, latest 30"
                },
                "steps": {
                  "title": "Steps",
                  "explainerId": "steps-calories",
                  "bars": [
                    {"dayIndex": 0, "label": "10 Nov", "steps": 9200, "faded": false},
                    {"dayIndex": 1, "label": "11 Nov", "steps": 1400, "faded": true}
                  ],
                  "goalSteps": 10000.0,
                  "yMax": 10000.0,
                  "yTicks": [{"position": 0.0, "label": "0"}, {"position": 5000.0, "label": "5k"}, {"position": 10000.0, "label": "10k"}],
                  "defaultValueText": "1,400 so far",
                  "scrubValueTexts": ["10 Nov · 9,200", "11 Nov · 1,400 so far"],
                  "caption": "Steps caption",
                  "emptyMessage": "No steps in these days.",
                  "spokenLabel": "Steps over 2 days",
                  "spokenSummary": "Lowest 9,200 steps, highest 9,200 steps, latest 9,200 steps. Today 1,400 steps so far."
                },
                "weekendSleep": {
                  "title": "Weekdays vs weekends",
                  "summaryLine": "On weekends you sleep 35 m longer than on weekdays.",
                  "weekdayBedtime": "23:10",
                  "weekendBedtime": "23:45",
                  "weekdayWake": "06:45",
                  "weekendWake": "07:55",
                  "durationLabel": "Time asleep",
                  "weekdayDuration": "7 h 05 m",
                  "weekendDuration": "7 h 40 m",
                  "caption": "From 20 weekday nights and 8 weekend nights in the last 30 days."
                },
                "dataCoverage": {
                  "title": "Data coverage",
                  "summaryLine": "34 of 35 readings recorded over the last 7 days (97%).",
                  "dayHeaders": [{"iso": "2026-11-16", "weekdayShort": "Mon"}],
                  "rows": [
                    {
                      "metricLabel": "Sleep",
                      "cells": [
                        {
                          "id": "sleep-2026-11-16",
                          "state": "recorded",
                          "accessibilityLabel": "Sleep, Mon, recorded",
                          "explanation": "Sleep on 16 Nov: 7 h 40 m in bed recorded."
                        }
                      ]
                    }
                  ],
                  "defaultCaption": "Tap any dot to see what was recorded on that day."
                },
                "ringBattery": {
                  "hasReadings": true,
                  "emptyMessage": "No battery readings yet.",
                  "levelLabel": "Level at 08:00",
                  "levelValue": "78",
                  "levelUnit": "%",
                  "batterySymbol": "battery.75percent",
                  "drainLabel": "Drain",
                  "drainValue": "0.8",
                  "drainUnit": "%/h",
                  "timeLeftLabel": "Time left",
                  "timeLeftValue": "4.1",
                  "timeLeftUnit": "days",
                  "projectionLine": "About 4.1 days left at the recent rate of 0.8% an hour (an estimate from the last 48 hours).",
                  "warn": false,
                  "chargeSoonLabel": "Charge soon",
                  "lastSyncedText": "Synced 8:00 AM"
                },
                "explainers": {},
                "footerLines": [
                  "These are estimates from a consumer ring.",
                  "For general wellness only. Not a medical device."
                ]
              }
            }
        """.trimIndent()

        val parsed = TrendsJsonParser.parseTrendsPage(json)
        assertTrue("Expected Trends parse success: $parsed", parsed is EngineResult.Success)
        val snap = (parsed as EngineResult.Success).data
        assertEquals(9L, snap.snapshotGeneration)
        assertNull(snap.emptyState)
        assertEquals(7, snap.rangeDays)
        assertEquals("Trends", snap.headerTitle)
        assertEquals("2026-11-15", snap.weekReview?.weekEnd)
        assertEquals(true, snap.weekReview?.shouldMarkSeen)
        assertEquals(1, snap.scores?.rows?.size)
        assertEquals(35.0, snap.scores?.rows?.first()?.todayDotValue!!, 0.001)
        assertEquals("35 so far", snap.scores?.rows?.first()?.defaultValueText)
        assertEquals(1, snap.recovery.size)
        assertEquals(52.0, snap.recovery.first().bands.first().low, 0.001)
        assertEquals(10000.0, snap.steps?.goalSteps!!, 0.001)
        assertEquals(true, snap.steps?.bars?.last()?.faded)
        assertEquals("Time asleep", snap.weekendSleep?.durationLabel)
        assertEquals("recorded", snap.dataCoverage?.rows?.first()?.cells?.first()?.state)
        assertEquals("78", snap.ringBattery?.levelValue)
        assertEquals("4.1", snap.ringBattery?.timeLeftValue)
        assertEquals("Synced 8:00 AM", snap.ringBattery?.lastSyncedText)
        assertFalse(snap.ringBattery?.warn == true)
    }

    @Test
    fun parsesRingStatusNewPart3bFields() {
        val json = """
            {
              "ok": true,
              "data": {
                "revision": 7,
                "hasRing": true,
                "ringName": "R09 Test",
                "pairedToThisPhone": true,
                "isFinding": false,
                "isSyncing": false,
                "searched": false,
                "tapYourRingText": "Tap only your own ring.",
                "candidates": [
                  {
                    "peripheralID": "11111111-1111-1111-1111-111111111111",
                    "displayName": "R09 Test",
                    "rssi": -55,
                    "pairedToThisPhone": true,
                    "subtitle": "Paired to this phone · the ring you chose before",
                    "isChosenRing": true,
                    "needsConfirmation": false,
                    "mustBeAlone": false,
                    "looksTheSameNote": null,
                    "modelNote": null
                  }
                ],
                "loggingPrefs": {"hrIntervalMinutes": 10, "spo2Enabled": false, "stressEnabled": true},
                "hasData": true,
                "dataGeneration": 2,
                "pretendRingEnabled": false,
                "canSync": true,
                "showsSyncProblem": false,
                "pairedToThisPhoneText": "Paired to this phone",
                "sameNamesNote": null,
                "lastSyncedText": "Synced 07:42",
                "readingsReceivedText": "1,240",
                "loggingButtonLabel": "Apply logging settings to ring",
                "loggingNotReadText": "Not read yet. Sync now to see it.",
                "loggingConfirmTitle": "Update ring logging settings?",
                "loggingConfirmMessage": "Your ring will record heart rate every 10 minutes.",
                "loggingIntervalLabel": "10 min (Sharper)",
                "loggingIntervalDescription": "Every 10 min gives sharper overnight heart rate curves.",
                "loggingIntervalChoices": [
                  {"minutes": 5, "label": "5 min (Detailed)", "description": "Detailed"},
                  {"minutes": 10, "label": "10 min (Sharper)", "description": "Sharper"}
                ],
                "loggingSettingsNote": "HRV and skin temperature stay on.",
                "footerText": "Raavu syncs with the ring paired to this phone."
              }
            }
        """.trimIndent()
        val parsed = EngineJsonParser.parseSyncStatus(json)
        assertTrue("Expected SyncStatus parse success: $parsed", parsed is EngineResult.Success)
        val st = (parsed as EngineResult.Success).data
        assertTrue(st.canSync)
        assertEquals("Paired to this phone", st.pairedToThisPhoneText)
        assertEquals("Synced 07:42", st.lastSyncedText)
        assertEquals("1,240", st.readingsReceivedText)
        assertEquals("Apply logging settings to ring", st.loggingButtonLabel)
        assertEquals(2, st.loggingIntervalChoices.size)
        assertEquals(10, st.loggingIntervalChoices[1].minutes)
        assertFalse(st.footerText.contains("iPhone"))
    }
}
