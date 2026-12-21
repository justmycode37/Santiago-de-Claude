package app.omniroute.santiago.ui.glass

import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.map.glass.GlassBounds
import app.omniroute.santiago.map.glass.GlassDrawLedger
import app.omniroute.santiago.map.glass.GlassSnapshot
import app.omniroute.santiago.map.glass.MapGlass
import app.omniroute.santiago.map.glass.layoutGlass
import app.omniroute.santiago.rendering.glass.GlassKind
import app.omniroute.santiago.ui.LocalLiquidGlassEnabled
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w400dp-h800dp-mdpi")
class GlassRegistrationTest {
    @get:Rule val ui = createEmptyComposeRule()
    private lateinit var host: ActivityController<ComponentActivity>

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
    }

    @After
    fun tearDown() {
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    private fun show(content: @Composable () -> Unit) {
        host.get().setContent(content = content)
        ui.waitForIdle()
    }

    @Test
    fun aPlacedSurfaceRegistersAndGoesLiveOnlyWhenTheMapSaysSo() {
        var registry: GlassRegistry? = null
        var registration = GlassRegistration.Inert
        var active by mutableStateOf(true)
        show {
            GlassHost {
                registry = LocalGlassRegistry.current
                CompositionLocalProvider(LocalLiquidGlassEnabled provides true) {
                    registration = rememberGlassRegistration(GlassKind.CARD, 20.dp, active = active, press = 2f)
                    Box(Modifier.padding(start = 16.dp, top = 40.dp).size(200.dp, 80.dp).then(registration.modifier))
                }
            }
        }
        val glass = registry!!
        val entry = glass.registered.single()
        assertTrue(entry.placed)
        assertEquals(16f, entry.left, 0.5f)
        assertEquals(40f, entry.top, 0.5f)
        assertEquals(216f, entry.right, 0.5f)
        assertEquals(120f, entry.bottom, 0.5f)
        assertEquals(20f, entry.radius, 0.01f)
        assertEquals(1f, entry.press, 0f)
        assertEquals(GlassKind.CARD, entry.kind)
        assertFalse("frosted until the map drew the glass", registration.live)

        glass.showLive(setOf(entry.id))
        ui.waitForIdle()
        assertTrue(registration.live)
        glass.showLive(emptySet())
        ui.waitForIdle()
        assertFalse(registration.live)

        glass.showLive(setOf(entry.id))
        active = false // e.g. a sheet now covers the surface
        ui.waitForIdle()
        assertTrue(glass.registered.isEmpty())
        assertFalse(entry.live.value)
        assertFalse(registration.live)
        assertSame(Modifier, registration.modifier)
    }

    @Test
    fun leavingTheCompositionUnregistersAndNotifiesTheMapAtOnce() {
        var registry: GlassRegistry? = null
        var shown by mutableStateOf(true)
        val calls = mutableListOf<Boolean>()
        show {
            GlassHost {
                registry = LocalGlassRegistry.current
                CompositionLocalProvider(LocalLiquidGlassEnabled provides true) {
                    if (shown) {
                        val registration = rememberGlassRegistration(GlassKind.PILL, 12.dp)
                        Box(Modifier.size(100.dp, 40.dp).then(registration.modifier))
                    }
                }
            }
        }
        val glass = registry!!
        glass.attach { urgent -> calls += urgent }
        assertEquals(listOf(true), calls) // attaching asks for a first snapshot right away
        val entry = glass.registered.single()
        glass.showLive(setOf(entry.id))
        calls.clear()
        shown = false
        ui.waitForIdle()
        assertTrue(glass.registered.isEmpty())
        assertFalse(entry.placed)
        assertFalse(entry.live.value)
        assertTrue("a surface that left is flushed before the next frame", calls.contains(true))
    }

    @Test
    fun nothingRegistersWithoutTheSettingOrOutsideAHost() {
        var registry: GlassRegistry? = null
        var off = GlassRegistration.Inert
        var orphan = GlassRegistration.Inert
        show {
            GlassHost {
                registry = LocalGlassRegistry.current
                off = rememberGlassRegistration(GlassKind.BAR, 30.dp) // LocalLiquidGlassEnabled defaults to false
                Box(Modifier.size(100.dp).then(off.modifier))
            }
            CompositionLocalProvider(LocalLiquidGlassEnabled provides true) {
                orphan = rememberGlassRegistration(GlassKind.BAR, 30.dp)
                Box(Modifier.size(100.dp).then(orphan.modifier))
            }
        }
        assertTrue(registry!!.registered.isEmpty())
        assertFalse(off.live)
        assertFalse(orphan.live)
        assertSame(Modifier, off.modifier)
        assertSame(Modifier, orphan.modifier)
    }

    @Test
    fun nestedHostsShareOneRegistry() {
        var outer: GlassRegistry? = null
        var inner: GlassRegistry? = null
        show {
            GlassHost {
                outer = LocalGlassRegistry.current
                GlassHost { inner = LocalGlassRegistry.current }
            }
        }
        assertNotNull(outer)
        assertSame(outer, inner)
    }

    @Test
    fun aMapOnlyTakesPlacedSurfacesOfItsOwnWindow() {
        var registry: GlassRegistry? = null
        var root: Any? = null
        show {
            GlassHost {
                registry = LocalGlassRegistry.current
                root = LocalView.current
                CompositionLocalProvider(LocalLiquidGlassEnabled provides true) {
                    val registration = rememberGlassRegistration(GlassKind.CARD, 16.dp)
                    Box(Modifier.size(120.dp, 60.dp).then(registration.modifier))
                }
            }
        }
        val glass = registry!!
        val popup = GlassEntry(Any()).also {
            it.place(0f, 0f, 50f, 50f)
            glass.register(it)
        }
        val unplaced = GlassEntry(root!!).also { glass.register(it) }
        val specs = MapGlass(glass, root!!).specs()
        assertEquals(1, specs.size)
        assertTrue(specs.none { it.id == popup.id || it.id == unplaced.id })
        assertEquals(120f, specs.single().bounds.width, 0.5f)
        // A detached map turns every surface frosted.
        val map = GlassRegistry.Listener { }
        glass.attach(map)
        glass.showLive(glass.registered.map { it.id }.toSet())
        assertTrue(glass.registered.first().live.value)
        glass.detach(map)
        assertTrue(glass.registered.none { it.live.value })
    }

    @Test
    fun rapidReactivationAndKindChangeRequireFreshDrawBeforeGoingLive() {
        var registry: GlassRegistry? = null
        var root: Any? = null
        var registration = GlassRegistration.Inert
        var kind by mutableStateOf(GlassKind.PILL)
        var height by mutableStateOf(46.dp)
        var active by mutableStateOf(true)

        show {
            GlassHost {
                registry = LocalGlassRegistry.current
                root = LocalView.current
                CompositionLocalProvider(LocalLiquidGlassEnabled provides true) {
                    registration = rememberGlassRegistration(kind, 22.dp, active = active)
                    Box(Modifier.padding(start = 16.dp, top = 24.dp).size(300.dp, height).then(registration.modifier))
                }
            }
        }

        val glass = registry!!
        val mapGlass = MapGlass(glass, root!!)
        val bounds = GlassBounds(0f, 0f, 400f, 800f)
        val ledger = GlassDrawLedger()
        var version = 0L
        fun snapshot() = GlassSnapshot.of(++version, layoutGlass(mapGlass.specs(), bounds, bounds))

        val pillEntry = glass.registered.single()
        assertEquals(GlassKind.PILL, pillEntry.kind)
        assertEquals(46f, pillEntry.bottom - pillEntry.top, 1f)
        val pillSnap = snapshot()
        ledger.record(pillSnap, 1L, ledger.epoch)
        glass.showLive(ledger.live(pillSnap, drawing = true))
        ui.waitForIdle()
        assertTrue(registration.live)

        // Rapid deactivate -> reactivate as 180dp CARD before GL renders an empty frame:
        // stale 46dp PILL draw in ledger must NOT mark the new 180dp CARD live.
        active = false
        ui.waitForIdle()
        assertTrue(glass.registered.isEmpty())
        assertFalse(registration.live)

        kind = GlassKind.CARD
        height = 180.dp
        active = true
        ui.waitForIdle()

        val cardEntry = glass.registered.single()
        assertNotEquals(pillEntry.id, cardEntry.id)
        assertEquals(GlassKind.CARD, cardEntry.kind)
        assertTrue(cardEntry.placed)
        assertEquals(180f, cardEntry.bottom - cardEntry.top, 1f)
        val cardSnap = snapshot()
        glass.showLive(ledger.live(cardSnap, drawing = true))
        ui.waitForIdle()
        assertFalse("new 180dp CARD must stay frosted until GL draws it", registration.live)

        ledger.record(cardSnap, 1L, ledger.epoch)
        glass.showLive(ledger.live(cardSnap, drawing = true))
        ui.waitForIdle()
        assertTrue(registration.live)

        // Rapid same-kind reactivation without an intervening empty GL frame also requires a fresh draw.
        active = false
        ui.waitForIdle()
        active = true
        ui.waitForIdle()
        val reactivatedEntry = glass.registered.single()
        assertNotEquals(cardEntry.id, reactivatedEntry.id)
        val reactivatedSnap = snapshot()
        glass.showLive(ledger.live(reactivatedSnap, drawing = true))
        ui.waitForIdle()
        assertFalse("reactivated surface must stay frosted until GL draws its new id", registration.live)

        ledger.record(reactivatedSnap, 1L, ledger.epoch)
        glass.showLive(ledger.live(reactivatedSnap, drawing = true))
        ui.waitForIdle()
        assertTrue(registration.live)

        // Direct kind change (CARD -> PILL) while active stays true and bounds do not change:
        // retarget preserves placement, mints a fresh id, and keeps fallback until drawn.
        kind = GlassKind.PILL
        ui.waitForIdle()
        val directPillEntry = glass.registered.single()
        assertNotEquals(reactivatedEntry.id, directPillEntry.id)
        assertEquals(GlassKind.PILL, directPillEntry.kind)
        assertTrue("retarget must preserve placement when layout bounds are unchanged", directPillEntry.placed)
        val directPillSnap = snapshot()
        glass.showLive(ledger.live(directPillSnap, drawing = true))
        ui.waitForIdle()
        assertFalse("kind change while active must stay frosted until GL draws the new kind", registration.live)

        ledger.record(directPillSnap, 1L, ledger.epoch)
        glass.showLive(ledger.live(directPillSnap, drawing = true))
        ui.waitForIdle()
        assertTrue(registration.live)
    }

    @Test
    fun ordinaryMoveAndPressKeepEntryIdentityAndLiveState() {
        var registry: GlassRegistry? = null
        var root: Any? = null
        var registration = GlassRegistration.Inert
        var topPadding by mutableStateOf(20.dp)
        var radius by mutableStateOf(22.dp)
        var press by mutableStateOf(0f)

        show {
            GlassHost {
                registry = LocalGlassRegistry.current
                root = LocalView.current
                CompositionLocalProvider(LocalLiquidGlassEnabled provides true) {
                    registration = rememberGlassRegistration(GlassKind.PILL, radius, active = true, press = press)
                    Box(Modifier.padding(start = 16.dp, top = topPadding).size(120.dp, 46.dp).then(registration.modifier))
                }
            }
        }

        val glass = registry!!
        val mapGlass = MapGlass(glass, root!!)
        val bounds = GlassBounds(0f, 0f, 400f, 800f)
        val ledger = GlassDrawLedger()
        val initialEntry = glass.registered.single()
        val snap1 = GlassSnapshot.of(1L, layoutGlass(mapGlass.specs(), bounds, bounds))
        ledger.record(snap1, 1L, ledger.epoch)
        glass.showLive(ledger.live(snap1, drawing = true))
        ui.waitForIdle()
        assertTrue(registration.live)

        // Move, change press, and adjust radius: same entry identity, live stays true while GL catches up.
        topPadding = 90.dp
        press = 0.75f
        radius = 16.dp
        ui.waitForIdle()

        val movedEntry = glass.registered.single()
        assertSame(initialEntry, movedEntry)
        assertEquals(90f, movedEntry.top, 1f)
        assertEquals(0.75f, movedEntry.press, 0.001f)
        assertEquals(16f, movedEntry.radius, 0.01f)
        val snap2 = GlassSnapshot.of(2L, layoutGlass(mapGlass.specs(), bounds, bounds))
        glass.showLive(ledger.live(snap2, drawing = true))
        ui.waitForIdle()
        assertTrue("ordinary move and press must not drop live glass", registration.live)
    }
}
