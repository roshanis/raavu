package local.example.raavu.ui

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.hideFromAccessibility
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import local.example.raavu.engine.TodayActivity
import local.example.raavu.engine.TodayBatteryRow
import local.example.raavu.engine.TodayContributor
import local.example.raavu.engine.TodayDayChoice
import local.example.raavu.engine.TodayDrift
import local.example.raavu.engine.TodayExplainer
import local.example.raavu.engine.TodayHero
import local.example.raavu.engine.TodayHeroScore
import local.example.raavu.engine.TodayLastNight
import local.example.raavu.engine.TodayNightPage
import local.example.raavu.engine.TodayNudge
import local.example.raavu.engine.TodayScoreDetail
import local.example.raavu.engine.TodayScorePoints
import local.example.raavu.engine.TodaySlot
import local.example.raavu.engine.TodayStageTotal
import local.example.raavu.engine.TodayStepsNow
import local.example.raavu.engine.TodayThroughTheDay
import local.example.raavu.engine.TodayTonight
import local.example.raavu.engine.TodayVital
import local.example.raavu.engine.TodayVitals
import local.example.raavu.engine.TodayYourDay

// MARK: - Core Card Primitives

@Composable
fun DashCard(
    modifier: Modifier = Modifier,
    title: String? = null,
    trailing: String? = null,
    backgroundBrush: Brush? = null,
    backdrop: (@Composable BoxScope.() -> Unit)? = null,
    content: @Composable ColumnScope.() -> Unit
) {
    val colors = LocalRaavuColors.current
    val shape = RoundedCornerShape(RaavuRadius.card)
    val fontScale = LocalDensity.current.fontScale
    Box(
        modifier = modifier
            .fillMaxWidth()
            .clip(shape)
            .background(colors.card)
            .then(if (backgroundBrush != null) Modifier.background(backgroundBrush) else Modifier)
            .border(0.75.dp, colors.hairline, shape)
    ) {
        if (backdrop != null) {
            backdrop()
        }
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(RaavuSpace.xl),
            verticalArrangement = Arrangement.spacedBy(RaavuSpace.l)
        ) {
            if (title != null) {
                if (fontScale >= 1.4f && trailing != null) {
                    Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                        Text(
                            text = title,
                            style = RaavuType.cardTitle,
                            color = colors.inkPrimary,
                            modifier = Modifier.semantics { heading() }
                        )
                        Text(text = trailing, style = RaavuType.footnote, color = colors.inkSecondary)
                    }
                } else {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Text(
                            text = title,
                            style = RaavuType.cardTitle,
                            color = colors.inkPrimary,
                            modifier = Modifier
                                .weight(1f, fill = false)
                                .semantics { heading() }
                        )
                        if (trailing != null) {
                            Spacer(modifier = Modifier.width(RaavuSpace.s))
                            Text(text = trailing, style = RaavuType.footnote, color = colors.inkSecondary)
                        }
                    }
                }
            }
            content()
        }
    }
}

@Composable
fun RaavuHairline(modifier: Modifier = Modifier) {
    val colors = LocalRaavuColors.current
    HorizontalDivider(modifier = modifier.fillMaxWidth(), thickness = 0.75.dp, color = colors.hairline)
}

@Composable
fun ModuleHeaderRow(
    title: String,
    value: String? = null,
    valueColor: Color = LocalRaavuColors.current.inkSecondary,
    onInfoTap: (() -> Unit)? = null,
    infoLabel: String = "About $title"
) {
    val colors = LocalRaavuColors.current
    val fontScale = LocalDensity.current.fontScale
    if (fontScale >= 1.45f) {
        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Text(
                    text = title,
                    style = RaavuType.moduleTitle,
                    color = colors.inkPrimary,
                    modifier = Modifier.weight(1f)
                )
                if (onInfoTap != null) {
                    InfoIconButton(label = infoLabel, onClick = onInfoTap)
                }
            }
            if (!value.isNullOrBlank()) {
                Text(text = value, style = RaavuType.footnote, color = valueColor)
            }
        }
    } else {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(RaavuSpace.s)
        ) {
            Row(
                modifier = Modifier.weight(1f),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    text = title,
                    style = RaavuType.moduleTitle,
                    color = colors.inkPrimary,
                    modifier = Modifier.weight(1f, fill = false)
                )
                if (onInfoTap != null) {
                    InfoIconButton(label = infoLabel, onClick = onInfoTap)
                }
            }
            if (!value.isNullOrBlank()) {
                Text(
                    text = value,
                    style = RaavuType.footnote,
                    color = valueColor,
                    textAlign = TextAlign.End
                )
            }
        }
    }
}

@Composable
fun InfoIconButton(label: String, onClick: () -> Unit) {
    val colors = LocalRaavuColors.current
    Box(
        modifier = Modifier
            .defaultMinSize(minWidth = 48.dp, minHeight = 48.dp)
            .clip(CircleShape)
            .clickable(role = Role.Button, onClick = onClick)
            .semantics { contentDescription = label },
        contentAlignment = Alignment.Center
    ) {
        RaavuSymbol(name = "info.circle", tint = colors.inkSecondary, size = 18.dp)
    }
}

@Composable
fun FoldCardContainer(
    slot: TodaySlot,
    onToggle: () -> Unit,
    modifier: Modifier = Modifier,
    content: @Composable () -> Unit
) {
    val colors = LocalRaavuColors.current
    val fontScale = LocalDensity.current.fontScale
    val reduceMotion = LocalReduceMotion.current

    Column(
        modifier = modifier
            .fillMaxWidth()
            .testTag("today_slot_${slot.key}")
    ) {
        if (!slot.isOpen) {
            val shape = RoundedCornerShape(RaavuRadius.card)
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .defaultMinSize(minHeight = 56.dp)
                    .clip(shape)
                    .background(colors.card)
                    .border(0.75.dp, colors.hairline, shape)
                    .clickable(role = Role.Button, onClick = onToggle)
                    .semantics(mergeDescendants = true) {
                        contentDescription = slot.foldedSpoken ?: "${slot.title}, folded"
                    }
                    .padding(horizontal = RaavuSpace.xl, vertical = RaavuSpace.l)
            ) {
                if (fontScale >= 1.5f) {
                    Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.xs)) {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.SpaceBetween,
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Text(
                                text = slot.title,
                                style = RaavuType.cardTitle,
                                color = colors.inkPrimary,
                                modifier = Modifier.weight(1f)
                            )
                            RaavuSymbol(name = "chevron.down", tint = colors.inkSecondary, size = 16.dp)
                        }
                        if (!slot.foldedSummary.isNullOrBlank()) {
                            Text(
                                text = slot.foldedSummary,
                                style = RaavuType.body,
                                color = colors.inkSecondary
                            )
                        }
                    }
                } else {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(RaavuSpace.s)
                    ) {
                        Text(
                            text = slot.title,
                            style = RaavuType.cardTitle,
                            color = colors.inkPrimary,
                            modifier = Modifier.weight(1f)
                        )
                        if (!slot.foldedSummary.isNullOrBlank()) {
                            Text(
                                text = slot.foldedSummary,
                                style = RaavuType.body,
                                color = colors.inkSecondary
                            )
                        }
                        RaavuSymbol(name = "chevron.down", tint = colors.inkSecondary, size = 16.dp)
                    }
                }
            }
        } else {
            AnimatedVisibility(
                visible = true,
                enter = if (reduceMotion) EnterTransition.None else fadeIn() + expandVertically(),
                exit = if (reduceMotion) ExitTransition.None else fadeOut() + shrinkVertically()
            ) {
                Column(modifier = Modifier.fillMaxWidth()) {
                    content()
                    if (slot.foldable) {
                        Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .defaultMinSize(minHeight = 48.dp)
                                .clickable(role = Role.Button, onClick = onToggle)
                                .semantics(mergeDescendants = true) {
                                    contentDescription = "${slot.showLessLabel}, ${slot.title}"
                                }
                                .padding(horizontal = RaavuSpace.s, vertical = RaavuSpace.xs)
                                .testTag("fold_less_${slot.key}"),
                            contentAlignment = Alignment.CenterEnd
                        ) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(4.dp)
                            ) {
                                Text(
                                    text = slot.showLessLabel,
                                    style = RaavuType.footnote.copy(fontWeight = FontWeight.Medium),
                                    color = colors.inkSecondary
                                )
                                RaavuSymbol(name = "chevron.up", tint = colors.inkSecondary, size = 14.dp)
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Day Header & Banners

@Composable
fun DayHeaderSection(
    title: String,
    selectedLongDay: String,
    subtitle: String?,
    momentSymbol: String?,
    momentGlow: String?,
    canJumpToToday: Boolean,
    showUpdating: Boolean,
    hasPreviousDay: Boolean,
    hasNextDay: Boolean,
    onOpenDayPicker: () -> Unit,
    onJumpToToday: () -> Unit,
    onMoveDay: (Int) -> Unit,
    modifier: Modifier = Modifier
) {
    val colors = LocalRaavuColors.current
    val fontScale = LocalDensity.current.fontScale
    val glowColor = colors.momentGlowColor(momentGlow)
    val quietInk = if (glowColor != null) colors.inkPrimary else colors.inkSecondary

    val actions = buildList {
        if (hasPreviousDay) {
            add(CustomAccessibilityAction("Previous day") {
                onMoveDay(-1)
                true
            })
        }
        if (hasNextDay) {
            add(CustomAccessibilityAction("Next day") {
                onMoveDay(1)
                true
            })
        }
    }

    Column(
        modifier = modifier
            .fillMaxWidth()
            .testTag("today_header")
            .padding(horizontal = 4.dp, vertical = RaavuSpace.xs),
        verticalArrangement = Arrangement.spacedBy(4.dp)
    ) {
        val headerPicker: @Composable () -> Unit = {
            Row(
                modifier = Modifier
                    .defaultMinSize(minHeight = 48.dp)
                    .clip(RoundedCornerShape(RaavuRadius.inner))
                    .clickable(role = Role.Button, onClick = onOpenDayPicker)
                    .semantics(mergeDescendants = true) {
                        heading()
                        contentDescription = "Day shown: $selectedLongDay. Tap to choose a day."
                        if (actions.isNotEmpty()) customActions = actions
                    }
                    .padding(vertical = 4.dp, horizontal = 2.dp)
                    .testTag("day_picker_button"),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                if (momentSymbol != null) {
                    RaavuSymbol(name = momentSymbol, tint = quietInk, size = 24.dp)
                }
                Text(
                    text = title,
                    style = RaavuType.pageTitle,
                    color = colors.inkPrimary
                )
                RaavuSymbol(name = "chevron.down", tint = quietInk, size = 18.dp)
            }
        }

        val todayPill: @Composable () -> Unit = {
            Surface(
                shape = RoundedCornerShape(50),
                color = colors.card,
                border = BorderStroke(1.dp, colors.hairline),
                modifier = Modifier
                    .defaultMinSize(minWidth = 48.dp, minHeight = 48.dp)
                    .clip(RoundedCornerShape(50))
                    .clickable(role = Role.Button, onClick = onJumpToToday)
                    .semantics { contentDescription = "Return to today" }
                    .testTag("jump_today_button")
            ) {
                Box(
                    modifier = Modifier.padding(horizontal = 14.dp, vertical = 10.dp),
                    contentAlignment = Alignment.Center
                ) {
                    Text(
                        text = "Today",
                        style = RaavuType.footnote.copy(fontWeight = FontWeight.SemiBold),
                        color = colors.inkPrimary
                    )
                }
            }
        }

        if (fontScale >= 1.45f && canJumpToToday) {
            Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.xs)) {
                headerPicker()
                todayPill()
            }
        } else {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Box(modifier = Modifier.weight(1f)) { headerPicker() }
                if (canJumpToToday) {
                    Spacer(modifier = Modifier.width(RaavuSpace.s))
                    todayPill()
                }
            }
        }

        if (!subtitle.isNullOrBlank() || showUpdating) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                if (!subtitle.isNullOrBlank()) {
                    Text(
                        text = subtitle,
                        style = RaavuType.footnote,
                        color = quietInk,
                        modifier = Modifier.testTag("day_header_subtitle")
                    )
                }
                if (showUpdating) {
                    CircularProgressIndicator(
                        modifier = Modifier.size(14.dp),
                        strokeWidth = 2.dp,
                        color = quietInk
                    )
                }
            }
        }
    }
}

