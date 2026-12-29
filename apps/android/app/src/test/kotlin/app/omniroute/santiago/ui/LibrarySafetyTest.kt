package app.omniroute.santiago.ui

import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.unit.LayoutDirection
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.now.WrittenDetails
import app.omniroute.santiago.sharing.SharedTrip
import app.omniroute.santiago.storage.Recent
import app.omniroute.santiago.storage.RemovedRecent
import app.omniroute.santiago.storage.SavedTrip
import kante.v1.Place
import kante.v1.PlaceKind
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w411dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class LibrarySafetyTest {
    @get:Rule val ui = createEmptyComposeRule()
    private lateinit var host: ActivityController<ComponentActivity>

    private fun recent(id: String, name: String, time: Long, score: Double): Recent {
        val place =
            Place.newBuilder()
                .setId("st:$id")
                .setName(name)
                .setKind(PlaceKind.PLACE_KIND_STATION)
                .setPos(coord(46.9488, 7.4391))
                .build()
        return Recent(id, place, null, null, "", time, score)
    }

    private fun show(
        dark: Boolean = false,
        layoutDirection: LayoutDirection = LayoutDirection.Ltr,
        content: @Composable () -> Unit,
    ) {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        host.get().setContent {
            CompositionLocalProvider(
                LocalInspectionMode provides true,
                LocalLayoutDirection provides layoutDirection,
                LocalSantiagoColors provides if (dark) DarkSantiagoColors else LightSantiagoColors,
                LocalReducedMotion provides true,
            ) {
                MaterialTheme {
                    Column(Modifier.fillMaxWidth()) { content() }
                }
            }
        }
        ui.waitForIdle()
    }

    @After
    fun tearDown() {
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    private fun nodeLabel(node: SemanticsNode): String {
        val text = node.config.getOrNull(SemanticsProperties.Text)?.joinToString(" | ") { it.text }.orEmpty()
        val desc = node.config.getOrNull(SemanticsProperties.ContentDescription)?.joinToString(" | ").orEmpty()
        return listOf(text, desc).filter { it.isNotEmpty() }.joinToString(" / ")
    }

    private fun assertNoNestedClickables() {
        val clickables =
            ui.onAllNodes(hasClickAction(), useUnmergedTree = false).fetchSemanticsNodes(atLeastOneRootRequired = true)
        val ids = clickables.map { it.id }.toSet()
        for (node in clickables) {
            var parent = node.parent
            while (parent != null) {
                assertFalse(
                    "Nested clickable ${nodeLabel(node)} inside ${nodeLabel(parent)}",
                    parent.id in ids,
                )
                parent = parent.parent
            }
        }
    }

    @Test
    fun historyUndoTimeoutKeepsRemainingTimeAndClampsClockJumps() {
        val removed =
            RemovedRecent(recent("a1", "Bern", time = 1L, score = 1.0), index = 0, removedAt = 10_000L, epoch = 0)
        assertEquals(HISTORY_UNDO_TIMEOUT_MS, historyUndoRemainingMs(removed, now = 10_000L))
        // Rotation or a screen change two seconds later keeps the same offer with three seconds left.
        assertEquals(3_000L, historyUndoRemainingMs(removed, now = 12_000L))
        assertEquals(0L, historyUndoRemainingMs(removed, now = 99_000L))
        assertEquals(HISTORY_UNDO_TIMEOUT_MS, historyUndoRemainingMs(removed, now = 1_000L))
    }

    @Test
    fun clearHistoryDialogRequiresExplicitConfirmation() {
        var confirmed = 0
        var dismissed = 0

        show(dark = true) {
            ClearHistoryDialog(
                onConfirm = { confirmed++ },
                onDismiss = { dismissed++ },
            )
        }

        ui.onNodeWithText("Clear search history?").assertIsDisplayed()
        ui.onNodeWithText("Your saved places and journeys will stay on this device.").assertIsDisplayed()
        ui.onNodeWithText("Cancel").performClick()
        assertEquals(1, dismissed)
        assertEquals(0, confirmed)

        ui.onNodeWithText("Clear").performClick()
        assertEquals(1, confirmed)
    }

    @Test
    fun writtenBookmarkCanOpenTheSavedJourneyWithoutALiveCard() {
        val from = Place.newBuilder().setName("Bern").build()
        val to = Place.newBuilder().setName("Biel").build()
        val trip = SharedTrip(from, to, 1_800_000_000, "st:1|1800000060|st:2|IC1", description = "IC 1")
        val saved = SavedTrip("t1", trip, trip.at, trip.at + 1800, 1_000L)
        var closed = false
        var opened: SharedTrip? = null
        show { WrittenDetails(saved, { opened = it }) { closed = true } }

        ui.onNodeWithText("IC 1").assertIsDisplayed()
        ui.onNodeWithText("Show journey").performClick()
        assertTrue(closed)
        assertEquals(trip, opened)
    }

    @Test
    fun removeJourneyDialogRequiresExplicitConfirmation() {
        var confirmed = 0
        var dismissed = 0

        show {
            RemoveJourneyDialog(
                routeLabel = "Bern → Zürich HB",
                onConfirm = { confirmed++ },
                onDismiss = { dismissed++ },
            )
        }

        ui.onNodeWithText("Remove this journey?").assertIsDisplayed()
        ui.onNodeWithText("Bern → Zürich HB").assertIsDisplayed()
        ui.onNodeWithText("Cancel").performClick()
        assertEquals(1, dismissed)
        assertEquals(0, confirmed)

        ui.onNodeWithText("Remove").performClick()
        assertEquals(1, confirmed)
    }

    @Test
    fun historyUndoBarAnnouncesPolitelyAndMeets48dpTargetsInRtl() {
        var undone = 0
        var dismissed = 0
        val entry = recent("r1", "Lausanne", time = 1_000L, score = 1.0)

        show(dark = true, layoutDirection = LayoutDirection.Rtl) {
            HistoryUndoBar(
                pending = entry,
                onUndo = { undone++ },
                onDismiss = { dismissed++ },
            )
        }

        val density = host.get().resources.displayMetrics.density
        val undoNode = ui.onNodeWithText("Undo").assertIsDisplayed()
        val closeNode = ui.onNodeWithContentDescription("Close").assertIsDisplayed()
        val liveNode = ui.onNodeWithText("Removed from history").assertIsDisplayed()
        var ancestor: SemanticsNode? = liveNode.fetchSemanticsNode()
        var hasPoliteLiveRegion = false
        while (ancestor != null) {
            if (ancestor.config.getOrNull(SemanticsProperties.LiveRegion) == LiveRegionMode.Polite) {
                hasPoliteLiveRegion = true
                break
            }
            ancestor = ancestor.parent
        }
        assertTrue("Expected Polite liveRegion on HistoryUndoBar or ancestor", hasPoliteLiveRegion)
        assertTrue(undoNode.fetchSemanticsNode().boundsInRoot.height >= 47.5f * density)
        assertTrue(closeNode.fetchSemanticsNode().boundsInRoot.width >= 47.5f * density)
        assertTrue(closeNode.fetchSemanticsNode().boundsInRoot.height >= 47.5f * density)

        undoNode.performClick()
        closeNode.performClick()
        assertEquals(1, undone)
        assertEquals(1, dismissed)
    }

    @Test
    fun tripEntryKeepsRemoveActionOutsidePrimaryClickable() {
        val share =
            SharedTrip(
                Place.newBuilder().setName("Bern").setPos(coord(46.9488, 7.4391)).build(),
                Place.newBuilder().setName("Zürich HB").setPos(coord(47.3779, 8.5402)).build(),
                1_765_886_400,
                "",
            )
        val trip = SavedTrip("t1", share, dep = 1_765_886_400, arr = 1_765_889_760, time = 1_000L)
        var opened = 0
        var removed = 0

        show {
            TripEntry(
                trip = trip,
                open = { opened++ },
                remove = { removed++ },
            )
        }

        assertNoNestedClickables()
        ui.onNodeWithText("Bern → Zürich HB").performClick()
        assertEquals(1, opened)
        assertEquals(0, removed)

        ui.onNodeWithContentDescription("Remove from saved journeys").performClick()
        assertEquals(1, removed)
        assertEquals(1, opened)
    }
}
