package local.example.raavu.ui

import android.content.Context
import android.provider.Settings
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/**
 * Raavu light and dark color tokens, spacing, and typography mirroring
 * `ios/RingDiary/Shared/Palette.swift` and `MomentCards.swift` (`MomentWash`) so Android matches
 * the iPhone Today screen's calm palette, WCAG contrast ink variants, and Night moment dim look.
 */
@Immutable
data class RaavuColors(
    val isDark: Boolean,
    val page: Color,
    val card: Color,
    val hairline: Color,
    val track: Color,
    val band: Color,
    val prominent: Color,
    val inkPrimary: Color,
    val inkSecondary: Color,
    val onProminent: Color,
    val readiness: Color,
    val readinessInk: Color,
    val sleep: Color,
    val sleepInk: Color,
    val activity: Color,
    val activityInk: Color,
    val heartRate: Color,
    val heartRateInk: Color,
    val hrv: Color,
    val hrvInk: Color,
    val spo2: Color,
    val spo2Ink: Color,
    val stress: Color,
    val stressInk: Color,
    val temperature: Color,
    val temperatureInk: Color,
    val battery: Color,
    val stageDeep: Color,
    val stageLight: Color,
    val stageRem: Color,
    val stageAwake: Color,
    val statusGood: Color,
    val statusGoodInk: Color,
    val statusFair: Color,
    val statusFairInk: Color,
    val statusLow: Color,
    val statusLowInk: Color,
    val morningGlow: Color,
    val dayGlow: Color,
    val eveningGlow: Color,
    val nightGround: Color,
    val nightAmber: Color,
    val nightAmberDim: Color,
    val inProgressAlpha: Float
) {
    fun metricMark(colorKey: String): Color = when (colorKey) {
        "readiness" -> readiness
        "sleep" -> sleep
        "activity" -> activity
        "heart_rate", "restingHR" -> heartRate
        "hrv" -> hrv
        "spo2" -> spo2
        "stress" -> stress
        "temperature" -> temperature
        "stage_deep" -> stageDeep
        "battery" -> battery
        else -> inkPrimary
    }

    fun metricInk(colorKey: String): Color = when (colorKey) {
        "readiness" -> readinessInk
        "sleep" -> sleepInk
        "activity" -> activityInk
        "heart_rate", "restingHR" -> heartRateInk
        "hrv" -> hrvInk
        "spo2" -> spo2Ink
        "stress" -> stressInk
        "temperature" -> temperatureInk
        "stage_deep" -> stageDeep
        else -> inkPrimary
    }

    fun stageColor(stage: String): Color = when (stage) {
        "deep" -> stageDeep
        "rem" -> stageRem
        "awake" -> stageAwake
        else -> stageLight
    }

    fun momentGlowColor(moment: String?): Color? = when (moment) {
        "morning" -> morningGlow
        "day" -> dayGlow
        "evening" -> eveningGlow
        else -> null
    }

    /**
     * Top wash tint per moment matching `MomentWash.tint` in `MomentCards.swift:481-488`.
     */
    fun momentWashTint(moment: String?): Color? = when (moment) {
        "morning" -> morningGlow.copy(alpha = if (isDark) 0.20f else 0.10f)
        "day" -> dayGlow.copy(alpha = if (isDark) 0.20f else 0.06f)
        "evening" -> eveningGlow.copy(alpha = if (isDark) 0.26f else 0.05f)
        else -> null
    }
}

