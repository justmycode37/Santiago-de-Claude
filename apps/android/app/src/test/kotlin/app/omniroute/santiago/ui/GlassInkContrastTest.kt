package app.omniroute.santiago.ui

import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.graphics.luminance
import app.omniroute.santiago.map.vehicleGlassPalette
import app.omniroute.santiago.rendering.glass.GlassKind
import app.omniroute.santiago.rendering.glass.GlassMaterial
import app.omniroute.santiago.rendering.glass.GlassOptics
import app.omniroute.santiago.rendering.glass.GlassStyle
import app.omniroute.santiago.search.liquidGlassSearchPalette
import app.omniroute.santiago.search.searchPalette
import app.omniroute.santiago.ui.glass.GlassDayColors
import app.omniroute.santiago.ui.glass.LiquidGlassTokens
import app.omniroute.santiago.ui.glass.bodyAt
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Pure-JVM regression tests verifying opt-in Liquid Glass text palettes against real [GlassOptics] interiors (default +
 * all slider extremes + press peaks + night BAR/PILL lift + sweep leans + egl01/egl02 worst pixels), frosted fallback
 * veils, SearchShell contact wash, and pressed/inset/tinted text backgrounds.
 */
class GlassInkContrastTest {
    private val steps = floatArrayOf(0f, 0.5f, 1f)
    private val localLumas = floatArrayOf(0f, 0.01f, 0.04f, 0.1f, 0.25f, 0.5f, 0.65f, 0.75f, 1f)
    private val sweeps = floatArrayOf(-1.4143f, 0f, 1.4143f)
    // Actual night BAR/PILL press dome touches: mid-dome full press, held CONTACT_PEAK, max focus/overshoot.
    private val nightBarPillLifts =
        floatArrayOf(
            GlassOptics.pressTouch(0.5f, 1f),
            GlassOptics.pressTouch(0f, CONTACT_PEAK),
            GlassOptics.pressTouch(0f, 1f),
        )
    private val backdrops =
        intArrayOf(
            0x000000,
            0x10131A,
            0x141820,
            0x0B3B17,
            0x0B2D5C,
            0x4A0D12,
            0x3D4A2A,
            0x434A66,
            0x404040,
            0x808080,
            0xC0C0C0,
            0xFFFFFF,
            0xFF0000,
            0x00FF00,
            0x0000FF,
            0xFFFF00,
            0x00FFFF,
            0xFF00FF,
            0xE2231A,
            0xF2EFE9,
            0xC5DFF5,
            0xFFE9A6,
            0xD8EDC9,
            0xAAD3DF,
        )

    private fun contrast(fg: Color, bg: Color): Float {
        val la = fg.compositeOver(bg).luminance()
        val lb = bg.luminance()
        return (max(la, lb) + 0.05f) / (min(la, lb) + 0.05f)
    }

    private fun rgbColor(hex: Int): Color =
        Color(
            red = ((hex shr 16) and 0xFF) / 255f,
            green = ((hex shr 8) and 0xFF) / 255f,
            blue = (hex and 0xFF) / 255f,
            alpha = 1f,
        )

    private fun linear(hex: Int): FloatArray =
        floatArrayOf(
            GlassOptics.toLinear(((hex shr 16) and 0xFF) / 255f),
            GlassOptics.toLinear(((hex shr 8) and 0xFF) / 255f),
            GlassOptics.toLinear((hex and 0xFF) / 255f),
        )