@Composable
fun RaavuBanner(
    text: String,
    symbol: String = "exclamationmark.circle.fill",
    modifier: Modifier = Modifier
) {
    val colors = LocalRaavuColors.current
    val shape = RoundedCornerShape(RaavuRadius.inner)
    Row(
        modifier = modifier
            .fillMaxWidth()
            .clip(shape)
            .background(colors.card)
            .border(1.dp, colors.statusFair.copy(alpha = 0.5f), shape)
            .padding(RaavuSpace.l),
        horizontalArrangement = Arrangement.spacedBy(RaavuSpace.m),
        verticalAlignment = Alignment.Top
    ) {
        RaavuSymbol(name = symbol, tint = colors.statusFairInk, size = 18.dp, modifier = Modifier.padding(top = 2.dp))
        Text(text = text, style = RaavuType.body, color = colors.inkPrimary, modifier = Modifier.weight(1f))
    }
}

// MARK: - Score Hero Card & Morning Fold Row

@OptIn(ExperimentalFoundationApi::class)
private fun Modifier.scoreInteractive(
    hasComparisons: Boolean,
    onClick: () -> Unit,
    onLongClick: () -> Unit
): Modifier = if (hasComparisons) {
    combinedClickable(
        role = Role.Button,
        onClick = onClick,
        onLongClick = onLongClick
    )
} else {
    clickable(role = Role.Button, onClick = onClick)
}

/**
 * Subtle Ambient backdrop behind ScoreHeroCard mirroring `AmbientBackdrop.swift` (faint vertical
 * tint + upper-right horizon disc & line + personal-best halo). Decorative only: hidden from
 * TalkBack, never blocks taps, omitted under Plain look.
 */
