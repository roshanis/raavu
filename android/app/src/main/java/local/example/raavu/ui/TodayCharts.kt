package local.example.raavu.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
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
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import local.example.raavu.engine.TodayAxisTick
import local.example.raavu.engine.TodayDayRibbon
import local.example.raavu.engine.TodayHourlySteps
import local.example.raavu.engine.TodayHypnogram
import local.example.raavu.engine.TodayIntradaySeries
import local.example.raavu.engine.TodayOvernightHR
import local.example.raavu.engine.TodaySeriesPoint
import local.example.raavu.engine.TodaySleepNightsPicture
import kotlin.math.abs

/**
 * Custom-drawn Compose `Canvas` charts for Raavu Today (no third-party chart library).
 * Every chart receives pre-scaled coordinates, axis labels, and TalkBack summary sentences from
 * Swift (`TodayPageBuilder.swift`).
 */

@Composable
fun ScoreRingCanvas(
    score: Int?,
    color: Color,
    inProgress: Boolean,
    size: Dp = 56.dp
) {
    val colors = LocalRaavuColors.current
    val fill = if (inProgress) color.copy(alpha = colors.inProgressAlpha) else color
    Box(modifier = Modifier.size(size), contentAlignment = Alignment.Center) {
        Canvas(modifier = Modifier.matchParentSize()) {
            val stroke = 5.dp.toPx()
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
            maxLines = 1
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
 * usual hourly steps below it, from 06:00 to 22:00, with peak callouts and TalkBack sentence.
 */
@Composable
fun DayRibbonCanvas(
    ribbon: TodayDayRibbon,
    modifier: Modifier = Modifier
) {
    val colors = LocalRaavuColors.current
    val fontScale = LocalDensity.current.fontScale
    val chartHeight = (92f * fontScale.coerceIn(1f, 1.45f)).dp

    Column(
        modifier = modifier
            .fillMaxWidth()
            .clearAndSetSemantics { contentDescription = ribbon.spokenSummary },
        verticalArrangement = Arrangement.spacedBy(RaavuSpace.xs)
    ) {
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
            val maxY = ribbon.scale.coerceAtLeast(1).toDouble()
            val midY = size.height / 2f
            val halfH = (size.height / 2f) - 4.dp.toPx()

            fun xPx(hour: Double): Float = (((hour - minX) / spanX).coerceIn(0.0, 1.0) * size.width).toFloat()

            // Usual ribbon below midline.
            if (ribbon.usualPoints.size >= 2) {
                val p = Path().apply {
                    moveTo(xPx(ribbon.usualPoints.first().x), midY)
                    for (pt in ribbon.usualPoints) {
                        val h = ((pt.y / maxY).coerceIn(0.0, 1.0) * halfH).toFloat()
                        lineTo(xPx(pt.x), midY + h)
                    }
                    lineTo(xPx(ribbon.usualPoints.last().x), midY)
                    close()
                }
                drawPath(p, color = colors.inkSecondary.copy(alpha = 0.22f))
            }

            // Today ribbon above midline.
            if (ribbon.todayPoints.size >= 2) {
                val p = Path().apply {
                    moveTo(xPx(ribbon.todayPoints.first().x), midY)
                    for (pt in ribbon.todayPoints) {
                        val h = ((pt.y / maxY).coerceIn(0.0, 1.0) * halfH).toFloat()
                        lineTo(xPx(pt.x), midY - h)
                    }
                    lineTo(xPx(ribbon.todayPoints.last().x), midY)
                    close()
                }
                drawPath(p, color = colors.activity.copy(alpha = 0.88f))
            }

            // Midline baseline.
            drawLine(
                color = colors.hairline,
                start = Offset(0f, midY),
                end = Offset(size.width, midY),
                strokeWidth = 1.dp.toPx()
            )

            // Vertical line at end of last whole hour counted.
            val nowX = xPx((ribbon.throughHour + 1).toDouble())
            drawLine(
                color = colors.inkSecondary.copy(alpha = 0.5f),
                start = Offset(nowX, 2.dp.toPx()),
                end = Offset(nowX, size.height - 2.dp.toPx()),
                strokeWidth = 1.dp.toPx(),
                pathEffect = PathEffect.dashPathEffect(floatArrayOf(6f, 6f))
            )
        }
        AxisTicksRow(ticks = ribbon.axisLabels, minPos = 6.0, maxPos = 22.0, fontScale = fontScale)
        if (!ribbon.usualAheadLabel.isNullOrBlank()) {
            Text(
                text = ribbon.usualAheadLabel,
                style = RaavuType.caption,
                color = colors.inkSecondary
            )
        }
    }
}

/**
 * Sleep stages hypnogram (`LastNightCard`): 4 rows (Awake top down to Deep bottom) with
 * vertical stage-change connectors, right-hand stage labels, and clock axis ticks below.
 */
@Composable
fun SleepHypnogramCanvas(
    hypnogram: TodayHypnogram,
    modifier: Modifier = Modifier
) {
    val colors = LocalRaavuColors.current
    val fontScale = LocalDensity.current.fontScale
    val chartHeight = (156f * fontScale.coerceIn(1f, 1.55f)).dp
    val yColWidth = (48f * fontScale.coerceIn(1f, 1.5f)).dp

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

                // Subtle vertical grid lines for clock ticks.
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
            AxisTicksRow(
                ticks = hypnogram.xTicks,
                minPos = 0.0,
                maxPos = hypnogram.domainMinutes.coerceAtLeast(1.0),
                fontScale = fontScale,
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
 * highlighted lowest point dot + aligned X clock axis.
 */
@Composable
fun OvernightHrCanvas(
    hr: TodayOvernightHR,
    modifier: Modifier = Modifier
) {
    val colors = LocalRaavuColors.current
    val fontScale = LocalDensity.current.fontScale
    val chartHeight = (156f * fontScale.coerceIn(1f, 1.55f)).dp
    val yColWidth = (48f * fontScale.coerceIn(1f, 1.5f)).dp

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
                val topPad = 8.dp.toPx()
                val botPad = 14.dp.toPx()
                val plotH = (size.height - topPad - botPad).coerceAtLeast(1f)

                fun xPx(x: Double): Float = ((x / domainX).coerceIn(0.0, 1.0) * size.width).toFloat()
                fun yPx(y: Double): Float = (topPad + (1.0 - ((y - hr.yMin) / ySpan).coerceIn(0.0, 1.0)) * plotH).toFloat()

                // Horizontal grid lines at Y ticks.
                for (tick in hr.yTicks) {
                    val ty = yPx(tick.position)
                    drawLine(colors.hairline, Offset(0f, ty), Offset(size.width, ty), 0.75.dp.toPx())
                }

                // Segmented area + line.
                val segments = hr.points.groupBy { it.segment }
                val floorY = topPad + plotH
                val areaBrush = Brush.verticalGradient(
                    colors = listOf(colors.heartRate.copy(alpha = 0.24f), colors.heartRate.copy(alpha = 0f)),
                    startY = topPad,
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
            YAxisColumn(ticks = hr.yTicks, height = chartHeight, width = yColWidth)
        }
        Row(modifier = Modifier.fillMaxWidth()) {
            AxisTicksRow(
                ticks = hr.xTicks,
                minPos = 0.0,
                maxPos = hr.domainMinutes.coerceAtLeast(1.0),
                fontScale = fontScale,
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
 * sleep-need line; missing nights stay empty gaps.
 */
@Composable
fun SleepNightsPictureCanvas(
    picture: TodaySleepNightsPicture,
    modifier: Modifier = Modifier
) {
    val colors = LocalRaavuColors.current
    val fontScale = LocalDensity.current.fontScale
    val chartHeight = (116f * fontScale.coerceIn(1f, 1.5f)).dp
    val yColWidth = (48f * fontScale.coerceIn(1f, 1.5f)).dp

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
            YAxisColumn(ticks = picture.yTicks, height = chartHeight, width = yColWidth)
        }
        Text(text = picture.caption, style = RaavuType.caption, color = colors.inkSecondary)
    }
}

/**
 * Hourly steps bar chart (`ActivityCard`): 24 hourly columns, shaded unsynced span, "now" line,
 * and 6-hour clock axis.
 */
@Composable
fun HourlyStepsCanvas(
    chart: TodayHourlySteps,
    modifier: Modifier = Modifier
) {
    val colors = LocalRaavuColors.current
    val fontScale = LocalDensity.current.fontScale
    val chartHeight = (120f * fontScale.coerceIn(1f, 1.5f)).dp
    val yColWidth = (48f * fontScale.coerceIn(1f, 1.5f)).dp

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
                val maxY = chart.yMax.coerceAtLeast(1.0)
                val slotW = size.width / 24f
                val dash = PathEffect.dashPathEffect(floatArrayOf(4f, 6f))

                // 6-hour vertical gridlines.
                for (h in listOf(0, 6, 12, 18)) {
                    val x = (h / 24f) * size.width
                    drawLine(colors.hairline, Offset(x, 0f), Offset(x, size.height), 1.dp.toPx(), pathEffect = dash)
                }

                // Shaded unsynced span (today only).
                if (chart.unsyncedStartHour != null && chart.unsyncedEndHour != null) {
                    val left = ((chart.unsyncedStartHour / 24.0).coerceIn(0.0, 1.0) * size.width).toFloat()
                    val right = ((chart.unsyncedEndHour / 24.0).coerceIn(0.0, 1.0) * size.width).toFloat()
                    if (right > left) {
                        drawRect(colors.band, topLeft = Offset(left, 0f), size = Size(right - left, size.height))
                    }
                }

                // Hourly step bars.
                val barW = (slotW * 0.7f).coerceAtLeast(2.dp.toPx())
                val corner = CornerRadius(3.dp.toPx(), 3.dp.toPx())
                for (h in chart.hourlySteps.indices) {
                    val steps = chart.hourlySteps[h]
                    if (steps > 0) {
                        val hPx = ((steps / maxY).coerceIn(0.0, 1.0) * size.height).toFloat()
                        val left = h * slotW + (slotW - barW) / 2f
                        drawRoundRect(
                            color = colors.activity,
                            topLeft = Offset(left, size.height - hPx),
                            size = Size(barW, hPx),
                            cornerRadius = corner
                        )
                    }
                }

                // "now" vertical rule.
                chart.nowHour?.let { nowH ->
                    val nx = ((nowH / 24.0).coerceIn(0.0, 1.0) * size.width).toFloat()
                    drawLine(
                        color = colors.inkSecondary.copy(alpha = 0.55f),
                        start = Offset(nx, 0f),
                        end = Offset(nx, size.height),
                        strokeWidth = 1.dp.toPx()
                    )
                }
            }
            Spacer(modifier = Modifier.width(6.dp))
            YAxisColumn(ticks = chart.yTicks, height = chartHeight, width = yColWidth)
        }
        Row(modifier = Modifier.fillMaxWidth()) {
            AxisTicksRow(
                ticks = chart.xTicks,
                minPos = 0.0,
                maxPos = 24.0,
                fontScale = fontScale,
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
    scrubHour: Double?,
    onScrubChange: (Double?) -> Unit,
    onInfoTap: () -> Unit,
    modifier: Modifier = Modifier
) {
    val colors = LocalRaavuColors.current
    val fontScale = LocalDensity.current.fontScale
    val chartHeight = (116f * fontScale.coerceIn(1f, 1.5f)).dp
    val yColWidth = (48f * fontScale.coerceIn(1f, 1.5f)).dp
    val lineColor = colors.metricMark(series.colorKey)
    val inkColor = colors.metricInk(series.colorKey)
    var plotWidthPx by remember { mutableStateOf(1f) }

    // Nearest point within 90 minutes (1.5 hours) of the crosshair.
    val selectedPoint: TodaySeriesPoint? = remember(scrubHour, series.points) {
        if (scrubHour == null) null
        else series.points.minByOrNull { abs(it.x - scrubHour) }?.takeIf { abs(it.x - scrubHour) <= 1.5 }
    }
    val headerValue = if (scrubHour != null) {
        if (selectedPoint != null) "${selectedPoint.clock} · ${selectedPoint.valueText}"
        else "no reading"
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
                            onScrubChange(if (scrubHour != null && abs(scrubHour - hr) < 0.75) null else hr)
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
                val topPad = 6.dp.toPx()
                val botPad = 6.dp.toPx()
                val plotH = (size.height - topPad - botPad).coerceAtLeast(1f)

                fun xPx(hour: Double): Float = ((hour / 24.0).coerceIn(0.0, 1.0) * size.width).toFloat()
                fun yPx(y: Double): Float = (topPad + (1.0 - ((y - series.yMin) / ySpan).coerceIn(0.0, 1.0)) * plotH).toFloat()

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
            YAxisColumn(ticks = series.yTicks, height = chartHeight, width = yColWidth)
        }
        Row(modifier = Modifier.fillMaxWidth()) {
            AxisTicksRow(
                ticks = series.xTicks,
                minPos = 0.0,
                maxPos = 24.0,
                fontScale = fontScale,
                modifier = Modifier.weight(1f)
            )
            Spacer(modifier = Modifier.width(yColWidth + 6.dp))
        }
        Text(text = series.caption, style = RaavuType.caption, color = colors.inkSecondary)
    }
}

@Composable
private fun YAxisColumn(
    ticks: List<TodayAxisTick>,
    height: Dp,
    width: Dp
) {
    val colors = LocalRaavuColors.current
    // Ticks arrive low -> mid -> high; display top (high) -> mid -> bottom (low).
    val ordered = remember(ticks) { ticks.sortedByDescending { it.position } }
    Column(
        modifier = Modifier
            .width(width)
            .height(height),
        verticalArrangement = Arrangement.SpaceBetween
    ) {
        for (t in ordered) {
            Text(
                text = t.label,
                style = RaavuType.axis,
                color = colors.inkSecondary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
        }
    }
}

@Composable
private fun AxisTicksRow(
    ticks: List<TodayAxisTick>,
    minPos: Double,
    maxPos: Double,
    fontScale: Float,
    modifier: Modifier = Modifier
) {
    val colors = LocalRaavuColors.current
    if (ticks.isEmpty()) return
    // Thin labels automatically at large text sizes so clock labels never touch or clip.
    val visibleTicks = remember(ticks, fontScale) {
        when {
            fontScale >= 1.7f && ticks.size > 2 -> listOf(ticks.first(), ticks.last())
            fontScale >= 1.35f && ticks.size > 3 -> listOf(ticks.first(), ticks[ticks.size / 2], ticks.last())
            else -> ticks
        }
    }
    Row(
        modifier = modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.SpaceBetween
    ) {
        for (tick in visibleTicks) {
            Text(
                text = tick.label,
                style = RaavuType.axis,
                color = colors.inkSecondary,
                maxLines = 1,
                softWrap = false
            )
        }
    }
}