    private fun opticsSurfaces(light: Boolean): List<Color> {
        val unique = LinkedHashMap<Int, Color>()
        fun add(c: Color) {
            val key =
                (((c.red * 255f).toInt().coerceIn(0, 255) shl 16) or
                    ((c.green * 255f).toInt().coerceIn(0, 255) shl 8) or
                    (c.blue * 255f).toInt().coerceIn(0, 255))
            unique.putIfAbsent(key, c)
        }
        val out = FloatArray(3)
        fun addOut() = add(Color(out[0].coerceIn(0f, 1f), out[1].coerceIn(0f, 1f), out[2].coerceIn(0f, 1f), 1f))
        for (kind in GlassKind.entries) {
            for (t in steps) {
                for (d in steps) {
                    val m = GlassMaterial.of(kind, GlassStyle.adjusted(light, 0.5f, t, d))
                    val highs = floatArrayOf(0f, GlassOptics.mostHighlight(m, 0.30f))
                    // Only night BAR/PILL apply pressLift in GlassShaders; sample depth endpoints to avoid explosion.
                    val lifts =
                        if (!light && kind != GlassKind.CARD && (d == 0f || d == 1f)) nightBarPillLifts else null
                    for (high in highs) {
                        for (sweep in sweeps) {
                            for (hex in backdrops) {
                                val rgb = linear(hex)
                                for (lm in localLumas) {
                                    GlassOptics.interiorSrgb(rgb, lm, m, high, sweep, out)
                                    addOut()
                                    if (lifts != null) {
                                        for (lift in lifts) {
                                            GlassOptics.interiorSrgb(rgb, lm, m, high, sweep, out, lift = lift)
                                            addOut()
                                        }
                                    }
                                }
                                val selfLm = GlassOptics.luma(rgb[0], rgb[1], rgb[2])
                                GlassOptics.interiorSrgb(rgb, selfLm, m, high, sweep, out)
                                addOut()
                                if (lifts != null) {
                                    for (lift in lifts) {
                                        GlassOptics.interiorSrgb(rgb, selfLm, m, high, sweep, out, lift = lift)
                                        addOut()
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        // Include exact worst pixels measured in egl01/log/t3_merged.txt and egl02/log/t3*.json plus 1-level dither
        // headroom.
        // egl02's worst translucent secondary pixels are saturated red (#B10404 / #B10303 / #B10203). They set the
        // secondary ink's alpha: #FFFFFF @ 0xC7/255 only reaches 4.7478 on #B10404, short of the 4.75f margin.
        if (light) {
            add(rgbColor(0xB5B5B5))
            add(rgbColor(0xB4B4B4))
        } else {
            add(rgbColor(0x55585F))
            add(rgbColor(0x585856))
            add(rgbColor(0x485C58)) // egl02 tall idle/press noise max L (0.097366)
            add(rgbColor(0x575859)) // egl02 pill press still-sat max L (0.097270)
            add(rgbColor(0xB10404)) // egl02 tall press still-night, worst for secondary ink
            add(rgbColor(0xB10303)) // egl02 bar idle still-night
            add(rgbColor(0xB10203)) // egl02 bar idle still-night
        }
        return unique.values.toList()
    }

    private fun veilSurfaces(light: Boolean): List<Color> {
        val unique = LinkedHashMap<Int, Color>()
        val under = listOf(Color.White, Color.Black, rgbColor(0x6FA0C8), rgbColor(0x3B4A35), rgbColor(0xE2231A))
        for (kind in GlassKind.entries) {
            for (dense in listOf(false, true)) {
                for (f in steps) {
                    for (t in steps) {
                        for (d in steps) {
                            val spec = LiquidGlassTokens.specFor(kind, dense, GlassStyle.adjusted(light, f, t, d))
                            for (u in under) {
                                for (y in steps) {
                                    for (sheen in floatArrayOf(0f, 1f)) {
                                        val c = spec.bodyAt(y, sheen).compositeOver(u)
                                        val key =
                                            (((c.red * 255f).toInt().coerceIn(0, 255) shl 16) or
                                                ((c.green * 255f).toInt().coerceIn(0, 255) shl 8) or
                                                (c.blue * 255f).toInt().coerceIn(0, 255))
                                        unique.putIfAbsent(key, c)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        return unique.values.toList()
    }

    private fun assertAllClear(
        label: String,
        inks: List<Pair<String, Color>>,
        surfaces: List<Color>,
        minContrast: Float,
    ) {
        for ((name, ink) in inks) {
            var worst = Float.POSITIVE_INFINITY
            var worstBg = Color.Black
            for (bg in surfaces) {
                val cr = contrast(ink, bg)
                if (cr < worst) {
                    worst = cr
                    worstBg = bg
                }
            }
            assertTrue(
                "$label $name worst contrast $worst < $minContrast on $worstBg (ink=$ink)",
                worst >= minContrast,
            )
        }
    }

    @Test
    fun nightGlassInksClearContrastAcrossOpticsVeilsContactWashAndVehicleCards() {
        val chrome = liquidGlassChromePalette(light = false)
        val search = liquidGlassSearchPalette(searchPalette(dark = false), light = false)
        val vehicle = vehicleGlassPalette(light = false)

        val optics = opticsSurfaces(light = false)
        val veils = veilSurfaces(light = false)

        val allNightInks =
            listOf(
                "chrome.barText" to chrome.barText,
                "chrome.barSecondary" to chrome.barSecondary,
                "chrome.accentInk" to chrome.accentInk,
                "chrome.alert" to chrome.alert,
                "search.barText" to search.barText,
                "search.barSecondary" to search.barSecondary,
                "search.accentInk" to search.accentInk,
                "search.alert" to search.alert,
                "search.openGreen" to search.openGreen,
                "vehicle.ink" to vehicle.ink,
                "vehicle.ink2" to vehicle.ink2,
                "vehicle.ink3" to vehicle.ink3,
                "vehicle.accentInk" to vehicle.accentInk,
                "vehicle.alert" to vehicle.alert,
                "vehicle.warnTextOnTint" to vehicle.warnTextOnTint,
                "vehicle.live" to vehicle.live,
            )

        // Primary white ink maintains wide headroom.
        assertAllClear("night optics primary", listOf("primary" to chrome.barText), optics, 7.0f)
        assertAllClear("night veil primary", listOf("primary" to chrome.barText), veils, 6.9f)

        // Every night text role clears 4.5:1 with modest margin on raw GL optics and fallback veils.
        assertAllClear("night optics", allNightInks, optics, 4.75f)
        assertAllClear("night veil", allNightInks, veils, 4.65f)

        // SearchShell touch contact wash stays above 4.5:1 at both held CONTACT_PEAK and spring overshoot 1.0.
        for (strength in floatArrayOf(CONTACT_PEAK, 1f)) {
            val wash = Color.White.copy(alpha = CONTACT_LIGHT_NIGHT * strength)
            val washedOptics = optics.map { wash.compositeOver(it) }
            val washedVeils = veils.map { wash.compositeOver(it) }
            assertAllClear("night optics + contact($strength)", allNightInks, washedOptics, 4.60f)
            assertAllClear("night veil + contact($strength)", allNightInks, washedVeils, 4.50f)
            assertAllClear(
                "night optics primary + contact($strength)",
                listOf("primary" to chrome.barText),
                washedOptics,
                6.5f,
            )
        }

        // Real egl02 worst translucent secondary pixels (saturated red): clear WCAG 4.5:1 raw and under touch wash.
        val egl02WorstRed = listOf(rgbColor(0xB10404), rgbColor(0xB10303), rgbColor(0xB10203))
        assertAllClear("night egl02 worst red", allNightInks, egl02WorstRed, 4.70f)
        for (strength in floatArrayOf(CONTACT_PEAK, 1f)) {
            val wash = Color.White.copy(alpha = CONTACT_LIGHT_NIGHT * strength)
            assertAllClear(
                "night egl02 worst red + contact($strength)",
                allNightInks,
                egl02WorstRed.map { wash.compositeOver(it) },
                4.65f,
            )
        }

        // VehicleExplorerCard inner card and warning banner backgrounds.
        val vehicleCards = optics.map { vehicle.card.compositeOver(it) }
        val vehicleWarnBgs = optics.map { vehicle.warnContainer.compositeOver(it) }
        assertAllClear(
            "night vehicle.card",
            listOf(
                "ink" to vehicle.ink,
                "ink2" to vehicle.ink2,
                "ink3" to vehicle.ink3,
                "accentInk" to vehicle.accentInk,
                "alert" to vehicle.alert,
                "live" to vehicle.live,
            ),
            vehicleCards,
            4.75f,
        )
        assertAllClear(
            "night vehicle.warnContainer",
            listOf("warnTextOnTint" to vehicle.warnTextOnTint),
            vehicleWarnBgs,
            4.75f,
        )
    }

    @Test
    fun dayGlassInksClearContrastAcrossOpticsVeilsPressedRowBgAndTintedOverlays() {
        val chrome = liquidGlassChromePalette(light = true)
        val search = liquidGlassSearchPalette(searchPalette(dark = true), light = true)
        val vehicle = vehicleGlassPalette(light = true)

        val optics = opticsSurfaces(light = true)
        val veils = veilSurfaces(light = true)

        val allDayInks =
            listOf(
                "chrome.barText" to chrome.barText,
                "chrome.barSecondary" to chrome.barSecondary,
                "chrome.accentInk" to chrome.accentInk,
                "chrome.alert" to chrome.alert,
                "search.barText" to search.barText,
                "search.barSecondary" to search.barSecondary,
                "search.accentInk" to search.accentInk,
                "search.alert" to search.alert,
                "search.openGreen" to search.openGreen,
                "vehicle.ink" to vehicle.ink,
                "vehicle.ink2" to vehicle.ink2,
                "vehicle.ink3" to vehicle.ink3,
                "vehicle.accentInk" to vehicle.accentInk,
                "vehicle.alert" to vehicle.alert,
                "vehicle.warnTextOnTint" to vehicle.warnTextOnTint,
                "vehicle.live" to vehicle.live,
            )

        // Primary ink maintains wide headroom across raw and pressed states.
        assertAllClear("day optics primary", listOf("primary" to chrome.barText), optics, 8.0f)
        assertAllClear(
            "day optics primary pressed",
            listOf("primary" to chrome.barText),
            optics.map { GlassDayColors.Pressed.compositeOver(it) },
            6.3f,
        )

        // Raw optics and fallback veils.
        assertAllClear("day optics", allDayInks, optics, 5.8f)
        assertAllClear("day veil", allDayInks, veils, 6.7f)

        // Day rowBg (11% ink) and Pressed (14% ink) over extreme tint=0 optics and veils.
        val rowOptics = optics.map { chrome.rowBg.compositeOver(it) }
        val pressedOptics = optics.map { GlassDayColors.Pressed.compositeOver(it) }
        val pressedVeils = veils.map { GlassDayColors.Pressed.compositeOver(it) }
        assertAllClear("day optics + rowBg", allDayInks, rowOptics, 4.75f)
        assertAllClear("day optics + pressed", allDayInks, pressedOptics, 4.55f)
        assertAllClear("day veil + pressed", allDayInks, pressedVeils, 5.25f)

        // Day SearchShell contact wash only brightens glass, never hurting dark ink.
        val dayWash = Color.White.copy(alpha = CONTACT_LIGHT_DAY)
        assertAllClear("day optics + contact", allDayInks, optics.map { dayWash.compositeOver(it) }, 5.8f)

        // SearchScreen day tinted chip / banner surfaces.
        val openChipBgs = optics.map { search.openGreen.copy(alpha = 0.12f).compositeOver(it) }
        val outageBannerBgs = optics.map { search.alert.copy(alpha = 0.08f).compositeOver(it) }
        assertAllClear("day search open chip", listOf("openGreen" to search.openGreen), openChipBgs, 4.75f)
        assertAllClear(
            "day search outage banner",
            listOf("barText" to search.barText, "accentInk" to search.accentInk, "alert" to search.alert),
            outageBannerBgs,
            4.75f,
        )

        // VehicleExplorerCard day inner card, tonal, alert, warn, and ok containers.
        assertAllClear(
            "day vehicle.card",
            allDayInks.filter { it.first.startsWith("vehicle.") },
            optics.map { vehicle.card.compositeOver(it) },
            5.8f,
        )
        assertAllClear(
            "day vehicle.tonal",
            allDayInks.filter { it.first.startsWith("vehicle.") },
            optics.map { vehicle.tonal.compositeOver(it) },
            4.75f,
        )
        assertAllClear(
            "day vehicle.alertContainer",
            listOf("alert" to vehicle.alert),
            optics.map { vehicle.alertContainer.compositeOver(it) },
            4.75f,
        )
        assertAllClear(
            "day vehicle.warnContainer",
            listOf("warnTextOnTint" to vehicle.warnTextOnTint),
            optics.map { vehicle.warnContainer.compositeOver(it) },
            4.75f,
        )
        assertAllClear(
            "day vehicle.okContainer",
            listOf("ok" to vehicle.ok),
            optics.map { vehicle.okContainer.compositeOver(it) },
            4.75f,
        )
    }

    @Test
    fun glassTextRolesStayDistinguishableAndPreserveNonGlassPalettes() {
        // Night hues stay distinct from white, secondary, and each other.
        assertTrue(GlassNightColors.AccentText.blue > GlassNightColors.AccentText.red + 0.25f)
        assertTrue(GlassNightColors.AlertText.red > GlassNightColors.AlertText.green + 0.15f)
        assertTrue(GlassNightColors.AlertText.blue > GlassNightColors.WarnText.blue + 0.15f)
        assertTrue(
            GlassNightColors.WarnText.red > GlassNightColors.WarnText.green &&
                GlassNightColors.WarnText.green > GlassNightColors.WarnText.blue + 0.2f,
        )
        assertTrue(GlassNightColors.GoodText.green > GlassNightColors.GoodText.red + 0.25f)
        assertTrue(GlassNightColors.LiveText.green > GlassNightColors.LiveText.red + 0.25f)
        assertTrue(abs(GlassNightColors.LiveText.blue - GlassNightColors.GoodText.blue) > 0.15f)
        assertTrue(LiquidGlassTokens.TextSecondary.alpha < 0.85f)

        // Day hues stay distinct from primary ink, secondary ink, and each other.
        assertTrue(GlassDayColors.InkSecondary.luminance() > GlassDayColors.Ink.luminance() + 0.018f)
        assertTrue(GlassDayColors.AccentInk.blue > GlassDayColors.AccentInk.red + 0.25f)
        assertTrue(GlassDayColors.Alert.red > GlassDayColors.Alert.green + 0.30f)
        assertTrue(
            GlassDayColors.Warn.red > GlassDayColors.Warn.green &&
                GlassDayColors.Warn.green > GlassDayColors.Warn.blue + 0.05f,
        )
        assertTrue(GlassDayColors.Alert.blue > GlassDayColors.Warn.blue + 0.10f)
        assertTrue(GlassDayColors.Open.green > GlassDayColors.Open.red + 0.18f)
        assertTrue(GlassDayColors.Live.green > GlassDayColors.Live.red + 0.18f)

        // Non-glass search palettes remain untouched.
        val light = searchPalette(dark = false)
        assertEquals(Color(0xFF1C1C1E), light.barText)
        assertEquals(Color(0xFF6C6C70), light.barSecondary)
        assertEquals(Color(0xFF344D77), light.accentInk)
        assertEquals(Color(0xFFA8456B), light.alert)
        assertEquals(Color(0xFF188038), light.openGreen)

        val dark = searchPalette(dark = true)
        assertEquals(Color.White, dark.barText)
        assertEquals(Color(0xFFAEAEB2), dark.barSecondary)
        assertEquals(Color(0xFF9DB4DD), dark.accentInk)
        assertEquals(Color(0xFFE28CAD), dark.alert)
        assertEquals(Color(0xFF81C995), dark.openGreen)
    }
}
