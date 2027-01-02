package app.omniroute.santiago.ui

import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.assertContentDescriptionEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsFocused
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertIsNotFocused
import androidx.compose.ui.test.assertIsNotSelected
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.assertTextContains
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performImeAction
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.test.performTextClearance
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.Santiago
import app.omniroute.santiago.TimetableWindow
import app.omniroute.santiago.i18n.AppLocalization
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.search.coordinatePlace
import java.time.Instant
import java.time.LocalDate
import java.time.LocalTime
import java.time.ZonedDateTime
import kante.v1.OnboardRef
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
class TripTimeSheetTest {
    @get:org.junit.Rule val sharedRules = SharedRules.use()

    @get:Rule val ui = createEmptyComposeRule()

    private var host: ActivityController<ComponentActivity>? = null

    @After
    fun tearDown() {
        host?.get()?.let { AppLocalization.setLanguage(it, "en") }
        host?.pause()?.stop()?.destroy()
        host = null
    }

    private fun launch(content: @androidx.compose.runtime.Composable () -> Unit): ComponentActivity {
        val controller = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        host = controller
        val activity = controller.get()
        activity.getSharedPreferences("santiago.shared", 0).edit().clear().commit()
        activity.setContent(content = content)
        ui.waitForIdle()
        return activity
    }

    @Test
    fun overnightArrivalSearchUsesTheEndAsItsAnchor() {
        var submitted: Triple<Int, Boolean, Int>? = null
        launch {
            SantiagoTheme("en", dark = false) {
                TripTimeEditor(
                    initialDraft = TripTimeDraft(LocalDate.of(2026, 12, 17), LocalTime.of(23, 40), true),
                    nowMs = Instant.parse("2026-12-17T08:15:00Z").toEpochMilli(),
                    coverage = TimetableWindow(LocalDate.of(2026, 12, 10), LocalDate.of(2027, 1, 10)),
                    hasDestination = true,
                    onClose = {},
                    onLeaveNow = {},
                    onSubmit = { _, _ -> error("Expected a range") },
                    onRange = { time, arrive, span -> submitted = Triple(time, arrive, span) },
                )
            }
        }
        ui.onNodeWithText("Time range").performScrollTo().performClick()
        ui.onNodeWithText("Until tomorrow").performScrollTo().assertIsDisplayed()
        ui.onNodeWithTag("trip-time-submit").performScrollTo().performClick()
        ui.runOnIdle {
            assertEquals(Triple(Instant.parse("2026-12-17T23:40:00Z").epochSecond.toInt(), true, 3600), submitted)
        }
    }

