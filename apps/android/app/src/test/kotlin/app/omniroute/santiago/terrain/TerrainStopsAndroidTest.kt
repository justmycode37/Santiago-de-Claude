package app.omniroute.santiago.terrain

import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChanged
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.unit.dp
import kante.v1.Mode
import kante.v1.Place
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class TerrainStopsAndroidTest {
    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>
    private var sceneToClose: TerrainScene? = null

    @Before
    fun setUp() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        TerrainStopIndexCache.overrideForTest(
            TerrainStopIndex.fromSeeds(
                listOf(
                    TerrainStopSeed(
                        "st:Parentch:1:sloid:7000",
                        "Bern",
                        46.9488,
                        7.4391,
                        Mode.MODE_RAIL,
                        quayCount = 16,
                        hasSectors = true,
                    ),
                    TerrainStopSeed(
                        "st:Parentch:1:sloid:8100",
                        "Gurten Kulm",
                        46.9195,
                        7.4435,
                        Mode.MODE_CABLEWAY,
                        quayCount = 2,
                    ),
                    TerrainStopSeed(
                        "st:Parentch:1:sloid:8200",
                        "Bern, Zytglogge",
                        46.9480,
                        7.4478,
                        Mode.MODE_TRAM,
                        quayCount = 2,
                    ),
                ),
            ),
        )
    }

    @After
    fun tearDown() {
        TerrainStopIndexCache.overrideForTest(null)
        sceneToClose?.close()
        sceneToClose = null
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    @Test
    fun rendersStopLabelsHitsOnTapClearsOnZoomOutAndNeverStealsDragGestures() {
        val widthPx = 412
        val heightPx = 892
        val density = 1f
        val frame = WorldFrame(46.9488, 7.4391)
        val scene = TerrainScene(host.get(), frame, lowMemory = false).also { sceneToClose = it }

        val baseCam =
            TerrainCamera(
                targetX = 0.0,
                targetY = 0.0,
                targetZ = frame.z(540.0, 0.0),
                zoom = 15.8,
                pitchDeg = 50.0,
                bearingDeg = 0.0,
            )
        var info by mutableStateOf(TerrainFrameInfo(camera = baseCam, widthPx = widthPx, heightPx = heightPx))
        var dark by mutableStateOf(false)
        var satellite by mutableStateOf(false)

        val tapped = ArrayList<Place>()
        var panAccumulated = Offset.Zero
        lateinit var stopsRef: TerrainStops

        host.get().setContent {
            val stops = remember { TerrainStops() }
            stopsRef = stops
            Box(Modifier.size(412.dp, 892.dp).testTag("terrain-box")) {
                Box(
                    Modifier.fillMaxSize().pointerInput(density) {
                        awaitEachGesture {
                            val down = awaitFirstDown(requireUnconsumed = false)
                            val start = down.position
                            var moved = false
                            while (true) {
                                val event = awaitPointerEvent()
                                val pressed = event.changes.filter { it.pressed }
                                if (pressed.isEmpty()) break
                                val p = pressed[0]
                                if (!moved && (p.position - start).getDistance() > viewConfiguration.touchSlop) {
                                    moved = true
                                }
                                if (moved) {
                                    panAccumulated += (p.position - p.previousPosition)
                                }
                                event.changes.forEach { if (it.positionChanged()) it.consume() }
                            }
                            if (!moved) {
                                stops.hit(start.x, start.y)?.let(tapped::add)
                            }
                        }
                    },
                )
                TerrainStopLabels(stops, scene, info, density, dark, satellite) { tapped += it }
            }
        }

        ui.waitForIdle()

        val proj = Projector(baseCam.viewProjection(widthPx, heightPx, density), widthPx, heightPx)
        val bernScreen = requireNotNull(proj.project(0.0, 0.0, baseCam.targetZ))
        val bernOffset = Offset(bernScreen[0].toFloat(), bernScreen[1].toFloat())
        ui.waitUntil(timeoutMillis = 3_000) { stopsRef.hit(bernOffset.x, bernOffset.y) != null }

        // 1. Direct hit query and single tap on Bern's projected symbol open Bern's station Place.
        assertEquals("st:Parentch:1:sloid:7000", stopsRef.hit(bernOffset.x, bernOffset.y)?.id)
        ui.onNodeWithTag("terrain-box").performTouchInput {
            down(bernOffset)
            up()
        }
        ui.waitForIdle()
        assertEquals(1, tapped.size)
        assertEquals("Bern", tapped.single().name)
        assertEquals("st:Parentch:1:sloid:7000", tapped.single().id)

        // 2. Dragging starting directly on Bern's station label must NOT be stolen by TerrainStopLabels.
        ui.onNodeWithTag("terrain-box").performTouchInput {
            down(bernOffset)
            moveTo(bernOffset + Offset(60f, -45f))
            up()
        }
        ui.waitForIdle()
        assertEquals("drag must not trigger station tap", 1, tapped.size)
        assertTrue(
            "underlying gesture handler must receive full pan delta",
            panAccumulated.x > 30f && panAccumulated.y < -20f,
        )

        // 3. Dark and satellite palettes recompose cleanly while keeping hit-testing active.
        dark = true
        satellite = true
        ui.waitForIdle()
        assertEquals("st:Parentch:1:sloid:7000", stopsRef.hit(bernOffset.x, bernOffset.y)?.id)

        // 4. Zooming out below 12.8 clears hit targets so empty terrain taps never open a stale station.
        info = info.copy(camera = baseCam.copy(zoom = 12.2))
        ui.waitForIdle()
        assertNull(stopsRef.hit(bernOffset.x, bernOffset.y))
    }
}
