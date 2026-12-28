package local.example.raavu.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import local.example.raavu.engine.TodayAxisTick
import local.example.raavu.engine.TodayDayRibbon
import local.example.raavu.engine.TodayHourlySteps
import local.example.raavu.engine.TodayHypnogram
import local.example.raavu.engine.TodayIntradaySeries
import local.example.raavu.engine.TodayOvernightHR
import local.example.raavu.engine.TodaySeriesPoint
import local.example.raavu.engine.TodaySleepNightsPicture
import java.util.Locale
import kotlin.math.abs
import kotlin.math.roundToInt

/**
 * Pure coordinate-aligned axis placement and label thinning helpers (Point 1 / C7).
 * Uses the exact same linear plot transform as the Canvas grid lines and reference rules, then
 * thins labels by measured pixel width + gap mirroring `NightAxis.swift` and `TodayMoment.swift`.
 */
object ChartAxisLayout {
    enum class XAxisMode {
        /** Night charts (sleep hypnogram & overnight HR): label starts right of its gridline, drops if past right edge. */
        NIGHT_TRAILING,
        /** Day ribbon (06..22): mirrors `TodayMoment.ribbonLabelHours` candidate subsets. */
        RIBBON_EDGE_ALIGNED,
        /** 24-hour intraday & hourly steps (0..24): each tick starts at its exact hour fraction (e.g. 18:00 at 75%). */
        INTRADAY_LEADING
    }

    data class PlacedTick(
        val label: String,
        val positionPx: Float
    )

    fun placeXTicks(
        ticks: List<TodayAxisTick>,
        minPos: Double,
        maxPos: Double,
        plotWidthPx: Float,
        labelWidthsPx: List<Float>,
        gapPx: Float,
        mode: XAxisMode,
        lineLeadPx: Float = 0f
    ): List<PlacedTick> {
        if (ticks.isEmpty() || plotWidthPx <= 0f || maxPos <= minPos) return emptyList()
        val span = maxPos - minPos
        fun xOf(pos: Double): Float = (((pos - minPos) / span).coerceIn(0.0, 1.0) * plotWidthPx).toFloat()

        return when (mode) {
            XAxisMode.RIBBON_EDGE_ALIGNED -> {
                val maxLabelW = labelWidthsPx.maxOrNull() ?: 0f
                val candidates: List<List<Int>> = if (ticks.size == 5) {
                    listOf(listOf(0, 1, 2, 3, 4), listOf(0, 2, 4), listOf(0, 4), listOf(0))
                } else {
                    listOf(ticks.indices.toList(), listOf(0, ticks.lastIndex).distinct(), listOf(0))
                }
                fun startPx(idx: Int, w: Float): Float {
                    val x = xOf(ticks[idx].position)
                    return when (idx) {
                        0 -> 0f
                        ticks.lastIndex -> (plotWidthPx - w).coerceAtLeast(0f)
                        else -> (x - w / 2f).coerceIn(0f, (plotWidthPx - w).coerceAtLeast(0f))
                    }
                }
                val chosen = candidates.firstOrNull { subset ->
                    subset.zipWithNext().all { (a, b) ->
                        val sa = startPx(a, maxLabelW)
                        val sb = startPx(b, maxLabelW)
                        (sb - sa) >= (maxLabelW + gapPx)
                    }
                } ?: listOf(0)
                chosen.map { idx ->
                    val w = labelWidthsPx.getOrElse(idx) { maxLabelW }
                    PlacedTick(ticks[idx].label, startPx(idx, w))
                }
            }

            XAxisMode.NIGHT_TRAILING -> {
                // Mirrors `NightAxis.labels` + `NightAxis.labelRoom`: require (labelWidth + gap)
                // room between the line and the plot's right end, and never overlap the previous label.
                val out = ArrayList<PlacedTick>()
                var prevEnd = Float.NEGATIVE_INFINITY
                for (i in ticks.indices) {
                    val x = xOf(ticks[i].position)
                    val w = labelWidthsPx.getOrElse(i) { 0f }
                    if (plotWidthPx - x < w + gapPx) continue
                    val start = x + lineLeadPx
                    if (start < prevEnd + gapPx) continue
                    out.add(PlacedTick(ticks[i].label, start))
                    prevEnd = start + w
                }
                out
            }

            XAxisMode.INTRADAY_LEADING -> {
                // Mirrors `DashboardCards.swift` `thinnedLabels`: position at exact hour fraction
                // (e.g. 00:00=0%, 06:00=25%, 12:00=50%, 18:00=75%), thinning labels that would touch.
                val out = ArrayList<PlacedTick>()
                var prevEnd = Float.NEGATIVE_INFINITY
                for (i in ticks.indices) {
                    val x = xOf(ticks[i].position)
                    val w = labelWidthsPx.getOrElse(i) { 0f }
                    val clampedStart = x.coerceIn(0f, (plotWidthPx - w).coerceAtLeast(0f))
                    if (x + w > plotWidthPx + 1f && i > 0) continue
                    if (clampedStart < prevEnd + gapPx) continue
                    out.add(PlacedTick(ticks[i].label, clampedStart))
                    prevEnd = clampedStart + w
                }
                out
            }
        }
    }