@Composable
private fun BoxScope.AmbientHeroBackdrop(
    mood: String,
    glow: Boolean,
    modifier: Modifier = Modifier
) {
    val colors = LocalRaavuColors.current
    val tint = when (mood) {
        "warm" -> if (colors.isDark) Color(0xFFF0B45A) else Color(0xFFE9A23B)
        "calm" -> if (colors.isDark) Color(0xFF7FA6F5) else Color(0xFF5B8DEF)
        "soft" -> Color(0xFF8FB09C)
        "evening" -> if (colors.isDark) Color(0xFF8C84E0) else Color(0xFF6C63C7)
        else -> return
    }
    androidx.compose.foundation.Canvas(
        modifier = modifier
            .matchParentSize()
            .testTag("ambient_backdrop_$mood")
            .clearAndSetSemantics { hideFromAccessibility() }
    ) {
        val w = size.width
        val h = size.height
        val gradH = minOf(h, 320.dp.toPx())
        drawRect(
            brush = Brush.verticalGradient(
                colors = listOf(tint.copy(alpha = 0.09f), tint.copy(alpha = 0.02f), Color.Transparent),
                startY = 0f,
                endY = gradH
            ),
            size = androidx.compose.ui.geometry.Size(w, gradH)
        )
        val cx = w * 0.80f
        val discRadius = 27.dp.toPx()
        val discCy = 22.dp.toPx() + discRadius
        drawCircle(color = tint.copy(alpha = 0.06f), radius = discRadius, center = androidx.compose.ui.geometry.Offset(cx, discCy))
        val lineY = 76.dp.toPx()
        val halfLine = w * 0.14f
        drawLine(
            color = tint.copy(alpha = 0.06f),
            start = androidx.compose.ui.geometry.Offset(cx - halfLine, lineY),
            end = androidx.compose.ui.geometry.Offset(cx + halfLine, lineY),
            strokeWidth = 0.75.dp.toPx()
        )
        if (glow) {
            drawCircle(
                color = tint.copy(alpha = 0.06f),
                radius = 35.dp.toPx(),
                center = androidx.compose.ui.geometry.Offset(cx, discCy),
                style = androidx.compose.ui.graphics.drawscope.Stroke(width = 1.5.dp.toPx())
            )
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
fun ScoreHeroCard(
    hero: TodayHero,
    onExplainScore: (TodayHeroScore) -> Unit,
    onCompareScore: (TodayHeroScore) -> Unit,
    onOpenPoints: (TodayScorePoints) -> Unit,
    onExplainVital: (TodayVital) -> Unit,
    modifier: Modifier = Modifier
) {
    val colors = LocalRaavuColors.current
    val fontScale = LocalDensity.current.fontScale
    val axLayout = fontScale >= 1.4f
    var noteExpanded by rememberSaveable(hero.noteFullText) { mutableStateOf(false) }

    val ambientBackdrop: (@Composable BoxScope.() -> Unit)? = hero.ambientMood?.let { mood ->
        { AmbientHeroBackdrop(mood = mood, glow = hero.isPersonalBest) }
    }
    DashCard(
        modifier = modifier.testTag("today_hero_card"),
        backdrop = ambientBackdrop
    ) {
        if (axLayout) {
            Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.l)) {
                hero.scores.forEachIndexed { idx, s ->
                    HeroScoreAccessibleRow(
                        score = s,
                        isLead = idx == 0,
                        isBest = idx == 0 && hero.isPersonalBest,
                        personalBestLine = hero.personalBestLine,
                        onClick = { onExplainScore(s) },
                        onLongClick = { onCompareScore(s) }
                    )
                }
            }
        } else {
            val lead = hero.scores.firstOrNull()
            if (lead != null) {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(RaavuRadius.inner))
                        .scoreInteractive(
                            hasComparisons = lead.comparisonLines.isNotEmpty(),
                            onClick = { onExplainScore(lead) },
                            onLongClick = { onCompareScore(lead) }
                        )
                        .semantics(mergeDescendants = true) {
                            // Point 15 & 24: Readiness names ONLY Readiness (never Sleep/Activity).
                            contentDescription = lead.spokenLabel
                        }
                        .padding(vertical = 4.dp)
                        .testTag("hero_score_${lead.title}"),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(RaavuSpace.xs)
                ) {
                    Text(
                        text = lead.title.uppercase(),
                        style = RaavuType.footnote.copy(fontWeight = FontWeight.Medium, letterSpacing = 1.4.sp),
                        color = colors.inkSecondary
                    )
                    Text(
                        text = lead.displayValue,
                        style = RaavuType.leadNumber,
                        color = if (lead.score == null) colors.inkSecondary else colors.inkPrimary
                    )
                    ScoreBandBadge(band = lead.band, bandKind = lead.bandKind, inProgress = lead.inProgress)
                    if (!lead.leadLine.isNullOrBlank()) {
                        Box(
                            modifier = Modifier
                                .padding(top = RaavuSpace.xs)
                                .clip(RoundedCornerShape(50))
                                .background(colors.band)
                                .padding(horizontal = RaavuSpace.m, vertical = 6.dp)
                        ) {
                            Text(
                                text = lead.leadLine,
                                style = RaavuType.body,
                                color = colors.inkPrimary,
                                textAlign = TextAlign.Center
                            )
                        }
                    }
                    if (hero.isPersonalBest && !hero.personalBestLine.isNullOrBlank()) {
                        Text(
                            text = hero.personalBestLine,
                            style = RaavuType.caption,
                            color = colors.inkSecondary,
                            textAlign = TextAlign.Center
                        )
                    }
                }
            }

            if (hero.scores.size > 1) {
                RaavuHairline()
                Row(modifier = Modifier.fillMaxWidth(), verticalAlignment = Alignment.Top) {
                    hero.scores.drop(1).forEachIndexed { idx, s ->
                        if (idx > 0) {
                            Box(
                                modifier = Modifier
                                    .padding(vertical = 4.dp)
                                    .width(0.75.dp)
                                    .height(54.dp)
                                    .background(colors.hairline)
                            )
                        }
                        val ink = colors.metricInk(s.colorKey)
                        Column(
                            modifier = Modifier
                                .weight(1f)
                                .defaultMinSize(minHeight = 48.dp)
                                .clip(RoundedCornerShape(RaavuRadius.inner))
                                .scoreInteractive(
                                    hasComparisons = s.comparisonLines.isNotEmpty(),
                                    onClick = { onExplainScore(s) },
                                    onLongClick = { onCompareScore(s) }
                                )
                                .semantics(mergeDescendants = true) {
                                    contentDescription = s.spokenLabel
                                }
                                .padding(horizontal = 6.dp, vertical = 4.dp)
                                .testTag("hero_score_${s.title}"),
                            horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.spacedBy(2.dp)
                        ) {
                            Text(
                                text = s.displayValue,
                                style = RaavuType.heroNumber,
                                color = if (s.stepsSoFarText == null && s.score == null) colors.inkSecondary else ink,
                                modifier = Modifier.alpha(if (s.stepsSoFarText == null && s.inProgress) colors.inProgressAlpha else 1f)
                            )
                            Text(text = s.title, style = RaavuType.footnote, color = colors.inkSecondary)
                            if (s.stepsSoFarCaption != null) {
                                Text(
                                    text = s.stepsSoFarCaption,
                                    style = RaavuType.footnote.copy(fontWeight = FontWeight.SemiBold),
                                    color = colors.inkSecondary,
                                    textAlign = TextAlign.Center
                                )
                            } else {
                                ScoreBandBadge(band = s.band, bandKind = s.bandKind, inProgress = s.inProgress)
                            }
                            if (!s.shortUsualLine.isNullOrBlank()) {
                                Text(
                                    text = s.shortUsualLine,
                                    style = RaavuType.caption,
                                    color = colors.inkSecondary,
                                    textAlign = TextAlign.Center
                                )
                            }
                        }
                    }
                }
            }
        }

        if (!hero.dayLine.isNullOrBlank()) {
            Text(
                text = hero.dayLine,
                style = RaavuType.body,
                color = colors.inkPrimary,
                textAlign = if (axLayout) TextAlign.Start else TextAlign.Center,
                modifier = Modifier.fillMaxWidth()
            )
        }

        hero.leadPoints?.let { pts ->
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .defaultMinSize(minHeight = 48.dp)
                    .clip(RoundedCornerShape(RaavuRadius.inner))
                    .clickable(role = Role.Button) { onOpenPoints(pts) }
                    .testTag("why_this_score_button"),
                horizontalArrangement = Arrangement.Center,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(text = "Why this score?", style = RaavuType.body, color = colors.inkSecondary)
                Spacer(modifier = Modifier.width(4.dp))
                RaavuSymbol(name = "chevron.right", tint = colors.inkSecondary, size = 14.dp)
            }
        }

        if (hero.vitalsStrip.isNotEmpty()) {
            RaavuHairline()
            VitalStripGrid(vitals = hero.vitalsStrip, onTap = onExplainVital)
        }

        if (!hero.noteFullText.isNullOrBlank()) {
            RaavuHairline()
            Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.xs)) {
                val first = hero.noteFirstSentence ?: hero.noteFullText
                val hasRest = first.length < hero.noteFullText.length
                if (noteExpanded || !hasRest) {
                    Text(text = hero.noteFullText, style = RaavuType.body, color = colors.inkPrimary)
                } else {
                    Text(
                        text = "$first  More",
                        style = RaavuType.body,
                        color = colors.inkPrimary,
                        modifier = Modifier
                            .defaultMinSize(minHeight = 48.dp)
                            .clickable(role = Role.Button) { noteExpanded = true }
                    )
                }
                if (!hero.noteAuthor.isNullOrBlank()) {
                    Text(text = hero.noteAuthor, style = RaavuType.caption, color = colors.inkSecondary)
                }
            }
        }

        if (!hero.calibratingShort.isNullOrBlank()) {
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(RaavuRadius.inner))
                    .background(colors.track)
                    .padding(horizontal = RaavuSpace.m, vertical = RaavuSpace.s)
                    .semantics { contentDescription = hero.calibratingFull ?: hero.calibratingShort }
                    .testTag("hero_calibrating_banner")
            ) {
                Text(text = hero.calibratingShort, style = RaavuType.footnote, color = colors.inkSecondary)
            }
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun HeroScoreAccessibleRow(
    score: TodayHeroScore,
    isLead: Boolean,
    isBest: Boolean,
    personalBestLine: String?,
    onClick: () -> Unit,
    onLongClick: () -> Unit
) {
    val colors = LocalRaavuColors.current
    val markColor = colors.metricMark(score.colorKey)
    val inkColor = colors.metricInk(score.colorKey)
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .defaultMinSize(minHeight = 56.dp)
            .clip(RoundedCornerShape(RaavuRadius.inner))
            .scoreInteractive(
                hasComparisons = score.comparisonLines.isNotEmpty(),
                onClick = onClick,
                onLongClick = onLongClick
            )
            .semantics(mergeDescendants = true) {
                contentDescription = score.spokenLabel
            }
            .padding(vertical = 4.dp)
            .testTag("hero_score_${score.title}"),
        horizontalArrangement = Arrangement.spacedBy(RaavuSpace.m),
        verticalAlignment = Alignment.CenterVertically
    ) {
        if (!isLead && score.stepsSoFarText != null) {
            Text(text = score.stepsSoFarText, style = RaavuType.heroNumber, color = inkColor)
        } else {
            ScoreRingCanvas(score = score.score, color = markColor, inProgress = score.inProgress)
        }
        Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(text = score.title, style = RaavuType.footnote, color = colors.inkSecondary)
            if (!isLead && score.stepsSoFarCaption != null) {
                Text(
                    text = score.stepsSoFarCaption,
                    style = RaavuType.footnote.copy(fontWeight = FontWeight.SemiBold),
                    color = colors.inkSecondary
                )
            } else {
                ScoreBandBadge(band = score.band, bandKind = score.bandKind, inProgress = score.inProgress)
            }
            val line = if (isLead) score.leadLine else score.shortUsualLine
            if (!line.isNullOrBlank()) {
                Text(text = line, style = RaavuType.caption, color = colors.inkSecondary)
            }
            if (isBest && !personalBestLine.isNullOrBlank()) {
                Text(text = personalBestLine, style = RaavuType.caption, color = colors.inkSecondary)
            }
        }
    }
}

@Composable
private fun ScoreBandBadge(band: String, bandKind: String, inProgress: Boolean) {
    val colors = LocalRaavuColors.current
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
        if (!inProgress && (bandKind == "fair" || bandKind == "low")) {
            RaavuSymbol(
                name = "exclamationmark.circle.fill",
                tint = if (bandKind == "low") colors.statusLow else colors.statusFair,
                size = 14.dp
            )
        }
        Text(
            text = band,
            style = RaavuType.footnote.copy(fontWeight = FontWeight.SemiBold),
            color = if (inProgress) colors.inkSecondary else colors.inkPrimary
        )
    }
}

@Composable
private fun VitalStripGrid(
    vitals: List<TodayVital>,
    onTap: (TodayVital) -> Unit
) {
    val fontScale = LocalDensity.current.fontScale
    BoxWithConstraints(modifier = Modifier.fillMaxWidth()) {
        when {
            fontScale >= 1.55f -> {
                Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.m)) {
                    for (v in vitals) {
                        VitalStripCell(vital = v, onTap = { onTap(v) }, modifier = Modifier.fillMaxWidth())
                    }
                }
            }
            fontScale >= 1.2f || maxWidth < 290.dp -> {
                Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.m)) {
                    vitals.chunked(2).forEach { pair ->
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.spacedBy(RaavuSpace.l)
                        ) {
                            for (v in pair) {
                                VitalStripCell(vital = v, onTap = { onTap(v) }, modifier = Modifier.weight(1f))
                            }
                            if (pair.size == 1) Spacer(modifier = Modifier.weight(1f))
                        }
                    }
                }
            }
            else -> {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween
                ) {
                    for (v in vitals) {
                        VitalStripCell(vital = v, onTap = { onTap(v) }, singleLineLabel = true)
                    }
                }
            }
        }
    }
}

