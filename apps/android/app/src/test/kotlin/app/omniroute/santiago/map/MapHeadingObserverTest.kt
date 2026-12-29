package app.omniroute.santiago.map

import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Column
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
class MapHeadingObserverTest {
    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>

    @Before
    fun setUp() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
    }

    @After
    fun tearDown() {
        if (::host.isInitialized) {
            host.pause().stop().destroy()
        }
    }

    @Test
    fun mapHeadingObserverDeliversHeadingChangesWithoutRecomposingParentSubtree() {
        val state = HeadingProbeState()
        val counters = HeadingRecompositionCounters()
        val observed = ArrayList<Float?>()

        host.get().setContent {
            HeadingParentHost(state, counters) { observed.add(it) }
        }
        ui.waitForIdle()
        assertEquals(1, counters.parent)
        assertEquals(1, counters.sibling)
        assertEquals(listOf<Float?>(10f), observed)
        assertEquals(10f, counters.lastSnapshotHeading)

        // 10 compass heading updates must only recompose the narrow MapHeadingObserver leaf.
        for (i in 1..10) {
            ui.runOnIdle { state.compassHeading = 10f + i * 10f }
            ui.waitForIdle()
        }
        assertEquals(1, counters.parent)
        assertEquals(1, counters.sibling)
        assertEquals(110f, observed.last())
        assertEquals(11, observed.size)

        // Switching to GPS course overrides compass without leaking compass reads to parent.
        ui.runOnIdle { state.gpsCourse = 250f }
        ui.waitForIdle()
        val parentAfterCourse = counters.parent
        val siblingAfterCourse = counters.sibling
        assertEquals(250f, observed.last())
        assertEquals(250f, counters.lastSnapshotHeading)

        ui.runOnIdle { state.compassHeading = 12f }
        ui.waitForIdle()
        assertEquals(parentAfterCourse, counters.parent)
        assertEquals(siblingAfterCourse, counters.sibling)
        assertEquals(250f, observed.last())

        // Clearing GPS course resumes live compass heading immediately.
        ui.runOnIdle { state.gpsCourse = null }
        ui.waitForIdle()
        assertEquals(12f, observed.last())
        assertEquals(12f, counters.lastSnapshotHeading)
    }
}

@Stable
private class HeadingProbeState {
    var compassHeading by mutableStateOf<Float?>(10f)
    var gpsCourse by mutableStateOf<Float?>(null)
}

@Stable
private class HeadingRecompositionCounters {
    var parent = 0
    var sibling = 0
    var lastSnapshotHeading: Float? = null
}

@Composable
private fun HeadingParentHost(
    state: HeadingProbeState,
    counters: HeadingRecompositionCounters,
    onHeading: (Float?) -> Unit,
) {
    val gpsCourse = state.gpsCourse
    val headingProvider =
        remember(state, gpsCourse) {
            { gpsCourse ?: state.compassHeading }
        }
    val snapshotHeading = Snapshot.withoutReadObservation { headingProvider() }
    SideEffect {
        counters.parent++
        counters.lastSnapshotHeading = snapshotHeading
    }
    Column {
        HeadingSiblingProbe(counters)
        MapHeadingObserver(headingProvider, onHeading)
    }
}

@Composable
private fun HeadingSiblingProbe(counters: HeadingRecompositionCounters) {
    SideEffect { counters.sibling++ }
    Text("map-chrome")
}
