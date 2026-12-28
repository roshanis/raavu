package local.example.raavu.ui

import local.example.raavu.engine.TodayAxisTick
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Pure JVM tests verifying Point 1 (C7): chart X and Y labels stand at their true plot
 * coordinates (same transform as gridlines & reference lines) and thin dynamically by measured
 * pixel width + gap.
 */
class ChartAxisLayoutTest {
    @Test
    fun intradayAxisPlaces6PmAt75PercentNotMidnightAndThinsWhenCrowded() {
        val ticks = listOf(
            TodayAxisTick(0.0, "00:00"),
            TodayAxisTick(6.0, "06:00"),
            TodayAxisTick(12.0, "12:00"),
            TodayAxisTick(18.0, "18:00")
        )
        // Plenty of room (400px plot, 32px labels, 8px gap): all 4 sit at 0, 100, 200, 300!
        val wide = ChartAxisLayout.placeXTicks(
            ticks = ticks,
            minPos = 0.0,
            maxPos = 24.0,
            plotWidthPx = 400f,
            labelWidthsPx = listOf(32f, 32f, 32f, 32f),
            gapPx = 8f,
            mode = ChartAxisLayout.XAxisMode.INTRADAY_LEADING
        )
        assertEquals(listOf("00:00", "06:00", "12:00", "18:00"), wide.map { it.label })
        assertEquals(0f, wide[0].positionPx, 0.5f)
        assertEquals(100f, wide[1].positionPx, 0.5f)
        assertEquals(200f, wide[2].positionPx, 0.5f)
        assertEquals(300f, wide[3].positionPx, 0.5f) // 75% of 400, NOT stretched to 400!

        // Large text scale (200% -> 80px wide labels on 240px plot): 06:00 would touch 00:00 -> thins to 00:00 & 12:00.
        val crowded = ChartAxisLayout.placeXTicks(
            ticks = ticks,
            minPos = 0.0,
            maxPos = 24.0,
            plotWidthPx = 240f,
            labelWidthsPx = listOf(80f, 80f, 80f, 80f),
            gapPx = 8f,
            mode = ChartAxisLayout.XAxisMode.INTRADAY_LEADING
        )
        assertEquals(listOf("00:00", "12:00"), crowded.map { it.label })
        assertEquals(0f, crowded[0].positionPx, 0.5f)
        assertEquals(120f, crowded[1].positionPx, 0.5f)
    }

    @Test
    fun nightAxisPlacesLabelsAtTrueMinutePositionsAndDropsRightEdgeOverflow() {
        // 7-hour night (420 min) from 23:00 to 06:00: 2-hour lines at 00:00 (60m), 02:00 (180m),
        // 04:00 (300m), 06:00 (420m).
        val ticks = listOf(
            TodayAxisTick(60.0, "00:00"),
            TodayAxisTick(180.0, "02:00"),
            TodayAxisTick(300.0, "04:00"),
            TodayAxisTick(420.0, "06:00")
        )
        val placed = ChartAxisLayout.placeXTicks(
            ticks = ticks,
            minPos = 0.0,
            maxPos = 420.0,
            plotWidthPx = 420f,
            labelWidthsPx = listOf(30f, 30f, 30f, 30f),
            gapPx = 8f,
            mode = ChartAxisLayout.XAxisMode.NIGHT_TRAILING,
            lineLeadPx = 3f
        )
        // 06:00 at x=420 has 0px room to right edge -> dropped; 00:00, 02:00, 04:00 sit at 63, 183, 303!
        assertEquals(listOf("00:00", "02:00", "04:00"), placed.map { it.label })
        assertEquals(63f, placed[0].positionPx, 0.5f)
        assertEquals(183f, placed[1].positionPx, 0.5f)
        assertEquals(303f, placed[2].positionPx, 0.5f)
    }

    @Test
    fun ribbonAxisFollowsTodayMomentSubsetThinningAndEdgeAlignment() {
        val ticks = listOf(
            TodayAxisTick(6.0, "06:00"),
            TodayAxisTick(10.0, "10:00"),
            TodayAxisTick(14.0, "14:00"),
            TodayAxisTick(18.0, "18:00"),
            TodayAxisTick(22.0, "22:00")
        )
        val wide = ChartAxisLayout.placeXTicks(
            ticks = ticks,
            minPos = 6.0,
            maxPos = 22.0,
            plotWidthPx = 400f,
            labelWidthsPx = List(5) { 36f },
            gapPx = 8f,
            mode = ChartAxisLayout.XAxisMode.RIBBON_EDGE_ALIGNED
        )
        assertEquals(listOf("06:00", "10:00", "14:00", "18:00", "22:00"), wide.map { it.label })
        assertEquals(0f, wide.first().positionPx, 0.5f)
        assertEquals(400f - 36f, wide.last().positionPx, 0.5f)
        assertEquals(200f - 18f, wide[2].positionPx, 0.5f)

        // Medium crowding drops 10:00 and 18:00, keeping [06:00, 14:00, 22:00].
        val medium = ChartAxisLayout.placeXTicks(
            ticks = ticks,
            minPos = 6.0,
            maxPos = 22.0,
            plotWidthPx = 220f,
            labelWidthsPx = List(5) { 52f },
            gapPx = 8f,
            mode = ChartAxisLayout.XAxisMode.RIBBON_EDGE_ALIGNED
        )
        assertEquals(listOf("06:00", "14:00", "22:00"), medium.map { it.label })
    }