@Composable
private fun VitalStripCell(
    vital: TodayVital,
    onTap: () -> Unit,
    modifier: Modifier = Modifier,
    singleLineLabel: Boolean = false
) {
    val colors = LocalRaavuColors.current
    val markColor = colors.metricMark(vital.kind)
    val inkColor = colors.metricInk(vital.kind)
    val deltaColor = when (vital.tone) {
        "better" -> colors.statusGoodInk
        "notable" -> colors.statusFairInk
        else -> colors.inkSecondary
    }
    Column(
        modifier = modifier
            .defaultMinSize(minHeight = 48.dp)
            .clip(RoundedCornerShape(RaavuRadius.mark))
            .clickable(role = Role.Button, onClick = onTap)
            .clearAndSetSemantics { contentDescription = "${vital.spoken} Opens a card that explains it." }
            .padding(vertical = 2.dp),
        verticalArrangement = Arrangement.spacedBy(2.dp)
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(3.dp)) {
            RaavuSymbol(name = vital.kind, tint = markColor, size = 12.dp)
            Text(
                text = vital.shortLabel,
                style = RaavuType.footnote.copy(fontWeight = FontWeight.SemiBold),
                color = inkColor,
                maxLines = if (singleLineLabel) 1 else Int.MAX_VALUE,
                softWrap = !singleLineLabel
            )
        }
        if (vital.valueText != null) {
            Row(verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(text = vital.valueText, style = RaavuType.rowNumber, color = colors.inkPrimary)
                if (vital.unitText.isNotEmpty()) {
                    Text(text = vital.unitText, style = RaavuType.caption, color = colors.inkSecondary)
                }
            }
        } else {
            Text(text = "–", style = RaavuType.rowNumber, color = colors.inkSecondary)
        }
        if (!vital.shortDelta.isNullOrBlank()) {
            Text(text = vital.shortDelta, style = RaavuType.footnote, color = deltaColor)
        }
    }
}

@Composable
fun MorningScoresFoldedRow(
    title: String,
    line: String?,
    onOpen: () -> Unit
) {
    val colors = LocalRaavuColors.current
    val shape = RoundedCornerShape(RaavuRadius.card)
    val spoken = listOfNotNull(title, line?.takeIf { it.isNotBlank() }, "folded").joinToString(", ")
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .defaultMinSize(minHeight = 56.dp)
            .clip(shape)
            .background(colors.card)
            .border(0.75.dp, colors.hairline, shape)
            .clickable(role = Role.Button, onClick = onOpen)
            .semantics(mergeDescendants = true) {
                contentDescription = spoken
            }
            .padding(horizontal = RaavuSpace.xl, vertical = RaavuSpace.l)
            .testTag("morning_scores_folded"),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.SpaceBetween
    ) {
        Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(text = title, style = RaavuType.cardTitle, color = colors.inkPrimary)
            if (!line.isNullOrBlank()) {
                Text(text = line, style = RaavuType.body, color = colors.inkSecondary)
            }
        }
        RaavuSymbol(name = "chevron.down", tint = colors.inkSecondary, size = 16.dp)
    }
}

// MARK: - Moment Cards (Day, Evening, Night)

@Composable
private fun MomentNumberBlock(
    label: String,
    value: String,
    ink: Color
) {
    val colors = LocalRaavuColors.current
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .semantics(mergeDescendants = true) {},
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(RaavuSpace.xs)
    ) {
        Text(
            text = label.uppercase(),
            style = RaavuType.caption.copy(letterSpacing = 1.5.sp),
            color = colors.inkSecondary,
            textAlign = TextAlign.Center
        )
        Text(
            text = value,
            style = RaavuType.leadNumber,
            color = ink,
            maxLines = 1,
            textAlign = TextAlign.Center
        )
    }
}

@Composable
private fun MomentPillBadge(text: String) {
    val colors = LocalRaavuColors.current
    Box(
        modifier = Modifier
            .clip(RoundedCornerShape(50))
            .background(colors.band)
            .padding(horizontal = RaavuSpace.m, vertical = RaavuSpace.s)
    ) {
        Text(
            text = text,
            style = RaavuType.body,
            color = colors.inkPrimary,
            textAlign = TextAlign.Center
        )
    }
}

@Composable
private fun MomentPairBlock(
    left: Pair<String, String>,
    right: Pair<String, String>?
) {
    val colors = LocalRaavuColors.current
    val fontScale = LocalDensity.current.fontScale
    Column(modifier = Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(RaavuSpace.m)) {
        RaavuHairline()
        if (right == null) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .semantics(mergeDescendants = true) {},
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(2.dp)
            ) {
                Text(text = left.first, style = RaavuType.statNumber, color = colors.inkPrimary)
                Text(text = left.second, style = RaavuType.caption, color = colors.inkSecondary, textAlign = TextAlign.Center)
            }
        } else if (fontScale >= 1.45f) {
            Column(
                modifier = Modifier.fillMaxWidth(),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(RaavuSpace.m)
            ) {
                Column(
                    modifier = Modifier.semantics(mergeDescendants = true) {},
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(2.dp)
                ) {
                    Text(text = left.first, style = RaavuType.statNumber, color = colors.inkPrimary)
                    Text(text = left.second, style = RaavuType.caption, color = colors.inkSecondary, textAlign = TextAlign.Center)
                }
                RaavuHairline()
                Column(
                    modifier = Modifier.semantics(mergeDescendants = true) {},
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(2.dp)
                ) {
                    Text(text = right.first, style = RaavuType.statNumber, color = colors.inkPrimary)
                    Text(text = right.second, style = RaavuType.caption, color = colors.inkSecondary, textAlign = TextAlign.Center)
                }
            }
        } else {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.Top
            ) {
                Column(
                    modifier = Modifier
                        .weight(1f)
                        .semantics(mergeDescendants = true) {},
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(2.dp)
                ) {
                    Text(text = left.first, style = RaavuType.statNumber, color = colors.inkPrimary)
                    Text(text = left.second, style = RaavuType.caption, color = colors.inkSecondary, textAlign = TextAlign.Center)
                }
                Box(
                    modifier = Modifier
                        .padding(vertical = 4.dp)
                        .width(0.75.dp)
                        .height(44.dp)
                        .background(colors.hairline)
                )
                Column(
                    modifier = Modifier
                        .weight(1f)
                        .semantics(mergeDescendants = true) {},
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(2.dp)
                ) {
                    Text(text = right.first, style = RaavuType.statNumber, color = colors.inkPrimary)
                    Text(text = right.second, style = RaavuType.caption, color = colors.inkSecondary, textAlign = TextAlign.Center)
                }
            }
        }
    }
}

@Composable
fun StepsNowMomentCard(card: TodayStepsNow) {
    val colors = LocalRaavuColors.current
    DashCard(modifier = Modifier.testTag("today_steps_now_card")) {
        Column(
            modifier = Modifier.fillMaxWidth(),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(RaavuSpace.m)
        ) {
            MomentNumberBlock(
                label = card.title,
                value = card.stepsValue,
                ink = if (card.hasReadToday) colors.activityInk else colors.inkSecondary
            )
            if (!card.hasReadToday) {
                if (!card.emptyPaceLine.isNullOrBlank()) {
                    Text(
                        text = card.emptyPaceLine,
                        style = RaavuType.caption,
                        color = colors.inkSecondary,
                        textAlign = TextAlign.Center
                    )
                }
            } else {
                if (!card.paceLine.isNullOrBlank()) {
                    MomentPillBadge(text = card.paceLine)
                }
                if (card.ribbon != null) {
                    DayRibbonCanvas(ribbon = card.ribbon)
                    if (!card.trackLine.isNullOrBlank()) {
                        Text(
                            text = card.trackLine,
                            style = RaavuType.caption,
                            color = colors.inkSecondary,
                            modifier = Modifier.fillMaxWidth()
                        )
                    }
                } else if (!card.trackLine.isNullOrBlank()) {
                    Text(
                        text = card.trackLine,
                        style = RaavuType.caption,
                        color = colors.inkSecondary,
                        textAlign = TextAlign.Center
                    )
                } else if (!card.emptyPaceLine.isNullOrBlank()) {
                    Text(
                        text = card.emptyPaceLine,
                        style = RaavuType.caption,
                        color = colors.inkSecondary,
                        textAlign = TextAlign.Center
                    )
                }
            }
            if (!card.readLine.isNullOrBlank()) {
                Text(
                    text = card.readLine,
                    style = RaavuType.caption,
                    color = colors.inkSecondary,
                    textAlign = TextAlign.Center
                )
            }
            if (!card.activeHoursText.isNullOrBlank() && !card.activeHoursLabel.isNullOrBlank()) {
                MomentPairBlock(
                    left = card.activeHoursText to card.activeHoursLabel,
                    right = null
                )
            }
        }
    }
}

@Composable
fun YourDayMomentCard(card: TodayYourDay) {
    val colors = LocalRaavuColors.current
    DashCard(modifier = Modifier.testTag("today_your_day_card")) {
        Column(
            modifier = Modifier.fillMaxWidth(),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(RaavuSpace.m)
        ) {
            MomentNumberBlock(
                label = card.title,
                value = card.stepsValue,
                ink = if (card.hasReadToday) colors.inkPrimary else colors.inkSecondary
            )
            if (!card.hasReadToday) {
                if (!card.emptyLine.isNullOrBlank()) {
                    Text(
                        text = card.emptyLine,
                        style = RaavuType.caption,
                        color = colors.inkSecondary,
                        textAlign = TextAlign.Center
                    )
                }
            } else {
                if (!card.stepsUnit.isNullOrBlank()) {
                    Text(
                        text = card.stepsUnit,
                        style = RaavuType.body,
                        color = colors.inkSecondary
                    )
                }
                if (!card.paceLine.isNullOrBlank()) {
                    MomentPillBadge(text = card.paceLine)
                }
            }
            // Addition B: Always show the MomentPair ("hours with movement" + Activity) beneath
            // the dash and sentence before today's first read too (MomentCards.swift:256-281).
            if (!card.activeHoursText.isNullOrBlank() && !card.activeHoursLabel.isNullOrBlank()) {
                val right = if (!card.activityValue.isNullOrBlank() && !card.activityLabel.isNullOrBlank()) {
                    card.activityValue to card.activityLabel
                } else {
                    null
                }
                MomentPairBlock(
                    left = card.activeHoursText to card.activeHoursLabel,
                    right = right
                )
            }
        }
    }
}