    fun placeYTicks(
        ticks: List<TodayAxisTick>,
        yMin: Double,
        yMax: Double,
        totalHeightPx: Float,
        topPadPx: Float,
        botPadPx: Float,
        labelHeightPx: Float,
        minGapPx: Float = 2f
    ): List<PlacedTick> {
        if (ticks.isEmpty() || totalHeightPx <= 0f || yMax <= yMin) return emptyList()
        val plotH = (totalHeightPx - topPadPx - botPadPx).coerceAtLeast(1f)
        val span = yMax - yMin
        val maxTop = (totalHeightPx - labelHeightPx).coerceAtLeast(0f)
        val candidates = ticks.sortedByDescending { it.position }.map { t ->
            val frac = ((t.position - yMin) / span).coerceIn(0.0, 1.0)
            val yPx = topPadPx + ((1.0 - frac) * plotH).toFloat()
            val top = (yPx - labelHeightPx / 2f).coerceIn(0f, maxTop)
            PlacedTick(t.label, top)
        }
        if (candidates.size <= 2) return candidates

        // Keep top and bottom bounds anchored and drop any intermediate label that would collide
        // vertically at large text sizes (e.g. 200% fontScale).
        val topTick = candidates.first()
        val bottomTick = candidates.last()
        val kept = ArrayList<PlacedTick>(candidates.size)
        kept.add(topTick)
        var lastBottom = topTick.positionPx + labelHeightPx
        for (i in 1 until candidates.lastIndex) {
            val c = candidates[i]
            val fitsBelowPrev = c.positionPx >= lastBottom + minGapPx
            val fitsAboveBottom = (c.positionPx + labelHeightPx + minGapPx) <= bottomTick.positionPx
            if (fitsBelowPrev && fitsAboveBottom) {
                kept.add(c)
                lastBottom = c.positionPx + labelHeightPx
            }
        }
        if (bottomTick.positionPx >= lastBottom + minGapPx) {
            kept.add(bottomTick)
        }
        return kept
    }

    /**
     * Formats an exact live touch-scrub hour (0.0..24.0) for the intraday crosshair header when no
     * reading falls within 90 minutes, truncating seconds to whole minutes (e.g. 14:30:40 -> 14:30),
     * matching `DashboardCards.swift:2200-2205` and `DesignSystem.swift:849-851`.
     */
    fun formatScrubClock(hourDouble: Double, use24HourClock: Boolean): String {
        val totalMinutes = kotlin.math.floor(hourDouble.coerceIn(0.0, 23.9999) * 60.0)
            .toInt()
            .coerceIn(0, 23 * 60 + 59)
        val h24 = totalMinutes / 60
        val m = totalMinutes % 60
        return if (use24HourClock) {
            String.format(Locale.US, "%02d:%02d", h24, m)
        } else {
            val h12 = when {
                h24 == 0 -> 12
                h24 > 12 -> h24 - 12
                else -> h24
            }
            val period = if (h24 < 12) "AM" else "PM"
            String.format(Locale.US, "%d:%02d %s", h12, m, period)
        }
    }
}

/**
 * Measures the widest Y-axis label at the active fontScale (including 200%) so axis labels never
 * ellipsize in a narrow fixed-width column.
 */
@Composable
fun rememberYAxisWidth(labels: List<String>, minWidth: Dp = 36.dp): Dp {
    val density = LocalDensity.current
    val textMeasurer = rememberTextMeasurer()
    return remember(labels, density.fontScale, density.density, minWidth) {
        var maxPx = 0
        for (label in labels) {
            val w = textMeasurer.measure(label, style = RaavuType.axis, maxLines = 1, softWrap = false).size.width
            if (w > maxPx) maxPx = w
        }
        val measuredDp = with(density) { maxPx.toDp() } + 4.dp
        if (measuredDp > minWidth) measuredDp else minWidth
    }
}

/**
 * Decorative score ring inside labeled accessible hero rows (scales with fontScale and measured
 * "100" width so "100" fits comfortably inside the ring at 200% text size without clipping).
 */
@Composable
fun ScoreRingCanvas(
    score: Int?,
    color: Color,
    inProgress: Boolean,
    size: Dp = 56.dp
) {
    val colors = LocalRaavuColors.current
    val density = LocalDensity.current
    val fontScale = density.fontScale
    val textMeasurer = rememberTextMeasurer()
    val strokeDp = (5f * fontScale.coerceIn(1f, 1.4f)).dp
    val measured100Dp = remember(fontScale, density.density) {
        val m = textMeasurer.measure("100", style = RaavuType.rowNumber, maxLines = 1, softWrap = false)
        with(density) { maxOf(m.size.width, m.size.height).toDp() }
    }
    val scaledSize = maxOf((size.value * fontScale.coerceIn(1f, 1.85f)).dp, measured100Dp + strokeDp * 2 + 12.dp)
    val fill = if (inProgress) color.copy(alpha = colors.inProgressAlpha) else color
    Box(
        modifier = Modifier
            .size(scaledSize)
            .testTag("score_ring_box"),
        contentAlignment = Alignment.Center
    ) {
        Canvas(modifier = Modifier.matchParentSize()) {
            val stroke = strokeDp.toPx()
            val inset = stroke / 2f
            val arcSize = Size(this.size.width - stroke, this.size.height - stroke)
            drawArc(
                color = colors.track,
                startAngle = -90f,
                sweepAngle = 360f,
                useCenter = false,
                topLeft = Offset(inset, inset),
                size = arcSize,
                style = Stroke(stroke, cap = StrokeCap.Round)
            )
            if (score != null) {
                val sweep = (score.coerceIn(0, 100) / 100f) * 360f
                drawArc(
                    color = fill,
                    startAngle = -90f,
                    sweepAngle = sweep,
                    useCenter = false,
                    topLeft = Offset(inset, inset),
                    size = arcSize,
                    style = Stroke(stroke, cap = StrokeCap.Round)
                )
            }
        }
        Text(
            text = score?.toString() ?: "–",
            style = RaavuType.rowNumber,
            color = if (score == null) colors.inkSecondary else colors.inkPrimary,
            maxLines = 1,
            softWrap = false,
            modifier = Modifier.testTag("score_ring_text")
        )
    }
}