    @Test
    fun editorMatchesWebControlsCalendarClockAndSubmitsSwissEpoch() {
        val nowMs = Instant.parse("2026-12-17T08:15:00Z").toEpochMilli() // 09:15 CET
        val initial = TripTimeDraft(LocalDate.of(2026, 12, 17), LocalTime.of(9, 15), arriveBy = false)
        val coverage = TimetableWindow(LocalDate.of(2026, 12, 10), LocalDate.of(2027, 1, 10))
        var submitted: Pair<Int, Boolean>? = null
        var leftNow = false
        var closed = false

        launch {
            SantiagoTheme("en", dark = false) {
                TripTimeEditor(
                    initialDraft = initial,
                    nowMs = nowMs,
                    coverage = coverage,
                    hasDestination = true,
                    onClose = { closed = true },
                    onLeaveNow = { leftNow = true },
                    onSubmit = { sec, arr -> submitted = sec to arr },
                )
            }
        }

        // Core web-faithful layout controls & accessibility descriptions
        ui.onNodeWithText("Choose travel time").assertIsDisplayed()
        ui.onNodeWithContentDescription("Close").assertIsDisplayed()
        ui.onNodeWithTag("trip-time-mode-dep").assertIsDisplayed().assertIsSelected()
        ui.onNodeWithTag("trip-time-mode-arr").assertIsDisplayed().assertIsNotSelected()
        ui.onNodeWithText("Date").assertIsDisplayed()
        ui.onNodeWithText("Time").assertIsDisplayed()
        ui.onNodeWithText("Swiss time").assertIsDisplayed()
        ui.onNodeWithContentDescription("Earlier, 15 min").assertIsDisplayed()
        ui.onNodeWithContentDescription("Later, 15 min").assertIsDisplayed()
        ui.onNodeWithTag("trip-time-leave-now").assertIsDisplayed().assertTextContains("Leave now")
        ui.onNodeWithTag("trip-time-submit").assertIsDisplayed().assertTextContains("Search").assertIsEnabled()

        // Switch mode to Arrive by
        ui.onNodeWithTag("trip-time-mode-arr").performClick()
        ui.onNodeWithTag("trip-time-mode-arr").assertIsSelected()
        ui.onNodeWithTag("trip-time-mode-dep").assertIsNotSelected()

        // Expand inline calendar and verify out-of-coverage day is disabled
        ui.onNodeWithTag("trip-time-date-value").performClick()
        ui.onNodeWithTag("trip-time-calendar").assertIsDisplayed()
        ui.onNodeWithContentDescription("Previous month").assertIsNotEnabled()
        ui.onNodeWithContentDescription("Next month").assertIsEnabled()
        ui.onNodeWithTag("trip-time-day-2026-12-09").assertIsNotEnabled()

        // Navigate to next month and pick an in-range date
        ui.onNodeWithContentDescription("Next month").performClick()
        ui.onNodeWithTag("trip-time-month-title").assertTextContains("January 2027")
        ui.onNodeWithContentDescription("Next month").assertIsNotEnabled()
        ui.onNodeWithTag("trip-time-day-2027-01-11").assertIsNotEnabled()
        ui.onNodeWithTag("trip-time-day-2027-01-05").performScrollTo().performClick()
        ui.onNodeWithTag("trip-time-calendar").assertDoesNotExist()

        // Expand inline 24h time editor, adjust hour and tap quarter-hour preset
        ui.onNodeWithTag("trip-time-clock-value").performScrollTo().performClick()
        ui.onNodeWithTag("trip-time-clock-editor").assertIsDisplayed()
        ui.onNodeWithContentDescription("Increase hour").performScrollTo().performClick() // 10:15
        ui.onNodeWithTag("trip-time-preset-30").performScrollTo().performClick() // 10:30
        ui.onNodeWithTag("trip-time-clock-value").assertContentDescriptionEquals("Time, 10:30, Swiss time")
        ui.onNodeWithText("10:30", useUnmergedTree = true).assertExists()

        // Direct numeric entry into hour field
        ui.onNodeWithTag("trip-time-hour-input").performScrollTo().performClick()
        ui.onNodeWithTag("trip-time-hour-input").performTextClearance()
        ui.onNodeWithTag("trip-time-hour-input").performTextInput("14")
        ui.onNodeWithTag("trip-time-clock-value").assertContentDescriptionEquals("Time, 14:30, Swiss time")
        ui.onNodeWithText("14:30", useUnmergedTree = true).assertExists()

        // Quick +15 minute shortcut
        ui.onNodeWithTag("trip-time-plus-15").performScrollTo().performClick()
        ui.onNodeWithTag("trip-time-clock-value").assertContentDescriptionEquals("Time, 14:45, Swiss time")
        ui.onNodeWithText("14:45", useUnmergedTree = true).assertExists()

        // Submit and verify exact Swiss epoch seconds
        ui.onNodeWithTag("trip-time-submit").performScrollTo().performClick()
        val expectedSec =
            ZonedDateTime.of(LocalDate.of(2027, 1, 5), LocalTime.of(14, 45), swissZone).toEpochSecond().toInt()
        assertEquals(expectedSec to true, submitted)
        assertFalse(leftNow)
        assertFalse(closed)
    }