@Composable
fun TonightMomentCard(card: TodayTonight) {
    val colors = LocalRaavuColors.current
    DashCard(
        title = card.title,
        modifier = Modifier
            .testTag("today_tonight_card")
            .semantics(mergeDescendants = true) { contentDescription = card.spoken }
    ) {
        Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.xs)) {
            Text(text = card.bedWindow, style = RaavuType.statNumber, color = colors.sleepInk)
            Text(text = card.caption, style = RaavuType.footnote, color = colors.inkSecondary)
        }
    }
}

@Composable
fun TonightBatteryCard(row: TodayBatteryRow) {
    val colors = LocalRaavuColors.current
    DashCard(modifier = Modifier.testTag("today_battery_row")) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween
        ) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                RaavuSymbol(name = "battery", tint = colors.battery, size = 18.dp)
                Text(text = row.title, style = RaavuType.moduleTitle, color = colors.inkPrimary)
            }
            Spacer(modifier = Modifier.width(RaavuSpace.s))
            Text(text = row.line, style = RaavuType.body, color = colors.inkSecondary)
        }
    }
}

@Composable
fun NightMomentFullPage(
    night: TodayNightPage,
    selectedLongDay: String,
    hasPreviousDay: Boolean,
    hasNextDay: Boolean,
    onShowNumbers: () -> Unit,
    onOpenDayPicker: () -> Unit,
    onMoveDay: (Int) -> Unit,
    modifier: Modifier = Modifier
) {
    val colors = LocalRaavuColors.current
    val dayActions = buildList {
        if (hasPreviousDay) {
            add(CustomAccessibilityAction("Previous day") {
                onMoveDay(-1)
                true
            })
        }
        if (hasNextDay) {
            add(CustomAccessibilityAction("Next day") {
                onMoveDay(1)
                true
            })
        }
    }
    Column(
        modifier = modifier
            .fillMaxWidth()
            .testTag("today_night_page")
            .padding(horizontal = RaavuSpace.xl, vertical = RaavuSpace.xxl),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(RaavuSpace.xl)
    ) {
        Spacer(modifier = Modifier.height(RaavuSpace.l))
        RaavuSymbol(name = "moon", tint = colors.nightAmber, size = 44.dp)
        Text(
            text = night.title,
            style = RaavuType.pageTitle,
            color = colors.nightAmber,
            textAlign = TextAlign.Center,
            modifier = Modifier.semantics {
                heading()
                if (dayActions.isNotEmpty()) customActions = dayActions
            }
        )
        Text(
            text = night.line,
            style = RaavuType.body,
            color = colors.nightAmberDim,
            textAlign = TextAlign.Center
        )
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(RaavuRadius.card))
                .background(Color(0xFF0E1410))
                .border(0.75.dp, colors.nightAmberDim.copy(alpha = 0.25f), RoundedCornerShape(RaavuRadius.card))
                .padding(RaavuSpace.xl),
            verticalArrangement = Arrangement.spacedBy(RaavuSpace.m)
        ) {
            Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                Text(text = night.wakeTitle, style = RaavuType.body, color = colors.nightAmberDim)
                Text(text = night.wakeLine, style = RaavuType.rowNumber, color = colors.nightAmber)
            }
            if (!night.batteryLine.isNullOrBlank()) {
                HorizontalDivider(color = colors.nightAmberDim.copy(alpha = 0.2f), thickness = 0.75.dp)
                Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                    Text(text = night.batteryTitle, style = RaavuType.body, color = colors.nightAmberDim)
                    Text(text = night.batteryLine, style = RaavuType.body, color = colors.nightAmber)
                }
            }
        }
        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(RaavuSpace.xs)
        ) {
            TextButton(
                onClick = onShowNumbers,
                modifier = Modifier
                    .defaultMinSize(minWidth = 48.dp, minHeight = 48.dp)
                    .testTag("show_numbers_button")
            ) {
                Text(text = night.showNumbersLabel, style = RaavuType.body, color = colors.nightAmber)
            }
            if (hasPreviousDay || hasNextDay) {
                TextButton(
                    onClick = onOpenDayPicker,
                    modifier = Modifier
                        .defaultMinSize(minWidth = 48.dp, minHeight = 48.dp)
                        .semantics {
                            contentDescription = "Day shown: $selectedLongDay. Tap to choose another day."
                            if (dayActions.isNotEmpty()) customActions = dayActions
                        }
                        .testTag("night_day_picker_button")
                ) {
                    Text(text = selectedLongDay, style = RaavuType.footnote, color = colors.nightAmberDim)
                }
            }
        }
    }
}

// MARK: - Nudges & Body Drift

@Composable
fun SmartNudgeCard(nudge: TodayNudge) {
    val colors = LocalRaavuColors.current
    DashCard {
        Row(
            horizontalArrangement = Arrangement.spacedBy(RaavuSpace.m),
            verticalAlignment = Alignment.Top
        ) {
            RaavuSymbol(name = nudge.symbol, tint = colors.statusFairInk, size = 18.dp, modifier = Modifier.padding(top = 2.dp))
            Text(text = nudge.message, style = RaavuType.body, color = colors.inkPrimary, modifier = Modifier.weight(1f))
        }
    }
}

@Composable
fun BodyDriftNoteCard(drift: TodayDrift) {
    val colors = LocalRaavuColors.current
    var expanded by rememberSaveable(drift.headline) { mutableStateOf(false) }
    DashCard(
        title = drift.title,
        modifier = Modifier.testTag("today_drift_card")
    ) {
        Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.s)) {
            Text(
                text = drift.headline,
                style = RaavuType.body,
                color = colors.inkPrimary
            )
            if (!drift.doctorLine.isNullOrBlank()) {
                Text(
                    text = drift.doctorLine,
                    style = RaavuType.body,
                    color = colors.inkPrimary
                )
            }
            Row(
                modifier = Modifier
                    .defaultMinSize(minHeight = 48.dp)
                    .clip(RoundedCornerShape(RaavuRadius.mark))
                    .clickable(role = Role.Button) { expanded = !expanded }
                    .padding(vertical = RaavuSpace.xs)
                    .testTag("drift_what_changed_button"),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp)
            ) {
                Text(
                    text = drift.whatChangedTitle,
                    style = RaavuType.caption.copy(fontWeight = FontWeight.Medium),
                    color = colors.inkSecondary
                )
                RaavuSymbol(
                    name = if (expanded) "chevron.up" else "chevron.down",
                    tint = colors.inkSecondary,
                    size = 13.dp
                )
            }
            if (expanded) {
                Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.xs)) {
                    for (sig in drift.signals) {
                        Text(text = sig, style = RaavuType.caption, color = colors.inkPrimary)
                    }
                    Text(
                        text = drift.comparisonNote,
                        style = RaavuType.caption,
                        color = colors.inkSecondary
                    )
                }
            }
        }
    }
}

// MARK: - Score Detail Card

@Composable
fun ScoreDetailSectionCard(
    detail: TodayScoreDetail
) {
    val colors = LocalRaavuColors.current
    val fontScale = LocalDensity.current.fontScale
    val markColor = colors.metricMark(detail.colorKey)
    val inkColor = colors.metricInk(detail.colorKey)
    var showAllContributors by rememberSaveable(detail.title) { mutableStateOf(false) }
    var showMethod by rememberSaveable(detail.title) { mutableStateOf(false) }

    DashCard {
        // Header: "Readiness   99 Good" (stacks on large font scales).
        if (fontScale >= 1.4f) {
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(text = detail.title, style = RaavuType.cardTitle, color = colors.inkPrimary, modifier = Modifier.semantics { heading() })
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.Bottom) {
                    Text(
                        text = detail.score?.toString() ?: "–",
                        style = RaavuType.rowNumber,
                        color = if (detail.score == null) colors.inkSecondary else inkColor
                    )
                    Text(text = detail.label, style = RaavuType.body, color = colors.inkSecondary)
                }
            }
        } else {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(text = detail.title, style = RaavuType.cardTitle, color = colors.inkPrimary, modifier = Modifier.semantics { heading() })
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.Bottom) {
                    Text(
                        text = detail.score?.toString() ?: "–",
                        style = RaavuType.rowNumber,
                        color = if (detail.score == null) colors.inkSecondary else inkColor
                    )
                    Text(text = detail.label, style = RaavuType.body, color = colors.inkSecondary)
                }
            }
        }

        if (!detail.confidenceLine.isNullOrBlank()) {
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.Top) {
                RaavuSymbol(name = "info.circle", tint = colors.inkSecondary, size = 14.dp, modifier = Modifier.padding(top = 3.dp))
                Text(text = detail.confidenceLine, style = RaavuType.caption, color = colors.inkSecondary, modifier = Modifier.weight(1f))
            }
        }

        Text(text = detail.insight, style = RaavuType.body, color = colors.inkPrimary)

        if (detail.shownContributors.isNotEmpty()) {
            Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.m)) {
                for (c in detail.shownContributors) {
                    ContributorBarRow(contributor = c, scoreColor = markColor, inProgress = detail.inProgress)
                }
            }
        }

        if (detail.restContributors.isNotEmpty()) {
            DisclosureRow(
                title = "All contributors",
                expanded = showAllContributors,
                onToggle = { showAllContributors = !showAllContributors }
            ) {
                Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.m)) {
                    for (c in detail.restContributors) {
                        ContributorBarRow(contributor = c, scoreColor = markColor, inProgress = detail.inProgress)
                    }
                }
            }
        }

        if (!detail.methodTitle.isNullOrBlank() && detail.methodParagraphs.isNotEmpty()) {
            DisclosureRow(
                title = detail.methodTitle,
                expanded = showMethod,
                onToggle = { showMethod = !showMethod }
            ) {
                Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.s)) {
                    for (p in detail.methodParagraphs) {
                        Text(text = p, style = RaavuType.caption, color = colors.inkSecondary)
                    }
                }
            }
        }
    }
}