@Composable
fun PercentBarCanvas(
    percent: Int,
    color: Color,
    height: Dp = 6.dp,
    modifier: Modifier = Modifier
) {
    val colors = LocalRaavuColors.current
    Canvas(
        modifier = modifier
            .fillMaxWidth()
            .height(height)
    ) {
        val r = CornerRadius(size.height / 2f, size.height / 2f)
        drawRoundRect(color = colors.track, size = size, cornerRadius = r)
        val clamped = percent.coerceIn(0, 100) / 100f
        if (clamped > 0f) {
            drawRoundRect(
                color = color,
                size = Size(width = (size.width * clamped).coerceAtLeast(size.height), height = size.height),
                cornerRadius = r
            )
        }
    }
}

/**
 * Minard-style day ribbon (`StepsNowCard`): today's hourly steps above the horizontal midline,
 * usual hourly steps below it, from 06:00 to 22:00, with the "Today, above" / "Your usual, below"
 * key, darker edge outlines, peak callouts, coordinate-aligned clock axis, and TalkBack sentence.
 */
@Composable
fun DayRibbonCanvas(
    ribbon: TodayDayRibbon,
    modifier: Modifier = Modifier
) {
    val colors = LocalRaavuColors.current
    val fontScale = LocalDensity.current.fontScale
    val chartHeight = (112f * fontScale.coerceIn(1f, 1.45f)).dp

    Column(
        modifier = modifier
            .fillMaxWidth()
            .clearAndSetSemantics {
                contentDescription = "Steps today hour by hour against your usual day. ${ribbon.spokenSummary}"
            },
        verticalArrangement = Arrangement.spacedBy(RaavuSpace.xs)
    ) {
        // Key above the ribbon (Point 9: mirrors `RibbonKey` in `MomentCards.swift:222-235`).
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .clearAndSetSemantics {},
            horizontalArrangement = Arrangement.spacedBy(RaavuSpace.m),
            verticalAlignment = Alignment.CenterVertically
        ) {
            RibbonKeyItem(
                text = "Today, above",
                fill = colors.activity,
                edge = colors.activityInk
            )
            RibbonKeyItem(
                text = "Your usual, below",
                fill = colors.inkSecondary.copy(alpha = 0.30f),
                edge = colors.inkSecondary
            )
        }
        if (!ribbon.todayPeakLabel.isNullOrBlank()) {
            Text(
                text = ribbon.todayPeakLabel,
                style = RaavuType.caption,
                color = colors.activityInk
            )
        }
        Canvas(
            modifier = Modifier
                .fillMaxWidth()
                .height(chartHeight)
        ) {
            val minX = 6.0
            val maxX = 22.0
            val spanX = maxX - minX
            val maxY = (ribbon.scale.coerceAtLeast(1) * 1.15)
            val midY = size.height / 2f
            val halfH = (size.height / 2f) - 4.dp.toPx()

            fun xPx(hour: Double): Float = (((hour - minX) / spanX).coerceIn(0.0, 1.0) * size.width).toFloat()

            // Usual ribbon below midline + edge outline.
            if (ribbon.usualPoints.size >= 2) {
                val fillPath = Path().apply {
                    moveTo(xPx(ribbon.usualPoints.first().x), midY)
                    for (pt in ribbon.usualPoints) {
                        val h = ((pt.y / maxY).coerceIn(0.0, 1.0) * halfH).toFloat()
                        lineTo(xPx(pt.x), midY + h)
                    }
                    lineTo(xPx(ribbon.usualPoints.last().x), midY)
                    close()
                }
                drawPath(fillPath, color = colors.inkSecondary.copy(alpha = 0.30f))

                val edgePath = Path().apply {
                    val firstH = ((ribbon.usualPoints.first().y / maxY).coerceIn(0.0, 1.0) * halfH).toFloat()
                    moveTo(xPx(ribbon.usualPoints.first().x), midY + firstH)
                    for (i in 1 until ribbon.usualPoints.size) {
                        val pt = ribbon.usualPoints[i]
                        val h = ((pt.y / maxY).coerceIn(0.0, 1.0) * halfH).toFloat()
                        lineTo(xPx(pt.x), midY + h)
                    }
                }
                drawPath(
                    edgePath,
                    color = colors.inkSecondary,
                    style = Stroke(1.dp.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round)
                )
            }

            // Today ribbon above midline + darker ink edge outline.
            if (ribbon.todayPoints.size >= 2) {
                val fillPath = Path().apply {
                    moveTo(xPx(ribbon.todayPoints.first().x), midY)
                    for (pt in ribbon.todayPoints) {
                        val h = ((pt.y / maxY).coerceIn(0.0, 1.0) * halfH).toFloat()
                        lineTo(xPx(pt.x), midY - h)
                    }
                    lineTo(xPx(ribbon.todayPoints.last().x), midY)
                    close()
                }
                drawPath(fillPath, color = colors.activity)

                val edgePath = Path().apply {
                    val firstH = ((ribbon.todayPoints.first().y / maxY).coerceIn(0.0, 1.0) * halfH).toFloat()
                    moveTo(xPx(ribbon.todayPoints.first().x), midY - firstH)
                    for (i in 1 until ribbon.todayPoints.size) {
                        val pt = ribbon.todayPoints[i]
                        val h = ((pt.y / maxY).coerceIn(0.0, 1.0) * halfH).toFloat()
                        lineTo(xPx(pt.x), midY - h)
                    }
                }
                drawPath(
                    edgePath,
                    color = colors.activityInk,
                    style = Stroke(1.5.dp.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round)
                )
            }

            // Midline baseline.
            drawLine(
                color = colors.inkSecondary.copy(alpha = 0.50f),
                start = Offset(0f, midY),
                end = Offset(size.width, midY),
                strokeWidth = 0.75.dp.toPx()
            )

            // Vertical dashed line at end of last whole hour counted.
            val nowX = xPx((ribbon.throughHour + 1).toDouble())
            drawLine(
                color = colors.inkSecondary,
                start = Offset(nowX, 2.dp.toPx()),
                end = Offset(nowX, size.height - 2.dp.toPx()),
                strokeWidth = 1.dp.toPx(),
                pathEffect = PathEffect.dashPathEffect(floatArrayOf(6f, 6f))
            )
        }
        PositionedXAxis(
            ticks = ribbon.axisLabels,
            minPos = 6.0,
            maxPos = 22.0,
            mode = ChartAxisLayout.XAxisMode.RIBBON_EDGE_ALIGNED
        )
        if (!ribbon.usualAheadLabel.isNullOrBlank()) {
            Text(
                text = ribbon.usualAheadLabel,
                style = RaavuType.caption,
                color = colors.inkSecondary
            )
        }
    }
}