    @Test
    fun yAxisPlacesSleepNeedAtTrueScaleFractionNotHalfway() {
        // 10-hour chart (0..10 h), sleep need at 7.167 h (7 h 10 m) must sit at ~28.3% from top
        // (71.7% up), NOT halfway down at 50%!
        val ticks = listOf(
            TodayAxisTick(0.0, "0"),
            TodayAxisTick(7.167, "7h 10m"),
            TodayAxisTick(10.0, "10h")
        )
        val placed = ChartAxisLayout.placeYTicks(
            ticks = ticks,
            yMin = 0.0,
            yMax = 10.0,
            totalHeightPx = 200f,
            topPadPx = 0f,
            botPadPx = 0f,
            labelHeightPx = 14f
        )
        val needTick = placed.first { it.label == "7h 10m" }
        val expectedCenterY = (1.0 - 0.7167) * 200.0 // 56.66px
        assertEquals((expectedCenterY - 7.0).toFloat(), needTick.positionPx, 1.0f)
        assertTrue("7h 10m must sit clearly above midpoint (93px)", needTick.positionPx < 65f)
    }

    @Test
    fun scrubClockFormats12HourAnd24HourCleanlyAndTruncatesSeconds() {
        assertEquals("00:00", ChartAxisLayout.formatScrubClock(0.0, use24HourClock = true))
        assertEquals("14:30", ChartAxisLayout.formatScrubClock(14.5, use24HourClock = true))
        // Round 2 follow-up: 14:30:40 must truncate to 14:30 (not round up to 14:31).
        val fourteenThirtyForty = 14.0 + (30.0 / 60.0) + (40.0 / 3600.0)
        assertEquals("14:30", ChartAxisLayout.formatScrubClock(fourteenThirtyForty, use24HourClock = true))
        assertEquals("2:30 PM", ChartAxisLayout.formatScrubClock(fourteenThirtyForty, use24HourClock = false))
        assertEquals("12:00 AM", ChartAxisLayout.formatScrubClock(0.0, use24HourClock = false))
        assertEquals("2:30 PM", ChartAxisLayout.formatScrubClock(14.5, use24HourClock = false))
    }

    @Test
    fun yAxisDropsOverlappingIntermediateTicksAt200PercentTextHeight() {
        // Round 2 follow-up: At 200% fontScale (tall labelHeightPx), intermediate Y ticks that
        // would collide vertically are dropped while top & bottom bounds stay anchored.
        val ticks = listOf(
            TodayAxisTick(40.0, "40"),
            TodayAxisTick(50.0, "50"),
            TodayAxisTick(60.0, "60"),
            TodayAxisTick(70.0, "70"),
            TodayAxisTick(80.0, "80")
        )
        val placed = ChartAxisLayout.placeYTicks(
            ticks = ticks,
            yMin = 40.0,
            yMax = 80.0,
            totalHeightPx = 120f,
            topPadPx = 0f,
            botPadPx = 0f,
            labelHeightPx = 36f,
            minGapPx = 2f
        )
        assertEquals("80", placed.first().label)
        assertEquals("40", placed.last().label)
        for (i in 1 until placed.size) {
            val prevBottom = placed[i - 1].positionPx + 36f
            assertTrue(
                "Adjacent placed Y ticks must not overlap (${placed[i - 1]} vs ${placed[i]})",
                placed[i].positionPx >= prevBottom + 2f - 0.01f
            )
        }
    }