@Composable
private fun ContributorBarRow(
    contributor: TodayContributor,
    scoreColor: Color,
    inProgress: Boolean
) {
    val colors = LocalRaavuColors.current
    val barColor = if (inProgress) {
        scoreColor.copy(alpha = colors.inProgressAlpha)
    } else {
        when (contributor.tone) {
            "fair" -> colors.statusFair
            "low" -> colors.statusLow
            else -> scoreColor
        }
    }
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .semantics(mergeDescendants = true) { contentDescription = contributor.spoken },
        verticalArrangement = Arrangement.spacedBy(6.dp)
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text(text = contributor.label, style = RaavuType.body, color = colors.inkPrimary, modifier = Modifier.weight(1f))
            Spacer(modifier = Modifier.width(RaavuSpace.s))
            Text(text = contributor.value.toString(), style = RaavuType.monoBody, color = colors.inkSecondary)
        }
        PercentBarCanvas(percent = contributor.value, color = barColor)
        if (!contributor.note.isNullOrBlank()) {
            Text(text = contributor.note, style = RaavuType.caption, color = colors.inkSecondary)
        }
    }
}

@Composable
private fun DisclosureRow(
    title: String,
    expanded: Boolean,
    onToggle: () -> Unit,
    content: @Composable () -> Unit
) {
    val colors = LocalRaavuColors.current
    Column(modifier = Modifier.fillMaxWidth()) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .defaultMinSize(minHeight = 48.dp)
                .clickable(role = Role.Button, onClick = onToggle),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text(text = title, style = RaavuType.body, color = colors.inkSecondary, modifier = Modifier.weight(1f))
            RaavuSymbol(
                name = if (expanded) "chevron.up" else "chevron.down",
                tint = colors.inkSecondary,
                size = 14.dp
            )
        }
        if (expanded) {
            Spacer(modifier = Modifier.height(RaavuSpace.s))
            content()
        }
    }
}

// MARK: - Last Night Card

@Composable
fun LastNightSectionCard(
    lastNight: TodayLastNight,
    onOpenExplainer: (String, String?) -> Unit,
    onCorrectSleepTimes: (() -> Unit)? = null
) {
    val colors = LocalRaavuColors.current
    val fontScale = LocalDensity.current.fontScale

    DashCard(title = lastNight.title, trailing = lastNight.inBedLine) {
        when {
            !lastNight.stagesUnreadableLine.isNullOrBlank() -> {
                Text(text = lastNight.stagesUnreadableLine, style = RaavuType.body, color = colors.inkSecondary)
                if (!lastNight.correctedLine.isNullOrBlank()) {
                    Text(
                        text = lastNight.correctedLine,
                        style = RaavuType.footnote,
                        color = colors.inkSecondary,
                        modifier = Modifier.testTag("corrected_sleep_notice")
                    )
                }
                if (lastNight.canCorrectSleepTimes && onCorrectSleepTimes != null) {
                    TextButton(
                        onClick = onCorrectSleepTimes,
                        contentPadding = PaddingValues(horizontal = 0.dp, vertical = RaavuSpace.xs),
                        modifier = Modifier
                            .defaultMinSize(minHeight = 48.dp)
                            .testTag("correct_sleep_times_button")
                    ) {
                        Text(
                            text = lastNight.correctSleepTimesLabel,
                            style = RaavuType.caption.copy(fontWeight = FontWeight.SemiBold),
                            color = colors.readinessInk
                        )
                    }
                }
            }
            lastNight.hasNight && lastNight.hypnogram != null -> {
                ModuleHeaderRow(
                    title = "Sleep stages",
                    onInfoTap = { onOpenExplainer(lastNight.hypnogram.explainerId, "last_night_stages") },
                    infoLabel = "About Sleep stages"
                )
                SleepHypnogramCanvas(hypnogram = lastNight.hypnogram)

                Row(verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(RaavuSpace.s)) {
                    Text(text = "Asleep", style = RaavuType.body, color = colors.inkSecondary)
                    Text(text = lastNight.asleepText ?: "–", style = RaavuType.statNumber, color = colors.inkPrimary)
                }

                if (fontScale >= 1.45f) {
                    Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.m)) {
                        for (st in lastNight.stages) StageTotalTile(stage = st)
                    }
                } else {
                    Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.m)) {
                        lastNight.stages.chunked(2).forEach { pair ->
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.spacedBy(RaavuSpace.l)
                            ) {
                                for (st in pair) {
                                    StageTotalTile(stage = st, modifier = Modifier.weight(1f))
                                }
                                if (pair.size == 1) Spacer(modifier = Modifier.weight(1f))
                            }
                        }
                    }
                }

                if (!lastNight.partialUnreadableLine.isNullOrBlank()) {
                    Text(text = lastNight.partialUnreadableLine, style = RaavuType.footnote, color = colors.inkSecondary)
                }
                if (!lastNight.correctedLine.isNullOrBlank()) {
                    Text(
                        text = lastNight.correctedLine,
                        style = RaavuType.footnote,
                        color = colors.inkSecondary,
                        modifier = Modifier.testTag("corrected_sleep_notice")
                    )
                }
                if (lastNight.canCorrectSleepTimes && onCorrectSleepTimes != null) {
                    TextButton(
                        onClick = onCorrectSleepTimes,
                        contentPadding = PaddingValues(horizontal = 0.dp, vertical = RaavuSpace.xs),
                        modifier = Modifier
                            .defaultMinSize(minHeight = 48.dp)
                            .testTag("correct_sleep_times_button")
                    ) {
                        Text(
                            text = lastNight.correctSleepTimesLabel,
                            style = RaavuType.caption.copy(fontWeight = FontWeight.SemiBold),
                            color = colors.readinessInk
                        )
                    }
                }
            }
            else -> {
                Row(horizontalArrangement = Arrangement.spacedBy(RaavuSpace.s), verticalAlignment = Alignment.CenterVertically) {
                    RaavuSymbol(name = "moon.zzz", tint = colors.inkSecondary, size = 20.dp)
                    Text(text = lastNight.emptyNightMessage, style = RaavuType.body, color = colors.inkSecondary, modifier = Modifier.weight(1f))
                }
                if (!lastNight.correctedLine.isNullOrBlank()) {
                    Text(
                        text = lastNight.correctedLine,
                        style = RaavuType.footnote,
                        color = colors.inkSecondary,
                        modifier = Modifier.testTag("corrected_sleep_notice")
                    )
                }
                if (lastNight.canCorrectSleepTimes && onCorrectSleepTimes != null) {
                    TextButton(
                        onClick = onCorrectSleepTimes,
                        contentPadding = PaddingValues(horizontal = 0.dp, vertical = RaavuSpace.xs),
                        modifier = Modifier
                            .defaultMinSize(minHeight = 48.dp)
                            .testTag("correct_sleep_times_button")
                    ) {
                        Text(
                            text = lastNight.correctSleepTimesLabel,
                            style = RaavuType.caption.copy(fontWeight = FontWeight.SemiBold),
                            color = colors.readinessInk
                        )
                    }
                }
            }
        }

        // Sleep debt & regularity + 14-night picture.
        lastNight.sleepBalance?.let { b ->
            RaavuHairline()
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .semantics(mergeDescendants = true) { contentDescription = "Sleep debt and regularity. ${b.spokenSummary}" },
                verticalArrangement = Arrangement.spacedBy(RaavuSpace.m)
            ) {
                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    ModuleHeaderRow(title = b.debtTitle, value = b.debtValue, valueColor = colors.inkPrimary)
                    Text(text = b.debtCaption, style = RaavuType.caption, color = colors.inkSecondary)
                }
                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    ModuleHeaderRow(title = b.regularityTitle, value = b.regularityValue, valueColor = colors.inkPrimary)
                    Text(text = b.regularityCaption, style = RaavuType.caption, color = colors.inkSecondary)
                }
            }
            b.picture?.let { pic ->
                SleepNightsPictureCanvas(picture = pic)
            }
            if (!b.shortUsualHint.isNullOrBlank()) {
                Text(text = b.shortUsualHint, style = RaavuType.caption, color = colors.inkSecondary)
            }
        }

        // Tonight's bedtime.
        lastNight.tonightBedtime?.let { bt ->
            RaavuHairline()
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .semantics(mergeDescendants = true) { contentDescription = bt.spoken },
                verticalArrangement = Arrangement.spacedBy(4.dp)
            ) {
                ModuleHeaderRow(title = bt.title, value = bt.value, valueColor = colors.sleepInk)
                Text(text = bt.caption, style = RaavuType.caption, color = colors.inkSecondary)
            }
        }

        // Overnight heart rate.
        RaavuHairline()
        val hr = lastNight.overnightHR
        ModuleHeaderRow(
            title = hr.title,
            value = hr.valueText,
            valueColor = colors.heartRateInk,
            onInfoTap = { onOpenExplainer(hr.explainerId, "last_night_hr") },
            infoLabel = "About Resting heart rate"
        )
        if (hr.points.isEmpty()) {
            Text(text = hr.emptyMessage, style = RaavuType.body, color = colors.inkSecondary)
        } else {
            OvernightHrCanvas(hr = hr)
            if (!hr.curveSentence.isNullOrBlank()) {
                Text(text = hr.curveSentence, style = RaavuType.footnote, color = colors.inkSecondary)
            }
        }
    }
}

