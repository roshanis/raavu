package local.example.raavu.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.sin

/**
 * Lightweight, zero-dependency Canvas icons matching Raavu's iOS SF Symbols without adding
 * `material-icons-extended` bloat to the APK/AAB. Decorative icons leave contentDescription to
 * their parent interactive element.
 */
@Composable
fun RaavuSymbol(
    name: String,
    tint: Color,
    size: Dp = 18.dp,
    modifier: Modifier = Modifier
) {
    Canvas(modifier = modifier.size(size)) {
        val w = this.size.width
        val h = this.size.height
        val stroke = (w * 0.105f).coerceAtLeast(1.4f)
        val cx = w / 2f
        val cy = h / 2f

        when (name) {
            "sunrise" -> {
                val horizonY = h * 0.78f
                // Upward rising arrow above the sun (mirrors SF Symbol sunrise).
                val arrow = Path().apply {
                    moveTo(cx, h * 0.12f)
                    lineTo(cx, h * 0.34f)
                    moveTo(w * 0.38f, h * 0.22f)
                    lineTo(cx, h * 0.12f)
                    lineTo(w * 0.62f, h * 0.22f)
                }
                drawPath(arrow, tint, style = Stroke(stroke, cap = StrokeCap.Round, join = StrokeJoin.Round))
                drawLine(tint, Offset(w * 0.1f, horizonY), Offset(w * 0.9f, horizonY), stroke, StrokeCap.Round)
                drawArc(
                    color = tint,
                    startAngle = 180f,
                    sweepAngle = 180f,
                    useCenter = false,
                    topLeft = Offset(w * 0.26f, horizonY - w * 0.24f),
                    size = Size(w * 0.48f, w * 0.48f),
                    style = Stroke(stroke, cap = StrokeCap.Round)
                )
                for (angleDeg in listOf(210.0, 330.0)) {
                    val rad = angleDeg * PI / 180.0
                    val r1 = w * 0.32f
                    val r2 = w * 0.42f
                    drawLine(
                        tint,
                        Offset(cx + (cos(rad) * r1).toFloat(), horizonY + (sin(rad) * r1).toFloat()),
                        Offset(cx + (cos(rad) * r2).toFloat(), horizonY + (sin(rad) * r2).toFloat()),
                        stroke,
                        StrokeCap.Round
                    )
                }
            }

            "sunset" -> {
                val horizonY = h * 0.78f
                // Downward setting arrow into the sun + wave under horizon (distinct from sunrise).
                val arrow = Path().apply {
                    moveTo(cx, h * 0.12f)
                    lineTo(cx, h * 0.36f)
                    moveTo(w * 0.38f, h * 0.26f)
                    lineTo(cx, h * 0.36f)
                    lineTo(w * 0.62f, h * 0.26f)
                }
                drawPath(arrow, tint, style = Stroke(stroke, cap = StrokeCap.Round, join = StrokeJoin.Round))
                drawLine(tint, Offset(w * 0.1f, horizonY), Offset(w * 0.9f, horizonY), stroke, StrokeCap.Round)
                drawLine(tint, Offset(w * 0.24f, h * 0.90f), Offset(w * 0.76f, h * 0.90f), stroke * 0.85f, StrokeCap.Round)
                drawArc(
                    color = tint,
                    startAngle = 180f,
                    sweepAngle = 180f,
                    useCenter = false,
                    topLeft = Offset(w * 0.28f, horizonY - w * 0.22f),
                    size = Size(w * 0.44f, w * 0.44f),
                    style = Stroke(stroke, cap = StrokeCap.Round)
                )
                for (angleDeg in listOf(215.0, 325.0)) {
                    val rad = angleDeg * PI / 180.0
                    val r1 = w * 0.30f
                    val r2 = w * 0.40f
                    drawLine(
                        tint,
                        Offset(cx + (cos(rad) * r1).toFloat(), horizonY + (sin(rad) * r1).toFloat()),
                        Offset(cx + (cos(rad) * r2).toFloat(), horizonY + (sin(rad) * r2).toFloat()),
                        stroke,
                        StrokeCap.Round
                    )
                }
            }

            "sun.max" -> {
                val r = w * 0.22f
                drawCircle(tint, radius = r, center = Offset(cx, cy), style = Stroke(stroke))
                for (i in 0 until 8) {
                    val rad = i * (PI / 4.0)
                    val r1 = w * 0.33f
                    val r2 = w * 0.45f
                    drawLine(
                        tint,
                        Offset(cx + (cos(rad) * r1).toFloat(), cy + (sin(rad) * r1).toFloat()),
                        Offset(cx + (cos(rad) * r2).toFloat(), cy + (sin(rad) * r2).toFloat()),
                        stroke,
                        StrokeCap.Round
                    )
                }
            }

            "moon", "moon.zzz" -> {
                val path = Path().apply {
                    moveTo(w * 0.62f, h * 0.16f)
                    cubicTo(w * 0.30f, h * 0.18f, w * 0.16f, h * 0.46f, w * 0.28f, h * 0.72f)
                    cubicTo(w * 0.40f, h * 0.92f, w * 0.72f, h * 0.90f, w * 0.84f, h * 0.68f)
                    cubicTo(w * 0.62f, h * 0.72f, w * 0.46f, h * 0.54f, w * 0.52f, h * 0.32f)
                    cubicTo(w * 0.54f, h * 0.25f, w * 0.58f, h * 0.20f, w * 0.62f, h * 0.16f)
                    close()
                }
                drawPath(path, color = tint)
            }

            "ring" -> {
                drawCircle(tint, radius = w * 0.38f, center = Offset(cx, cy), style = Stroke(stroke * 1.15f))
                drawCircle(tint, radius = w * 0.18f, center = Offset(cx, cy), style = Stroke(stroke * 0.9f))
            }

            "chevron.down" -> {
                val p = Path().apply {
                    moveTo(w * 0.22f, h * 0.36f)
                    lineTo(cx, h * 0.66f)
                    lineTo(w * 0.78f, h * 0.36f)
                }
                drawPath(p, tint, style = Stroke(stroke, cap = StrokeCap.Round, join = StrokeJoin.Round))
            }

            "chevron.up" -> {
                val p = Path().apply {
                    moveTo(w * 0.22f, h * 0.64f)
                    lineTo(cx, h * 0.34f)
                    lineTo(w * 0.78f, h * 0.64f)
                }
                drawPath(p, tint, style = Stroke(stroke, cap = StrokeCap.Round, join = StrokeJoin.Round))
            }

            "chevron.right" -> {
                val p = Path().apply {
                    moveTo(w * 0.36f, h * 0.22f)
                    lineTo(w * 0.66f, cy)
                    lineTo(w * 0.36f, h * 0.78f)
                }
                drawPath(p, tint, style = Stroke(stroke, cap = StrokeCap.Round, join = StrokeJoin.Round))
            }

            "chevron.left" -> {
                val p = Path().apply {
                    moveTo(w * 0.64f, h * 0.22f)
                    lineTo(w * 0.34f, cy)
                    lineTo(w * 0.64f, h * 0.78f)
                }
                drawPath(p, tint, style = Stroke(stroke, cap = StrokeCap.Round, join = StrokeJoin.Round))
            }

            "checkmark.circle.fill" -> {
                drawCircle(tint, radius = w * 0.42f, center = Offset(cx, cy))
                val p = Path().apply {
                    moveTo(w * 0.30f, cy)
                    lineTo(w * 0.45f, h * 0.65f)
                    lineTo(w * 0.72f, h * 0.36f)
                }
                drawPath(p, Color.White, style = Stroke(stroke * 1.05f, cap = StrokeCap.Round, join = StrokeJoin.Round))
            }

            "exclamationmark.circle.fill" -> {
                drawCircle(tint, radius = w * 0.42f, center = Offset(cx, cy))
                drawLine(Color.White, Offset(cx, h * 0.28f), Offset(cx, h * 0.56f), stroke * 1.05f, StrokeCap.Round)
                drawCircle(Color.White, radius = stroke * 0.62f, center = Offset(cx, h * 0.70f))
            }

            "info.circle" -> {
                drawCircle(tint, radius = w * 0.41f, center = Offset(cx, cy), style = Stroke(stroke))
                drawCircle(tint, radius = stroke * 0.55f, center = Offset(cx, h * 0.31f))
                drawLine(tint, Offset(cx, h * 0.46f), Offset(cx, h * 0.72f), stroke, StrokeCap.Round)
            }

            "arrow.up.right" -> {
                val p = Path().apply {
                    moveTo(w * 0.26f, h * 0.74f)
                    lineTo(w * 0.74f, h * 0.26f)
                    moveTo(w * 0.40f, h * 0.26f)
                    lineTo(w * 0.74f, h * 0.26f)
                    lineTo(w * 0.74f, h * 0.60f)
                }
                drawPath(p, tint, style = Stroke(stroke, cap = StrokeCap.Round, join = StrokeJoin.Round))
            }

            "arrow.down.right" -> {
                val p = Path().apply {
                    moveTo(w * 0.26f, h * 0.26f)
                    lineTo(w * 0.74f, h * 0.74f)
                    moveTo(w * 0.40f, h * 0.74f)
                    lineTo(w * 0.74f, h * 0.74f)
                    lineTo(w * 0.74f, h * 0.40f)
                }
                drawPath(p, tint, style = Stroke(stroke, cap = StrokeCap.Round, join = StrokeJoin.Round))
            }

            "heart.fill", "restingHR" -> {
                val p = Path().apply {
                    moveTo(cx, h * 0.82f)
                    cubicTo(w * 0.14f, h * 0.56f, w * 0.12f, h * 0.22f, w * 0.34f, h * 0.20f)
                    cubicTo(w * 0.45f, h * 0.19f, cx, h * 0.28f, cx, h * 0.34f)
                    cubicTo(cx, h * 0.28f, w * 0.55f, h * 0.19f, w * 0.66f, h * 0.20f)
                    cubicTo(w * 0.88f, h * 0.22f, w * 0.86f, h * 0.56f, cx, h * 0.82f)
                    close()
                }
                drawPath(p, tint)
            }

            "waveform.path", "hrv" -> {
                val p = Path().apply {
                    moveTo(w * 0.10f, cy)
                    lineTo(w * 0.28f, cy)
                    lineTo(w * 0.40f, h * 0.22f)
                    lineTo(w * 0.56f, h * 0.78f)
                    lineTo(w * 0.70f, h * 0.38f)
                    lineTo(w * 0.80f, cy)
                    lineTo(w * 0.90f, cy)
                }
                drawPath(p, tint, style = Stroke(stroke, cap = StrokeCap.Round, join = StrokeJoin.Round))
            }

            "thermometer.medium", "temperature" -> {
                drawLine(tint, Offset(cx, h * 0.16f), Offset(cx, h * 0.66f), stroke * 1.4f, StrokeCap.Round)
                drawCircle(tint, radius = w * 0.19f, center = Offset(cx, h * 0.74f))
            }

            "drop.fill", "spo2" -> {
                val p = Path().apply {
                    moveTo(cx, h * 0.14f)
                    cubicTo(w * 0.76f, h * 0.46f, w * 0.80f, h * 0.82f, cx, h * 0.84f)
                    cubicTo(w * 0.20f, h * 0.82f, w * 0.24f, h * 0.46f, cx, h * 0.14f)
                    close()
                }
                drawPath(p, tint)
            }

            "brain.head.profile", "stress" -> {
                drawCircle(tint, radius = w * 0.30f, center = Offset(cx, cy), style = Stroke(stroke))
                drawCircle(tint, radius = w * 0.12f, center = Offset(cx, cy))
            }

            "sparkles" -> {
                val p = Path().apply {
                    moveTo(cx, h * 0.12f)
                    quadraticTo(cx, cy, w * 0.88f, cy)
                    quadraticTo(cx, cy, cx, h * 0.88f)
                    quadraticTo(cx, cy, w * 0.12f, cy)
                    quadraticTo(cx, cy, cx, h * 0.12f)
                    close()
                }
                drawPath(p, tint)
            }

            "figure.walk" -> {
                drawCircle(tint, radius = w * 0.11f, center = Offset(w * 0.54f, h * 0.20f))
                val p = Path().apply {
                    moveTo(w * 0.52f, h * 0.34f)
                    lineTo(w * 0.46f, h * 0.60f)
                    lineTo(w * 0.32f, h * 0.86f)
                    moveTo(w * 0.48f, h * 0.56f)
                    lineTo(w * 0.68f, h * 0.86f)
                    moveTo(w * 0.30f, h * 0.48f)
                    lineTo(w * 0.50f, h * 0.40f)
                    lineTo(w * 0.70f, h * 0.52f)
                }
                drawPath(p, tint, style = Stroke(stroke, cap = StrokeCap.Round, join = StrokeJoin.Round))
            }

            "battery", "battery.0percent", "battery.25percent", "battery.50percent", "battery.75percent", "battery.100percent" -> {
                drawRoundRect(
                    tint,
                    topLeft = Offset(w * 0.08f, h * 0.26f),
                    size = Size(w * 0.74f, h * 0.48f),
                    cornerRadius = CornerRadius(w * 0.08f, w * 0.08f),
                    style = Stroke(stroke)
                )
                val fillFrac = when (name) {
                    "battery.0percent" -> 0f
                    "battery.25percent", "battery" -> 0.28f
                    "battery.50percent" -> 0.52f
                    "battery.75percent" -> 0.76f
                    else -> 1.0f
                }
                if (fillFrac > 0f) {
                    drawRoundRect(
                        tint,
                        topLeft = Offset(w * 0.16f, h * 0.35f),
                        size = Size(w * 0.58f * fillFrac, h * 0.30f),
                        cornerRadius = CornerRadius(w * 0.04f, w * 0.04f)
                    )
                }
                drawLine(tint, Offset(w * 0.88f, h * 0.38f), Offset(w * 0.88f, h * 0.62f), stroke * 1.15f, StrokeCap.Round)
            }

            "chart.line.uptrend.xyaxis" -> {
                val p = Path().apply {
                    moveTo(w * 0.14f, h * 0.20f)
                    lineTo(w * 0.14f, h * 0.82f)
                    lineTo(w * 0.88f, h * 0.82f)
                    moveTo(w * 0.24f, h * 0.66f)
                    lineTo(w * 0.44f, h * 0.46f)
                    lineTo(w * 0.60f, h * 0.56f)
                    lineTo(w * 0.84f, h * 0.26f)
                }
                drawPath(p, tint, style = Stroke(stroke, cap = StrokeCap.Round, join = StrokeJoin.Round))
            }

            "arrow.triangle.2.circlepath" -> {
                drawArc(
                    color = tint,
                    startAngle = -140f,
                    sweepAngle = 140f,
                    useCenter = false,
                    topLeft = Offset(w * 0.16f, h * 0.16f),
                    size = Size(w * 0.68f, h * 0.68f),
                    style = Stroke(stroke, cap = StrokeCap.Round)
                )
                drawArc(
                    color = tint,
                    startAngle = 40f,
                    sweepAngle = 140f,
                    useCenter = false,
                    topLeft = Offset(w * 0.16f, h * 0.16f),
                    size = Size(w * 0.68f, h * 0.68f),
                    style = Stroke(stroke, cap = StrokeCap.Round)
                )
                val head1 = Path().apply {
                    moveTo(w * 0.72f, h * 0.20f)
                    lineTo(w * 0.84f, h * 0.34f)
                    lineTo(w * 0.66f, h * 0.36f)
                }
                val head2 = Path().apply {
                    moveTo(w * 0.28f, h * 0.80f)
                    lineTo(w * 0.16f, h * 0.66f)
                    lineTo(w * 0.34f, h * 0.64f)
                }
                drawPath(head1, tint, style = Stroke(stroke, cap = StrokeCap.Round, join = StrokeJoin.Round))
                drawPath(head2, tint, style = Stroke(stroke, cap = StrokeCap.Round, join = StrokeJoin.Round))
            }

            "dot.radiowaves.left.and.right" -> {
                drawCircle(tint, radius = w * 0.10f, center = Offset(cx, cy))
                for (rFrac in listOf(0.24f, 0.39f)) {
                    val r = w * rFrac
                    drawArc(
                        color = tint,
                        startAngle = -45f,
                        sweepAngle = 90f,
                        useCenter = false,
                        topLeft = Offset(cx - r, cy - r),
                        size = Size(r * 2f, r * 2f),
                        style = Stroke(stroke, cap = StrokeCap.Round)
                    )
                    drawArc(
                        color = tint,
                        startAngle = 135f,
                        sweepAngle = 90f,
                        useCenter = false,
                        topLeft = Offset(cx - r, cy - r),
                        size = Size(r * 2f, r * 2f),
                        style = Stroke(stroke, cap = StrokeCap.Round)
                    )
                }
            }

            "waveform.path.ecg" -> {
                val p = Path().apply {
                    moveTo(w * 0.10f, cy)
                    lineTo(w * 0.28f, cy)
                    lineTo(w * 0.38f, h * 0.24f)
                    lineTo(w * 0.52f, h * 0.76f)
                    lineTo(w * 0.64f, h * 0.36f)
                    lineTo(w * 0.74f, cy)
                    lineTo(w * 0.90f, cy)
                }
                drawPath(p, tint, style = Stroke(stroke, cap = StrokeCap.Round, join = StrokeJoin.Round))
            }

            "gearshape" -> {
                drawCircle(tint, radius = w * 0.16f, center = Offset(cx, cy), style = Stroke(stroke))
                drawCircle(tint, radius = w * 0.30f, center = Offset(cx, cy), style = Stroke(stroke))
                for (i in 0 until 8) {
                    val rad = i * (PI / 4.0)
                    val r1 = w * 0.31f
                    val r2 = w * 0.44f
                    drawLine(
                        tint,
                        Offset(cx + (cos(rad) * r1).toFloat(), cy + (sin(rad) * r1).toFloat()),
                        Offset(cx + (cos(rad) * r2).toFloat(), cy + (sin(rad) * r2).toFloat()),
                        stroke * 1.2f,
                        StrokeCap.Round
                    )
                }
            }

            "eye.slash" -> {
                val eye = Path().apply {
                    moveTo(w * 0.10f, cy)
                    quadraticTo(cx, h * 0.18f, w * 0.90f, cy)
                    quadraticTo(cx, h * 0.82f, w * 0.10f, cy)
                    close()
                }
                drawPath(eye, tint, style = Stroke(stroke, cap = StrokeCap.Round, join = StrokeJoin.Round))
                drawCircle(tint, radius = w * 0.13f, center = Offset(cx, cy), style = Stroke(stroke))
                drawLine(tint, Offset(w * 0.18f, h * 0.82f), Offset(w * 0.82f, h * 0.18f), stroke * 1.1f, StrokeCap.Round)
            }

            "clock" -> {
                drawCircle(tint, radius = w * 0.40f, center = Offset(cx, cy), style = Stroke(stroke))
                drawLine(tint, Offset(cx, cy), Offset(cx, h * 0.26f), stroke, StrokeCap.Round)
                drawLine(tint, Offset(cx, cy), Offset(w * 0.68f, cy), stroke, StrokeCap.Round)
            }

            "clock.arrow.circlepath" -> {
                drawArc(
                    color = tint,
                    startAngle = -55f,
                    sweepAngle = 290f,
                    useCenter = false,
                    topLeft = Offset(w * 0.12f, h * 0.12f),
                    size = Size(w * 0.76f, h * 0.76f),
                    style = Stroke(stroke, cap = StrokeCap.Round)
                )
                val head = Path().apply {
                    moveTo(w * 0.14f, h * 0.22f)
                    lineTo(w * 0.16f, h * 0.40f)
                    lineTo(w * 0.34f, h * 0.34f)
                }
                drawPath(head, tint, style = Stroke(stroke, cap = StrokeCap.Round, join = StrokeJoin.Round))
                drawLine(tint, Offset(cx, cy), Offset(cx, h * 0.30f), stroke, StrokeCap.Round)
                drawLine(tint, Offset(cx, cy), Offset(w * 0.66f, cy), stroke, StrokeCap.Round)
            }

            "bed.double" -> {
                drawLine(tint, Offset(w * 0.12f, h * 0.78f), Offset(w * 0.12f, h * 0.30f), stroke, StrokeCap.Round)
                drawLine(tint, Offset(w * 0.88f, h * 0.78f), Offset(w * 0.88f, h * 0.50f), stroke, StrokeCap.Round)
                drawLine(tint, Offset(w * 0.12f, h * 0.64f), Offset(w * 0.88f, h * 0.64f), stroke, StrokeCap.Round)
                drawRoundRect(
                    tint,
                    topLeft = Offset(w * 0.20f, h * 0.42f),
                    size = Size(w * 0.24f, h * 0.18f),
                    cornerRadius = CornerRadius(w * 0.06f, w * 0.06f),
                    style = Stroke(stroke)
                )
                drawRoundRect(
                    tint,
                    topLeft = Offset(w * 0.48f, h * 0.46f),
                    size = Size(w * 0.34f, h * 0.14f),
                    cornerRadius = CornerRadius(w * 0.06f, w * 0.06f),
                    style = Stroke(stroke)
                )
            }

            "slider.horizontal.3" -> {
                val ys = listOf(h * 0.24f, cy, h * 0.76f)
                val knobs = listOf(w * 0.34f, w * 0.66f, w * 0.44f)
                ys.zip(knobs).forEach { (y, kx) ->
                    drawLine(tint, Offset(w * 0.12f, y), Offset(w * 0.88f, y), stroke, StrokeCap.Round)
                    drawCircle(tint, radius = w * 0.09f, center = Offset(kx, y))
                }
            }

            "sun.horizon" -> {
                val horizonY = h * 0.68f
                drawLine(tint, Offset(w * 0.10f, horizonY), Offset(w * 0.90f, horizonY), stroke, StrokeCap.Round)
                drawArc(
                    color = tint,
                    startAngle = 180f,
                    sweepAngle = 180f,
                    useCenter = false,
                    topLeft = Offset(w * 0.26f, horizonY - w * 0.24f),
                    size = Size(w * 0.48f, w * 0.48f),
                    style = Stroke(stroke, cap = StrokeCap.Round)
                )
                for (angleDeg in listOf(215.0, 270.0, 325.0)) {
                    val rad = angleDeg * PI / 180.0
                    val r1 = w * 0.32f
                    val r2 = w * 0.42f
                    drawLine(
                        tint,
                        Offset(cx + (cos(rad) * r1).toFloat(), horizonY + (sin(rad) * r1).toFloat()),
                        Offset(cx + (cos(rad) * r2).toFloat(), horizonY + (sin(rad) * r2).toFloat()),
                        stroke,
                        StrokeCap.Round
                    )
                }
            }

            "externaldrive" -> {
                drawRoundRect(
                    tint,
                    topLeft = Offset(w * 0.14f, h * 0.24f),
                    size = Size(w * 0.72f, h * 0.52f),
                    cornerRadius = CornerRadius(w * 0.12f, w * 0.12f),
                    style = Stroke(stroke)
                )
                drawLine(tint, Offset(w * 0.14f, h * 0.56f), Offset(w * 0.86f, h * 0.56f), stroke)
                drawCircle(tint, radius = w * 0.055f, center = Offset(w * 0.72f, h * 0.66f))
            }

            "folder", "folder.badge.plus" -> {
                val p = Path().apply {
                    moveTo(w * 0.14f, h * 0.28f)
                    lineTo(w * 0.42f, h * 0.28f)
                    lineTo(w * 0.50f, h * 0.36f)
                    lineTo(w * 0.86f, h * 0.36f)
                    lineTo(w * 0.86f, h * 0.76f)
                    lineTo(w * 0.14f, h * 0.76f)
                    close()
                }
                drawPath(p, tint, style = Stroke(stroke, cap = StrokeCap.Round, join = StrokeJoin.Round))
            }

            "square.and.arrow.up" -> {
                drawLine(tint, Offset(cx, h * 0.14f), Offset(cx, h * 0.56f), stroke, StrokeCap.Round)
                val head = Path().apply {
                    moveTo(w * 0.36f, h * 0.28f)
                    lineTo(cx, h * 0.14f)
                    lineTo(w * 0.64f, h * 0.28f)
                }
                drawPath(head, tint, style = Stroke(stroke, cap = StrokeCap.Round, join = StrokeJoin.Round))
                val box = Path().apply {
                    moveTo(w * 0.30f, h * 0.44f)
                    lineTo(w * 0.18f, h * 0.44f)
                    lineTo(w * 0.18f, h * 0.84f)
                    lineTo(w * 0.82f, h * 0.84f)
                    lineTo(w * 0.82f, h * 0.44f)
                    lineTo(w * 0.70f, h * 0.44f)
                }
                drawPath(box, tint, style = Stroke(stroke, cap = StrokeCap.Round, join = StrokeJoin.Round))
            }

            "arrow.counterclockwise" -> {
                drawArc(
                    color = tint,
                    startAngle = -140f,
                    sweepAngle = 290f,
                    useCenter = false,
                    topLeft = Offset(w * 0.18f, h * 0.18f),
                    size = Size(w * 0.64f, h * 0.64f),
                    style = Stroke(stroke, cap = StrokeCap.Round)
                )
                val tip = Path().apply {
                    moveTo(w * 0.16f, h * 0.22f)
                    lineTo(w * 0.22f, h * 0.40f)
                    lineTo(w * 0.40f, h * 0.34f)
                }
                drawPath(tip, tint, style = Stroke(stroke, cap = StrokeCap.Round, join = StrokeJoin.Round))
            }

            "xmark.circle" -> {
                drawCircle(tint, radius = w * 0.36f, center = Offset(cx, cy), style = Stroke(stroke))
                drawLine(tint, Offset(w * 0.36f, h * 0.36f), Offset(w * 0.64f, h * 0.64f), stroke, StrokeCap.Round)
                drawLine(tint, Offset(w * 0.64f, h * 0.36f), Offset(w * 0.36f, h * 0.64f), stroke, StrokeCap.Round)
            }

            "trash" -> {
                drawLine(tint, Offset(w * 0.18f, h * 0.26f), Offset(w * 0.82f, h * 0.26f), stroke, StrokeCap.Round)
                drawLine(tint, Offset(w * 0.38f, h * 0.16f), Offset(w * 0.62f, h * 0.16f), stroke, StrokeCap.Round)
                val bin = Path().apply {
                    moveTo(w * 0.26f, h * 0.26f)
                    lineTo(w * 0.31f, h * 0.84f)
                    lineTo(w * 0.69f, h * 0.84f)
                    lineTo(w * 0.74f, h * 0.26f)
                }
                drawPath(bin, tint, style = Stroke(stroke, cap = StrokeCap.Round, join = StrokeJoin.Round))
                drawLine(tint, Offset(w * 0.44f, h * 0.40f), Offset(w * 0.44f, h * 0.70f), stroke * 0.85f, StrokeCap.Round)
                drawLine(tint, Offset(w * 0.56f, h * 0.40f), Offset(w * 0.56f, h * 0.70f), stroke * 0.85f, StrokeCap.Round)
            }

            "lock" -> {
                drawRoundRect(
                    tint,
                    topLeft = Offset(w * 0.22f, h * 0.44f),
                    size = Size(w * 0.56f, h * 0.40f),
                    cornerRadius = CornerRadius(w * 0.10f, w * 0.10f),
                    style = Stroke(stroke)
                )
                drawArc(
                    color = tint,
                    startAngle = 180f,
                    sweepAngle = 180f,
                    useCenter = false,
                    topLeft = Offset(w * 0.32f, h * 0.16f),
                    size = Size(w * 0.36f, h * 0.48f),
                    style = Stroke(stroke, cap = StrokeCap.Round)
                )
            }

            else -> {
                // Default subtle dot / ring glyph for fallback symbols.
                drawCircle(tint, radius = w * 0.34f, center = Offset(cx, cy), style = Stroke(stroke))
            }
        }
    }
}
