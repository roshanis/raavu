package local.example.raavu.ui

import androidx.compose.foundation.Canvas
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
import androidx.compose.foundation.layout.width
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import local.example.raavu.engine.TodayAxisTick
import local.example.raavu.engine.TrendsMetricChart
import local.example.raavu.engine.TrendsScoreRow
import local.example.raavu.engine.TrendsStepsChart
import kotlin.math.floor
import kotlin.math.roundToInt

/**
 * Pure day-axis placement logic for Trends charts (7-day and 30-day), mirroring `DayAxis.swift`:
 * places edge labels flush inside plot bounds and selects evenly spaced intermediate date labels
 * that never collide horizontally even at 200% text scale on 320x640 screens.
 */
object TrendsAxisLayout {
    data class PlacedDayLabel(
        val index: Int,
        val label: String,
        val leftPx: Float
    )

    fun placeDayLabels(
        labels: List<String>,
        labelWidthsPx: List<Float>,
        plotWidthPx: Float,
        gapPx: Float
    ): List<PlacedDayLabel> {
        val n = labels.size
        if (n == 0 || plotWidthPx <= 0f || labelWidthsPx.size != n) return emptyList()
        if (n == 1) {
            val w = labelWidthsPx[0]
            val x = ((plotWidthPx - w) / 2f).coerceIn(0f, (plotWidthPx - w).coerceAtLeast(0f))
            return listOf(PlacedDayLabel(0, labels[0], x))
        }

        fun leftFor(idx: Int): Float {
            val frac = idx.toFloat() / (n - 1).toFloat()
            val w = labelWidthsPx[idx]
            return when (idx) {
                0 -> 0f
                n - 1 -> (plotWidthPx - w).coerceAtLeast(0f)
                else -> (frac * plotWidthPx - w / 2f).coerceIn(0f, (plotWidthPx - w).coerceAtLeast(0f))
            }
        }

        // Try descending target counts (all, then 5, 4, 3, 2, 1) and keep the richest non-overlapping set.
        val candidateCounts = buildList {
            if (n <= 7) add(n)
            for (c in listOf(5, 4, 3, 2, 1)) {
                if (c < n) add(c)
            }
        }.distinct()

        for (count in candidateCounts) {
            val indices = if (count == 1) {
                listOf(n - 1)
            } else {
                (0 until count).map { k ->
                    ((k.toDouble() * (n - 1)) / (count - 1).toDouble()).roundToInt().coerceIn(0, n - 1)
                }.distinct()
            }
            val placed = indices.map { idx -> PlacedDayLabel(idx, labels[idx], leftFor(idx)) }
            var overlaps = false
            for (i in 1 until placed.size) {
                val prev = placed[i - 1]
                val prevRight = prev.leftPx + labelWidthsPx[prev.index]
                if (placed[i].leftPx < prevRight + gapPx) {
                    overlaps = true
                    break
                }
            }
            if (!overlaps) return placed
        }
        return listOf(PlacedDayLabel(n - 1, labels.last(), leftFor(n - 1)))
    }

    /** Drawn X position of day `dayIndex` on a line chart with horizontal inset `hPadPx`. */
    fun linePointX(dayIndex: Int, plotWidthPx: Float, dayCount: Int, hPadPx: Float): Float {
        if (dayCount <= 1) return plotWidthPx / 2f
        val clampedPad = hPadPx.coerceIn(0f, (plotWidthPx / 2f).coerceAtLeast(0f))
        val usableW = (plotWidthPx - clampedPad * 2f).coerceAtLeast(1f)
        val clampedIdx = dayIndex.coerceIn(0, dayCount - 1)
        return clampedPad + (clampedIdx.toFloat() / (dayCount - 1).toFloat()) * usableW
    }

    /** Exact inverse of [linePointX] for tap/drag scrubbing on line charts. */
    fun lineIndexForTouchX(touchX: Float, plotWidthPx: Float, dayCount: Int, hPadPx: Float): Int {
        if (dayCount <= 1 || plotWidthPx <= 0f) return 0
        val clampedPad = hPadPx.coerceIn(0f, (plotWidthPx / 2f).coerceAtLeast(0f))
        val usableW = (plotWidthPx - clampedPad * 2f).coerceAtLeast(1f)
        val frac = ((touchX - clampedPad) / usableW).coerceIn(0f, 1f)
        return (frac * (dayCount - 1)).roundToInt().coerceIn(0, dayCount - 1)
    }