@Composable
private fun StageTotalTile(stage: TodayStageTotal, modifier: Modifier = Modifier) {
    val colors = LocalRaavuColors.current
    Column(
        modifier = modifier.semantics(mergeDescendants = true) {},
        verticalArrangement = Arrangement.spacedBy(2.dp)
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Box(
                modifier = Modifier
                    .size(10.dp)
                    .clip(RoundedCornerShape(3.dp))
                    .background(colors.stageColor(stage.stage))
            )
            Text(text = stage.label, style = RaavuType.footnote, color = colors.inkSecondary)
        }
        Text(text = stage.durationText, style = RaavuType.rowNumber, color = colors.inkPrimary)
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            RaavuSymbol(
                name = if (stage.onTarget) "checkmark.circle.fill" else "exclamationmark.circle.fill",
                tint = if (stage.onTarget) colors.statusGood else colors.statusFair,
                size = 13.dp
            )
            Text(
                text = stage.targetText,
                style = RaavuType.footnote,
                color = if (stage.onTarget) colors.inkSecondary else colors.statusFairInk
            )
        }
    }
}

// MARK: - Vitals ("Readings") Card

@Composable
fun VitalsSectionCard(
    vitals: TodayVitals,
    onOpenVital: (TodayVital) -> Unit
) {
    val colors = LocalRaavuColors.current
    val fontScale = LocalDensity.current.fontScale

    DashCard(title = vitals.title) {
        if (vitals.allMissing) {
            Text(text = vitals.emptyMessage, style = RaavuType.body, color = colors.inkSecondary)
        } else {
            if (!vitals.calibratingBanner.isNullOrBlank()) {
                Text(text = vitals.calibratingBanner, style = RaavuType.footnote, color = colors.inkSecondary)
            }
            Column(modifier = Modifier.fillMaxWidth()) {
                vitals.rows.forEachIndexed { idx, row ->
                    if (idx > 0) RaavuHairline()
                    VitalDetailRow(vital = row, stacked = fontScale >= 1.4f, onClick = { onOpenVital(row) })
                }
            }
        }
        Text(text = vitals.caption, style = RaavuType.caption, color = colors.inkSecondary)
    }
}

@Composable
private fun VitalDetailRow(
    vital: TodayVital,
    stacked: Boolean,
    onClick: () -> Unit
) {
    val colors = LocalRaavuColors.current
    val compColor = when (vital.tone) {
        "better" -> colors.statusGoodInk
        "notable" -> colors.statusFairInk
        else -> colors.inkSecondary
    }
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .defaultMinSize(minHeight = 56.dp)
            .clickable(role = Role.Button, onClick = onClick)
            .clearAndSetSemantics { contentDescription = "${vital.spoken} ${vital.why} Opens a card that explains it." }
            .padding(vertical = RaavuSpace.m),
        horizontalArrangement = Arrangement.spacedBy(RaavuSpace.s),
        verticalAlignment = Alignment.Top
    ) {
        RaavuSymbol(name = vital.kind, tint = colors.metricMark(vital.kind), size = 16.dp, modifier = Modifier.padding(top = 3.dp))
        Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            if (stacked) {
                Text(text = vital.label, style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold), color = colors.inkPrimary)
                VitalValueText(vital = vital)
            } else {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text(
                        text = vital.label,
                        style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold),
                        color = colors.inkPrimary,
                        modifier = Modifier.weight(1f)
                    )
                    Spacer(modifier = Modifier.width(RaavuSpace.s))
                    VitalValueText(vital = vital)
                }
            }
            if (vital.valueText != null) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    if (vital.arrowDirection == "up") {
                        RaavuSymbol(name = "arrow.up.right", tint = compColor, size = 12.dp)
                    } else if (vital.arrowDirection == "down") {
                        RaavuSymbol(name = "arrow.down.right", tint = compColor, size = 12.dp)
                    }
                    Text(text = vital.comparisonText, style = RaavuType.footnote, color = compColor)
                }
            }
            Text(text = vital.why, style = RaavuType.footnote, color = colors.inkSecondary)
        }
    }
}

@Composable
private fun VitalValueText(vital: TodayVital) {
    val colors = LocalRaavuColors.current
    if (vital.valueText == null) {
        Text(text = vital.missingText, style = RaavuType.footnote, color = colors.inkSecondary)
    } else {
        Row(verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(text = vital.valueText, style = RaavuType.rowNumber, color = colors.inkPrimary)
            if (vital.unitText.isNotEmpty()) {
                Text(text = vital.unitText, style = RaavuType.caption, color = colors.inkSecondary)
            }
        }
    }
}

// MARK: - Activity & Through The Day Cards

@Composable
fun ActivitySectionCard(
    activity: TodayActivity,
    onOpenExplainer: (String, String?) -> Unit
) {
    val colors = LocalRaavuColors.current
    DashCard(title = activity.title) {
        if (!activity.hasSteps) {
            Row(horizontalArrangement = Arrangement.spacedBy(RaavuSpace.s), verticalAlignment = Alignment.CenterVertically) {
                RaavuSymbol(name = "figure.walk", tint = colors.inkSecondary, size = 18.dp)
                Text(text = activity.emptyMessage, style = RaavuType.body, color = colors.inkSecondary, modifier = Modifier.weight(1f))
            }
            if (!activity.asOfLine.isNullOrBlank()) {
                Text(text = activity.asOfLine, style = RaavuType.footnote, color = colors.inkSecondary)
            }
        } else {
            Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.s)) {
                Row(verticalAlignment = Alignment.Bottom, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(text = activity.stepsText ?: "0", style = RaavuType.statNumber, color = colors.inkPrimary)
                    if (!activity.targetSuffix.isNullOrBlank()) {
                        Text(text = activity.targetSuffix, style = RaavuType.body, color = colors.inkSecondary)
                    }
                }
                activity.barPercent?.let { pct ->
                    PercentBarCanvas(percent = pct, color = colors.activity, height = 8.dp)
                }
                if (activity.isWellPast && !activity.wellPastLine.isNullOrBlank()) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        RaavuSymbol(name = "sparkles", tint = colors.activityInk, size = 14.dp)
                        Text(text = activity.wellPastLine, style = RaavuType.footnote, color = colors.activityInk)
                    }
                }
                if (!activity.detailsLine.isNullOrBlank()) {
                    Text(text = activity.detailsLine, style = RaavuType.footnote, color = colors.inkSecondary)
                }
                if (!activity.stepPaceLine.isNullOrBlank()) {
                    Text(text = activity.stepPaceLine, style = RaavuType.footnote, color = colors.inkSecondary)
                }
                if (!activity.targetLine.isNullOrBlank()) {
                    Text(text = activity.targetLine, style = RaavuType.footnote, color = colors.inkSecondary)
                }
                if (!activity.asOfLine.isNullOrBlank()) {
                    Text(text = activity.asOfLine, style = RaavuType.footnote, color = colors.inkSecondary)
                }
            }
            activity.hourlyChart?.let { hourly ->
                RaavuHairline()
                ModuleHeaderRow(
                    title = hourly.title,
                    value = hourly.busiestTitle,
                    valueColor = colors.activityInk,
                    onInfoTap = { onOpenExplainer(hourly.explainerId, null) },
                    infoLabel = "About Steps, distance and calories"
                )
                HourlyStepsCanvas(chart = hourly)
            }
        }
    }
}

@Composable
fun ThroughTheDaySectionCard(
    throughTheDay: TodayThroughTheDay,
    use24HourClock: Boolean,
    onScrubActivity: () -> Unit,
    onOpenExplainer: (String, String?) -> Unit
) {
    val colors = LocalRaavuColors.current
    var scrubHour by remember(throughTheDay) { mutableStateOf<Double?>(null) }

    DashCard(title = throughTheDay.title) {
        if (throughTheDay.series.isEmpty()) {
            Text(text = throughTheDay.emptyMessage, style = RaavuType.body, color = colors.inkSecondary)
        } else {
            throughTheDay.series.forEachIndexed { idx, s ->
                if (idx > 0) RaavuHairline()
                IntradayLineCanvas(
                    series = s,
                    use24HourClock = use24HourClock,
                    scrubHour = scrubHour,
                    onScrubChange = { next ->
                        scrubHour = next
                        if (next != null) onScrubActivity()
                    },
                    onInfoTap = { onOpenExplainer(s.explainerId, null) }
                )
            }
        }
    }
}

// MARK: - Empty States & Loading Skeleton

@Composable
fun TodayEmptyStateCard(
    message: String,
    spinning: Boolean,
    actionLabel: String?,
    onAction: () -> Unit,
    modifier: Modifier = Modifier,
    detail: String? = null,
    secondaryActionLabel: String? = null,
    onSecondaryAction: () -> Unit = {}
) {
    val colors = LocalRaavuColors.current
    DashCard(modifier = modifier.testTag("today_empty_state")) {
        Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.s)) {
            Row(
                horizontalArrangement = Arrangement.spacedBy(RaavuSpace.m),
                verticalAlignment = Alignment.CenterVertically
            ) {
                if (spinning) {
                    CircularProgressIndicator(modifier = Modifier.size(20.dp), strokeWidth = 2.dp, color = colors.inkSecondary)
                }
                Text(text = message, style = RaavuType.body, color = colors.inkSecondary, modifier = Modifier.weight(1f))
            }
            if (!detail.isNullOrBlank()) {
                Text(text = detail, style = RaavuType.footnote, color = colors.inkSecondary)
            }
        }
        if (!actionLabel.isNullOrBlank()) {
            Button(
                onClick = onAction,
                colors = ButtonDefaults.buttonColors(
                    containerColor = colors.prominent,
                    contentColor = colors.onProminent
                ),
                contentPadding = PaddingValues(horizontal = RaavuSpace.xl, vertical = RaavuSpace.m),
                modifier = Modifier
                    .fillMaxWidth()
                    .defaultMinSize(minHeight = 48.dp)
                    .testTag("empty_action_button")
            ) {
                Text(text = actionLabel, style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold))
            }
        }
        if (!secondaryActionLabel.isNullOrBlank()) {
            TextButton(
                onClick = onSecondaryAction,
                modifier = Modifier
                    .fillMaxWidth()
                    .defaultMinSize(minHeight = 48.dp)
                    .testTag("empty_secondary_action_button")
            ) {
                Text(
                    text = secondaryActionLabel,
                    style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold),
                    color = colors.inkPrimary
                )
            }
        }
    }
}