@Composable
private fun RibbonKeyItem(text: String, fill: Color, edge: Color) {
    val colors = LocalRaavuColors.current
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(RaavuSpace.xs)
    ) {
        Box(
            modifier = Modifier
                .width(14.dp)
                .height(8.dp)
                .clip(RoundedCornerShape(2.dp))
                .background(fill)
                .border(1.dp, edge, RoundedCornerShape(2.dp))
        )
        Text(text = text, style = RaavuType.caption, color = colors.inkSecondary)
    }
}

/**
 * Sleep stages hypnogram (`LastNightCard`): 4 rows (Awake top down to Deep bottom) with
 * vertical stage-change connectors, right-hand stage labels, and exact-position clock axis below.
 */
@Composable
fun SleepHypnogramCanvas(
    hypnogram: TodayHypnogram,
    modifier: Modifier = Modifier
) {
    val colors = LocalRaavuColors.current
    val fontScale = LocalDensity.current.fontScale
    val chartHeight = (156f * fontScale.coerceIn(1f, 1.7f)).dp
    val yColWidth = rememberYAxisWidth(listOf("Awake", "REM", "Light", "Deep"), minWidth = 44.dp)

    Column(
        modifier = modifier
            .fillMaxWidth()
            .clearAndSetSemantics { contentDescription = "Sleep stages. ${hypnogram.spokenSummary}" },
        verticalArrangement = Arrangement.spacedBy(RaavuSpace.xs)
    ) {
        Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Canvas(
                modifier = Modifier
                    .weight(1f)
                    .height(chartHeight)
            ) {
                val domain = hypnogram.domainMinutes.coerceAtLeast(1.0)
                val rowBandH = size.height / 4f
                fun xPx(min: Double): Float = ((min / domain).coerceIn(0.0, 1.0) * size.width).toFloat()
                // Row 3 = Awake (top), 2 = REM, 1 = Light, 0 = Deep (bottom).
                fun rowCenterY(row: Double): Float = ((3.5 - row) / 4.0 * size.height).toFloat()

                // Subtle vertical grid lines for all 2-hour clock ticks.
                val dash = PathEffect.dashPathEffect(floatArrayOf(4f, 6f))
                for (tick in hypnogram.xTicks) {
                    val tx = xPx(tick.position)
                    drawLine(colors.hairline, Offset(tx, 0f), Offset(tx, size.height), 1.dp.toPx(), pathEffect = dash)
                }

                // Vertical connectors between neighbouring readable stages.
                for (c in hypnogram.connectors) {
                    val cx = xPx(c.minute)
                    drawLine(
                        color = colors.inkSecondary.copy(alpha = 0.35f),
                        start = Offset(cx, rowCenterY(c.fromRow)),
                        end = Offset(cx, rowCenterY(c.toRow)),
                        strokeWidth = 1.dp.toPx()
                    )
                }

                // Stage bars.
                val barHalfH = rowBandH * 0.34f
                val corner = CornerRadius(RaavuRadius.mark.toPx(), RaavuRadius.mark.toPx())
                for (span in hypnogram.spans) {
                    val left = xPx(span.startMinute)
                    val right = xPx(span.drawnEndMinute).coerceAtLeast(left + 2.dp.toPx())
                    val cy = rowCenterY(span.row)
                    drawRoundRect(
                        color = colors.stageColor(span.stage),
                        topLeft = Offset(left, cy - barHalfH),
                        size = Size(width = (right - left).coerceAtLeast(2.dp.toPx()), height = barHalfH * 2f),
                        cornerRadius = corner
                    )
                }
            }
            Spacer(modifier = Modifier.width(6.dp))
            Column(
                modifier = Modifier
                    .width(yColWidth)
                    .height(chartHeight),
                verticalArrangement = Arrangement.SpaceAround
            ) {
                for (label in listOf("Awake", "REM", "Light", "Deep")) {
                    Text(
                        text = label,
                        style = RaavuType.axis,
                        color = colors.inkSecondary,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }
            }
        }
        Row(modifier = Modifier.fillMaxWidth()) {
            PositionedXAxis(
                ticks = hypnogram.xTicks,
                minPos = 0.0,
                maxPos = hypnogram.domainMinutes.coerceAtLeast(1.0),
                mode = ChartAxisLayout.XAxisMode.NIGHT_TRAILING,
                modifier = Modifier.weight(1f)
            )
            Spacer(modifier = Modifier.width(yColWidth + 6.dp))
        }
        Text(
            text = hypnogram.caption,
            style = RaavuType.caption,
            color = colors.inkSecondary
        )
    }
}

/**
 * Overnight heart rate (`LastNightCard`): gradient area + segmented line + dashed 14-day average +
 * highlighted lowest point dot + coordinate-aligned X & Y axes + 14-day average in spoken text.
 */
