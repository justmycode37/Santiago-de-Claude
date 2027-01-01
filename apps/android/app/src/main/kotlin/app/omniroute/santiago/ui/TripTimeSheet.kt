package app.omniroute.santiago.ui

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowLeft
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.ExpandMore
import androidx.compose.material.icons.rounded.KeyboardArrowDown
import androidx.compose.material.icons.rounded.KeyboardArrowUp
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.draw.scale
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.TimetableWindow
import app.omniroute.santiago.journeys.dayLabel
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.now.Evening
import app.omniroute.santiago.now.NowDetails
import app.omniroute.santiago.now.NowQuery
import app.omniroute.santiago.now.NowSelection
import app.omniroute.santiago.now.loadCached
import app.omniroute.santiago.search.coordinatePlace
import app.omniroute.santiago.stations.trf
import java.time.LocalDate
import java.time.LocalTime
import java.time.YearMonth
import java.util.Locale
import kotlin.math.roundToInt

private enum class ExpandedPicker {
    None,
    Date,
    Time,
}

private val QUARTER_HOUR_MINUTES = listOf(0, 15, 30, 45)

@Composable
internal fun TripTimeSheet(model: Planner, modifier: Modifier = Modifier) {
    val coverage = model.coverage
    if (!LocalInspectionMode.current) {
        LaunchedEffect(model) { model.refreshCoverage() }
    }
    val nowMs = remember { EngineClock.nowMs() }
    val initialWindow = if (model.tappedTime == null) model.windowS else 0
    val initialDraft = remember {
        initialTripTimeDraft(
            requestedTimeSeconds =
                model.tappedTime?.seconds ?: model.time?.minus(if (model.arriveBy) initialWindow else 0),
            requestedArriveBy = model.tappedTime?.arrive ?: model.arriveBy,
            lastArriveBy = model.settings.lastArriveBy,
            activeDepSeconds = model.active?.dep,
            activeArrSeconds = model.active?.arr,
            nowMs = nowMs,
        )
    }
    TripTimeEditor(
        initialDraft = initialDraft,
        initialWindow = initialWindow,
        onRange = { anchor, arrive, span ->
            if (model.panel == Panel.Time) model.updateTime(anchor, arrive, span)
        },
        nowMs = nowMs,
        coverage = coverage,
        hasDestination = model.tappedTime?.guidance != null || model.destination != null,
        onClose = { if (model.panel == Panel.Time) model.back() },
        onLeaveNow = {
            if (model.panel == Panel.Time) {
                model.settings.rememberTimeMode(false)
                model.updateTime(null, false)
            }
        },
        onSubmit = { epochSeconds, arriveBy ->
            if (model.panel == Panel.Time) model.updateTime(epochSeconds, arriveBy)
        },
        lastConnection = { day, enabled -> LastConnectionAction(model, day, enabled) },
        modifier = modifier,
    )
}

/** Preview the exact result here. updateTime would start a second, potentially remote plan. */
@Composable
private fun LastConnectionAction(model: Planner, day: LocalDate, enabled: Boolean) {
    if (model.panel != Panel.Time) return
    val guidance = model.tappedTime?.guidance
    if (guidance != null) {
        if (guidance.vias.isNotEmpty()) return
    } else if (model.onboard != null || (model.request?.viaCount ?: 0) > 0) return
    val to = guidance?.to ?: model.destination ?: return
    val origin = if (guidance != null) guidance.from else model.origin
    if (origin == null && model.fix?.current != true) return
    val prefs = model.settings.prefs
    val focus = LocalFocusManager.current
    key(day, origin, to, prefs, enabled) {
        var pending by remember { mutableStateOf<NowQuery?>(null) }
        var selected by remember { mutableStateOf<NowSelection?>(null) }
        pending?.let { query ->
            LaunchedEffect(query) {
                val now = EngineClock.nowS()
                val reading = query.loadCached(model.client.local, now)?.read(now)
                pending = null
                if (model.panel != Panel.Time) return@LaunchedEffect
                when {
                    reading == null -> model.tell("Connections could not be loaded")
                    reading.selected == null -> model.tell("No last connection was found for that evening.")
                    else -> selected = reading.selected
                }
            }
        }
        selected?.let { NowDetails(model, it) { selected = null } }
        Spacer(Modifier.height(8.dp))
        TripTimeActionButton(
            label = tr(if (pending == null) "Last connection" else "Searching…"),
            primary = false,
            enabled = enabled && pending == null,
            reduced = isReducedMotion,
            tag = "trip-time-last",
            modifier = Modifier.fillMaxWidth(),
            onClick = {
                focus.clearFocus()
                val from =
                    origin ?: model.fix?.takeIf { it.current }?.let { coordinatePlace(it.point, "Your location") }
                val evening = Evening.of(day, home = false)
                if (from == null || evening == null) model.tell("Connections could not be loaded")
                else pending = NowQuery(from, to, prefs.options(), prefs.lessOutside, evening)
            },
        )
    }
}

