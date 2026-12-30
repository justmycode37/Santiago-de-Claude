package app.omniroute.santiago.ui

import android.content.Context
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.isEnabled
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.community.PrefsValues
import app.omniroute.santiago.i18n.AppLocalization
import app.omniroute.santiago.kante.SharedRules
import kotlin.math.abs
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * The corner menu's motion under interrupts, on a paused clock: reversals start from where the menu stands, nothing
 * blinks out on the way, and only what the latest tap asked for can be pressed.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class CornerMenuMotionTest {
    @get:org.junit.Rule val preferenceRules = SharedRules.use()

    @get:Rule val ui = createEmptyComposeRule()
    private lateinit var host: ActivityController<ComponentActivity>
    private lateinit var model: Planner

    /** Fan-out order with no add-on; Views is the farthest slot. */
    private val entries = listOf("Nearby departures", "Saved", "Now", "Explore", "Add-ons", "Settings", "Views")

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        val activity = host.get()
        activity.getSharedPreferences("santiago.shared", Context.MODE_PRIVATE).edit().clear().commit()
        activity.getSharedPreferences(PrefsValues.FILE, Context.MODE_PRIVATE).edit().clear().commit()
        activity.getSharedPreferences("santiago.i18n", Context.MODE_PRIVATE).edit().clear().commit()
        AppLocalization.setLanguage(activity, "en")
        model = Planner(activity.application, PhoneExperienceFixtures.offlineClient())
        model.ready = true
        model.settings.completeIntro()
        model.settings.update(model.settings.prefs.copy(alternativeSettings = false))
    }

    @After
    fun tearDown() {
        ui.mainClock.autoAdvance = true
        if (::model.isInitialized) model.home()
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    private fun mount(reducedMotion: Boolean = false, availableHeight: Dp = Dp.Unspecified) {
        host.get().setContent {
            SantiagoTheme("en", false) {
                CompositionLocalProvider(LocalReducedMotion provides reducedMotion) {
                    Box(Modifier.fillMaxSize()) {
                        MapButtons(model, Modifier.align(Alignment.TopEnd), availableHeight = availableHeight)
                    }
                }
            }
        }
        ui.waitForIdle()
        ui.mainClock.autoAdvance = false
    }

    private fun frame() {
        Snapshot.sendApplyNotifications()
        ui.mainClock.advanceTimeByFrame()
    }

    private fun frames(count: Int) = repeat(count) { frame() }

    /** 800 ms, frame by frame, so every threshold crossing is recomposed on the way. */
    private fun settle() = frames(50)

    private fun advanceUntil(what: String, reached: () -> Boolean) {
        repeat(40) {
            if (reached()) return
            frame()
        }
        fail("never reached: $what")
    }

    private fun tap(description: String) {
        ui.onNodeWithContentDescription(description).performClick()
    }

    /** The unmerged tree also holds what a closing menu has already hidden from accessibility. */
    private fun described(description: String) =
        ui.onAllNodesWithContentDescription(description, useUnmergedTree = true).fetchSemanticsNodes()

    private fun written(text: String) = ui.onAllNodesWithText(text, useUnmergedTree = true).fetchSemanticsNodes()

    /** Vertical centre of the only control named [description], null while it is not composed. */
    private fun centreY(description: String): Float? {
        val nodes = described(description)
        assertTrue("$description is duplicated", nodes.size <= 1)
        return nodes.firstOrNull()?.boundsInRoot?.center?.y
    }

    /** Names of everything that would act on a press right now; a compact row has none of its own. */
    private fun actionable(): List<String> =
        ui.onAllNodes(hasClickAction() and isEnabled(), useUnmergedTree = true).fetchSemanticsNodes().map { node ->
            node.config.getOrNull(SemanticsProperties.ContentDescription)?.firstOrNull()
                ?: node.config.getOrNull(SemanticsProperties.Text)?.firstOrNull()?.text.orEmpty()
        }

    @Test
    fun everySlotAnswersOnTheSameFrameAndRewindsAlongItsOwnPath() {
        for (index in 0..5) {
            var previous = 0f
            for (step in 1..100) {
                val now = cornerMenuItemProgress(step / 100f, index)
                assertTrue("slot $index stalls at $step%", now > previous)
                if (index > 0) assertTrue(now <= cornerMenuItemProgress(step / 100f, index - 1))
                previous = now
            }
            assertEquals(0f, cornerMenuItemProgress(-0.02f, index), 0f)
            assertEquals(1.02f, cornerMenuItemProgress(1.02f, index), 0f)
            assertEquals(0f, cornerMenuItemAlpha(cornerMenuItemProgress(0f, index)), 0f)
            assertEquals(1f, cornerMenuItemAlpha(cornerMenuItemProgress(1f, index)), 0f)
        }
    }

    @Test
    fun fanOutTurnsRoundFromWhereItStandsWithoutABlankFrame() {
        mount()
        val closed = checkNotNull(centreY("More"))
        tap("More")
        settle()
        val open = checkNotNull(centreY("Views"))
        val travel = open - closed
        tap("More")
        settle()
        assertNull(centreY("Views"))

        tap("More")
        advanceUntil("Views part way out") { (centreY("Views") ?: closed) > closed + travel * 0.3f }
        var last = checkNotNull(centreY("Views"))
        fun follow(count: Int) =
            repeat(count) {
                frame()
                val now = checkNotNull(centreY("Views")) { "Views blinked out mid-way" }
                assertTrue("Views jumped from $last to $now", abs(now - last) < travel * 0.4f)
                last = now
            }

        val turnedBack = last
        tap("More")
        follow(8)
        assertTrue("closing must start at once ($turnedBack -> $last)", last < turnedBack)
        assertEquals(listOf("More", "Show my location"), actionable().sorted())

        val turnedOut = last
        tap("More")
        follow(8)
        assertTrue("reopening must not wait ($turnedOut -> $last)", last > turnedOut)
        settle()
        assertEquals(open, checkNotNull(centreY("Views")), 0.5f)
        for (entry in entries) assertEquals(entry, 1, described(entry).size)
        assertEquals(0, described("Show my location").size)
    }

    @Test
    fun aBurstOfTapsLeavesNoStaleOrDuplicateControl() {
        mount()
        var expanded = false
        for (gap in listOf(2, 3, 5, 2, 9, 3, 2, 14, 4)) {
            tap("More")
            expanded = !expanded
            repeat(gap) { step ->
                frame()
                for (name in entries + "Show my location") {
                    assertTrue("$name is duplicated", described(name).size <= 1)
                }
                // The first frame may still be the one that hands the tap to composition.
                if (step == 0) return@repeat
                val live = actionable()
                if (expanded) {
                    assertTrue("covered Locate is pressable: $live", "Show my location" !in live)
                } else {
                    assertTrue(
                        "closing menu is pressable: $live",
                        live.all { it == "More" || it == "Show my location" },
                    )
                }
            }
        }
        settle()
        for (entry in entries) assertEquals(entry, 1, described(entry).size)

        tap("More")
        settle()
        for (entry in entries) assertEquals(entry, 0, described(entry).size)
        assertEquals(listOf("More", "Show my location"), actionable().sorted())
    }

    @Test
    fun aTapOnAnEntryStillArrivingSelectsIt() {
        mount()
        val closed = checkNotNull(centreY("More"))
        tap("More")
        advanceUntil("Saved part way out") { (centreY("Saved") ?: closed) > closed + 70f }
        tap("Saved")
        frames(2)
        assertEquals(Panel.Saved, model.panel)
    }

    @Test
    fun pressHoldAndReleaseSelectsOnRelease() {
        mount()
        tap("More")
        settle()
        ui.onNodeWithContentDescription("Saved").performTouchInput { down(center) }
        frames(45)
        assertNull(model.panel)
        ui.onNodeWithContentDescription("Saved").performTouchInput { up() }
        frames(2)
        assertEquals(Panel.Saved, model.panel)
    }

    @Test
    fun viewPickerAndItsLabelTradePlacesWithoutBothOrNeither() {
        mount()
        tap("More")
        settle()
        tap("Views")
        settle()
        assertEquals(1, written("Normal").size)
        assertEquals(0, written("Views").size)

        tap("Views")
        frames(3)
        assertEquals("picker must fade, not vanish", 1, written("Normal").size)
        assertEquals(0, written("Views").size)
        // The Normal and Satellite options carry no name of their own; everything else on screen does.
        assertTrue("folding picker is pressable", actionable().none { it == "3D terrain" || it.isEmpty() })

        tap("Views")
        frames(3)
        assertEquals(1, written("Normal").size)
        assertTrue("3D terrain" in actionable())

        tap("Views")
        settle()
        assertEquals(0, written("Normal").size)
        assertEquals(1, written("Views").size)
    }

    @Test
    fun compactListKeepsViewsOpenThroughAReversalAndFoldsItOnlyOnceGone() {
        mount(availableHeight = 248.dp)
        ui.mainClock.autoAdvance = true
        tap("More")
        ui.onNodeWithText("Views").performScrollTo().performClick()
        ui.waitForIdle()
        ui.mainClock.autoAdvance = false
        assertEquals(1, written("Normal").size)

        tap("More")
        frames(5)
        assertEquals("picker must not pop out of a fading card", 1, written("Normal").size)
        assertEquals(listOf("More", "Show my location"), actionable().sorted())

        tap("More")
        frames(4)
        assertEquals(1, written("Normal").size)
        assertEquals(1, written("Views").size)
        settle()

        tap("More")
        settle()
        assertEquals(0, written("Views").size)
        tap("More")
        settle()
        assertEquals(1, written("Views").size)
        assertEquals(0, written("Normal").size)
    }

    @Test
    fun reducedMotionOpensAndClosesWithoutTravel() {
        mount(reducedMotion = true)
        val closed = checkNotNull(centreY("More"))
        tap("More")
        frames(6)
        entries.forEachIndexed { index, entry ->
            assertEquals(entry, closed + (index + 1) * 54f, checkNotNull(centreY(entry)), 0.5f)
        }
        tap("More")
        frames(6)
        assertNull(centreY("Views"))
    }
}
