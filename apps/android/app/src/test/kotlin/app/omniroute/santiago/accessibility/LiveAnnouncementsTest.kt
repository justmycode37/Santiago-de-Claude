package app.omniroute.santiago.accessibility

import android.os.Looper
import android.view.View
import android.view.ViewGroup
import android.view.accessibility.AccessibilityManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.ViewRootForTest
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import app.omniroute.santiago.accessibility.LiveFixtures.NOW
import app.omniroute.santiago.accessibility.LiveFixtures.call
import app.omniroute.santiago.accessibility.LiveFixtures.journey
import app.omniroute.santiago.accessibility.LiveFixtures.ride
import app.omniroute.santiago.tracking.FollowText
import kante.v1.Journey
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * The announcer inside a real (Robolectric) activity: the polite live region a screen reader reads, when it is filled,
 * emptied and left alone. The speaker itself (TalkBack) is not here; its contract is the live region semantics.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class LiveAnnouncementsTest {
    @get:org.junit.Rule val identityRules = app.omniroute.santiago.kante.SharedRules.use()

    @get:Rule val ui = createEmptyComposeRule()
    private lateinit var host: ActivityController<ComponentActivity>
    private var journey by mutableStateOf<Journey?>(null)
    private var screenReader = true

    private val region = SemanticsMatcher.keyIsDefined(SemanticsProperties.LiveRegion)

    private fun lateBus(lateS: Int) = journey(ride(from = call(1, 600, lateS = lateS)))

    private fun lateText(minutes: Int) =
        "Bus 10 is $minutes min late, leaves at ${FollowText.clock(NOW + 600_000L + minutes * 60_000L)}."

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        host.get().setContent {
            LiveAnnouncementsHost(journey, Modifier, LiveAnnouncementEnv({ NOW }, { screenReader }))
        }
        ui.waitForIdle()
        ui.mainClock.autoAdvance = false // the 120 ms and 7 s of the announcer are driven by hand
    }

    private companion object {
        const val FRAME_MS = 16L
    }

    @After
    fun tearDown() {
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    /**
     * Time on the test clock, a frame at a time. State written outside composition (the journey here, the message from
     * the announcer's coroutines and its lifecycle observer) reaches the recomposer only by an apply notification,
     * which Compose posts to the paused Robolectric looper; without them two quick writes melt into one frame and the
     * change between them is never seen.
     */
    private fun advance(ms: Long) {
        var left = ms
        while (left > 0) {
            val step = minOf(FRAME_MS, left)
            Snapshot.sendApplyNotifications()
            ui.mainClock.advanceTimeBy(step, ignoreFrameDuration = true)
            left -= step
        }
        Snapshot.sendApplyNotifications()
    }

    private fun show(next: Journey?, ms: Long = 40) {
        ui.runOnUiThread { journey = next }
        advance(ms)
    }

    /**
     * What the live region holds now. Read from the activity's own semantics tree, not through the rule's finders:
     * those see only resumed roots, and the stopped activity is just what two of the tests look at.
     */
    private fun said(): String? {
        Snapshot.sendApplyNotifications()
        shadowOf(Looper.getMainLooper()).idle()
        val root = composeRoot(host.get().window.decorView) ?: error("No Compose root in the activity")
        root.measureAndLayoutForTest()
        val regions = liveRegions(root.semanticsOwner.unmergedRootSemanticsNode)
        assertEquals("one live region", 1, regions.size)
        return regions.single().config.getOrNull(SemanticsProperties.ContentDescription)?.joinToString(" ")
    }

    private fun composeRoot(view: View): ViewRootForTest? =
        view as? ViewRootForTest
            ?: (view as? ViewGroup)?.let { group ->
                (0 until group.childCount).firstNotNullOfOrNull { composeRoot(group.getChildAt(it)) }
            }

    private fun liveRegions(node: SemanticsNode): List<SemanticsNode> =
        (if (SemanticsProperties.LiveRegion in node.config) listOf(node) else emptyList()) +
            node.children.flatMap(::liveRegions)

    @Test
    fun theNodeIsOnePoliteLiveRegionAndEmptyUntilSomethingIsSaid() {
        val config = ui.onNode(region, useUnmergedTree = true).fetchSemanticsNode().config
        assertEquals(LiveRegionMode.Polite, config[SemanticsProperties.LiveRegion])
        assertNull(said())
        assertNull(config.getOrNull(SemanticsProperties.Text))
    }

    @Test
    fun aChangeIsPutInAMomentAfterTheRegionIsEmptiedAndTakenOutAgainAfterSevenSeconds() {
        show(lateBus(0)) // the baseline: nothing said
        advance(500)
        assertNull(said())
        show(lateBus(120))
        assertNull(said()) // not at once: the region is emptied first
        advance(300)
        assertEquals(lateText(2), said())
        advance(6_000)
        assertEquals(lateText(2), said()) // still there while it is being read
        advance(1_500)
        assertNull(said()) // nothing old left to find by swiping
    }

    @Test
    fun theSameThingIsNotSaidTwiceButItIsSaidAgainWhenItChangesBack() {
        show(lateBus(0))
        show(lateBus(120))
        advance(8_000)
        assertNull(said())
        show(lateBus(120))
        advance(300) // refreshed, the same: not said again
        assertNull(said())
        show(lateBus(0))
        advance(300)
        assertEquals("Bus 10 is on time again, leaves at ${FollowText.clock(NOW + 600_000L)}.", said())
        advance(8_000)
        show(lateBus(120))
        advance(300)
        assertEquals(lateText(2), said()) // late again: a new change, said again
    }

    @Test
    fun aNewerMessageTakesThePlaceOfOneStillWaiting() {
        show(lateBus(0))
        show(lateBus(120), 40)
        show(lateBus(240), 40)
        val seen = mutableListOf<String>()
        repeat(20) {
            advance(20)
            said()?.let(seen::add)
        }
        assertTrue(seen.toString(), seen.isNotEmpty() && seen.all { it == lateText(4) })
    }

    @Test
    fun withoutAJourneyNothingIsWaitingAndTheNextOneStartsOver() {
        show(lateBus(0))
        show(lateBus(120), 40)
        show(null, 40) // the sheet closed before it was said
        advance(500)
        assertNull(said())
        show(lateBus(600)) // another open of it: this is the state it starts from
        advance(500)
        assertNull(said())
    }

    @Test
    fun anotherJourneyTakesTheMessageOfTheOldOneOut() {
        val other = journey(ride(trip = "t2", from = call(1, 900, lateS = 600)), id = "j2")
        show(lateBus(0))
        show(lateBus(120), 40) // waiting to be put in
        show(other, 40) // another journey opened before it was
        advance(500)
        assertNull(said())
        show(lateBus(0))
        show(lateBus(120))
        advance(300)
        assertEquals(lateText(2), said())
        show(other)
        advance(40) // and one already in the region is taken out too
        assertNull(said())
    }

    @Test
    fun withNoAccessibilityServiceNothingIsSaidButTheStateIsStillFollowed() {
        screenReader = false
        show(lateBus(0))
        show(lateBus(120))
        advance(500)
        assertNull(said())
        screenReader = true
        show(lateBus(120))
        advance(500) // switched on: what was already so is not news
        assertNull(said())
        show(lateBus(240))
        advance(500)
        assertEquals(lateText(4), said())
    }

    @Test
    fun whatHappensWhileTheAppIsOutOfSightIsNotSaidOnReturn() {
        show(lateBus(0))
        host.pause().stop()
        show(lateBus(120))
        advance(500)
        assertNull(said())
        host.start().resume()
        advance(500)
        assertNull(said())
        show(lateBus(480))
        advance(500) // and a change after that is said as ever
        assertNotNull(said())
    }

    @Test
    fun goingOutOfSightTakesTheMessageBackOut() {
        show(lateBus(0))
        show(lateBus(120))
        advance(300)
        assertEquals(lateText(2), said())
        host.pause().stop()
        advance(300)
        assertNull(said())
    }

    @Test
    fun theSystemEnvironmentAsksTheAccessibilityManagerAtTheTime() {
        val app = host.get().applicationContext
        val manager = app.getSystemService(AccessibilityManager::class.java)!!
        val env = LiveAnnouncementEnv.system(app)
        shadowOf(manager).setEnabled(false)
        assertEquals(false, env.screenReaderOn())
        shadowOf(manager).setEnabled(true)
        assertEquals(true, env.screenReaderOn())
    }
}