@Composable
fun TodayLoadingSkeleton(message: String) {
    val colors = LocalRaavuColors.current
    DashCard(
        modifier = Modifier
            .testTag("today_loading_skeleton")
            .clearAndSetSemantics { contentDescription = message }
    ) {
        Column(
            modifier = Modifier.fillMaxWidth(),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(RaavuSpace.m)
        ) {
            CircularProgressIndicator(modifier = Modifier.size(28.dp), strokeWidth = 2.5.dp, color = colors.readiness)
            Text(text = message, style = RaavuType.body, color = colors.inkSecondary, textAlign = TextAlign.Center)
        }
    }
}

// MARK: - Sheets & Dialogs (Day Picker, Score Points, Metric Explainer, Score Comparison)

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun DayPickerSheet(
    days: List<TodayDayChoice>,
    selectedIso: String,
    onSelectDay: (String) -> Unit,
    onDismiss: () -> Unit
) {
    val colors = LocalRaavuColors.current
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = colors.card
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = RaavuSpace.xl, vertical = RaavuSpace.s)
                .padding(bottom = RaavuSpace.xxl),
            verticalArrangement = Arrangement.spacedBy(RaavuSpace.m)
        ) {
            // Pinned header row above the scrolling day list.
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    text = "Choose a day",
                    style = RaavuType.cardTitle,
                    color = colors.inkPrimary,
                    modifier = Modifier
                        .weight(1f)
                        .semantics { heading() }
                )
                TextButton(
                    onClick = onDismiss,
                    modifier = Modifier.defaultMinSize(minWidth = 48.dp, minHeight = 48.dp)
                ) {
                    Text(text = "Done", style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold), color = colors.inkPrimary)
                }
            }
            RaavuHairline()
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(RaavuSpace.xs)
            ) {
                // Show newest days first, matching iOS DayHeader Menu.
                for (d in days.reversed()) {
                    val isSelected = d.iso == selectedIso
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .defaultMinSize(minHeight = 48.dp)
                            .clip(RoundedCornerShape(RaavuRadius.inner))
                            .background(if (isSelected) colors.track else Color.Transparent)
                            .clickable(role = Role.Button) {
                                onSelectDay(d.iso)
                                onDismiss()
                            }
                            .padding(horizontal = RaavuSpace.m, vertical = RaavuSpace.m)
                            .testTag("day_choice_${d.iso}"),
                        horizontalArrangement = Arrangement.SpaceBetween,
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Column(modifier = Modifier.weight(1f)) {
                            Text(
                                text = d.title,
                                style = RaavuType.body.copy(fontWeight = if (isSelected) FontWeight.SemiBold else FontWeight.Normal),
                                color = colors.inkPrimary
                            )
                            if (d.title != d.longDay) {
                                Text(text = d.longDay, style = RaavuType.caption, color = colors.inkSecondary)
                            }
                        }
                        if (isSelected) {
                            RaavuSymbol(name = "checkmark.circle.fill", tint = colors.readiness, size = 18.dp)
                        }
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ScorePointsBottomSheet(
    points: TodayScorePoints,
    onDismiss: () -> Unit
) {
    val colors = LocalRaavuColors.current
    val markColor = colors.metricMark(points.colorKey)
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = colors.card
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = RaavuSpace.xl, vertical = RaavuSpace.s)
                .padding(bottom = RaavuSpace.xxl)
                .testTag("score_points_sheet"),
            verticalArrangement = Arrangement.spacedBy(RaavuSpace.m)
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Row(
                    modifier = Modifier.weight(1f),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Box(modifier = Modifier.size(12.dp).clip(CircleShape).background(markColor))
                    Text(
                        text = "${points.title} ${points.score}",
                        style = RaavuType.cardTitle,
                        color = colors.inkPrimary,
                        modifier = Modifier
                            .semantics { heading() }
                            .testTag("points_sheet_title")
                    )
                }
                TextButton(onClick = onDismiss, modifier = Modifier.defaultMinSize(minWidth = 48.dp, minHeight = 48.dp)) {
                    Text(text = "Done", style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold), color = colors.inkPrimary)
                }
            }
            RaavuHairline()
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(RaavuSpace.l)
            ) {
                val usualText = points.usualDetail ?: points.notComparedDetail
                if (!usualText.isNullOrBlank()) {
                    Text(text = usualText, style = RaavuType.body, color = colors.inkSecondary)
                }
                Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.m)) {
                    for (row in points.rows) {
                        val pct = if (row.available > 0) (row.earned * 100) / row.available else 0
                        val lost = row.available - row.earned
                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                .semantics(mergeDescendants = true) { contentDescription = row.spoken },
                            verticalArrangement = Arrangement.spacedBy(6.dp)
                        ) {
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.SpaceBetween
                            ) {
                                Text(text = row.label, style = RaavuType.body, color = colors.inkPrimary, modifier = Modifier.weight(1f))
                                Spacer(modifier = Modifier.width(RaavuSpace.s))
                                Text(
                                    text = row.line,
                                    style = RaavuType.monoBody,
                                    color = if (lost == 0) colors.inkSecondary else colors.inkPrimary
                                )
                            }
                            PercentBarCanvas(percent = pct, color = markColor)
                        }
                    }
                }
                RaavuHairline()
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .semantics(mergeDescendants = true) {},
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text(
                        text = "Total",
                        style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold),
                        color = colors.inkPrimary
                    )
                    Spacer(modifier = Modifier.width(RaavuSpace.s))
                    Text(
                        text = points.totalLine,
                        style = RaavuType.monoBody.copy(fontWeight = FontWeight.SemiBold),
                        color = colors.inkPrimary
                    )
                }
                Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.s)) {
                    Text(text = points.summary, style = RaavuType.body, color = colors.inkSecondary)
                    if (points.insight.isNotBlank()) {
                        Text(text = points.insight, style = RaavuType.body, color = colors.inkSecondary)
                    }
                }
                if (points.footer.isNotBlank()) {
                    RaavuHairline()
                    Text(text = points.footer, style = RaavuType.footnote, color = colors.inkSecondary)
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun MetricExplainerBottomSheet(
    explainer: TodayExplainer,
    currentLine: String?,
    onDismiss: () -> Unit
) {
    val colors = LocalRaavuColors.current
    val markColor = colors.metricMark(explainer.colorKey)
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = colors.card
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = RaavuSpace.xl, vertical = RaavuSpace.s)
                .padding(bottom = RaavuSpace.xxl)
                .testTag("metric_explainer_sheet"),
            verticalArrangement = Arrangement.spacedBy(RaavuSpace.m)
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Row(
                    modifier = Modifier.weight(1f),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    Box(modifier = Modifier.size(12.dp).clip(CircleShape).background(markColor))
                    Text(
                        text = explainer.title,
                        style = RaavuType.cardTitle,
                        color = colors.inkPrimary,
                        modifier = Modifier
                            .semantics { heading() }
                            .testTag("explainer_sheet_title")
                    )
                }
                TextButton(onClick = onDismiss, modifier = Modifier.defaultMinSize(minWidth = 48.dp, minHeight = 48.dp)) {
                    Text(text = "Done", style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold), color = colors.inkPrimary)
                }
            }
            RaavuHairline()
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(RaavuSpace.l)
            ) {
                if (!currentLine.isNullOrBlank()) {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(RaavuRadius.inner))
                            .background(colors.track)
                            .padding(RaavuSpace.m),
                        verticalArrangement = Arrangement.spacedBy(2.dp)
                    ) {
                        Text(text = "Yours", style = RaavuType.footnote, color = colors.inkSecondary)
                        Text(text = currentLine, style = RaavuType.body.copy(fontWeight = FontWeight.SemiBold), color = colors.inkPrimary)
                    }
                }

                for (sec in explainer.sections) {
                    Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.s)) {
                        Text(
                            text = sec.heading,
                            style = RaavuType.moduleTitle,
                            color = colors.inkPrimary,
                            modifier = Modifier.semantics { heading() }
                        )
                        for (line in sec.lines) {
                            if (line.isBullet) {
                                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.Top) {
                                    Text(text = "•", style = RaavuType.body, color = colors.inkSecondary)
                                    Text(text = line.text, style = RaavuType.body, color = colors.inkPrimary, modifier = Modifier.weight(1f))
                                }
                            } else {
                                Text(text = line.text, style = RaavuType.body, color = colors.inkPrimary)
                            }
                        }
                    }
                }

                RaavuHairline()
                Text(text = explainer.footer, style = RaavuType.footnote, color = colors.inkSecondary)
            }
        }
    }
}

@Composable
fun ScoreComparisonDialog(
    score: TodayHeroScore,
    onExplain: () -> Unit,
    onDismiss: () -> Unit
) {
    val colors = LocalRaavuColors.current
    AlertDialog(
        onDismissRequest = onDismiss,
        containerColor = colors.card,
        title = { Text(text = score.title, style = RaavuType.cardTitle, color = colors.inkPrimary) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(RaavuSpace.xs)) {
                for (line in score.comparisonLines) {
                    Text(text = line, style = RaavuType.body, color = colors.inkPrimary)
                }
            }
        },
        confirmButton = {
            TextButton(onClick = {
                onDismiss()
                onExplain()
            }) {
                Text(text = "About ${score.title}", color = colors.readinessInk)
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) {
                Text(text = "Close", color = colors.inkSecondary)
            }
        }
    )
}