object RaavuPalette {
    val Light = RaavuColors(
        isDark = false,
        page = Color(0xFFF4F3EF),
        card = Color(0xFFFFFFFF),
        hairline = Color(0xFFE6E4DE),
        track = Color(0xFFECEBE6),
        band = Color(0x0F17181A),
        prominent = Color(0xFF14352A),
        inkPrimary = Color(0xFF17181A),
        inkSecondary = Color(0xFF67696E),
        onProminent = Color(0xFFFFFFFF),
        readiness = Color(0xFF16A37F),
        readinessInk = Color(0xFF0E7C60),
        sleep = Color(0xFF5866F2),
        sleepInk = Color(0xFF3F4BD8),
        activity = Color(0xFFEF8A1F),
        activityInk = Color(0xFFA85600),
        heartRate = Color(0xFFE2475F),
        heartRateInk = Color(0xFFC02A43),
        hrv = Color(0xFF0F9AAE),
        hrvInk = Color(0xFF0B7686),
        spo2 = Color(0xFF3A8FD6),
        spo2Ink = Color(0xFF1F6FB0),
        stress = Color(0xFF9A6BD1),
        stressInk = Color(0xFF7A4BB5),
        temperature = Color(0xFFC75B86),
        temperatureInk = Color(0xFFA8406B),
        battery = Color(0xFF8E9196),
        stageDeep = Color(0xFF2D3AA8),
        stageLight = Color(0xFF8A97FF),
        stageRem = Color(0xFFD46BC0),
        stageAwake = Color(0xFFF0B440),
        statusGood = Color(0xFF16A37F),
        statusGoodInk = Color(0xFF0E7C60),
        statusFair = Color(0xFFD9822B),
        statusFairInk = Color(0xFFA8590F),
        statusLow = Color(0xFFD64545),
        statusLowInk = Color(0xFFD64545),
        morningGlow = Color(0xFFE9A23B),
        dayGlow = Color(0xFF2FA36F),
        eveningGlow = Color(0xFF6C63C7),
        nightGround = Color(0xFF050806),
        nightAmber = Color(0xFFD9A166),
        nightAmberDim = Color(0xFF997A54),
        inProgressAlpha = 0.45f
    )

    val Dark = RaavuColors(
        isDark = true,
        page = Color(0xFF0B1A13),
        card = Color(0xFF12261C),
        hairline = Color(0xFF24392E),
        track = Color(0xFF1F3329),
        band = Color(0x17F1F1F2),
        prominent = Color(0xFF1E3A2C),
        inkPrimary = Color(0xFFF1F1F2),
        inkSecondary = Color(0xFFA0A2A8),
        onProminent = Color(0xFFF1F1F2),
        readiness = Color(0xFF34C79B),
        readinessInk = Color(0xFF34C79B),
        sleep = Color(0xFF8590FF),
        sleepInk = Color(0xFF8590FF),
        activity = Color(0xFFF6A24C),
        activityInk = Color(0xFFF6A24C),
        heartRate = Color(0xFFF26D82),
        heartRateInk = Color(0xFFF26D82),
        hrv = Color(0xFF3FC6D6),
        hrvInk = Color(0xFF3FC6D6),
        spo2 = Color(0xFF62AEEE),
        spo2Ink = Color(0xFF62AEEE),
        stress = Color(0xFFB690E8),
        stressInk = Color(0xFFB690E8),
        temperature = Color(0xFFE47FA6),
        temperatureInk = Color(0xFFE47FA6),
        battery = Color(0xFF8E9196),
        stageDeep = Color(0xFF5664E0),
        stageLight = Color(0xFF97A2FF),
        stageRem = Color(0xFFE66BC9),
        stageAwake = Color(0xFFF0B440),
        statusGood = Color(0xFF34C79B),
        statusGoodInk = Color(0xFF34C79B),
        statusFair = Color(0xFFF0A04B),
        statusFairInk = Color(0xFFF0A04B),
        statusLow = Color(0xFFF06A6A),
        statusLowInk = Color(0xFFF06A6A),
        morningGlow = Color(0xFFF0B45A),
        dayGlow = Color(0xFF3FC6A0),
        eveningGlow = Color(0xFF8C84E0),
        nightGround = Color(0xFF050806),
        nightAmber = Color(0xFFD9A166),
        nightAmberDim = Color(0xFF997A54),
        inProgressAlpha = 0.70f
    )
}

object RaavuSpace {
    val xs = 4.dp
    val s = 8.dp
    val m = 12.dp
    val l = 16.dp
    val xl = 20.dp
    val xxl = 24.dp
    val maxPageWidth = 640.dp
}

object RaavuRadius {
    val card = 22.dp
    val inner = 14.dp
    val mark = 4.dp
}