/**
 * Web-faithful departure/arrival editor matching `index.html` (`.t-sheet`, `.t-seg`, `.t-field`, `.t-actions`) and
 * `src/app/time-picker.ts`, styled with [SantiagoStyle] and native inline Swiss calendar & 24-hour clock pickers.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun TripTimeEditor(
    initialDraft: TripTimeDraft,
    nowMs: Long,
    coverage: TimetableWindow,
    hasDestination: Boolean,
    onClose: () -> Unit,
    onLeaveNow: () -> Unit,
    onSubmit: (epochSeconds: Int, arriveBy: Boolean) -> Unit,
    initialWindow: Int = 0,
    onRange: ((Int, Boolean, Int) -> Unit)? = null,
    modifier: Modifier = Modifier,
    lastConnection: (@Composable (LocalDate, Boolean) -> Unit)? = null,
) {
    val colors = santiagoColors
    val reduced = isReducedMotion
    val config = LocalConfiguration.current
    val focusManager = LocalFocusManager.current
    val fontScale = maxOf(config.fontScale, LocalDensity.current.fontScale)
    val language = currentTranslationSnapshot().language

    var draft by remember(initialDraft) { mutableStateOf(initialDraft) }
    var displayedMonth by remember(initialDraft) { mutableStateOf(YearMonth.from(initialDraft.date)) }
    var expanded by remember { mutableStateOf(ExpandedPicker.None) }
    val bodyScrollState = rememberScrollState()

    val today = remember(nowMs) { swissToday(nowMs) }
    val tomorrow = remember(today) { today.plusDays(1) }
    val resolution =
        remember(draft.date, draft.time, draft.preferLaterOverlap) {
            resolveSwissDateTime(draft.date, draft.time, draft.preferLaterOverlap)
        }
    var ranged by remember { mutableStateOf(initialWindow > 0) }
    var until by remember {
        mutableStateOf(
            resolution.zoned.plusSeconds(if (initialWindow > 0) initialWindow.toLong() else 3600L).toLocalTime(),
        )
    }
    val endDay = if (until < draft.time) draft.date.plusDays(1) else draft.date
    val end = resolveSwissDateTime(endDay, until)
    val span = end.epochSeconds - resolution.epochSeconds
    val canSubmit =
        draft.date in coverage &&
            resolution.isWithinEpochIntRange &&
            (!ranged || (span > 0 && endDay in coverage && end.isWithinEpochIntRange))

    val todayLabel = tr("Today")
    val tomorrowLabel = tr("Tomorrow")
    val yesterdayLabel = tr("Yesterday")
    val dateChipText =
        formatTripDateChip(
            date = draft.date,
            today = today,
            language = language,
            todayLabel = todayLabel,
            tomorrowLabel = tomorrowLabel,
            yesterdayLabel = yesterdayLabel,
        )
    val fullDateText = formatTripDateFull(draft.date, language)
    val timeText = formatSwissTime(draft.time)
    val resolvedTimeText = formatSwissTime(resolution.zoned.toLocalTime())
    val swissTimeSubtitle =
        if (resolution.isAutumnOverlap) {
            "${tr("Swiss time")} · ${formatUtcOffset(resolution.zoned.offset)}"
        } else {
            tr("Swiss time")
        }
    val modeLabel = tr(if (draft.arriveBy) "Arrive by" else "Depart at")
    val summaryText =
        if (ranged) {
            tr(if (draft.arriveBy) "Arrive" else "Leave") +
                " · $dateChipText, $resolvedTimeText–" +
                formatSwissTime(end.zoned.toLocalTime()) +
                if (endDay != draft.date) " +1" else ""
        } else if (resolution.isAutumnOverlap) {
            "$modeLabel · $dateChipText, $resolvedTimeText (${formatUtcOffset(resolution.zoned.offset)})"
        } else {
            "$modeLabel · $dateChipText, $resolvedTimeText"
        }
    val summaryDescription =
        if (ranged) summaryText else "$modeLabel, $fullDateText, $resolvedTimeText, $swissTimeSubtitle"
    val submitLabel = tr(if (hasDestination) "Search" else "Done")
    val leaveNowLabel = tr("Leave now")

    BoxWithConstraints(
        modifier = modifier.fillMaxWidth().imePadding(),
        contentAlignment = Alignment.TopCenter,
    ) {
        val sheetWidth = minOf(maxWidth, 460.dp)
        val hPad = if (sheetWidth <= 360.dp) 12.dp else 18.dp
        val contentWidth = (sheetWidth - hPad * 2).coerceAtLeast(0.dp)
        val shortViewport = maxHeight < 480.dp || config.screenHeightDp < 480
        val ultraShortViewport = maxHeight < 300.dp
        val topPad =
            when {
                shortViewport -> 0.dp
                config.screenWidthDp >= 700 -> 12.dp
                else -> 2.dp
            }
        val bigText = fontScale >= 1.45f || contentWidth < 260.dp
        val compactField = fontScale >= 1.2f || contentWidth < 330.dp
        val stackedMode = fontScale >= 1.35f || contentWidth < 260.dp || (fontScale >= 1.2f && contentWidth < 340.dp)
        val sectionGap = if (shortViewport) 8.dp else 12.dp
        val fieldGap = if (shortViewport) 8.dp else 10.dp

        val headerContent: @Composable (Modifier) -> Unit = { headerModifier ->
            // Compact sheet header matching Santiago .sheet-title + .round-btn
            Row(
                modifier = headerModifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text(
                    text = tr("Choose travel time"),
                    modifier = Modifier.weight(1f).semantics { heading() },
                    fontSize = 17.sp,
                    lineHeight = 22.sp,
                    fontWeight = FontWeight.Bold,
                    color = colors.barText,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
                TripTimeCloseButton(
                    onClick = {
                        focusManager.clearFocus()
                        onClose()
                    },
                )
            }
        }

        val bodyContent: @Composable () -> Unit = {
            // .t-seg: Depart at / Arrive by
            TripTimeModeToggle(
                arriveBy = draft.arriveBy,
                stacked = stackedMode,
                ranged = ranged,
                onSelect = { arrive -> draft = draft.copy(arriveBy = arrive) },
            )

            Spacer(Modifier.height(sectionGap))

            // .t-field: Date row
            TripTimeDateRow(
                label = tr("Date"),
                valueText = dateChipText,
                fullDateText = fullDateText,
                expanded = expanded == ExpandedPicker.Date,
                stacked = compactField,
                onClick = {
                    focusManager.clearFocus()
                    if (expanded == ExpandedPicker.Date) {
                        expanded = ExpandedPicker.None
                    } else {
                        displayedMonth = YearMonth.from(draft.date)
                        expanded = ExpandedPicker.Date
                    }
                },
            )

            // Day shortcuts: Today / Tomorrow (native shortcuts bounded by timetable coverage)
            FlowRow(
                modifier = Modifier.fillMaxWidth().padding(top = 6.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                TripTimeShortcutChip(
                    label = todayLabel,
                    selected = draft.date == today,
                    enabled = today in coverage,
                    tag = "trip-time-shortcut-today",
                    onClick = {
                        focusManager.clearFocus()
                        draft = draft.copy(date = today, preferLaterOverlap = false)
                        displayedMonth = YearMonth.from(today)
                    },
                )
                TripTimeShortcutChip(
                    label = tomorrowLabel,
                    selected = draft.date == tomorrow,
                    enabled = tomorrow in coverage,
                    tag = "trip-time-shortcut-tomorrow",
                    onClick = {
                        focusManager.clearFocus()
                        draft = draft.copy(date = tomorrow, preferLaterOverlap = false)
                        displayedMonth = YearMonth.from(tomorrow)
                    },
                )
            }

            // Expandable inline Swiss calendar
            SantiagoSectionVisibility(visible = expanded == ExpandedPicker.Date) {
                TripTimeCalendarCard(
                    displayedMonth = displayedMonth,
                    selectedDate = draft.date,
                    today = today,
                    coverage = coverage,
                    language = language,
                    narrowWeekdays = compactField,
                    todayLabel = todayLabel,
                    tomorrowLabel = tomorrowLabel,
                    yesterdayLabel = yesterdayLabel,
                    onPrevMonth = { displayedMonth = displayedMonth.minusMonths(1) },
                    onNextMonth = { displayedMonth = displayedMonth.plusMonths(1) },
                    onSelectDate = { picked ->
                        draft = draft.copy(date = picked, preferLaterOverlap = false)
                        displayedMonth = YearMonth.from(picked)
                        expanded = ExpandedPicker.None
                    },
                    modifier = Modifier.padding(top = 8.dp),
                )
            }

            Spacer(Modifier.height(fieldGap))

            // .t-field: Time row with inline -15 / +15 shortcuts
            val canStepBack = canStepSwissMinutes(draft, -15L, coverage)
            val canStepForward = canStepSwissMinutes(draft, 15L, coverage)
            TripTimeClockRow(
                label = tr("Time"),
                subtitle = swissTimeSubtitle,
                timeText = timeText,
                expanded = expanded == ExpandedPicker.Time,
                stacked = compactField,
                canStepBack = canStepBack,
                canStepForward = canStepForward,
                onToggleEditor = {
                    focusManager.clearFocus()
                    expanded = if (expanded == ExpandedPicker.Time) ExpandedPicker.None else ExpandedPicker.Time
                },
                onStepBack = {
                    focusManager.clearFocus()
                    val stepped = stepSwissMinutes(draft, -15L)
                    draft = stepped
                    displayedMonth = YearMonth.from(stepped.date)
                },
                onStepForward = {
                    focusManager.clearFocus()
                    val stepped = stepSwissMinutes(draft, 15L)
                    draft = stepped
                    displayedMonth = YearMonth.from(stepped.date)
                },
            )

            // Expandable inline 24-hour time editor
            SantiagoSectionVisibility(visible = expanded == ExpandedPicker.Time) {
                TripTimeClockEditorCard(
                    time = draft.time,
                    onTimeChange = { nextTime ->
                        draft = draft.copy(time = nextTime, preferLaterOverlap = false)
                    },
                    modifier = Modifier.padding(top = 8.dp),
                )
            }

            if (onRange != null) {
                androidx.compose.material3.TextButton(
                    onClick = {
                        ranged = !ranged
                        if (ranged) until = resolution.zoned.plusHours(1).toLocalTime()
                    },
                ) {
                    Text(tr(if (ranged) "Use one time" else "Time range"))
                }
                if (ranged) {
                    val untilLabel =
                        when (endDay) {
                            draft.date -> tr("Until")
                            tomorrow -> tr("Until tomorrow")
                            else -> "${dayLabel(endDay, today)} · ${tr("Until")}"
                        }
                    Text(untilLabel, color = colors.barSecondary)
                    TripTimeClockEditorCard(
                        time = until,
                        onTimeChange = { until = it },
                        modifier = Modifier.padding(top = 8.dp),
                    )
                }
            }
            if (!ranged) lastConnection?.invoke(draft.date, draft.date in coverage)

            // Native timetable coverage alert
            if (draft.date !in coverage) {
                val message = coverageText(coverage)
                if (message.isNotBlank()) {
                    Spacer(Modifier.height(10.dp))
                    Box(
                        modifier =
                            Modifier.fillMaxWidth()
                                .clip(RoundedCornerShape(12.dp))
                                .background(colors.alert.copy(alpha = if (colors.isDark) 0.18f else 0.10f))
                                .padding(horizontal = 12.dp, vertical = 10.dp)
                                .semantics(mergeDescendants = true) { liveRegion = LiveRegionMode.Polite }
                                .testTag("trip-time-coverage-notice"),
                    ) {
                        Text(
                            text = message,
                            color = colors.alert,
                            fontSize = 13.sp,
                            lineHeight = 18.sp,
                            fontWeight = FontWeight.Medium,
                        )
                    }
                }
            }

            // Spring DST gap adjustment notice (only on the 1 skipped hour per year)
            if (resolution.springGapAdjusted) {
                Spacer(Modifier.height(8.dp))
                Box(
                    modifier =
                        Modifier.fillMaxWidth()
                            .clip(RoundedCornerShape(12.dp))
                            .background(colors.rowBg)
                            .padding(horizontal = 12.dp, vertical = 8.dp)
                            .semantics(mergeDescendants = true) { liveRegion = LiveRegionMode.Polite }
                            .testTag("trip-time-dst-notice"),
                ) {
                    Text(
                        text =
                            trf(
                                "Clocks move forward at this time. Resolved as {1}.",
                                resolvedTimeText,
                            ),
                        color = colors.barSecondary,
                        fontSize = 13.sp,
                        lineHeight = 18.sp,
                    )
                }
            }
        }

        val footerContent: @Composable (Modifier) -> Unit = { footerModifier ->
            Column(
                modifier = footerModifier.fillMaxWidth(),
                verticalArrangement = Arrangement.spacedBy(if (shortViewport) 6.dp else 8.dp),
            ) {
                Box(
                    modifier =
                        Modifier.fillMaxWidth().testTag("trip-time-summary").clearAndSetSemantics {
                            contentDescription = summaryDescription
                        },
                    contentAlignment = Alignment.Center,
                ) {
                    Text(
                        text = summaryText,
                        fontSize = 13.sp,
                        lineHeight = 18.sp,
                        fontWeight = FontWeight.Medium,
                        color = colors.barSecondary,
                        textAlign = TextAlign.Center,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                TripTimeActionsBar(
                    leaveNowLabel = leaveNowLabel,
                    submitLabel = submitLabel,
                    submitStateDescription = summaryDescription,
                    canSubmit = canSubmit,
                    forceStacked = bigText,
                    reduced = reduced,
                    onLeaveNow = {
                        focusManager.clearFocus()
                        onLeaveNow()
                    },
                    onSubmit = {
                        focusManager.clearFocus()
                        if (ranged && onRange != null) {
                            val anchor = if (draft.arriveBy) end else resolution
                            onRange(anchor.epochSeconds.toInt(), draft.arriveBy, span.toInt())
                        } else onSubmit(resolution.epochSeconds.toInt(), draft.arriveBy)
                    },
                )
            }
        }

        if (ultraShortViewport) {
            // Very short viewports (e.g. landscape with IME visible) scroll as one unit so the
            // focused field is never squeezed between pinned header and footer bars.
            Column(
                modifier =
                    Modifier.widthIn(max = 460.dp)
                        .fillMaxWidth()
                        .verticalScroll(bodyScrollState)
                        .testTag("trip-time-scroll")
                        .padding(start = hPad, end = hPad, top = topPad, bottom = 12.dp),
            ) {
                headerContent(Modifier.padding(bottom = 6.dp))
                bodyContent()
                Spacer(Modifier.height(10.dp))
                footerContent(Modifier)
            }
        } else {
            Column(
                modifier = Modifier.widthIn(max = 460.dp).fillMaxWidth(),
            ) {
                headerContent(
                    Modifier.padding(
                        start = hPad,
                        end = hPad,
                        top = topPad,
                        bottom = if (shortViewport) 6.dp else 10.dp,
                    ),
                )
                Column(
                    modifier =
                        Modifier.weight(1f, fill = false)
                            .fillMaxWidth()
                            .verticalScroll(bodyScrollState)
                            .testTag("trip-time-scroll")
                            .padding(start = hPad, end = hPad, bottom = if (shortViewport) 8.dp else 12.dp),
                ) {
                    bodyContent()
                }
                if (bodyScrollState.maxValue > 0) {
                    HorizontalDivider(thickness = 0.5.dp, color = colors.hair)
                }
                // Keep confirmation controls pinned and reachable while the calendar or clock editor
                // is open, wrapped in a no-op scroll container so scroll-to actions stay compatible.
                footerContent(
                    Modifier.verticalScroll(rememberScrollState())
                        .padding(
                            start = hPad,
                            end = hPad,
                            top = if (shortViewport) 8.dp else 10.dp,
                            bottom = if (shortViewport) 10.dp else 16.dp,
                        ),
                )
            }
        }
    }
}

@Composable
private fun TripTimeActionsBar(
    leaveNowLabel: String,
    submitLabel: String,
    submitStateDescription: String,
    canSubmit: Boolean,
    forceStacked: Boolean,
    reduced: Boolean,
    onLeaveNow: () -> Unit,
    onSubmit: () -> Unit,
) {
    val textMeasurer = rememberTextMeasurer()
    val density = LocalDensity.current
    val buttonStyle =
        TextStyle(
            fontSize = 17.sp,
            lineHeight = 21.sp,
            fontWeight = FontWeight.Bold,
        )
    BoxWithConstraints(modifier = Modifier.fillMaxWidth()) {
        val gap = 10.dp
        val availPx = with(density) { (maxWidth - gap).coerceAtLeast(0.dp).toPx() }
        val padPx = with(density) { 24.dp.toPx() }
        val leaveWidthPx =
            remember(textMeasurer, leaveNowLabel, density) {
                textMeasurer
                    .measure(leaveNowLabel, style = buttonStyle, maxLines = 1, softWrap = false)
                    .size
                    .width
                    .toFloat()
            }
        val submitWidthPx =
            remember(textMeasurer, submitLabel, density) {
                textMeasurer
                    .measure(submitLabel, style = buttonStyle, maxLines = 1, softWrap = false)
                    .size
                    .width
                    .toFloat()
            }
        val fitsOneToTwo =
            !forceStacked && leaveWidthPx + padPx <= availPx / 3f && submitWidthPx + padPx <= availPx * 2f / 3f
        val fitsEqualSplit =
            !forceStacked &&
                !fitsOneToTwo &&
                leaveWidthPx + padPx <= availPx / 2f &&
                submitWidthPx + padPx <= availPx / 2f

        if (!fitsOneToTwo && !fitsEqualSplit) {
            Column(
                modifier = Modifier.fillMaxWidth(),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                TripTimeActionButton(
                    label = leaveNowLabel,
                    primary = false,
                    enabled = true,
                    reduced = reduced,
                    tag = "trip-time-leave-now",
                    onClick = onLeaveNow,
                    modifier = Modifier.fillMaxWidth(),
                )
                TripTimeActionButton(
                    label = submitLabel,
                    primary = true,
                    enabled = canSubmit,
                    reduced = reduced,
                    tag = "trip-time-submit",
                    stateDesc = submitStateDescription,
                    onClick = onSubmit,
                    modifier = Modifier.fillMaxWidth(),
                )
            }
        } else {
            val submitWeight = if (fitsOneToTwo) 2f else 1f
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(gap),
            ) {
                TripTimeActionButton(
                    label = leaveNowLabel,
                    primary = false,
                    enabled = true,
                    reduced = reduced,
                    tag = "trip-time-leave-now",
                    onClick = onLeaveNow,
                    modifier = Modifier.weight(1f),
                )
                TripTimeActionButton(
                    label = submitLabel,
                    primary = true,
                    enabled = canSubmit,
                    reduced = reduced,
                    tag = "trip-time-submit",
                    stateDesc = submitStateDescription,
                    onClick = onSubmit,
                    modifier = Modifier.weight(submitWeight),
                )
            }
        }
    }
}

@Composable
private fun TripTimeCloseButton(onClick: () -> Unit) {
    val colors = santiagoColors
    val reduced = isReducedMotion
    val interaction = remember { MutableInteractionSource() }
    val scale by
        animateFloatAsState(
            targetValue = rememberPressScale(interaction, 0.92f),
            animationSpec = SantiagoMotion.springTween(180, reduced),
            label = "timeCloseScale",
        )
    val closeDesc = tr("Close")
    Box(
        modifier =
            Modifier.size(44.dp)
                .scale(scale)
                .clip(CircleShape)
                .clickable(
                    role = Role.Button,
                    interactionSource = interaction,
                    indication = null,
                    onClick = onClick,
                )
                .semantics { contentDescription = closeDesc }
                .testTag("trip-time-close"),
        contentAlignment = Alignment.Center,
    ) {
        Box(
            modifier = Modifier.size(32.dp).clip(CircleShape).background(colors.rowBg),
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                imageVector = Icons.Rounded.Close,
                contentDescription = null,
                modifier = Modifier.size(16.dp),
                tint = colors.barSecondary,
            )
        }
    }
}

/**
 * Web `.t-seg` 2-option segmented control (`Depart at` / `Arrive by`) with spring sliding thumb and exact dark-mode
 * thumb contrast (`#636366`).
 */