    /** Exact slot-based hit mapping for bar charts (`slotW = plotWidthPx / dayCount`). */
    fun barIndexForTouchX(touchX: Float, plotWidthPx: Float, dayCount: Int): Int {
        if (dayCount <= 1 || plotWidthPx <= 0f) return 0
        val slotW = plotWidthPx / dayCount.toFloat()
        return floor(touchX / slotW).toInt().coerceIn(0, dayCount - 1)
    }

    fun dayIndexForTouchX(touchX: Float, plotWidthPx: Float, dayCount: Int): Int =
        lineIndexForTouchX(touchX, plotWidthPx, dayCount, hPadPx = 0f)
}

/**
 * One score row inside Trends' Scores card (`ScoreTrendRow` in `DashboardCards.swift:2280-2342`):
 * finished days joined by a line, today's unfinished Activity rendered as a hollow dot with no
 * line to it, both ends of the Y axis labelled, interactive tap/drag scrub, and TalkBack summary.
 */
@Composable
fun ScoreTrendRowCanvas(
    row: TrendsScoreRow,
    dayLabels: List<String>,
    onInfoTap: () -> Unit,
    modifier: Modifier = Modifier
) {
    val colors = LocalRaavuColors.current
    val density = LocalDensity.current
    val fontScale = density.fontScale
    val lineColor = colors.metricMark(row.colorKey)
    val inkColor = colors.metricInk(row.colorKey)
    val chartHeight = (58f * fontScale.coerceIn(1f, 1.7f)).dp
    val yColWidth = rememberYAxisWidth(row.yTicks.map { it.label }, minWidth = 34.dp)
    val topPad = 6.dp
    val botPad = 6.dp
    val hPadPx = with(density) { 4.dp.toPx() }
    var scrubIdx by remember(row) { mutableStateOf<Int?>(null) }
    val currentScrub by rememberUpdatedState(scrubIdx)
    var plotWidthPx by remember { mutableStateOf(1f) }
    val dayCount = dayLabels.size.coerceAtLeast(1)

    val valueText = if (scrubIdx != null && scrubIdx!! in row.scrubValueTexts.indices) {
        row.scrubValueTexts[scrubIdx!!]
    } else {
        row.defaultValueText
    }

    Column(
        modifier = modifier.fillMaxWidth(),
        verticalArrangement = Arrangement.spacedBy(RaavuSpace.xs)
    ) {
        ModuleHeaderRow(
            title = row.title,
            value = valueText,
            valueColor = inkColor,
            onInfoTap = onInfoTap,
            infoLabel = "About ${row.title}"
        )
        if (row.points.isEmpty() && row.todayDotValue == null) {
            Text(
                text = row.emptyMessage,
                style = RaavuType.footnote,
                color = colors.inkSecondary
            )
        } else {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .clearAndSetSemantics { contentDescription = "${row.spokenLabel}. ${row.spokenSummary}" },
                verticalAlignment = Alignment.CenterVertically
            ) {
                Canvas(
                    modifier = Modifier
                        .weight(1f)
                        .height(chartHeight)
                        .onSizeChanged { plotWidthPx = it.width.coerceAtLeast(1).toFloat() }
                        .pointerInput(row.title, dayCount, hPadPx) {
                            detectTapGestures { offset ->
                                val idx = TrendsAxisLayout.lineIndexForTouchX(offset.x, plotWidthPx, dayCount, hPadPx)
                                scrubIdx = if (currentScrub == idx) null else idx
                            }
                        }
                        .pointerInput(row.title, dayCount, hPadPx) {
                            detectHorizontalDragGestures(
                                onDragEnd = { scrubIdx = null },
                                onDragCancel = { scrubIdx = null }
                            ) { change, _ ->
                                scrubIdx = TrendsAxisLayout.lineIndexForTouchX(change.position.x, plotWidthPx, dayCount, hPadPx)
                            }
                        }
                ) {
                    val topPadPx = topPad.toPx()
                    val botPadPx = botPad.toPx()
                    val plotH = (size.height - topPadPx - botPadPx).coerceAtLeast(1f)
                    val ySpan = (row.yMax - row.yMin).coerceAtLeast(1.0)
                    val hPad = 4.dp.toPx()

                    fun xPx(dayIdx: Int): Float =
                        TrendsAxisLayout.linePointX(dayIdx, size.width, dayCount, hPad)
                    fun yPx(v: Double): Float =
                        (topPadPx + (1.0 - ((v - row.yMin) / ySpan).coerceIn(0.0, 1.0)) * plotH).toFloat()

                    for (tick in row.yTicks) {
                        val ty = yPx(tick.position)
                        drawLine(colors.hairline, Offset(0f, ty), Offset(size.width, ty), 0.75.dp.toPx())
                    }

                    val segments = row.points.groupBy { it.segment }
                    for ((_, seg) in segments) {
                        if (seg.size >= 2) {
                            val path = Path().apply {
                                moveTo(xPx(seg.first().dayIndex), yPx(seg.first().value))
                                for (i in 1 until seg.size) lineTo(xPx(seg[i].dayIndex), yPx(seg[i].value))
                            }
                            drawPath(
                                path,
                                color = lineColor,
                                style = Stroke(2.2.dp.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round)
                            )
                        } else if (seg.size == 1) {
                            drawCircle(lineColor, radius = 3.dp.toPx(), center = Offset(xPx(seg[0].dayIndex), yPx(seg[0].value)))
                        }
                    }
                    row.points.lastOrNull()?.let { last ->
                        drawCircle(lineColor, radius = 3.5.dp.toPx(), center = Offset(xPx(last.dayIndex), yPx(last.value)))
                    }

                    // Hollow dot for today's in-progress Activity (matches ScoreTrendRow on iPhone).
                    if (row.todayDotIndex != null && row.todayDotValue != null) {
                        val center = Offset(xPx(row.todayDotIndex), yPx(row.todayDotValue))
                        drawCircle(lineColor, radius = 4.5.dp.toPx(), center = center)
                        drawCircle(colors.card, radius = 2.4.dp.toPx(), center = center)
                    }

                    scrubIdx?.let { sx ->
                        val x = xPx(sx)
                        drawLine(
                            color = colors.inkSecondary.copy(alpha = 0.6f),
                            start = Offset(x, 0f),
                            end = Offset(x, size.height),
                            strokeWidth = 1.dp.toPx(),
                            pathEffect = PathEffect.dashPathEffect(floatArrayOf(5f, 4f))
                        )
                    }
                }
                Spacer(modifier = Modifier.width(6.dp))
                TrendsYAxis(
                    ticks = row.yTicks,
                    yMin = row.yMin,
                    yMax = row.yMax,
                    height = chartHeight,
                    width = yColWidth,
                    topPad = topPad,
                    botPad = botPad
                )
            }
            if (row.showsXAxis) {
                Row(modifier = Modifier.fillMaxWidth()) {
                    TrendsDayXAxis(labels = dayLabels, modifier = Modifier.weight(1f))
                    Spacer(modifier = Modifier.width(yColWidth + 6.dp))
                }
            }
        }
    }
}