@Composable
fun OvernightHrCanvas(
    hr: TodayOvernightHR,
    modifier: Modifier = Modifier
) {
    val colors = LocalRaavuColors.current
    val fontScale = LocalDensity.current.fontScale
    val chartHeight = (156f * fontScale.coerceIn(1f, 1.7f)).dp
    val yColWidth = rememberYAxisWidth(hr.yTicks.map { it.label }, minWidth = 36.dp)
    val topPad = 8.dp
    val botPad = 14.dp

    Column(
        modifier = modifier
            .fillMaxWidth()
            .clearAndSetSemantics { contentDescription = "Overnight heart rate. ${hr.spokenSummary}" },
        verticalArrangement = Arrangement.spacedBy(RaavuSpace.xs)
    ) {
        Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Canvas(
                modifier = Modifier
                    .weight(1f)
                    .height(chartHeight)
            ) {
                val domainX = hr.domainMinutes.coerceAtLeast(1.0)
                val ySpan = (hr.yMax - hr.yMin).coerceAtLeast(1.0)
                val topPadPx = topPad.toPx()
                val botPadPx = botPad.toPx()
                val plotH = (size.height - topPadPx - botPadPx).coerceAtLeast(1f)

                fun xPx(x: Double): Float = ((x / domainX).coerceIn(0.0, 1.0) * size.width).toFloat()
                fun yPx(y: Double): Float = (topPadPx + (1.0 - ((y - hr.yMin) / ySpan).coerceIn(0.0, 1.0)) * plotH).toFloat()

                // Vertical 2-hour grid lines aligned with hypnogram above.
                val dash = PathEffect.dashPathEffect(floatArrayOf(4f, 6f))
                for (tick in hr.xTicks) {
                    val tx = xPx(tick.position)
                    drawLine(colors.hairline, Offset(tx, topPadPx), Offset(tx, topPadPx + plotH), 0.75.dp.toPx(), pathEffect = dash)
                }

                // Horizontal grid lines at exact Y tick coordinates.
                for (tick in hr.yTicks) {
                    val ty = yPx(tick.position)
                    drawLine(colors.hairline, Offset(0f, ty), Offset(size.width, ty), 0.75.dp.toPx())
                }

                // Segmented area + line.
                val segments = hr.points.groupBy { it.segment }
                val floorY = topPadPx + plotH
                val areaBrush = Brush.verticalGradient(
                    colors = listOf(colors.heartRate.copy(alpha = 0.24f), colors.heartRate.copy(alpha = 0f)),
                    startY = topPadPx,
                    endY = floorY
                )
                for ((_, seg) in segments) {
                    if (seg.size >= 2) {
                        val area = Path().apply {
                            moveTo(xPx(seg.first().x), floorY)
                            for (p in seg) lineTo(xPx(p.x), yPx(p.y))
                            lineTo(xPx(seg.last().x), floorY)
                            close()
                        }
                        drawPath(area, brush = areaBrush)

                        val line = Path().apply {
                            moveTo(xPx(seg.first().x), yPx(seg.first().y))
                            for (i in 1 until seg.size) lineTo(xPx(seg[i].x), yPx(seg[i].y))
                        }
                        drawPath(
                            line,
                            color = colors.heartRate,
                            style = Stroke(2.2.dp.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round)
                        )
                    } else if (seg.size == 1) {
                        drawCircle(colors.heartRate, radius = 3.dp.toPx(), center = Offset(xPx(seg[0].x), yPx(seg[0].y)))
                    }
                }

                // Dashed 14-day average rule.
                hr.usualMean?.let { mean ->
                    val my = yPx(mean)
                    drawLine(
                        color = colors.inkSecondary.copy(alpha = 0.65f),
                        start = Offset(0f, my),
                        end = Offset(size.width, my),
                        strokeWidth = 1.dp.toPx(),
                        pathEffect = PathEffect.dashPathEffect(floatArrayOf(6f, 6f))
                    )
                }

                // Highlighted lowest dot.
                hr.lowestPoint?.let { low ->
                    val center = Offset(xPx(low.x), yPx(low.y))
                    drawCircle(colors.card, radius = 6.dp.toPx(), center = center)
                    drawCircle(colors.heartRate, radius = 3.8.dp.toPx(), center = center)
                }
            }
            Spacer(modifier = Modifier.width(6.dp))
            PositionedYAxis(
                ticks = hr.yTicks,
                yMin = hr.yMin,
                yMax = hr.yMax,
                height = chartHeight,
                width = yColWidth,
                topPad = topPad,
                botPad = botPad
            )
        }
        Row(modifier = Modifier.fillMaxWidth()) {
            PositionedXAxis(
                ticks = hr.xTicks,
                minPos = 0.0,
                maxPos = hr.domainMinutes.coerceAtLeast(1.0),
                mode = ChartAxisLayout.XAxisMode.NIGHT_TRAILING,
                modifier = Modifier.weight(1f)
            )
            Spacer(modifier = Modifier.width(yColWidth + 6.dp))
        }
        if (!hr.usualKeyText.isNullOrBlank()) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(RaavuSpace.s),
                modifier = Modifier.clearAndSetSemantics {
                    contentDescription = hr.usualKeySpoken ?: hr.usualKeyText
                }
            ) {
                Canvas(modifier = Modifier.width(18.dp).height(2.dp)) {
                    drawLine(
                        color = colors.inkSecondary.copy(alpha = 0.65f),
                        start = Offset(0f, size.height / 2f),
                        end = Offset(size.width, size.height / 2f),
                        strokeWidth = 1.2.dp.toPx(),
                        pathEffect = PathEffect.dashPathEffect(floatArrayOf(5f, 5f))
                    )
                }
                Text(text = hr.usualKeyText, style = RaavuType.axis, color = colors.inkSecondary)
            }
        }
        Text(text = hr.caption, style = RaavuType.caption, color = colors.inkSecondary)
    }
}

/**
 * Last 14 nights bar chart (`LastNightCard` -> Sleep balance): one bar per night against dashed
 * sleep-need line with coordinate-aligned Y ticks (need label sits directly on the dashed line).
 */