@Composable
private fun TripTimeModeToggle(
    arriveBy: Boolean,
    stacked: Boolean,
    ranged: Boolean,
    onSelect: (Boolean) -> Unit,
) {
    val colors = santiagoColors
    val reduced = isReducedMotion
    val thumbBg = if (colors.isDark) Color(0xFF636366) else colors.barBg
    val departLabel = tr(if (ranged) "Leave between" else "Depart at")
    val arriveLabel = tr(if (ranged) "Arrive between" else "Arrive by")
    val textMeasurer = rememberTextMeasurer()
    val density = LocalDensity.current
    val labelStyle =
        TextStyle(
            fontSize = 15.sp,
            lineHeight = 20.sp,
            fontWeight = FontWeight.SemiBold,
        )

    BoxWithConstraints(modifier = Modifier.fillMaxWidth()) {
        val segmentWidth = ((maxWidth - 6.dp) / 2).coerceAtLeast(0.dp)
        val textBudgetPx = with(density) { (segmentWidth - 16.dp).coerceAtLeast(0.dp).toPx() }
        val fitsSideBySide =
            !stacked &&
                remember(textMeasurer, departLabel, arriveLabel, textBudgetPx, density) {
                    val depWidth =
                        textMeasurer.measure(departLabel, style = labelStyle, maxLines = 1, softWrap = false).size.width
                    val arrWidth =
                        textMeasurer.measure(arriveLabel, style = labelStyle, maxLines = 1, softWrap = false).size.width
                    depWidth <= textBudgetPx && arrWidth <= textBudgetPx
                }

        if (!fitsSideBySide) {
            Column(
                modifier =
                    Modifier.fillMaxWidth()
                        .selectableGroup()
                        .clip(RoundedCornerShape(12.dp))
                        .background(colors.rowBg)
                        .padding(3.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                for ((arrive, label) in listOf(false to departLabel, true to arriveLabel)) {
                    val isSelected = arrive == arriveBy
                    Box(
                        modifier =
                            Modifier.fillMaxWidth()
                                .heightIn(min = 44.dp)
                                .then(
                                    if (isSelected && !colors.isDark) {
                                        Modifier.shadow(1.5.dp, RoundedCornerShape(10.dp), clip = false)
                                    } else {
                                        Modifier
                                    },
                                )
                                .clip(RoundedCornerShape(10.dp))
                                .background(if (isSelected) thumbBg else Color.Transparent)
                                .clickable(role = Role.RadioButton) { onSelect(arrive) }
                                .semantics { selected = isSelected }
                                .testTag(if (arrive) "trip-time-mode-arr" else "trip-time-mode-dep")
                                .padding(horizontal = 12.dp, vertical = 9.dp),
                        contentAlignment = Alignment.Center,
                    ) {
                        Text(
                            text = label,
                            style = labelStyle,
                            color = if (isSelected) colors.barText else colors.barSecondary,
                            textAlign = TextAlign.Center,
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                }
            }
        } else {
            val lineHeightPx =
                remember(textMeasurer, departLabel, density) {
                    textMeasurer.measure(departLabel, style = labelStyle, maxLines = 1, softWrap = false).size.height
                }
            val segmentHeight = maxOf(44.dp, with(density) { lineHeightPx.toDp() } + 16.dp)
            val targetIndex = if (arriveBy) 1f else 0f
            val animatedIndex by
                animateFloatAsState(
                    targetValue = targetIndex,
                    animationSpec = SantiagoMotion.springTween(300, reduced),
                    label = "tripTimeSegThumb",
                )
            Box(
                modifier =
                    Modifier.fillMaxWidth()
                        .selectableGroup()
                        .clip(RoundedCornerShape(12.dp))
                        .background(colors.rowBg)
                        .padding(3.dp),
            ) {
                Box(
                    modifier =
                        Modifier.offset { IntOffset((segmentWidth.toPx() * animatedIndex).roundToInt(), 0) }
                            .width(segmentWidth)
                            .height(segmentHeight)
                            .then(
                                if (colors.isDark) Modifier
                                else Modifier.shadow(1.5.dp, RoundedCornerShape(10.dp), clip = false),
                            )
                            .clip(RoundedCornerShape(10.dp))
                            .background(thumbBg),
                )
                Row(modifier = Modifier.fillMaxWidth()) {
                    for ((arrive, label) in listOf(false to departLabel, true to arriveLabel)) {
                        val isSelected = arrive == arriveBy
                        Box(
                            modifier =
                                Modifier.weight(1f)
                                    .height(segmentHeight)
                                    .clip(RoundedCornerShape(10.dp))
                                    .clickable(
                                        role = Role.RadioButton,
                                        interactionSource = remember { MutableInteractionSource() },
                                        indication = null,
                                    ) {
                                        onSelect(arrive)
                                    }
                                    .semantics { selected = isSelected }
                                    .testTag(if (arrive) "trip-time-mode-arr" else "trip-time-mode-dep")
                                    .padding(horizontal = 8.dp),
                            contentAlignment = Alignment.Center,
                        ) {
                            Text(
                                text = label,
                                style = labelStyle,
                                color = if (isSelected) colors.barText else colors.barSecondary,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun TripTimeDateRow(
    label: String,
    valueText: String,
    fullDateText: String,
    expanded: Boolean,
    stacked: Boolean,
    onClick: () -> Unit,
) {
    val colors = santiagoColors
    val reduced = isReducedMotion
    val textMeasurer = rememberTextMeasurer()
    val density = LocalDensity.current
    val chevAngle by
        animateFloatAsState(
            targetValue = if (expanded) 180f else 0f,
            animationSpec = SantiagoMotion.springTween(220, reduced),
            label = "dateChev",
        )
    val valueBorder = if (expanded) BorderStroke(1.5.dp, colors.accentInk) else null
    val expandedStateDesc = tr(if (expanded) "Expanded" else "Collapsed")
    val rowModifier =
        Modifier.fillMaxWidth()
            .clip(RoundedCornerShape(12.dp))
            .background(colors.rowBg)
            .padding(start = 14.dp, end = 8.dp, top = 7.dp, bottom = 7.dp)

    val labelStyle = TextStyle(fontSize = 16.sp, lineHeight = 20.sp)
    val valueStyle = TextStyle(fontSize = 16.sp, lineHeight = 20.sp, fontWeight = FontWeight.SemiBold)

    val pill: @Composable (Modifier, Boolean) -> Unit = { pillModifier, fillWidth ->
        Surface(
            modifier =
                pillModifier
                    .widthIn(min = 44.dp)
                    .heightIn(min = 44.dp)
                    .clip(RoundedCornerShape(8.dp))
                    .clickable(role = Role.Button, onClick = onClick)
                    .testTag("trip-time-date-value")
                    .clearAndSetSemantics {
                        contentDescription = "$label, $fullDateText"
                        stateDescription = expandedStateDesc
                        selected = expanded
                    },
            shape = RoundedCornerShape(8.dp),
            color = colors.barBg,
            border = valueBorder,
        ) {
            Row(
                modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = if (fillWidth) Arrangement.SpaceBetween else Arrangement.spacedBy(6.dp),
            ) {
                Text(
                    text = valueText,
                    modifier = Modifier.weight(1f, fill = false),
                    style = valueStyle,
                    color = colors.barText,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
                Icon(
                    imageVector = Icons.Rounded.ExpandMore,
                    contentDescription = null,
                    modifier = Modifier.size(18.dp).rotate(chevAngle),
                    tint = colors.barSecondary,
                )
            }
        }
    }

    BoxWithConstraints(modifier = Modifier.fillMaxWidth()) {
        val fitsSingleRow =
            !stacked &&
                remember(textMeasurer, label, valueText, maxWidth, density) {
                    val labelW =
                        textMeasurer.measure(label, style = labelStyle, maxLines = 1, softWrap = false).size.width
                    val valueW =
                        textMeasurer.measure(valueText, style = valueStyle, maxLines = 1, softWrap = false).size.width
                    // 22dp row padding + 10dp label end padding + 20dp pill hPad + 6dp gap + 18dp icon = 76dp
                    val neededPx = labelW + valueW + with(density) { 76.dp.toPx() }
                    neededPx <= with(density) { maxWidth.toPx() }
                }
        if (!fitsSingleRow) {
            Column(
                modifier = rowModifier,
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Text(
                    text = label,
                    style = labelStyle,
                    color = colors.barText,
                )
                pill(Modifier.fillMaxWidth(), true)
            }
        } else {
            Row(
                modifier = rowModifier,
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Text(
                    text = label,
                    modifier = Modifier.padding(end = 10.dp),
                    style = labelStyle,
                    color = colors.barText,
                )
                pill(Modifier, false)
            }
        }
    }
}

@Composable
private fun TripTimeShortcutChip(
    label: String,
    selected: Boolean,
    enabled: Boolean,
    tag: String,
    onClick: () -> Unit,
) {
    val colors = santiagoColors
    val reduced = isReducedMotion
    val bg by
        animateColorAsState(
            targetValue = if (selected) colors.userBlue else colors.rowBg,
            animationSpec = SantiagoMotion.easeTween(180, reduced),
            label = "shortcutBg",
        )
    val fg by
        animateColorAsState(
            targetValue = if (selected) Color.White else colors.barText,
            animationSpec = SantiagoMotion.easeTween(180, reduced),
            label = "shortcutFg",
        )
    Box(
        modifier =
            Modifier.widthIn(min = 44.dp)
                .heightIn(min = 44.dp)
                .alpha(if (enabled) 1f else 0.38f)
                .clip(RoundedCornerShape(10.dp))
                .background(bg)
                .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
                .semantics { this.selected = selected }
                .testTag(tag)
                .padding(horizontal = 14.dp, vertical = 8.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = label,
            fontSize = 14.sp,
            fontWeight = FontWeight.SemiBold,
            color = fg,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

@Composable
private fun TripTimeCalendarCard(
    displayedMonth: YearMonth,
    selectedDate: LocalDate,
    today: LocalDate,
    coverage: TimetableWindow,
    language: String,
    narrowWeekdays: Boolean,
    todayLabel: String,
    tomorrowLabel: String,
    yesterdayLabel: String,
    onPrevMonth: () -> Unit,
    onNextMonth: () -> Unit,
    onSelectDate: (LocalDate) -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = santiagoColors
    val textMeasurer = rememberTextMeasurer()
    val density = LocalDensity.current
    val canPrev = canStepPrevMonth(displayedMonth, coverage)
    val canNext = canStepNextMonth(displayedMonth, coverage)
    val shortWeekdays =
        remember(language) {
            calendarWeekdayLabels(language = language, narrow = false)
        }
    val narrowWeekdayList =
        remember(language) {
            calendarWeekdayLabels(language = language, narrow = true)
        }
    val weeks = remember(displayedMonth) { buildCalendarMonthGrid(displayedMonth) }
    val monthTitle =
        remember(displayedMonth, language) {
            formatCalendarMonthTitle(displayedMonth, language)
        }
    val prevDesc = tr("Previous month")
    val nextDesc = tr("Next month")
    val weekdayStyle = TextStyle(fontSize = 12.sp, fontWeight = FontWeight.SemiBold)

    BoxWithConstraints(
        modifier =
            modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(14.dp))
                .background(colors.rowBg)
                .padding(horizontal = 4.dp, vertical = 8.dp)
                .testTag("trip-time-calendar"),
    ) {
        val columnWidthPx = with(density) { (maxWidth / 7f).coerceAtLeast(0.dp).toPx() }
        val useNarrowWeekdays =
            narrowWeekdays ||
                remember(textMeasurer, shortWeekdays, columnWidthPx, density) {
                    shortWeekdays.any { dayLabel ->
                        textMeasurer
                            .measure(dayLabel, style = weekdayStyle, maxLines = 1, softWrap = false)
                            .size
                            .width > columnWidthPx - with(density) { 2.dp.toPx() }
                    }
                }
        val weekdays = if (useNarrowWeekdays) narrowWeekdayList else shortWeekdays

        Column(modifier = Modifier.fillMaxWidth()) {
            // Month navigation bar
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Box(
                    modifier =
                        Modifier.size(44.dp)
                            .alpha(if (canPrev) 1f else 0.3f)
                            .clip(RoundedCornerShape(10.dp))
                            .clickable(enabled = canPrev, role = Role.Button, onClick = onPrevMonth)
                            .semantics { contentDescription = prevDesc }
                            .testTag("trip-time-prev-month"),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(
                        imageVector = Icons.AutoMirrored.Rounded.KeyboardArrowLeft,
                        contentDescription = null,
                        tint = colors.barText,
                    )
                }
                Text(
                    text = monthTitle,
                    modifier = Modifier.weight(1f).testTag("trip-time-month-title"),
                    fontSize = 15.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = colors.barText,
                    textAlign = TextAlign.Center,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
                Box(
                    modifier =
                        Modifier.size(44.dp)
                            .alpha(if (canNext) 1f else 0.3f)
                            .clip(RoundedCornerShape(10.dp))
                            .clickable(enabled = canNext, role = Role.Button, onClick = onNextMonth)
                            .semantics { contentDescription = nextDesc }
                            .testTag("trip-time-next-month"),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(
                        imageVector = Icons.AutoMirrored.Rounded.KeyboardArrowRight,
                        contentDescription = null,
                        tint = colors.barText,
                    )
                }
            }

            Spacer(Modifier.height(4.dp))

            // Weekday headers
            Row(modifier = Modifier.fillMaxWidth()) {
                for (dayLabel in weekdays) {
                    Text(
                        text = dayLabel,
                        modifier = Modifier.weight(1f).padding(vertical = 4.dp),
                        style = weekdayStyle,
                        color = colors.barSecondary,
                        textAlign = TextAlign.Center,
                        maxLines = 1,
                        softWrap = false,
                    )
                }
            }

            Spacer(Modifier.height(2.dp))

            // Calendar day grid: 44dp minimum touch targets with subtle 1dp visual inset
            Column {
                for (week in weeks) {
                    Row(modifier = Modifier.fillMaxWidth()) {
                        for (day in week) {
                            if (day == null) {
                                Spacer(Modifier.weight(1f).height(44.dp))
                            } else {
                                val inRange = day in coverage
                                val isSelected = day == selectedDate
                                val isToday = day == today
                                val dayDesc =
                                    buildCalendarDayDescription(
                                        date = day,
                                        today = today,
                                        language = language,
                                        todayLabel = todayLabel,
                                        tomorrowLabel = tomorrowLabel,
                                        yesterdayLabel = yesterdayLabel,
                                    )
                                val cellBg =
                                    when {
                                        isSelected -> colors.userBlue
                                        isToday -> colors.barBg
                                        else -> Color.Transparent
                                    }
                                val cellTextColor =
                                    when {
                                        isSelected -> Color.White
                                        isToday -> colors.accentInk
                                        else -> colors.barText
                                    }
                                Box(
                                    modifier =
                                        Modifier.weight(1f)
                                            .heightIn(min = 44.dp)
                                            .clip(RoundedCornerShape(10.dp))
                                            .clickable(enabled = inRange, role = Role.Button) { onSelectDate(day) }
                                            .testTag("trip-time-day-$day")
                                            .clearAndSetSemantics {
                                                selected = isSelected
                                                contentDescription = dayDesc
                                            }
                                            .padding(1.dp),
                                    contentAlignment = Alignment.Center,
                                ) {
                                    Box(
                                        modifier =
                                            Modifier.fillMaxWidth()
                                                .heightIn(min = 42.dp)
                                                .alpha(if (inRange) 1f else 0.30f)
                                                .clip(RoundedCornerShape(10.dp))
                                                .background(cellBg)
                                                .then(
                                                    if (isToday && !isSelected) {
                                                        Modifier.border(
                                                            1.5.dp,
                                                            colors.accentInk,
                                                            RoundedCornerShape(10.dp),
                                                        )
                                                    } else {
                                                        Modifier
                                                    },
                                                ),
                                        contentAlignment = Alignment.Center,
                                    ) {
                                        Text(
                                            text = day.dayOfMonth.toString(),
                                            fontSize = 14.sp,
                                            fontWeight =
                                                if (isSelected || isToday) FontWeight.Bold else FontWeight.Medium,
                                            color = cellTextColor,
                                            style = TextStyle(fontFeatureSettings = "tnum"),
                                            maxLines = 1,
                                            softWrap = false,
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun TripTimeClockRow(
    label: String,
    subtitle: String,
    timeText: String,
    expanded: Boolean,
    stacked: Boolean,
    canStepBack: Boolean,
    canStepForward: Boolean,
    onToggleEditor: () -> Unit,
    onStepBack: () -> Unit,
    onStepForward: () -> Unit,
) {
    val colors = santiagoColors
    val reduced = isReducedMotion
    val textMeasurer = rememberTextMeasurer()
    val density = LocalDensity.current
    val chevAngle by
        animateFloatAsState(
            targetValue = if (expanded) 180f else 0f,
            animationSpec = SantiagoMotion.springTween(220, reduced),
            label = "timeChev",
        )
    val valueBorder = if (expanded) BorderStroke(1.5.dp, colors.accentInk) else null
    val earlierDesc = "${tr("Earlier")}, ${trf("{1} min", 15)}"
    val laterDesc = "${tr("Later")}, ${trf("{1} min", 15)}"
    val expandedStateDesc = tr(if (expanded) "Expanded" else "Collapsed")

    val labelStyle = TextStyle(fontSize = 16.sp, lineHeight = 20.sp)
    val subtitleStyle = TextStyle(fontSize = 12.sp, lineHeight = 16.sp)
    val timeStyle = TextStyle(fontSize = 17.sp, fontWeight = FontWeight.SemiBold, fontFeatureSettings = "tnum")
    val stepStyle = TextStyle(fontSize = 14.sp, fontWeight = FontWeight.SemiBold, fontFeatureSettings = "tnum")

    val containerModifier =
        Modifier.fillMaxWidth()
            .clip(RoundedCornerShape(12.dp))
            .background(colors.rowBg)
            .padding(start = 14.dp, end = 8.dp, top = 7.dp, bottom = 7.dp)

    val timePill: @Composable (Modifier) -> Unit = { pillModifier ->
        Surface(
            modifier =
                pillModifier
                    .widthIn(min = 44.dp)
                    .heightIn(min = 44.dp)
                    .clip(RoundedCornerShape(8.dp))
                    .clickable(role = Role.Button, onClick = onToggleEditor)
                    .testTag("trip-time-clock-value")
                    .clearAndSetSemantics {
                        contentDescription = "$label, $timeText, $subtitle"
                        stateDescription = expandedStateDesc
                        selected = expanded
                    },
            shape = RoundedCornerShape(8.dp),
            color = colors.barBg,
            border = valueBorder,
        ) {
            Row(
                modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr) {
                    Text(
                        text = timeText,
                        style = timeStyle,
                        color = colors.barText,
                        maxLines = 1,
                        softWrap = false,
                    )
                }
                Icon(
                    imageVector = Icons.Rounded.ExpandMore,
                    contentDescription = null,
                    modifier = Modifier.size(18.dp).rotate(chevAngle),
                    tint = colors.barSecondary,
                )
            }
        }
    }

    val stepButton: @Composable (String, String, Boolean, String, () -> Unit) -> Unit =
        { text, desc, enabled, tag, onClick ->
            Box(
                modifier =
                    Modifier.widthIn(min = 48.dp)
                        .heightIn(min = 44.dp)
                        .alpha(if (enabled) 1f else 0.35f)
                        .clip(RoundedCornerShape(8.dp))
                        .background(colors.barBg)
                        .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
                        .testTag(tag)
                        .clearAndSetSemantics { contentDescription = desc }
                        .padding(horizontal = 10.dp, vertical = 6.dp),
                contentAlignment = Alignment.Center,
            ) {
                CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr) {
                    Text(
                        text = text,
                        style = stepStyle,
                        color = colors.barText,
                        maxLines = 1,
                        softWrap = false,
                    )
                }
            }
        }

    BoxWithConstraints(modifier = Modifier.fillMaxWidth()) {
        val fitsSingleRow =
            !stacked &&
                remember(textMeasurer, label, subtitle, timeText, maxWidth, density) {
                    val labelW =
                        textMeasurer.measure(label, style = labelStyle, maxLines = 1, softWrap = false).size.width
                    val subW =
                        textMeasurer.measure(subtitle, style = subtitleStyle, maxLines = 1, softWrap = false).size.width
                    val timeW =
                        textMeasurer.measure(timeText, style = timeStyle, maxLines = 1, softWrap = false).size.width
                    val stepTextW =
                        textMeasurer.measure("−15", style = stepStyle, maxLines = 1, softWrap = false).size.width
                    val minStepPx = with(density) { 48.dp.toPx() }
                    val stepBtnPx = maxOf(minStepPx, stepTextW + with(density) { 20.dp.toPx() })
                    val timePillPx =
                        maxOf(
                            with(density) { 44.dp.toPx() },
                            timeW + with(density) { (20 + 4 + 18).dp.toPx() },
                        )
                    // 22dp container hPad + 8dp label end pad + 12dp controls gaps
                    val neededPx = maxOf(labelW, subW) + stepBtnPx * 2f + timePillPx + with(density) { 42.dp.toPx() }
                    neededPx <= with(density) { maxWidth.toPx() }
                }

        if (!fitsSingleRow) {
            Column(
                modifier = containerModifier,
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                FlowRow(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalArrangement = Arrangement.spacedBy(2.dp),
                    itemVerticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(text = label, style = labelStyle, color = colors.barText)
                    Text(text = subtitle, style = subtitleStyle, color = colors.barSecondary)
                }
                FlowRow(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    stepButton("−15", earlierDesc, canStepBack, "trip-time-minus-15", onStepBack)
                    timePill(Modifier)
                    stepButton("+15", laterDesc, canStepForward, "trip-time-plus-15", onStepForward)
                }
            }
        } else {
            Row(
                modifier = containerModifier,
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Column(modifier = Modifier.weight(1f).padding(end = 8.dp)) {
                    Text(
                        text = label,
                        style = labelStyle,
                        color = colors.barText,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    Text(
                        text = subtitle,
                        style = subtitleStyle,
                        color = colors.barSecondary,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    stepButton("−15", earlierDesc, canStepBack, "trip-time-minus-15", onStepBack)
                    timePill(Modifier)
                    stepButton("+15", laterDesc, canStepForward, "trip-time-plus-15", onStepForward)
                }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun TripTimeClockEditorCard(
    time: LocalTime,
    onTimeChange: (LocalTime) -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = santiagoColors
    val reduced = isReducedMotion
    val focusManager = LocalFocusManager.current
    val hourFocus = remember { FocusRequester() }
    val minuteFocus = remember { FocusRequester() }

    Column(
        modifier =
            modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(14.dp))
                .background(colors.rowBg)
                .padding(12.dp)
                .testTag("trip-time-clock-editor"),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        // Keep HH : MM strictly left-to-right even in RTL languages.
        CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                ClockComponentStepper(
                    label = tr("Hour"),
                    value = time.hour,
                    maxValue = 23,
                    increaseDesc = tr("Increase hour"),
                    decreaseDesc = tr("Decrease hour"),
                    imeAction = ImeAction.Next,
                    focusRequester = hourFocus,
                    onImeAction = { minuteFocus.requestFocus() },
                    upTag = "trip-time-hour-up",
                    downTag = "trip-time-hour-down",
                    inputTag = "trip-time-hour-input",
                    onIncrease = {
                        focusManager.clearFocus()
                        onTimeChange(adjustHour(time, 1))
                    },
                    onDecrease = {
                        focusManager.clearFocus()
                        onTimeChange(adjustHour(time, -1))
                    },
                    onValueChange = { hour ->
                        onTimeChange(LocalTime.of(hour, time.minute))
                    },
                )
                Text(
                    text = ":",
                    modifier = Modifier.padding(top = 18.dp),
                    fontSize = 26.sp,
                    fontWeight = FontWeight.Bold,
                    color = colors.barSecondary,
                )
                ClockComponentStepper(
                    label = tr("Minute"),
                    value = time.minute,
                    maxValue = 59,
                    increaseDesc = tr("Increase minute"),
                    decreaseDesc = tr("Decrease minute"),
                    imeAction = ImeAction.Done,
                    focusRequester = minuteFocus,
                    onImeAction = { focusManager.clearFocus() },
                    upTag = "trip-time-minute-up",
                    downTag = "trip-time-minute-down",
                    inputTag = "trip-time-minute-input",
                    onIncrease = {
                        focusManager.clearFocus()
                        onTimeChange(adjustMinute(time, 1))
                    },
                    onDecrease = {
                        focusManager.clearFocus()
                        onTimeChange(adjustMinute(time, -1))
                    },
                    onValueChange = { minute ->
                        onTimeChange(LocalTime.of(time.hour, minute))
                    },
                )
            }
        }

        // Quarter-hour presets (:00, :15, :30, :45)
        FlowRow(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            for (preset in QUARTER_HOUR_MINUTES) {
                val isSelected = time.minute == preset
                val bg by
                    animateColorAsState(
                        targetValue = if (isSelected) colors.userBlue else colors.barBg,
                        animationSpec = SantiagoMotion.easeTween(160, reduced),
                        label = "minutePresetBg",
                    )
                val fg by
                    animateColorAsState(
                        targetValue = if (isSelected) Color.White else colors.barText,
                        animationSpec = SantiagoMotion.easeTween(160, reduced),
                        label = "minutePresetFg",
                    )
                val label = ":%02d".format(Locale.ROOT, preset)
                Box(
                    modifier =
                        Modifier.widthIn(min = 56.dp)
                            .heightIn(min = 44.dp)
                            .clip(RoundedCornerShape(10.dp))
                            .background(bg)
                            .clickable(role = Role.Button) {
                                focusManager.clearFocus()
                                onTimeChange(LocalTime.of(time.hour, preset))
                            }
                            .semantics {
                                selected = isSelected
                                stateDescription = label
                            }
                            .testTag("trip-time-preset-$preset")
                            .padding(horizontal = 12.dp, vertical = 8.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr) {
                        Text(
                            text = label,
                            fontSize = 14.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = fg,
                            style = TextStyle(fontFeatureSettings = "tnum"),
                            maxLines = 1,
                            softWrap = false,
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun ClockComponentStepper(
    label: String,
    value: Int,
    maxValue: Int,
    increaseDesc: String,
    decreaseDesc: String,
    imeAction: ImeAction,
    focusRequester: FocusRequester,
    onImeAction: () -> Unit,
    upTag: String,
    downTag: String,
    inputTag: String,
    onIncrease: () -> Unit,
    onDecrease: () -> Unit,
    onValueChange: (Int) -> Unit,
) {
    val colors = santiagoColors
    var focused by remember { mutableStateOf(false) }
    var fieldValue by remember {
        val initial = "%02d".format(Locale.ROOT, value)
        mutableStateOf(TextFieldValue(initial, TextRange(initial.length)))
    }
    val invalidInput =
        focused && fieldValue.text.isNotEmpty() && parseBoundedClockComponent(fieldValue.text, maxValue) == null

    LaunchedEffect(value, focused) {
        if (!focused) {
            val formatted = "%02d".format(Locale.ROOT, value)
            fieldValue = TextFieldValue(formatted, TextRange(formatted.length))
        }
    }

    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Text(
            text = label,
            fontSize = 12.sp,
            fontWeight = FontWeight.Medium,
            color = colors.barSecondary,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
        Box(
            modifier =
                Modifier.widthIn(min = 68.dp)
                    .heightIn(min = 44.dp)
                    .clip(RoundedCornerShape(10.dp))
                    .background(colors.barBg)
                    .clickable(role = Role.Button) {
                        onIncrease()
                    }
                    .semantics { contentDescription = increaseDesc }
                    .testTag(upTag),
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                imageVector = Icons.Rounded.KeyboardArrowUp,
                contentDescription = null,
                tint = colors.barText,
            )
        }
        Box(
            modifier =
                Modifier.widthIn(min = 68.dp, max = 92.dp)
                    .heightIn(min = 48.dp)
                    .clip(RoundedCornerShape(10.dp))
                    .background(colors.barBg)
                    .then(
                        if (focused) {
                            Modifier.border(
                                1.5.dp,
                                if (invalidInput) colors.alert else colors.accentInk,
                                RoundedCornerShape(10.dp),
                            )
                        } else {
                            Modifier
                        },
                    )
                    .padding(horizontal = 8.dp, vertical = 6.dp),
            contentAlignment = Alignment.Center,
        ) {
            BasicTextField(
                value = fieldValue,
                onValueChange = { next ->
                    val digits = next.text.filter { it.isDigit() }.take(2)
                    val clampedSel =
                        TextRange(
                            next.selection.start.coerceIn(0, digits.length),
                            next.selection.end.coerceIn(0, digits.length),
                        )
                    fieldValue = next.copy(text = digits, selection = clampedSel)
                    parseBoundedClockComponent(digits, maxValue)?.let(onValueChange)
                },
                singleLine = true,
                textStyle =
                    TextStyle(
                        color = colors.barText,
                        fontSize = 24.sp,
                        fontWeight = FontWeight.Bold,
                        textAlign = TextAlign.Center,
                        fontFeatureSettings = "tnum",
                    ),
                cursorBrush = SolidColor(colors.accentInk),
                keyboardOptions =
                    KeyboardOptions(
                        keyboardType = KeyboardType.Number,
                        imeAction = imeAction,
                    ),
                keyboardActions =
                    KeyboardActions(
                        onNext = { onImeAction() },
                        onDone = { onImeAction() },
                    ),
                modifier =
                    Modifier.fillMaxWidth()
                        .focusRequester(focusRequester)
                        .onFocusChanged { state ->
                            val wasFocused = focused
                            focused = state.isFocused
                            if (!wasFocused && state.isFocused) {
                                fieldValue = fieldValue.copy(selection = TextRange(0, fieldValue.text.length))
                            } else if (!state.isFocused) {
                                val formatted = "%02d".format(Locale.ROOT, value)
                                fieldValue = TextFieldValue(formatted, TextRange(formatted.length))
                            }
                        }
                        .semantics { contentDescription = label }
                        .testTag(inputTag),
            )
        }
        Box(
            modifier =
                Modifier.widthIn(min = 68.dp)
                    .heightIn(min = 44.dp)
                    .clip(RoundedCornerShape(10.dp))
                    .background(colors.barBg)
                    .clickable(role = Role.Button) {
                        onDecrease()
                    }
                    .semantics { contentDescription = decreaseDesc }
                    .testTag(downTag),
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                imageVector = Icons.Rounded.KeyboardArrowDown,
                contentDescription = null,
                tint = colors.barText,
            )
        }
    }
}

@Composable
private fun TripTimeActionButton(
    label: String,
    primary: Boolean,
    enabled: Boolean,
    reduced: Boolean,
    tag: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    stateDesc: String? = null,
) {
    val colors = santiagoColors
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by
        animateFloatAsState(
            targetValue = if (pressed && enabled && !reduced) 0.98f else 1f,
            animationSpec = SantiagoMotion.springTween(180, reduced),
            label = "timeActionScale",
        )
    val bg = if (primary) colors.userBlue else colors.rowBg
    val fg = if (primary) Color.White else colors.barText
    Box(
        modifier =
            modifier
                .heightIn(min = 50.dp)
                .scale(scale)
                .alpha(if (enabled) 1f else 0.42f)
                .clip(RoundedCornerShape(14.dp))
                .background(bg)
                .clickable(
                    enabled = enabled,
                    role = Role.Button,
                    interactionSource = interaction,
                    indication = null,
                    onClick = onClick,
                )
                .then(
                    if (stateDesc != null) Modifier.semantics { stateDescription = stateDesc } else Modifier,
                )
                .testTag(tag)
                .padding(horizontal = 12.dp, vertical = 10.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = label,
            fontSize = 17.sp,
            lineHeight = 21.sp,
            fontWeight = FontWeight.Bold,
            color = fg,
            textAlign = TextAlign.Center,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
        )
    }
}