/**
 * Trend line chart with optional 14-day shaded usual-range band (`TrendChart` in `DashboardCards.swift`),
 * used for Resting HR, HRV, Skin temperature, Blood oxygen estimate, and Stress.
 */
@Composable
fun TrendsMetricChartCanvas(
    chart: TrendsMetricChart,
    dayLabels: List<String>,
    onInfoTap: () -> Unit,
    modifier: Modifier = Modifier
) {
    val colors = LocalRaavuColors.current
    val density = LocalDensity.current
    val fontScale = density.fontScale
    val lineColor = colors.metricMark(chart.colorKey)
    val inkColor = colors.metricInk(chart.colorKey)
    val chartHeight = (120f * fontScale.coerceIn(1f, 1.7f)).dp
    val yColWidth = rememberYAxisWidth(chart.yTicks.map { it.label }, minWidth = 36.dp)
    val topPad = 8.dp
    val botPad = 8.dp
    val hPadPx = with(density) { 4.dp.toPx() }
    var scrubIdx by remember(chart) { mutableStateOf<Int?>(null) }
    val currentScrub by rememberUpdatedState(scrubIdx)
    var plotWidthPx by remember { mutableStateOf(1f) }
    val dayCount = dayLabels.size.coerceAtLeast(1)

    val valueText = if (scrubIdx != null && scrubIdx!! in chart.scrubValueTexts.indices) {
        chart.scrubValueTexts[scrubIdx!!]
    } else {
        chart.defaultValueText
    }

    Column(
        modifier = modifier.fillMaxWidth(),
        verticalArrangement = Arrangement.spacedBy(RaavuSpace.xs)
    ) {
        ModuleHeaderRow(
            title = chart.title,
            value = valueText,
            valueColor = inkColor,
            onInfoTap = onInfoTap,
            infoLabel = "About ${chart.title}"
        )
        if (chart.points.isEmpty()) {
            Text(text = chart.emptyMessage, style = RaavuType.footnote, color = colors.inkSecondary)
        } else {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .clearAndSetSemantics { contentDescription = "${chart.spokenLabel}. ${chart.spokenSummary}" },
                verticalAlignment = Alignment.CenterVertically
            ) {
                Canvas(
                    modifier = Modifier
                        .weight(1f)
                        .height(chartHeight)
                        .onSizeChanged { plotWidthPx = it.width.coerceAtLeast(1).toFloat() }
                        .pointerInput(chart.title, dayCount, hPadPx) {
                            detectTapGestures { offset ->
                                val idx = TrendsAxisLayout.lineIndexForTouchX(offset.x, plotWidthPx, dayCount, hPadPx)
                                scrubIdx = if (currentScrub == idx) null else idx
                            }
                        }
                        .pointerInput(chart.title, dayCount, hPadPx) {
                            detectHorizontalDragGestures(
                                onDragEnd = { scrubIdx = null },
                                onDragCancel = { scrubIdx = null }
                            ) { change, _ ->
                                scrubIdx = TrendsAxisLayout.lineIndexForTouchX(change.position.x, plotWidthPx, dayCount, hPadPx)
                            }
                        }
                ) {
                    val topPadPx = topPad.toPx()
                    val botPadPx = botPad.toPx()
                    val plotH = (size.height - topPadPx - botPadPx).coerceAtLeast(1f)
                    val ySpan = (chart.yMax - chart.yMin).coerceAtLeast(0.01)
                    val hPad = 4.dp.toPx()

                    fun xPx(dayIdx: Int): Float =
                        TrendsAxisLayout.linePointX(dayIdx, size.width, dayCount, hPad)
                    fun yPx(v: Double): Float =
                        (topPadPx + (1.0 - ((v - chart.yMin) / ySpan).coerceIn(0.0, 1.0)) * plotH).toFloat()

                    for (tick in chart.yTicks) {
                        val ty = yPx(tick.position)
                        drawLine(colors.hairline, Offset(0f, ty), Offset(size.width, ty), 0.75.dp.toPx())
                    }

                    // Shaded 14-day usual range bands.
                    val bandSegments = chart.bands.groupBy { it.segment }
                    for ((_, seg) in bandSegments) {
                        if (seg.size >= 2) {
                            val area = Path().apply {
                                moveTo(xPx(seg.first().dayIndex), yPx(seg.first().high))
                                for (i in 1 until seg.size) lineTo(xPx(seg[i].dayIndex), yPx(seg[i].high))
                                for (i in seg.lastIndex downTo 0) lineTo(xPx(seg[i].dayIndex), yPx(seg[i].low))
                                close()
                            }
                            drawPath(area, color = colors.band)
                        } else if (seg.size == 1) {
                            val cx = xPx(seg[0].dayIndex)
                            val yTop = yPx(seg[0].high)
                            val yBot = yPx(seg[0].low)
                            val halfW = 6.dp.toPx()
                            drawRect(
                                color = colors.band,
                                topLeft = Offset((cx - halfW).coerceAtLeast(0f), yTop),
                                size = Size(halfW * 2f, (yBot - yTop).coerceAtLeast(2.dp.toPx()))
                            )
                        }
                    }

                    // Metric line segments.
                    val segments = chart.points.groupBy { it.segment }
                    for ((_, seg) in segments) {
                        if (seg.size >= 2) {
                            val path = Path().apply {
                                moveTo(xPx(seg.first().dayIndex), yPx(seg.first().value))
                                for (i in 1 until seg.size) lineTo(xPx(seg[i].dayIndex), yPx(seg[i].value))
                            }
                            drawPath(
                                path,
                                color = lineColor,
                                style = Stroke(2.2.dp.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round)
                            )
                        } else if (seg.size == 1) {
                            drawCircle(lineColor, radius = 3.dp.toPx(), center = Offset(xPx(seg[0].dayIndex), yPx(seg[0].value)))
                        }
                    }
                    chart.points.lastOrNull()?.let { last ->
                        drawCircle(lineColor, radius = 3.5.dp.toPx(), center = Offset(xPx(last.dayIndex), yPx(last.value)))
                    }

                    scrubIdx?.let { sx ->
                        val x = xPx(sx)
                        drawLine(
                            color = colors.inkSecondary.copy(alpha = 0.6f),
                            start = Offset(x, 0f),
                            end = Offset(x, size.height),
                            strokeWidth = 1.dp.toPx(),
                            pathEffect = PathEffect.dashPathEffect(floatArrayOf(5f, 4f))
                        )
                    }
                }
                Spacer(modifier = Modifier.width(6.dp))
                TrendsYAxis(
                    ticks = chart.yTicks,
                    yMin = chart.yMin,
                    yMax = chart.yMax,
                    height = chartHeight,
                    width = yColWidth,
                    topPad = topPad,
                    botPad = botPad
                )
            }
            Row(modifier = Modifier.fillMaxWidth()) {
                TrendsDayXAxis(labels = dayLabels, modifier = Modifier.weight(1f))
                Spacer(modifier = Modifier.width(yColWidth + 6.dp))
            }
        }
        Text(text = chart.caption, style = RaavuType.caption, color = colors.inkSecondary)
    }
}