@Composable
fun SleepNightsPictureCanvas(
    picture: TodaySleepNightsPicture,
    modifier: Modifier = Modifier
) {
    val colors = LocalRaavuColors.current
    val fontScale = LocalDensity.current.fontScale
    val chartHeight = (116f * fontScale.coerceIn(1f, 1.7f)).dp
    val yColWidth = rememberYAxisWidth(picture.yTicks.map { it.label }, minWidth = 42.dp)

    Column(
        modifier = modifier
            .fillMaxWidth()
            .clearAndSetSemantics { contentDescription = "${picture.title}. ${picture.spokenSummary}" },
        verticalArrangement = Arrangement.spacedBy(RaavuSpace.xs)
    ) {
        Text(text = picture.title, style = RaavuType.moduleTitle, color = colors.inkPrimary)
        Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Canvas(
                modifier = Modifier
                    .weight(1f)
                    .height(chartHeight)
            ) {
                val count = picture.barsHours.size.coerceAtLeast(1)
                val slotW = size.width / count
                val barW = (slotW * 0.6f).coerceAtLeast(2.dp.toPx())
                val topH = picture.topHours.coerceAtLeast(1.0)
                val corner = CornerRadius(3.dp.toPx(), 3.dp.toPx())

                for ((idx, hours) in picture.barsHours.withIndex()) {
                    if (hours != null && hours > 0.0) {
                        val hPx = ((hours / topH).coerceIn(0.0, 1.0) * size.height).toFloat()
                        val left = idx * slotW + (slotW - barW) / 2f
                        drawRoundRect(
                            color = colors.sleep,
                            topLeft = Offset(left, size.height - hPx),
                            size = Size(barW, hPx),
                            cornerRadius = corner
                        )
                    }
                }

                // Dashed sleep-need reference line.
                val needY = (size.height - (picture.needHours / topH).coerceIn(0.0, 1.0) * size.height).toFloat()
                drawLine(
                    color = colors.inkSecondary.copy(alpha = 0.8f),
                    start = Offset(0f, needY),
                    end = Offset(size.width, needY),
                    strokeWidth = 1.2.dp.toPx(),
                    pathEffect = PathEffect.dashPathEffect(floatArrayOf(8f, 6f))
                )
            }
            Spacer(modifier = Modifier.width(6.dp))
            PositionedYAxis(
                ticks = picture.yTicks,
                yMin = 0.0,
                yMax = picture.topHours.coerceAtLeast(1.0),
                height = chartHeight,
                width = yColWidth,
                topPad = 0.dp,
                botPad = 0.dp
            )
        }
        Text(text = picture.caption, style = RaavuType.caption, color = colors.inkSecondary)
    }
}

/**
 * Hourly steps bar chart (`ActivityCard`): 24 hourly columns, shaded unsynced span, "now" rule
 * with top "now" label clamped inside the plot, and coordinate-aligned 6-hour clock axis.
 */
@Composable
fun HourlyStepsCanvas(
    chart: TodayHourlySteps,
    modifier: Modifier = Modifier
) {
    val colors = LocalRaavuColors.current
    val fontScale = LocalDensity.current.fontScale
    val textMeasurer = rememberTextMeasurer()
    val nowLabelStyle = RaavuType.axis.copy(color = colors.inkSecondary)
    val nowTopPad = if (chart.nowHour != null) (16f * fontScale.coerceIn(1f, 1.7f)).dp else 0.dp
    val chartHeight = (120f * fontScale.coerceIn(1f, 1.7f)).dp + nowTopPad
    val yColWidth = rememberYAxisWidth(chart.yTicks.map { it.label }, minWidth = 36.dp)

    Column(
        modifier = modifier
            .fillMaxWidth()
            .clearAndSetSemantics { contentDescription = "${chart.title}. ${chart.spokenSummary}" },
        verticalArrangement = Arrangement.spacedBy(RaavuSpace.xs)
    ) {
        Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Canvas(
                modifier = Modifier
                    .weight(1f)
                    .height(chartHeight)
            ) {
                val topPadPx = nowTopPad.toPx()
                val plotH = (size.height - topPadPx).coerceAtLeast(1f)
                val maxY = chart.yMax.coerceAtLeast(1.0)
                val slotW = size.width / 24f
                val dash = PathEffect.dashPathEffect(floatArrayOf(4f, 6f))

                // 6-hour vertical gridlines (0%, 25%, 50%, 75%).
                for (h in listOf(0, 6, 12, 18)) {
                    val x = (h / 24f) * size.width
                    drawLine(colors.hairline, Offset(x, topPadPx), Offset(x, size.height), 1.dp.toPx(), pathEffect = dash)
                }

                // Shaded unsynced span (today only).
                if (chart.unsyncedStartHour != null && chart.unsyncedEndHour != null) {
                    val left = ((chart.unsyncedStartHour / 24.0).coerceIn(0.0, 1.0) * size.width).toFloat()
                    val right = ((chart.unsyncedEndHour / 24.0).coerceIn(0.0, 1.0) * size.width).toFloat()
                    if (right > left) {
                        drawRect(colors.band, topLeft = Offset(left, topPadPx), size = Size(right - left, plotH))
                    }
                }

                // Hourly step bars.
                val barW = (slotW * 0.7f).coerceAtLeast(2.dp.toPx())
                val corner = CornerRadius(3.dp.toPx(), 3.dp.toPx())
                for (h in chart.hourlySteps.indices) {
                    val steps = chart.hourlySteps[h]
                    if (steps > 0) {
                        val hPx = ((steps / maxY).coerceIn(0.0, 1.0) * plotH).toFloat()
                        val left = h * slotW + (slotW - barW) / 2f
                        drawRoundRect(
                            color = colors.activity,
                            topLeft = Offset(left, size.height - hPx),
                            size = Size(barW, hPx),
                            cornerRadius = corner
                        )
                    }
                }

                // "now" vertical rule + "now" annotation clamped inside plot bounds (Point 1).
                chart.nowHour?.let { nowH ->
                    val nx = ((nowH / 24.0).coerceIn(0.0, 1.0) * size.width).toFloat()
                    drawLine(
                        color = colors.inkSecondary.copy(alpha = 0.55f),
                        start = Offset(nx, topPadPx),
                        end = Offset(nx, size.height),
                        strokeWidth = 1.dp.toPx()
                    )
                    val measured = textMeasurer.measure("now", style = nowLabelStyle)
                    val labelX = (nx - measured.size.width / 2f).coerceIn(0f, (size.width - measured.size.width).coerceAtLeast(0f))
                    val labelY = (topPadPx - measured.size.height - 2.dp.toPx()).coerceAtLeast(0f)
                    drawText(measured, topLeft = Offset(labelX, labelY))
                }
            }
            Spacer(modifier = Modifier.width(6.dp))
            PositionedYAxis(
                ticks = chart.yTicks,
                yMin = 0.0,
                yMax = chart.yMax.coerceAtLeast(1.0),
                height = chartHeight,
                width = yColWidth,
                topPad = nowTopPad,
                botPad = 0.dp
            )
        }
        Row(modifier = Modifier.fillMaxWidth()) {
            PositionedXAxis(
                ticks = chart.xTicks,
                minPos = 0.0,
                maxPos = 24.0,
                mode = ChartAxisLayout.XAxisMode.INTRADAY_LEADING,
                modifier = Modifier.weight(1f)
            )
            Spacer(modifier = Modifier.width(yColWidth + 6.dp))
        }
        Text(text = chart.caption, style = RaavuType.caption, color = colors.inkSecondary)
    }
}