    @Test
    fun trendsDayAxisThinsCleanlyWithoutOverlapOnNarrowAnd30DayCharts() {
        val labels7 = listOf("10 Nov", "11 Nov", "12 Nov", "13 Nov", "14 Nov", "15 Nov", "16 Nov")
        val narrow200Pct = TrendsAxisLayout.placeDayLabels(
            labels = labels7,
            labelWidthsPx = List(7) { 82f },
            plotWidthPx = 220f,
            gapPx = 8f
        )
        assertTrue("Expected at least 2 day labels on 220px plot", narrow200Pct.size >= 2)
        assertEquals(0, narrow200Pct.first().index)
        assertEquals(6, narrow200Pct.last().index)
        for (i in 1 until narrow200Pct.size) {
            val prevRight = narrow200Pct[i - 1].leftPx + 82f
            assertTrue(
                "Adjacent Trends day labels must never overlap",
                narrow200Pct[i].leftPx >= prevRight + 8f - 0.01f
            )
        }

        val labels30 = (1..30).map { "$it Nov" }
        val placed30 = TrendsAxisLayout.placeDayLabels(
            labels = labels30,
            labelWidthsPx = List(30) { 42f },
            plotWidthPx = 300f,
            gapPx = 8f
        )
        assertTrue("30-day axis must thin to <= 5 labels", placed30.size in 2..5)
        assertEquals(0, placed30.first().index)
        assertEquals(29, placed30.last().index)
    }

    @Test
    fun trendsBarTouchMapsLeftMiddleAndRightOfEveryBarExactly() {
        // Blocking 1: Bar charts divide width into `n` slots (`slotW = width / n`).
        // Left edge, middle, and right edge of EVERY bar must map to that exact bar index.
        for (plotWidth in listOf(280f, 180f)) {
            for (dayCount in listOf(7, 30)) {
                val slotW = plotWidth / dayCount.toFloat()
                val barW = (slotW * 0.6f).coerceAtLeast(2f).coerceAtMost(slotW)
                for (i in 0 until dayCount) {
                    val left = i * slotW + (slotW - barW) / 2f
                    val mid = left + barW / 2f
                    val right = (left + barW) - 0.01f
                    assertEquals(
                        "Bar left edge failed (n=$dayCount, w=$plotWidth, i=$i, x=$left)",
                        i,
                        TrendsAxisLayout.barIndexForTouchX(left, plotWidth, dayCount)
                    )
                    assertEquals(
                        "Bar middle failed (n=$dayCount, w=$plotWidth, i=$i, x=$mid)",
                        i,
                        TrendsAxisLayout.barIndexForTouchX(mid, plotWidth, dayCount)
                    )
                    assertEquals(
                        "Bar right edge failed (n=$dayCount, w=$plotWidth, i=$i, x=$right)",
                        i,
                        TrendsAxisLayout.barIndexForTouchX(right, plotWidth, dayCount)
                    )
                }
            }
        }
        // Concrete regression check from Codex review (n=7, width=280 -> slotW=40, bar 0=[8,32], bar 6=[248,272]).
        assertEquals(0, TrendsAxisLayout.barIndexForTouchX(26f, 280f, 7))
        assertEquals(6, TrendsAxisLayout.barIndexForTouchX(254f, 280f, 7))
        assertEquals(0, TrendsAxisLayout.barIndexForTouchX(0f, 280f, 7))
        assertEquals(6, TrendsAxisLayout.barIndexForTouchX(280f, 280f, 7))
    }

    @Test
    fun trendsLineTouchMapsEveryDrawnPointIncludingFirstAndLastWithHorizontalInset() {
        // Blocking 1: Line charts draw with 4 dp horizontal inset (`hPadPx`), so touching any drawn
        // point (especially first and last on 7-day and 30-day narrow plots) must map back to it.
        for (plotWidth in listOf(280f, 180f)) {
            for (hPad in listOf(12f, 16f)) {
                for (dayCount in listOf(7, 30)) {
                    for (i in 0 until dayCount) {
                        val x = TrendsAxisLayout.linePointX(i, plotWidth, dayCount, hPad)
                        assertEquals(
                            "Drawn point failed (n=$dayCount, w=$plotWidth, pad=$hPad, i=$i, x=$x)",
                            i,
                            TrendsAxisLayout.lineIndexForTouchX(x, plotWidth, dayCount, hPad)
                        )
                    }
                    // Outer inset gutters clamp cleanly to first and last day.
                    assertEquals(0, TrendsAxisLayout.lineIndexForTouchX(0f, plotWidth, dayCount, hPad))
                    assertEquals(0, TrendsAxisLayout.lineIndexForTouchX(hPad * 0.5f, plotWidth, dayCount, hPad))
                    assertEquals(dayCount - 1, TrendsAxisLayout.lineIndexForTouchX(plotWidth - hPad * 0.5f, plotWidth, dayCount, hPad))
                    assertEquals(dayCount - 1, TrendsAxisLayout.lineIndexForTouchX(plotWidth, plotWidth, dayCount, hPad))
                }
            }
        }
    }
}