/**
 * Daily steps bar chart against the dashed 10,000-step reference line (`StepsTrend` in `DashboardCards.swift`),
 * with today's unfinished bar faded while steps are still in progress.
 */
@Composable
fun TrendsStepsChartCanvas(
    chart: TrendsStepsChart,
    dayLabels: List<String>,
    onInfoTap: () -> Unit,
    modifier: Modifier = Modifier
) {
    val colors = LocalRaavuColors.current
    val fontScale = LocalDensity.current.fontScale
    val chartHeight = (120f * fontScale.coerceIn(1f, 1.7f)).dp
    val yColWidth = rememberYAxisWidth(chart.yTicks.map { it.label }, minWidth = 36.dp)
    var scrubIdx by remember(chart) { mutableStateOf<Int?>(null) }
    val currentScrub by rememberUpdatedState(scrubIdx)
    var plotWidthPx by remember { mutableStateOf(1f) }
    val dayCount = dayLabels.size.coerceAtLeast(1)

    val valueText = if (scrubIdx != null && scrubIdx!! in chart.scrubValueTexts.indices) {
        chart.scrubValueTexts[scrubIdx!!]
    } else {
        chart.defaultValueText
    }

    Column(
        modifier = modifier.fillMaxWidth(),
        verticalArrangement = Arrangement.spacedBy(RaavuSpace.xs)
    ) {
        ModuleHeaderRow(
            title = chart.title,
            value = valueText,
            valueColor = colors.activityInk,
            onInfoTap = onInfoTap,
            infoLabel = "About Steps, distance and calories"
        )
        if (chart.bars.isEmpty()) {
            Text(text = chart.emptyMessage, style = RaavuType.footnote, color = colors.inkSecondary)
        } else {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .clearAndSetSemantics { contentDescription = "${chart.spokenLabel}. ${chart.spokenSummary}" },
                verticalAlignment = Alignment.CenterVertically
            ) {
                Canvas(
                    modifier = Modifier
                        .weight(1f)
                        .height(chartHeight)
                        .onSizeChanged { plotWidthPx = it.width.coerceAtLeast(1).toFloat() }
                        .pointerInput(chart.title, dayCount) {
                            detectTapGestures { offset ->
                                val idx = TrendsAxisLayout.barIndexForTouchX(offset.x, plotWidthPx, dayCount)
                                scrubIdx = if (currentScrub == idx) null else idx
                            }
                        }
                        .pointerInput(chart.title, dayCount) {
                            detectHorizontalDragGestures(
                                onDragEnd = { scrubIdx = null },
                                onDragCancel = { scrubIdx = null }
                            ) { change, _ ->
                                scrubIdx = TrendsAxisLayout.barIndexForTouchX(change.position.x, plotWidthPx, dayCount)
                            }
                        }
                ) {
                    val maxY = chart.yMax.coerceAtLeast(1.0)
                    val slotW = size.width / dayCount.toFloat()
                    val barW = (slotW * 0.6f).coerceAtLeast(2.dp.toPx())
                    val corner = CornerRadius(3.dp.toPx(), 3.dp.toPx())

                    for (tick in chart.yTicks) {
                        val ty = (size.height - (tick.position / maxY).coerceIn(0.0, 1.0) * size.height).toFloat()
                        drawLine(colors.hairline, Offset(0f, ty), Offset(size.width, ty), 0.75.dp.toPx())
                    }

                    for (bar in chart.bars) {
                        val hPx = ((bar.steps.toDouble() / maxY).coerceIn(0.0, 1.0) * size.height).toFloat()
                        val left = bar.dayIndex * slotW + (slotW - barW) / 2f
                        val barColor = if (bar.faded) {
                            colors.activity.copy(alpha = colors.inProgressAlpha)
                        } else {
                            colors.activity
                        }
                        if (hPx > 0f) {
                            drawRoundRect(
                                color = barColor,
                                topLeft = Offset(left, size.height - hPx),
                                size = Size(barW, hPx),
                                cornerRadius = corner
                            )
                        }
                    }

                    // Dashed 10,000-step Activity reference line.
                    val goalY = (size.height - (chart.goalSteps / maxY).coerceIn(0.0, 1.0) * size.height).toFloat()
                    drawLine(
                        color = colors.inkSecondary.copy(alpha = 0.7f),
                        start = Offset(0f, goalY),
                        end = Offset(size.width, goalY),
                        strokeWidth = 1.dp.toPx(),
                        pathEffect = PathEffect.dashPathEffect(floatArrayOf(8f, 6f))
                    )

                    scrubIdx?.let { sx ->
                        val cx = sx * slotW + slotW / 2f
                        drawLine(
                            color = colors.inkSecondary.copy(alpha = 0.6f),
                            start = Offset(cx, 0f),
                            end = Offset(cx, size.height),
                            strokeWidth = 1.dp.toPx(),
                            pathEffect = PathEffect.dashPathEffect(floatArrayOf(5f, 4f))
                        )
                    }
                }
                Spacer(modifier = Modifier.width(6.dp))
                TrendsYAxis(
                    ticks = chart.yTicks,
                    yMin = 0.0,
                    yMax = chart.yMax.coerceAtLeast(1.0),
                    height = chartHeight,
                    width = yColWidth,
                    topPad = 0.dp,
                    botPad = 0.dp
                )
            }
            Row(modifier = Modifier.fillMaxWidth()) {
                TrendsDayXAxis(labels = dayLabels, modifier = Modifier.weight(1f))
                Spacer(modifier = Modifier.width(yColWidth + 6.dp))
            }
        }
        Text(text = chart.caption, style = RaavuType.caption, color = colors.inkSecondary)
    }
}