/**
 * Intraday 24-hour segmented line chart (`ThroughTheDayCard`: Stress, HRV, Skin temperature)
 * supporting a synchronized touch scrub crosshair shared across all three charts.
 */
@Composable
fun IntradayLineCanvas(
    series: TodayIntradaySeries,
    use24HourClock: Boolean,
    scrubHour: Double?,
    onScrubChange: (Double?) -> Unit,
    onInfoTap: () -> Unit,
    modifier: Modifier = Modifier
) {
    val colors = LocalRaavuColors.current
    val fontScale = LocalDensity.current.fontScale
    val chartHeight = (116f * fontScale.coerceIn(1f, 1.7f)).dp
    val yColWidth = rememberYAxisWidth(series.yTicks.map { it.label }, minWidth = 36.dp)
    val topPad = 6.dp
    val botPad = 6.dp
    val lineColor = colors.metricMark(series.colorKey)
    val inkColor = colors.metricInk(series.colorKey)
    var plotWidthPx by remember { mutableStateOf(1f) }
    val currentScrubHour by rememberUpdatedState(scrubHour)

    // Nearest point within 90 minutes (1.5 hours) of the crosshair.
    val selectedPoint: TodaySeriesPoint? = remember(scrubHour, series.points) {
        if (scrubHour == null) null
        else series.points.minByOrNull { abs(it.x - scrubHour) }?.takeIf { abs(it.x - scrubHour) <= 1.5 }
    }
    val headerValue = if (scrubHour != null) {
        if (selectedPoint != null) "${selectedPoint.clock} · ${selectedPoint.valueText}"
        else "${ChartAxisLayout.formatScrubClock(scrubHour, use24HourClock)} · no reading"
    } else {
        series.latestText
    }

    Column(
        modifier = modifier.fillMaxWidth(),
        verticalArrangement = Arrangement.spacedBy(RaavuSpace.xs)
    ) {
        ModuleHeaderRow(
            title = series.title,
            value = headerValue,
            valueColor = inkColor,
            onInfoTap = onInfoTap,
            infoLabel = "About ${series.title}"
        )
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .clearAndSetSemantics { contentDescription = "${series.title}. ${series.spokenSummary}" },
            verticalAlignment = Alignment.CenterVertically
        ) {
            Canvas(
                modifier = Modifier
                    .weight(1f)
                    .height(chartHeight)
                    .onSizeChanged { plotWidthPx = it.width.coerceAtLeast(1).toFloat() }
                    .pointerInput(series.title) {
                        detectTapGestures { offset ->
                            val hr = (offset.x / plotWidthPx).coerceIn(0f, 1f) * 24.0
                            val prev = currentScrubHour
                            onScrubChange(if (prev != null && abs(prev - hr) < 0.75) null else hr)
                        }
                    }
                    .pointerInput(series.title) {
                        detectHorizontalDragGestures(
                            onDragEnd = { onScrubChange(null) },
                            onDragCancel = { onScrubChange(null) }
                        ) { change, _ ->
                            val hr = (change.position.x / plotWidthPx).coerceIn(0f, 1f) * 24.0
                            onScrubChange(hr)
                        }
                    }
            ) {
                val ySpan = (series.yMax - series.yMin).coerceAtLeast(0.01)
                val topPadPx = topPad.toPx()
                val botPadPx = botPad.toPx()
                val plotH = (size.height - topPadPx - botPadPx).coerceAtLeast(1f)

                fun xPx(hour: Double): Float = ((hour / 24.0).coerceIn(0.0, 1.0) * size.width).toFloat()
                fun yPx(y: Double): Float = (topPadPx + (1.0 - ((y - series.yMin) / ySpan).coerceIn(0.0, 1.0)) * plotH).toFloat()

                for (tick in series.yTicks) {
                    val ty = yPx(tick.position)
                    drawLine(colors.hairline, Offset(0f, ty), Offset(size.width, ty), 0.75.dp.toPx())
                }
                val dash = PathEffect.dashPathEffect(floatArrayOf(4f, 6f))
                for (h in listOf(0, 6, 12, 18)) {
                    val gx = xPx(h.toDouble())
                    drawLine(colors.hairline, Offset(gx, 0f), Offset(gx, size.height), 0.75.dp.toPx(), pathEffect = dash)
                }

                val segments = series.points.groupBy { it.segment }
                for ((_, seg) in segments) {
                    if (seg.size >= 2) {
                        val path = Path().apply {
                            moveTo(xPx(seg.first().x), yPx(seg.first().y))
                            for (i in 1 until seg.size) lineTo(xPx(seg[i].x), yPx(seg[i].y))
                        }
                        drawPath(
                            path,
                            color = lineColor,
                            style = Stroke(2.2.dp.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round)
                        )
                    } else if (seg.size == 1) {
                        drawCircle(lineColor, radius = 3.dp.toPx(), center = Offset(xPx(seg[0].x), yPx(seg[0].y)))
                    }
                }

                // End dot on latest point.
                series.points.lastOrNull()?.let { last ->
                    drawCircle(lineColor, radius = 3.5.dp.toPx(), center = Offset(xPx(last.x), yPx(last.y)))
                }

                // Synchronized scrub crosshair.
                scrubHour?.let { sh ->
                    val sx = xPx(sh)
                    drawLine(
                        color = colors.inkPrimary.copy(alpha = 0.65f),
                        start = Offset(sx, 0f),
                        end = Offset(sx, size.height),
                        strokeWidth = 1.2.dp.toPx()
                    )
                    selectedPoint?.let { sp ->
                        val c = Offset(xPx(sp.x), yPx(sp.y))
                        drawCircle(colors.card, radius = 5.5.dp.toPx(), center = c)
                        drawCircle(lineColor, radius = 3.5.dp.toPx(), center = c)
                    }
                }
            }
            Spacer(modifier = Modifier.width(6.dp))
            PositionedYAxis(
                ticks = series.yTicks,
                yMin = series.yMin,
                yMax = series.yMax,
                height = chartHeight,
                width = yColWidth,
                topPad = topPad,
                botPad = botPad
            )
        }
        Row(modifier = Modifier.fillMaxWidth()) {
            PositionedXAxis(
                ticks = series.xTicks,
                minPos = 0.0,
                maxPos = 24.0,
                mode = ChartAxisLayout.XAxisMode.INTRADAY_LEADING,
                modifier = Modifier.weight(1f)
            )
            Spacer(modifier = Modifier.width(yColWidth + 6.dp))
        }
        Text(text = series.caption, style = RaavuType.caption, color = colors.inkSecondary)
    }
}