    @Test
    fun outOfCoverageShowsNoticeDisablesSubmitAndRecoversViaShortcut() {
        val nowMs = Instant.parse("2026-12-17T08:00:00Z").toEpochMilli()
        val outOfRange = TripTimeDraft(LocalDate.of(2027, 2, 1), LocalTime.of(10, 0))
        val coverage = TimetableWindow(LocalDate.of(2026, 12, 1), LocalDate.of(2026, 12, 31))

        launch {
            SantiagoTheme("en", dark = false) {
                TripTimeEditor(
                    initialDraft = outOfRange,
                    nowMs = nowMs,
                    coverage = coverage,
                    hasDestination = false,
                    onClose = {},
                    onLeaveNow = {},
                    onSubmit = { _, _ -> },
                )
            }
        }

        ui.onNodeWithTag("trip-time-coverage-notice")
            .assertIsDisplayed()
            .assertTextContains("The timetable covers trips from 2026-12-01 to 2026-12-31.")
        ui.onNodeWithTag("trip-time-submit").assertTextContains("Done").assertIsNotEnabled()

        // Tap Today shortcut to return inside timetable coverage
        ui.onNodeWithTag("trip-time-shortcut-today").performClick()
        ui.onNodeWithTag("trip-time-coverage-notice").assertDoesNotExist()
        ui.onNodeWithTag("trip-time-submit").assertIsEnabled()
    }

    @Test
    fun springDstGapShowsNoticeAndSubmitsResolvedSummerTime() {
        val nowMs = Instant.parse("2026-03-28T12:00:00Z").toEpochMilli()
        val gapDraft = TripTimeDraft(LocalDate.of(2026, 3, 29), LocalTime.of(2, 30))
        var submittedSec: Int? = null

        launch {
            SantiagoTheme("en", dark = false) {
                TripTimeEditor(
                    initialDraft = gapDraft,
                    nowMs = nowMs,
                    coverage = TimetableWindow.unknown,
                    hasDestination = true,
                    onClose = {},
                    onLeaveNow = {},
                    onSubmit = { sec, _ -> submittedSec = sec },
                )
            }
        }

        ui.onNodeWithTag("trip-time-dst-notice").assertIsDisplayed().assertTextContains("03:30", substring = true)
        ui.onNodeWithTag("trip-time-submit").performScrollTo().performClick()
        assertEquals(Instant.parse("2026-03-29T01:30:00Z").epochSecond.toInt(), submittedSec)
    }