@Composable
private fun TrendsYAxis(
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
private fun TrendsDayXAxis(
    labels: List<String>,
    modifier: Modifier = Modifier
) {
    val colors = LocalRaavuColors.current
    if (labels.isEmpty()) return
    val density = LocalDensity.current
    val textMeasurer = rememberTextMeasurer()
    val labelHeightDp = remember(density.fontScale) {
        with(density) { textMeasurer.measure("9 Nov", style = RaavuType.axis).size.height.toDp() }
    }
    BoxWithConstraints(
        modifier = modifier
            .fillMaxWidth()
            .height(labelHeightDp + 2.dp)
    ) {
        val plotWidthPx = with(density) { maxWidth.toPx() }
        val gapPx = with(density) { 8.dp.toPx() }
        val widths = remember(labels, density.fontScale) {
            labels.map { textMeasurer.measure(it, style = RaavuType.axis, maxLines = 1, softWrap = false).size.width.toFloat() }
        }
        val placed = remember(labels, widths, plotWidthPx, gapPx) {
            TrendsAxisLayout.placeDayLabels(labels, widths, plotWidthPx, gapPx)
        }
        for (p in placed) {
            Text(
                text = p.label,
                style = RaavuType.axis,
                color = colors.inkSecondary,
                maxLines = 1,
                softWrap = false,
                modifier = Modifier.offset { IntOffset(p.leftPx.roundToInt(), 0) }
            )
        }
    }
}