@Composable
private fun PositionedYAxis(
    ticks: List<TodayAxisTick>,
    yMin: Double,
    yMax: Double,
    height: Dp,
    width: Dp,
    topPad: Dp,
    botPad: Dp
) {
    val colors = LocalRaavuColors.current
    val density = LocalDensity.current
    val textMeasurer = rememberTextMeasurer()
    val totalHeightPx = with(density) { height.toPx() }
    val topPadPx = with(density) { topPad.toPx() }
    val botPadPx = with(density) { botPad.toPx() }
    val sampleHeightPx = remember(ticks, density.fontScale) {
        textMeasurer.measure(ticks.firstOrNull()?.label ?: "0", style = RaavuType.axis).size.height.toFloat()
    }
    val placed = remember(ticks, yMin, yMax, totalHeightPx, topPadPx, botPadPx, sampleHeightPx) {
        ChartAxisLayout.placeYTicks(
            ticks = ticks,
            yMin = yMin,
            yMax = yMax,
            totalHeightPx = totalHeightPx,
            topPadPx = topPadPx,
            botPadPx = botPadPx,
            labelHeightPx = sampleHeightPx
        )
    }
    Box(
        modifier = Modifier
            .width(width)
            .height(height)
    ) {
        for (p in placed) {
            Text(
                text = p.label,
                style = RaavuType.axis,
                color = colors.inkSecondary,
                maxLines = 1,
                softWrap = false,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.offset { IntOffset(0, p.positionPx.roundToInt()) }
            )
        }
    }
}

@Composable
private fun PositionedXAxis(
    ticks: List<TodayAxisTick>,
    minPos: Double,
    maxPos: Double,
    mode: ChartAxisLayout.XAxisMode,
    modifier: Modifier = Modifier
) {
    val colors = LocalRaavuColors.current
    if (ticks.isEmpty()) return
    val density = LocalDensity.current
    val textMeasurer = rememberTextMeasurer()
    val gapPx = with(density) { 8.dp.toPx() }
    val leadPx = with(density) { 3.dp.toPx() }

    val measuredLabels = remember(ticks, density.fontScale) {
        ticks.map { textMeasurer.measure(it.label, style = RaavuType.axis) }
    }
    val rowHeight = with(density) { (measuredLabels.maxOfOrNull { it.size.height } ?: 14).toDp() }

    BoxWithConstraints(
        modifier = modifier
            .fillMaxWidth()
            .height(rowHeight)
    ) {
        val plotWidthPx = with(density) { maxWidth.toPx() }
        val widths = remember(measuredLabels) { measuredLabels.map { it.size.width.toFloat() } }
        val placed = remember(ticks, minPos, maxPos, plotWidthPx, widths, gapPx, mode, leadPx) {
            ChartAxisLayout.placeXTicks(
                ticks = ticks,
                minPos = minPos,
                maxPos = maxPos,
                plotWidthPx = plotWidthPx,
                labelWidthsPx = widths,
                gapPx = gapPx,
                mode = mode,
                lineLeadPx = leadPx
            )
        }
        for (p in placed) {
            Text(
                text = p.label,
                style = RaavuType.axis,
                color = colors.inkSecondary,
                maxLines = 1,
                softWrap = false,
                modifier = Modifier.offset { IntOffset(p.positionPx.roundToInt(), 0) }
            )
        }
    }
}