    @Test
    fun lastConnectionNeedsBothEndsAndACacheMissKeepsTheEditorOpen() {
        val controller = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        host = controller
        val model = Planner(controller.get().application)
        model.push(Panel.Time)
        controller.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme("en", dark = false) { TripTimeSheet(model) }
            }
        }
        val last = ui.onNodeWithTag("trip-time-last")
        last.assertDoesNotExist()
        ui.runOnIdle { model.destination = coordinatePlace(coord(47.05, 8.31), "Saved place") }
        last.assertDoesNotExist()
        ui.runOnIdle { model.origin = coordinatePlace(coord(46.95, 7.44), "Your location") }
        last.performScrollTo().assertIsEnabled().performClick()
        ui.runOnIdle {
            assertEquals(Panel.Time, model.panel)
            assertNull(model.request)
            assertNull(model.time)
            model.onboard = OnboardRef.getDefaultInstance()
        }
        last.assertDoesNotExist()
    }

    @Test
    fun plannerIntegrationPersistsModeAndLeaveNowClearsTimeAndMode() {
        val controller = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        host = controller
        val activity = controller.get()
        activity.getSharedPreferences("santiago.shared", 0).edit().clear().commit()
        val model = Planner(activity.application)
        model.ready = true
        model.settings.completeIntro()

        activity.setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme(model.settings.language, model.settings.theme == "dark") {
                    Santiago(model, model.settings.theme == "dark")
                }
            }
        }
        ui.waitForIdle()

        ui.runOnIdle { model.push(Panel.Time) }
        ui.onNodeWithTag("trip-time-mode-arr").performScrollTo().performClick()
        ui.onNodeWithTag("trip-time-submit").performScrollTo().performClick()

        ui.runOnIdle {
            assertNotNull(model.time)
            assertTrue(model.arriveBy)
            assertTrue(model.settings.lastArriveBy)
            assertNull(model.panel)
        }

        // Reopen: should remember Arrive by, and Leave now should clear both time and remembered mode
        ui.runOnIdle { model.push(Panel.Time) }
        ui.onNodeWithTag("trip-time-mode-arr").assertIsSelected()
        ui.onNodeWithTag("trip-time-leave-now").performScrollTo().performClick()

        ui.runOnIdle {
            assertNull(model.time)
            assertFalse(model.arriveBy)
            assertFalse(model.settings.lastArriveBy)
            assertNull(model.panel)
        }

        // Remembered mode applies when reopening with no explicit time
        ui.runOnIdle {
            model.settings.rememberTimeMode(true)
            model.push(Panel.Time)
        }
        ui.onNodeWithTag("trip-time-mode-arr").assertIsSelected()
        ui.onNodeWithContentDescription("Close").performClick()
        ui.runOnIdle { assertNull(model.panel) }
    }

    @Test
    @Config(qualifiers = "w320dp-h568dp-mdpi")
    fun darkModeReducedMotionLargeTextAndRtlStayAccessible() {
        val nowMs = Instant.parse("2026-12-17T08:00:00Z").toEpochMilli()
        val initial = TripTimeDraft(LocalDate.of(2026, 12, 17), LocalTime.of(14, 30))
        var observedDirection: LayoutDirection? = null
        var observedReduced = false
        var submitted = false

        launch {
            CompositionLocalProvider(
                LocalDensity provides Density(density = 1f, fontScale = 1.6f),
            ) {
                SantiagoTheme("ar", dark = true) {
                    CompositionLocalProvider(LocalReducedMotion provides true) {
                        observedDirection = LocalLayoutDirection.current
                        observedReduced = isReducedMotion
                        TripTimeEditor(
                            initialDraft = initial,
                            nowMs = nowMs,
                            coverage = TimetableWindow.unknown,
                            hasDestination = true,
                            onClose = {},
                            onLeaveNow = {},
                            onSubmit = { _, _ -> submitted = true },
                        )
                    }
                }
            }
        }

        assertEquals(LayoutDirection.Rtl, observedDirection)
        assertTrue(observedReduced)
        ui.onNodeWithTag("trip-time-mode-arr").performScrollTo().performClick()
        ui.onNodeWithTag("trip-time-date-value").performScrollTo().performClick()
        ui.onNodeWithTag("trip-time-calendar").assertExists()
        ui.onNodeWithTag("trip-time-clock-value").performScrollTo().performClick()
        ui.onNodeWithTag("trip-time-clock-editor").assertExists()
        ui.onNodeWithTag("trip-time-submit").performScrollTo().performClick()
        assertTrue(submitted)
    }

    @Test
    fun germanLanguageLocalizesLabelsAndCalendarMonth() {
        val nowMs = Instant.parse("2026-12-17T08:00:00Z").toEpochMilli()
        val initial = TripTimeDraft(LocalDate.of(2026, 12, 17), LocalTime.of(14, 30))

        val activity = launch {
            SantiagoTheme("de", dark = false) {
                TripTimeEditor(
                    initialDraft = initial,
                    nowMs = nowMs,
                    coverage = TimetableWindow.unknown,
                    hasDestination = true,
                    onClose = {},
                    onLeaveNow = {},
                    onSubmit = { _, _ -> },
                )
            }
        }

        val engine = AppLocalization.engine(activity)
        ui.waitUntil(12_000) {
            Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
            val state = engine.state.value
            state.language == "de" && !state.loading
        }
        ui.waitForIdle()

        ui.onNodeWithText("Schweizer Zeit").assertIsDisplayed()
        ui.onNodeWithText("Morgen").assertIsDisplayed()
        ui.onNodeWithTag("trip-time-date-value").performClick()
        ui.onNodeWithTag("trip-time-month-title").assertTextContains("Dezember 2026")
        if ("Depart at" in engine.state.value.words) {
            ui.onNodeWithText("Abfahrt um").assertIsDisplayed()
            ui.onNodeWithText("Ankunft bis").assertIsDisplayed()
        }
    }

    private fun assertTextNotTruncated(text: String) {
        val results = mutableListOf<TextLayoutResult>()
        val node = ui.onNodeWithText(text, useUnmergedTree = true).assertExists()
        node.performSemanticsAction(SemanticsActions.GetTextLayoutResult) { it(results) }
        val layout = results.single()
        assertFalse("$text overflowed height", layout.didOverflowHeight)
        assertEquals(
            "$text should render all characters without truncation",
            text.length,
            layout.getLineEnd(layout.lineCount - 1, visibleEnd = true),
        )
        repeat(layout.lineCount) { line ->
            assertFalse("$text ellipsized on line $line", layout.isLineEllipsized(line))
        }
    }

    @Test
    @Config(qualifiers = "w360dp-h780dp-mdpi")
    fun compact360dpGermanAtLargeFontDoesNotTruncateModeOrClockLabels() {
        val nowMs = Instant.parse("2026-12-17T08:15:00Z").toEpochMilli()
        val initial = TripTimeDraft(LocalDate.of(2026, 12, 17), LocalTime.of(9, 15))

        val activity = launch {
            CompositionLocalProvider(LocalDensity provides Density(density = 1f, fontScale = 1.34f)) {
                SantiagoTheme("de", dark = false) {
                    Box(Modifier.padding(8.dp)) {
                        TripTimeEditor(
                            initialDraft = initial,
                            nowMs = nowMs,
                            coverage = TimetableWindow.unknown,
                            hasDestination = true,
                            onClose = {},
                            onLeaveNow = {},
                            onSubmit = { _, _ -> },
                        )
                    }
                }
            }
        }

        val engine = AppLocalization.engine(activity)
        ui.waitUntil(12_000) {
            Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
            val state = engine.state.value
            state.language == "de" && !state.loading
        }
        ui.waitForIdle()

        assertEquals("Schweizer Zeit", engine.translate("Swiss time"))
        for (key in listOf("Depart at", "Arrive by", "Time", "Swiss time", "Leave now", "Search")) {
            assertTextNotTruncated(engine.translate(key))
        }
    }

    @Test
    @Config(qualifiers = "w360dp-h780dp-mdpi")
    fun compact360dpFrenchAtLargeFontDoesNotTruncateModeClockOrActions() {
        val nowMs = Instant.parse("2026-12-17T08:15:00Z").toEpochMilli()
        val initial = TripTimeDraft(LocalDate.of(2026, 12, 17), LocalTime.of(9, 15))

        val activity = launch {
            CompositionLocalProvider(LocalDensity provides Density(density = 1f, fontScale = 1.25f)) {
                SantiagoTheme("fr", dark = false) {
                    Box(Modifier.padding(8.dp)) {
                        TripTimeEditor(
                            initialDraft = initial,
                            nowMs = nowMs,
                            coverage = TimetableWindow.unknown,
                            hasDestination = true,
                            onClose = {},
                            onLeaveNow = {},
                            onSubmit = { _, _ -> },
                        )
                    }
                }
            }
        }

        val engine = AppLocalization.engine(activity)
        ui.waitUntil(12_000) {
            Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
            val state = engine.state.value
            state.language == "fr" && !state.loading
        }
        ui.waitForIdle()

        assertEquals("Heure suisse", engine.translate("Swiss time"))
        for (key in listOf("Depart at", "Arrive by", "Time", "Swiss time", "Leave now", "Search")) {
            assertTextNotTruncated(engine.translate(key))
        }
    }

    @Test
    @Config(qualifiers = "w360dp-h780dp-mdpi")
    fun touchTargetsMeet44dpMinimumOn360dpIncludingCalendarDays() {
        val nowMs = Instant.parse("2026-12-17T08:15:00Z").toEpochMilli()
        val initial = TripTimeDraft(LocalDate.of(2026, 12, 17), LocalTime.of(9, 15))

        val activity = launch {
            SantiagoTheme("en", dark = false) {
                Box(Modifier.padding(8.dp)) {
                    TripTimeEditor(
                        initialDraft = initial,
                        nowMs = nowMs,
                        coverage = TimetableWindow.unknown,
                        hasDestination = true,
                        onClose = {},
                        onLeaveNow = {},
                        onSubmit = { _, _ -> },
                    )
                }
            }
        }

        val minTargetPx = 44f * activity.resources.displayMetrics.density - 0.5f
        fun assertMinTarget(tag: String, scrollFirst: Boolean = true) {
            val node = ui.onNodeWithTag(tag)
            if (scrollFirst) node.performScrollTo()
            val bounds = node.fetchSemanticsNode().boundsInRoot
            assertTrue("$tag width ${bounds.width} < $minTargetPx", bounds.width >= minTargetPx)
            assertTrue("$tag height ${bounds.height} < $minTargetPx", bounds.height >= minTargetPx)
        }

        assertMinTarget("trip-time-close", scrollFirst = false)
        assertMinTarget("trip-time-mode-dep")
        assertMinTarget("trip-time-mode-arr")
        assertMinTarget("trip-time-date-value")
        assertMinTarget("trip-time-shortcut-today")
        assertMinTarget("trip-time-shortcut-tomorrow")

        ui.onNodeWithTag("trip-time-date-value").performScrollTo().performClick()
        assertMinTarget("trip-time-prev-month")
        assertMinTarget("trip-time-next-month")
        assertMinTarget("trip-time-day-2026-12-17")

        assertMinTarget("trip-time-minus-15")
        assertMinTarget("trip-time-clock-value")
        assertMinTarget("trip-time-plus-15")
        assertMinTarget("trip-time-leave-now")
        assertMinTarget("trip-time-submit")
    }

    @Test
    @Config(qualifiers = "w640dp-h360dp-land-mdpi")
    fun shortLandscapeKeepsSummaryAndSubmitReachableAndNavigatesClockViaIme() {
        val nowMs = Instant.parse("2026-12-17T08:15:00Z").toEpochMilli()
        val initial = TripTimeDraft(LocalDate.of(2026, 12, 17), LocalTime.of(9, 15))
        var submitted: Pair<Int, Boolean>? = null

        launch {
            SantiagoTheme("en", dark = false) {
                TripTimeEditor(
                    initialDraft = initial,
                    nowMs = nowMs,
                    coverage = TimetableWindow.unknown,
                    hasDestination = true,
                    onClose = {},
                    onLeaveNow = {},
                    onSubmit = { sec, arr -> submitted = sec to arr },
                )
            }
        }

        // Expanding the clock editor on a short landscape screen keeps summary and submit pinned.
        ui.onNodeWithTag("trip-time-clock-value").performScrollTo().performClick()
        ui.onNodeWithTag("trip-time-clock-editor").assertExists()
        ui.onNodeWithTag("trip-time-summary").assertIsDisplayed()
        ui.onNodeWithTag("trip-time-submit").assertIsDisplayed().assertIsEnabled()

        // Keyboard IME Next advances from Hour to Minute; IME Done clears focus.
        ui.onNodeWithTag("trip-time-hour-input").performScrollTo().performClick()
        ui.onNodeWithTag("trip-time-hour-input").performTextClearance()
        ui.onNodeWithTag("trip-time-hour-input").performTextInput("16")
        ui.onNodeWithTag("trip-time-hour-input").performImeAction()
        ui.onNodeWithTag("trip-time-minute-input").assertIsFocused()

        ui.onNodeWithTag("trip-time-minute-input").performTextClearance()
        ui.onNodeWithTag("trip-time-minute-input").performTextInput("45")
        ui.onNodeWithTag("trip-time-minute-input").performImeAction()
        ui.onNodeWithTag("trip-time-minute-input").assertIsNotFocused()

        val summaryDesc =
            ui.onNodeWithTag("trip-time-summary")
                .fetchSemanticsNode()
                .config
                .getOrNull(SemanticsProperties.ContentDescription)
                ?.singleOrNull()
                .orEmpty()
        assertTrue("Expected summary to contain 16:45, got: $summaryDesc", "16:45" in summaryDesc)
        ui.onNodeWithTag("trip-time-submit").performClick()

        val expectedSec =
            ZonedDateTime.of(LocalDate.of(2026, 12, 17), LocalTime.of(16, 45), swissZone).toEpochSecond().toInt()
        assertEquals(expectedSec to false, submitted)
    }

    @Test
    fun autumnOverlapClarifiesChosenDateTimeAndExposesExpandState() {
        val nowMs = Instant.parse("2026-10-24T12:00:00Z").toEpochMilli()
        val overlapDraft =
            TripTimeDraft(
                date = LocalDate.of(2026, 10, 25),
                time = LocalTime.of(2, 30),
                arriveBy = true,
                preferLaterOverlap = true,
            )
        var submitted: Pair<Int, Boolean>? = null

        launch {
            SantiagoTheme("en", dark = false) {
                TripTimeEditor(
                    initialDraft = overlapDraft,
                    nowMs = nowMs,
                    coverage = TimetableWindow.unknown,
                    hasDestination = true,
                    onClose = {},
                    onLeaveNow = {},
                    onSubmit = { sec, arr -> submitted = sec to arr },
                )
            }
        }

        val summaryDesc =
            ui.onNodeWithTag("trip-time-summary")
                .assertIsDisplayed()
                .fetchSemanticsNode()
                .config
                .getOrNull(SemanticsProperties.ContentDescription)
                ?.singleOrNull()
                .orEmpty()
        assertTrue("Expected Arrive by in summary: $summaryDesc", "Arrive by" in summaryDesc)
        assertTrue("Expected 02:30 in summary: $summaryDesc", "02:30" in summaryDesc)
        assertTrue("Expected UTC+1 in summary: $summaryDesc", "UTC+1" in summaryDesc)

        val dateNode = ui.onNodeWithTag("trip-time-date-value")
        assertEquals("Collapsed", dateNode.fetchSemanticsNode().config.getOrNull(SemanticsProperties.StateDescription))
        dateNode.performClick()
        assertEquals("Expanded", dateNode.fetchSemanticsNode().config.getOrNull(SemanticsProperties.StateDescription))
        dateNode.performClick()
        assertEquals("Collapsed", dateNode.fetchSemanticsNode().config.getOrNull(SemanticsProperties.StateDescription))

        val clockNode = ui.onNodeWithTag("trip-time-clock-value")
        clockNode.assertContentDescriptionEquals("Time, 02:30, Swiss time · UTC+1")
        assertEquals("Collapsed", clockNode.fetchSemanticsNode().config.getOrNull(SemanticsProperties.StateDescription))
        clockNode.performClick()
        assertEquals("Expanded", clockNode.fetchSemanticsNode().config.getOrNull(SemanticsProperties.StateDescription))

        ui.onNodeWithTag("trip-time-submit").performScrollTo().performClick()
        val expectedSec =
            ZonedDateTime.of(LocalDate.of(2026, 10, 25), LocalTime.of(2, 30), swissZone)
                .withLaterOffsetAtOverlap()
                .toEpochSecond()
                .toInt()
        assertEquals(expectedSec to true, submitted)
    }

    private fun checkAutumnRange(anchor: String, arrive: Boolean, initialWindow: Int, expectedWindow: Int) {
        val seconds = Instant.parse(anchor).epochSecond.toInt()
        val controller = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        host = controller
        val activity = controller.get()
        activity.getSharedPreferences("santiago.shared", 0).edit().clear().commit()
        val model = Planner(activity.application)
        model.time = seconds
        model.arriveBy = arrive
        model.windowS = initialWindow
        model.push(Panel.Time)
        activity.setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme("en", dark = false) { TripTimeSheet(model) }
            }
        }
        ui.waitForIdle()
        if (initialWindow == 0) ui.onNodeWithText("Time range").performScrollTo().performClick()
        ui.onNodeWithText("Until tomorrow").assertDoesNotExist()
        ui.onNodeWithTag("trip-time-submit").performScrollTo().assertIsEnabled().performClick()
        ui.runOnIdle {
            assertEquals(seconds, model.time)
            assertEquals(arrive, model.arriveBy)
            assertEquals(expectedWindow, model.windowS)
            assertNull(model.panel)
        }
    }

    @Test
    fun defaultRangeFromFirstAutumnHalfPastTwoLastsOneHour() {
        checkAutumnRange("2026-10-25T00:30:00Z", arrive = false, initialWindow = 0, expectedWindow = 3600)
    }

    @Test
    fun reopeningAutumnArrivalFrom0250SummerTimeTo0210WinterTimeKeepsBothInstants() {
        checkAutumnRange("2026-10-25T01:10:00Z", arrive = true, initialWindow = 1200, expectedWindow = 1200)
    }

    @Test
    fun reopeningRangeWithinSecondAutumnHourPreservesLaterOffset() {
        checkAutumnRange("2026-10-25T01:10:00Z", arrive = false, initialWindow = 1800, expectedWindow = 1800)
    }
}