object RaavuType {
    val pageTitle = TextStyle(fontSize = 32.sp, lineHeight = 38.sp, fontWeight = FontWeight.Bold)
    val leadNumber = TextStyle(
        fontSize = 76.sp,
        lineHeight = 82.sp,
        fontWeight = FontWeight.Light,
        fontFeatureSettings = "tnum"
    )
    val heroNumber = TextStyle(
        fontSize = 28.sp,
        lineHeight = 34.sp,
        fontWeight = FontWeight.SemiBold,
        fontFeatureSettings = "tnum"
    )
    val statNumber = TextStyle(
        fontSize = 22.sp,
        lineHeight = 28.sp,
        fontWeight = FontWeight.SemiBold,
        fontFeatureSettings = "tnum"
    )
    val rowNumber = TextStyle(
        fontSize = 20.sp,
        lineHeight = 26.sp,
        fontWeight = FontWeight.SemiBold,
        fontFeatureSettings = "tnum"
    )
    val cardTitle = TextStyle(fontSize = 20.sp, lineHeight = 26.sp, fontWeight = FontWeight.SemiBold)
    val moduleTitle = TextStyle(fontSize = 15.sp, lineHeight = 21.sp, fontWeight = FontWeight.SemiBold)
    val body = TextStyle(fontSize = 15.sp, lineHeight = 22.sp, fontWeight = FontWeight.Normal)
    val footnote = TextStyle(fontSize = 13.sp, lineHeight = 19.sp, fontWeight = FontWeight.Normal)
    val caption = TextStyle(fontSize = 13.sp, lineHeight = 18.sp, fontWeight = FontWeight.Normal)
    val axis = TextStyle(
        fontSize = 11.sp,
        lineHeight = 14.sp,
        fontWeight = FontWeight.Normal,
        fontFeatureSettings = "tnum"
    )
    val monoBody = TextStyle(
        fontSize = 15.sp,
        lineHeight = 21.sp,
        fontFamily = FontFamily.Default,
        fontFeatureSettings = "tnum"
    )
}

val LocalRaavuColors = staticCompositionLocalOf { RaavuPalette.Light }
val LocalReduceMotion = staticCompositionLocalOf { false }

/**
 * Checks Android's "Remove animations" accessibility setting (`ANIMATOR_DURATION_SCALE == 0`
 * or `TRANSITION_ANIMATOR_SCALE == 0`).
 */
fun isReduceMotionEnabled(context: Context): Boolean {
    return try {
        val dur = Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f)
        val trans = Settings.Global.getFloat(context.contentResolver, Settings.Global.TRANSITION_ANIMATION_SCALE, 1f)
        dur == 0f || trans == 0f
    } catch (_: Exception) {
        false
    }
}

@Composable
fun RaavuTheme(
    forceDark: Boolean? = null,
    content: @Composable () -> Unit
) {
    val isDark = forceDark ?: isSystemInDarkTheme()
    val colors = if (isDark) RaavuPalette.Dark else RaavuPalette.Light
    val context = LocalContext.current
    val reduceMotion = isReduceMotionEnabled(context)

    val m3Scheme = if (isDark) {
        darkColorScheme(
            primary = colors.readiness,
            onPrimary = colors.nightGround,
            secondary = colors.sleep,
            background = colors.page,
            onBackground = colors.inkPrimary,
            surface = colors.card,
            onSurface = colors.inkPrimary,
            surfaceVariant = colors.track,
            onSurfaceVariant = colors.inkSecondary,
            surfaceContainerLowest = colors.page,
            surfaceContainerLow = colors.page,
            surfaceContainer = colors.card,
            surfaceContainerHigh = colors.card,
            surfaceContainerHighest = colors.track,
            outline = colors.hairline,
            error = colors.statusLow
        )
    } else {
        lightColorScheme(
            primary = colors.prominent,
            onPrimary = colors.onProminent,
            secondary = colors.sleep,
            background = colors.page,
            onBackground = colors.inkPrimary,
            surface = colors.card,
            onSurface = colors.inkPrimary,
            surfaceVariant = colors.track,
            onSurfaceVariant = colors.inkSecondary,
            surfaceContainerLowest = colors.page,
            surfaceContainerLow = colors.page,
            surfaceContainer = colors.card,
            surfaceContainerHigh = colors.card,
            surfaceContainerHighest = colors.track,
            outline = colors.hairline,
            error = colors.statusLow
        )
    }

    CompositionLocalProvider(
        LocalRaavuColors provides colors,
        LocalReduceMotion provides reduceMotion
    ) {
        MaterialTheme(
            colorScheme = m3Scheme,
            typography = Typography(
                titleLarge = RaavuType.cardTitle,
                titleMedium = RaavuType.moduleTitle,
                bodyLarge = RaavuType.body,
                bodyMedium = RaavuType.body,
                bodySmall = RaavuType.footnote,
                labelMedium = RaavuType.caption
            ),
            content = content
        )
    }
}
