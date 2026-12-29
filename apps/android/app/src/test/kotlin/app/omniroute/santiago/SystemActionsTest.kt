package app.omniroute.santiago

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.ShortcutManager
import android.net.Uri
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.kante.ENGINE
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.storage.Recent
import app.omniroute.santiago.storage.SavedPlace
import kante.v1.Mode
import kante.v1.Place
import kante.v1.PlaceKind
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/** Baseline contracts for [recentTargets], [recentShortcuts], and [widgetStop] in `SystemActions.kt`. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class SystemActionsTest {
    private val app: Context
        get() = ApplicationProvider.getApplicationContext()

    private val shortcutManager: ShortcutManager
        get() = app.getSystemService(ShortcutManager::class.java)!!

    @Before
    fun setUp() {
        BoardWidget.prefs(app).edit().clear().commit()
        shortcutManager.removeAllDynamicShortcuts()
        shadowOf(shortcutManager).setMaxShortcutCountPerActivity(16)
    }

    private fun station(id: String, name: String, lat: Double, lon: Double, vararg modes: Mode): Place =
        Place.newBuilder()
            .setId(id)
            .setKind(PlaceKind.PLACE_KIND_STATION)
            .setName(name)
            .setPos(coord(lat, lon))
            .addAllModes(modes.toList())
            .build()

    private fun recent(
        id: String,
        destination: Place?,
        origin: Place? = null,
        category: String? = null,
        label: String = "",
    ) =
        Recent(
            id = id,
            destination = destination,
            origin = origin,
            category = category,
            label = label,
            time = 1L,
            score = 1.0,
        )

    @Test
    fun recentTargetsFiltersInvalidIdsCategoriesBlankNamesDeduplicatesSavedPlacesAndCapsAtTwo() {
        val bern = station("st:Parentch:1:sloid:7000", "Bern", 46.9488, 7.4391, Mode.MODE_RAIL)
        val zurich = station("st:Parentch:1:sloid:3000", "Zürich HB", 47.3779, 8.5402, Mode.MODE_RAIL)
        val basel = station("st:Parentch:1:sloid:10", "Basel SBB", 47.5474, 7.5896, Mode.MODE_RAIL)
        val geneva = station("st:Parentch:1:sloid:1008", "Genève", 46.2102, 6.1424, Mode.MODE_RAIL)
        val cafeSaved =
            Place.newBuilder()
                .setName("Café am See")
                .setKind(PlaceKind.PLACE_KIND_POI)
                .setPos(coord(47.0500, 8.3100))
                .build()
        // Same place by folded name + close coordinates (no id), should match cafeSaved via samePlace()
        val cafeRecent =
            Place.newBuilder()
                .setName("cafe am see")
                .setKind(PlaceKind.PLACE_KIND_POI)
                .setPos(coord(47.0502, 8.3101))
                .build()
        val blankNamed = Place.newBuilder().setId("st:blank").setName("   ").setPos(coord(46.9, 7.4)).build()

        val saved =
            listOf(
                SavedPlace(id = "s1", place = bern, role = "home", name = "Home", time = 1L),
                SavedPlace(id = "s2", place = cafeSaved, role = "fav", name = "Café", time = 2L),
            )

        val recents =
            listOf(
                recent("UPPER", zurich), // invalid uppercase id
                recent("bad-id", zurich), // invalid hyphen in id
                recent("", zurich), // empty id
                recent("a".repeat(17), zurich), // > 16 chars
                recent("cat1", destination = null, category = "coffee", label = "Coffee"), // category, no destination
                recent("savedid", destination = bern), // single-place duplicate of saved Home by id
                recent("savedgeo", destination = cafeRecent), // single-place duplicate of saved fav by folded name+pos
                recent("blank1", destination = blankNamed), // blank label
                // Journey whose destination IS saved must still be kept (origin != null)
                recent("a", destination = bern, origin = zurich),
                // Valid 16-char lowercase alphanumeric id
                recent("0123456789abcdef", destination = basel),
                // Third valid candidate must be dropped by take(2)
                recent("third", destination = geneva),
            )

        val targets = recentTargets(recents, saved)
        assertEquals(
            listOf(
                "a" to "Zürich HB → Bern",
                "0123456789abcdef" to "Basel SBB",
            ),
            targets,
        )
    }

    @Test
    fun recentShortcutsPublishesRanksIntentsClippedLabelsAndRespectsBudget() {
        val exact25 = "1234567890123456789012345"
        val trimBeforeEllipsis = "1234567890123456789012  tail"
        val longOver60 = "A".repeat(58) + "   overflow"
        assertEquals(25, exact25.length)

        // Max 5 reserves 3 static slots -> room = 2; third target is dropped
        shadowOf(shortcutManager).setMaxShortcutCountPerActivity(5)
        app.recentShortcuts(
            listOf(
                "first" to exact25,
                "second" to trimBeforeEllipsis,
                "third" to "Should not fit",
            ),
        )

        val installed = shortcutManager.dynamicShortcuts.sortedBy { it.rank }
        assertEquals(2, installed.size)

        assertEquals("recent-first", installed[0].id)
        assertEquals(0, installed[0].rank)
        assertEquals(exact25, installed[0].shortLabel.toString())
        assertEquals(exact25, installed[0].longLabel.toString())
        assertEquals(Intent.ACTION_VIEW, installed[0].intent?.action)
        assertEquals(Uri.parse("$SITE#go=recent&id=first"), installed[0].intent?.data)
        assertEquals(ComponentName(app, MainActivity::class.java), installed[0].intent?.component)

        assertEquals("recent-second", installed[1].id)
        assertEquals(1, installed[1].rank)
        // take(24) ends in spaces; trimEnd() removes them before appending ellipsis
        assertEquals("1234567890123456789012…", installed[1].shortLabel.toString())
        assertEquals(trimBeforeEllipsis, installed[1].longLabel.toString())

        // Long label > 60 chars clips both short (25) and long (60) labels
        app.recentShortcuts(listOf("long1" to longOver60))
        val single = shortcutManager.dynamicShortcuts.single()
        assertEquals("A".repeat(24) + "…", single.shortLabel.toString())
        assertEquals("A".repeat(58) + "…", single.longLabel.toString())

        // Exact 60-char label stays unclipped for longLabel
        val exact60 = "B".repeat(60)
        app.recentShortcuts(listOf("exact60" to exact60))
        val exactShortcut = shortcutManager.dynamicShortcuts.single()
        assertEquals("B".repeat(24) + "…", exactShortcut.shortLabel.toString())
        assertEquals(exact60, exactShortcut.longLabel.toString())

        // Max 4 -> room = 1
        shadowOf(shortcutManager).setMaxShortcutCountPerActivity(4)
        app.recentShortcuts(listOf("one" to "Bern", "two" to "Basel"))
        assertEquals(listOf("recent-one"), shortcutManager.dynamicShortcuts.map { it.id })

        // Max <= 3 -> room = 0 -> clears all dynamic shortcuts
        shadowOf(shortcutManager).setMaxShortcutCountPerActivity(3)
        app.recentShortcuts(listOf("one" to "Bern"))
        assertTrue(shortcutManager.dynamicShortcuts.isEmpty())

        // Repopulate, then passing empty targets clears dynamic shortcuts
        shadowOf(shortcutManager).setMaxShortcutCountPerActivity(5)
        app.recentShortcuts(listOf("one" to "Bern"))
        assertEquals(1, shortcutManager.dynamicShortcuts.size)
        app.recentShortcuts(emptyList())
        assertTrue(shortcutManager.dynamicShortcuts.isEmpty())
    }

    @Test
    fun widgetStopSerializesValidStationsAndRejectsNonStopIds() {
        val bern = station("st:Parentch:1:sloid:7000", "Bern", 46.9488, 7.4391, Mode.MODE_RAIL, Mode.MODE_TRAM)
        val serialized = app.widgetStop(bern)
        assertNotNull(serialized)
        val parsed = JSONObject(serialized!!)
        assertEquals("8507000", parsed.getString("id"))
        assertEquals("st:Parentch:1:sloid:7000", parsed.getString("station"))
        assertEquals("Bern", parsed.getString("name"))
        assertEquals("MODE_RAIL", parsed.getString("mode"))
        assertEquals(ENGINE, parsed.getString("engine"))
        assertNotNull(BoardWidget.checkedStop(serialized))
        assertEquals(serialized, BoardWidget.prefs(app).getString("last", null))

        // Bare 7-digit UIC without modes serializes mode as ""
        val bareUic = station("8503000", "Zürich HB", 47.3779, 8.5402)
        val bareJson = app.widgetStop(bareUic)
        assertNotNull(bareJson)
        val bareObj = JSONObject(bareJson!!)
        assertEquals("8503000", bareObj.getString("id"))
        assertEquals("8503000", bareObj.getString("station"))
        assertEquals("Zürich HB", bareObj.getString("name"))
        assertEquals("", bareObj.getString("mode"))
        assertEquals(ENGINE, bareObj.getString("engine"))
        assertEquals(bareJson, BoardWidget.prefs(app).getString("last", null))

        // Invalid stop IDs return null and leave previously remembered "last" untouched
        val invalidIds =
            listOf(
                "",
                "poi:cafe",
                "st:ch:1:sloid:7000",
                "850700",
                "85070001",
                "st:Parentch:1:sloid:123456",
            )
        for (badId in invalidIds) {
            assertNull("Expected null for id=$badId", app.widgetStop(station(badId, "Bad", 46.9, 7.4, Mode.MODE_BUS)))
        }
        assertEquals(bareJson, BoardWidget.prefs(app).getString("last", null))
    }
}
