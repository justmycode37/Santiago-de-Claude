package app.omniroute.santiago.map

import android.content.Context
import android.provider.Settings as SystemSettings
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.rendering.glass.GlassKind
import app.omniroute.santiago.rendering.glass.GlassMaterial
import app.omniroute.santiago.rendering.glass.GlassOptics
import app.omniroute.santiago.rendering.glass.GlassStyle
import app.omniroute.santiago.storage.GlassAppearance
import app.omniroute.santiago.storage.GlassTone
import app.omniroute.santiago.storage.NativeStorage
import app.omniroute.santiago.storage.Settings
import app.omniroute.santiago.ui.LiquidGlassPolicy
import app.omniroute.santiago.ui.LocalGlassLight
import app.omniroute.santiago.ui.ProvideLiquidGlassPreference
import app.omniroute.santiago.ui.SantiagoTheme
import app.omniroute.santiago.ui.glass.GlassRegistry
import app.omniroute.santiago.ui.glass.LiquidGlassTokens
import app.omniroute.santiago.ui.glass.LocalGlassRegistry
import kante.v1.Basis
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Vehicle
import kante.v1.VehiclesResponse
import kotlin.math.max
import kotlin.math.min
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertSame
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
@Config(sdk = [35], qualifiers = "w360dp-h780dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class VehicleGlassPaletteTest {
    @get:org.junit.Rule val sharedRules = SharedRules.use()
    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>

    @After
    fun tearDown() {
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    private fun contrast(fg: Color, bg: Color): Float {
        val la = fg.compositeOver(bg).luminance()
        val lb = bg.luminance()
        return (max(la, lb) + 0.05f) / (min(la, lb) + 0.05f)
    }

    private fun glassSheetSurface(mapHex: Int, light: Boolean): Color {
        val linear =
            floatArrayOf(
                GlassOptics.toLinear(((mapHex shr 16) and 0xFF) / 255f),
                GlassOptics.toLinear(((mapHex shr 8) and 0xFF) / 255f),
                GlassOptics.toLinear((mapHex and 0xFF) / 255f),
            )
        val out = FloatArray(3)
        GlassOptics.interiorSrgb(linear, GlassMaterial.of(GlassKind.CARD, GlassStyle.LIVE.copy(light = light)), out)
        return Color(out[0].coerceIn(0f, 1f), out[1].coerceIn(0f, 1f), out[2].coerceIn(0f, 1f), 1f)
    }

    @Test
    fun vehicleGlassPalettesPreserveLegibilityAcrossDarkBusyAndBrightMaps() {
        val dark = vehicleGlassPalette()
        assertEquals(vehicleGlassPalette(light = false), dark)
        assertTrue(dark.isDark)

        val light = vehicleGlassPalette(light = true)
        assertFalse(light.isDark)
        assertEquals(Color(0xFF1A1D21), light.ink)
        assertEquals(Color(0xFF31353D), light.ink2)
        // Nested BoardTag / LiveDot / LineBadge / BoardRoundButton inspect surface luminance against 0.45f.
        assertTrue(VEHICLE_LIGHT_GLASS_SURFACE.luminance() > 0.45f)
        assertTrue(LiquidGlassTokens.CardSolid.luminance() < 0.45f)

        val mapTiles =
            intArrayOf(
                0x000000,
                0x141820,
                0x0B3B17,
                0x0B2D5C,
                0x4A0D12,
                0x7F7F7F,
                0xFFE9A6,
                0xD8EDC9,
                0xF2EFE9,
                0xFFFFFF,
            )
        for (tile in mapTiles) {
            val lBg = glassSheetSurface(tile, light = true)
            val lCard = light.card.compositeOver(lBg)
            val lTonal = light.tonal.compositeOver(lBg)
            val lWarn = light.warnContainer.compositeOver(lBg)
            for (ink in listOf(light.ink, light.ink2, light.ink3, light.accentInk, light.alert, light.warnTextOnTint)) {
                assertTrue(
                    "light tile=#%06X ink=$ink cr=${contrast(ink, lBg)}".format(tile),
                    contrast(ink, lBg) >= 4.5f,
                )
            }
            for (ink in listOf(light.ink, light.ink2, light.accentInk, light.alert, light.live)) {
                assertTrue(contrast(ink, lCard) >= 4.5f)
            }
            for (ink in listOf(light.ink, light.ink2, light.accentInk)) {
                assertTrue(contrast(ink, lTonal) >= 4.5f)
            }
            assertTrue(contrast(light.warnTextOnTint, lWarn) >= 4.5f)
            assertTrue(contrast(Color.White, light.navy) >= 4.5f)
            assertTrue(contrast(light.navy, lBg) >= 3.0f)

            val dBg = glassSheetSurface(tile, light = false)
            val dCard = dark.card.compositeOver(dBg)
            val dTonal = dark.tonal.compositeOver(dBg)
            val dWarn = dark.warnContainer.compositeOver(dBg)
            for (ink in listOf(dark.ink, dark.ink2, dark.ink3, dark.accentInk, dark.alert, dark.warnTextOnTint)) {
                assertTrue(
                    "dark tile=#%06X ink=$ink cr=${contrast(ink, dBg)}".format(tile),
                    contrast(ink, dBg) >= 4.5f,
                )
            }
            for (ink in listOf(dark.ink, dark.ink2, dark.accentInk, dark.live)) {
                assertTrue(contrast(ink, dCard) >= 4.5f)
            }
            for (ink in listOf(dark.ink, dark.ink2, dark.accentInk)) {
                assertTrue(contrast(ink, dTonal) >= 4.5f)
            }
            assertTrue(contrast(dark.warnTextOnTint, dWarn) >= 4.5f)
            assertTrue(contrast(Color.White, dark.navy) >= 4.5f)
        }
    }

    @Test
    fun vehicleExplorerCardFollowsGlassToneAcrossThemeSwitchesAndPreservesNonGlass() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        val activity = host.get()
        activity.getSharedPreferences("santiago.shared", Context.MODE_PRIVATE).edit().clear().commit()
        SystemSettings.Global.putFloat(activity.contentResolver, SystemSettings.Global.ANIMATOR_DURATION_SCALE, 1f)
        val settings = Settings(NativeStorage(activity)).apply { load() }

        val line =
            Line.newBuilder().setMode(Mode.MODE_TRAM).setCategory("T").setOperator("BERNMOBIL").setName("9").build()
        val bern = coord(46.948, 7.44)
        val park = coord(46.955, 7.446)
        val now = EngineClock.nowS()
        val vehicle =
            Vehicle.newBuilder()
                .setTripId("V1")
                .setServiceDate("2026-12-22")
                .setLine(line)
                .setHeadsign("Wabern")
                .setFrom(park)
                .setTo(bern)
                .setNextSeq(8)
                .setNextStop("Bern, Bahnhof")
                .setDep(now - 120)
                .setArr(now + 180)
                .setBasis(Basis.BASIS_FORECAST)
                .build()
        val live = VehiclesResponse.newBuilder().setT(now).addVehicles(vehicle).build()
        val state = VehicleExplorer().apply { inspect(vehicle, now) }
        val client = KanteClient()

        var darkTheme by mutableStateOf(false)
        var observedLight = false
        var capturedRegistry: GlassRegistry? = null

        activity.setContent {
            SantiagoTheme("en", darkTheme) {
                capturedRegistry = LocalGlassRegistry.current
                ProvideLiquidGlassPreference(settings, policyOverride = LiquidGlassPolicy()) {
                    observedLight = LocalGlassLight.current
                    CompositionLocalProvider(LocalInspectionMode provides true) {
                        VehicleExplorerCard(
                            state = state,
                            client = client,
                            live = live,
                            center = bern,
                            bounds = vehicleWindow(bern),
                            userLocation = bern,
                            onTrip = { _, _ -> },
                            onBoard = {},
                        )
                    }
                }
            }
        }
        ui.waitForIdle()

        val registry = requireNotNull(capturedRegistry)
        // Non-glass: zero GL registration across light and dark themes.
        assertTrue(registry.registered.isEmpty())
        ui.onNodeWithTag("vehicle-card").assertIsDisplayed()

        // Enable opt-in Liquid Glass -> registers single CARD region and tracks Auto/Light/Dark overrides without GL
        // churn.
        ui.runOnIdle {
            settings.setLiquidGlass(true)
            settings.setGlassAppearance(GlassAppearance(tone = GlassTone.Auto))
            darkTheme = false
        }
        ui.waitForIdle()
        assertTrue(observedLight)
        val cardEntry = registry.registered.single()
        assertEquals(GlassKind.CARD, cardEntry.kind)
        for (tag in
            listOf(
                "vehicle-card",
                "vehicle-headsign",
                "vehicle-follow",
                "vehicle-close",
                "vehicle-board",
                "vehicle-line",
                "vehicle-trip",
            )) {
            ui.onNodeWithTag(tag).assertIsDisplayed()
        }

        // Dark theme + Auto -> dark glass, same GL entry (no churn).
        ui.runOnIdle { darkTheme = true }
        ui.waitForIdle()
        assertFalse(observedLight)
        assertSame(cardEntry, registry.registered.single())

        // Dark theme + Light tone override -> light glass, same GL entry.
        ui.runOnIdle { settings.setGlassAppearance(GlassAppearance(tone = GlassTone.Light)) }
        ui.waitForIdle()
        assertTrue(observedLight)
        assertSame(cardEntry, registry.registered.single())

        // Light theme + Dark tone override -> dark glass, same GL entry.
        ui.runOnIdle {
            darkTheme = false
            settings.setGlassAppearance(GlassAppearance(tone = GlassTone.Dark))
        }
        ui.waitForIdle()
        assertFalse(observedLight)
        assertSame(cardEntry, registry.registered.single())

        // Line picker mode (with BoardTag distance chip) renders cleanly in light glass.
        ui.runOnIdle { settings.setGlassAppearance(GlassAppearance(tone = GlassTone.Light)) }
        ui.waitForIdle()
        ui.onNodeWithTag("vehicle-line").performClick()
        ui.waitForIdle()
        ui.onNodeWithTag("vehicle-peer-0").assertIsDisplayed()
        ui.onNodeWithTag("vehicle-nearest").assertIsDisplayed()
        assertSame(cardEntry, registry.registered.single())

        // Turning Liquid Glass back off unregisters GL cleanly.
        ui.runOnIdle { settings.setLiquidGlass(false) }
        ui.waitForIdle()
        assertTrue(registry.registered.isEmpty())
    }
}
