package app.omniroute.santiago.storage

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import kante.v1.Place
import kante.v1.PlaceKind
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class LibraryRecentsTest {
    @get:org.junit.Rule val placeRules = SharedRules.use()

    private val app: Context
        get() = ApplicationProvider.getApplicationContext()

    private val key = "search-history-v1"

    private fun place(
        name: String,
        id: String = "",
        kind: PlaceKind = PlaceKind.PLACE_KIND_POI,
        icon: String = "pin",
        detail: String = "",
        lat: Double = 46.9488254,
        lon: Double = 7.4391226,
    ): Place =
        Place.newBuilder()
            .setId(id)
            .setKind(kind)
            .setIcon(icon)
            .setName(name)
            .setDetail(detail)
            .setPos(coord(lat, lon))
            .build()

    /** As saved-places.ts: a Home that was starred before is a star again once it is Home no more. */
    @Test
    fun aStarUnderHomeSurvivesAndComesBack() {
        val db = NativeStorage(app)
        val library = Library(db).apply { load() }
        val cafe = place("Café", id = "poi:1")
        val flat = place("Flat", id = "poi:2")
        assertTrue(library.savePlace(cafe, "fav"))
        val starred = library.places.single().time
        assertTrue(library.savePlace(cafe, "home"))
        assertEquals(starred, library.places.single().star)
        val again = Library(db).apply { load() }
        again.rename(again.places.single().id, "Mine")
        assertEquals(starred, Library(db).apply { load() }.places.single().star)
        assertTrue(again.savePlace(flat, "home"))
        assertEquals(listOf("home" to "Flat", "fav" to "Café"), again.places.map { it.role to it.place.name })
        assertTrue(again.savePlace(cafe, "work"))
        again.removePlace(again.places.single { it.role == "work" }.id)
        assertEquals(listOf("home", "fav"), again.places.map { it.role })
    }

    @Test
    fun v1FormatEscapingAndRepeatedWritesRoundTrip() {
        val db = NativeStorage(app)
        val library = Library(db).apply { load() }
        val trickyTitle = "Café \"A/B\" \\ C\nLine2\tZürich"
        val station =
            place(
                name = trickyTitle,
                id = "st:8507000",
                kind = PlaceKind.PLACE_KIND_STATION,
                icon = "BAD_ICON!",
                detail = "250 m · Bern · ★4.5 · Open now",
            )
        library.remember(station)
        val origin = place(name = "Biel/Bienne", kind = PlaceKind.PLACE_KIND_ADDRESS, icon = "address")
        val dest = place(name = "Thun", kind = PlaceKind.PLACE_KIND_POI, icon = "train")
        library.remember(dest, origin)
        library.category("wc", "Public / \"Toilets\"\\WC")

        val raw = requireNotNull(db[key])
        assertTrue(raw.startsWith("""{"v":1,"items":["""))
        assertTrue(raw.endsWith("]}"))
        val parsed = JSONObject(raw)
        assertEquals(1, parsed.getInt("v"))
        val items = parsed.getJSONArray("items")
        assertEquals(3, items.length())

        val byKind =
            (0 until items.length()).associate { items.getJSONObject(it).getString("k") to items.getJSONObject(it) }
        val p = byKind.getValue("p").getJSONObject("p")
        assertEquals(trickyTitle, p.getString("title"))
        assertEquals("Bern", p.getString("sub"))
        assertEquals("station", p.getString("kind"))
        assertEquals("kante", p.getString("origin"))
        assertEquals("st:8507000", p.getString("kanteId"))
        assertEquals(7.43912, p.getJSONArray("ll").getDouble(0), 0.0)
        assertEquals(46.94883, p.getJSONArray("ll").getDouble(1), 0.0)

        val j = byKind.getValue("j")
        assertEquals("address", j.getJSONObject("from").getString("origin"))
        assertFalse(j.getJSONObject("from").has("kanteId"))
        assertEquals("kante", j.getJSONObject("to").getString("origin"))
        assertEquals("train", j.getJSONObject("to").getString("kind"))

        val c = byKind.getValue("c")
        assertEquals("wc", c.getString("key"))
        assertEquals("Public / \"Toilets\"\\WC", c.getString("label"))

        // Subsequent edits preserve the same escaping.
        library.category("water", "Water")
        val raw2 = requireNotNull(db[key])
        val parsed2 = JSONObject(raw2)
        assertEquals(trickyTitle, parsed2.getJSONArray("items").getJSONObject(3).getJSONObject("p").getString("title"))
        assertEquals(4, Library(db).apply { load() }.recents.size)
    }

    @Test
    fun preservesCanonicalFieldsOnUpdateAndReload() {
        val db = NativeStorage(app)
        val storedCategory =
            JSONObject()
                .put("id", "c1")
                .put("k", "c")
                .put("t", 100L)
                .put("s", 1.0)
                .put("key", "dentist")
                .put("label", "Dentist")
                .put("query", "dentist")
        val storedPlace =
            JSONObject()
                .put("id", "p1")
                .put("k", "p")
                .put("t", 200L)
                .put("s", 1.0)
                .put(
                    "p",
                    JSONObject()
                        .put("title", "Bern")
                        .put("origin", "gazetteer")
                        .put("kind", "station")
                        .put("sub", "")
                        .put("ll", JSONArray(listOf(7.44, 46.95))),
                )
        db[key] = JSONObject().put("v", 1).put("items", JSONArray(listOf(storedCategory, storedPlace))).toString()

        val library = Library(db).apply { load() }
        assertEquals(listOf("p1", "c1"), library.recents.map { it.id })
        assertEquals("Dentist", library.recents.last().label)

        // Adding another category reuses loaded valid entries (extra fields kept).
        library.category("wc", "Public toilets")
        val afterFirst = db.json(key).getJSONArray("items")
        val byId =
            (0 until afterFirst.length()).associate {
                afterFirst.getJSONObject(it).getString("id") to afterFirst.getJSONObject(it)
            }
        assertEquals(setOf("p1", "c1", library.recents.first().id), byId.keys)
        assertEquals("dentist", byId.getValue("c1").optString("query"))
        assertEquals("Dentist", byId.getValue("c1").getString("label"))
        assertEquals("gazetteer", byId.getValue("p1").getJSONObject("p").optString("origin"))

        // Updating c1 replaces its query with the new category payload.
        library.category("dentist", "Zahnarzt")
        val afterUpdate = db.json(key).getJSONArray("items")
        val updatedC1 =
            (0 until afterUpdate.length()).map { afterUpdate.getJSONObject(it) }.single { it.getString("id") == "c1" }
        assertEquals("Zahnarzt", updatedC1.getString("label"))
        assertFalse(updatedC1.has("query"))

        // Reloading after another edit picks up the replacement record.
        val replacement =
            JSONObject()
                .put("id", "p1")
                .put("k", "p")
                .put("t", 500L)
                .put("s", 1.0)
                .put(
                    "p",
                    JSONObject()
                        .put("title", "Basel")
                        .put("origin", "kante")
                        .put("kind", "station")
                        .put("sub", "")
                        .put("ll", JSONArray(listOf(7.59, 47.56))),
                )
        db[key] = JSONObject().put("v", 1).put("items", JSONArray(listOf(replacement))).toString()
        library.load()
        library.category("cafe", "Cafe")
        val afterReload = db.json(key).getJSONArray("items")
        val reloadedIds = (0 until afterReload.length()).map { afterReload.getJSONObject(it).getString("id") }.toSet()
        assertEquals(2, reloadedIds.size)
        assertTrue("p1" in reloadedIds)
        assertFalse("c1" in reloadedIds)
        val reloadedP1 =
            (0 until afterReload.length()).map { afterReload.getJSONObject(it) }.single { it.getString("id") == "p1" }
        assertEquals("Basel", reloadedP1.getJSONObject("p").getString("title"))
        assertEquals("kante", reloadedP1.getJSONObject("p").getString("origin"))
    }

    @Test
    fun whatIsNoRecordIsDiscardedAndBlocksNoEdit() {
        val db = NativeStorage(app)
        val saved = "saved-places-v1"
        val library = Library(db)
        for (raw in
            listOf(
                "",
                "{",
                """{"items":[]}""",
                """{"v":2,"items":[]}""",
                """{"v":1,"items":[{"k":"c","id":"one","key":"wc","label":"Toilets","s":"NaN","t":1}]}""",
                """{"v":1,"items":[{"id":"a","t":1,"role":"home","p":{"title":"Bern","ll":[7.44,46.95]}}]}""",
            )) {
            db[key] = raw
            db[saved] = raw
            library.load()
            assertTrue(library.places.isEmpty() && library.recents.isEmpty())
            library.category("wc", "Public toilets")
            assertTrue(library.savePlace(place("Bern"), "home"))
            val restarted = Library(NativeStorage(app)).apply { load() }
            assertEquals("wc", restarted.recents.single().category)
            assertEquals("Bern", restarted.places.single().place.name)
        }
        val prefs = app.getSharedPreferences("santiago.shared", Context.MODE_PRIVATE)
        prefs.edit().putInt(key, 42).putInt(saved, 42).commit()
        library.load()
        assertTrue(library.places.isEmpty() && library.recents.isEmpty())
        assertTrue(library.savePlace(place("Bern"), "home"))
        library.clear()
        assertNull(db[key])
        library.category("water", "Water")
        assertEquals("water", library.recents.single().category)
    }

    @Test
    fun anUnavailableRuleCannotReplaceValidFiles() {
        val db = NativeStorage(app)
        val library = Library(db) { true }
        library.category("wc", "Public toilets")
        assertTrue(library.savePlace(place("Home"), "home"))
        val before = db[key]
        val saved = db["saved-places-v1"]
        val door = Rules.forTests
        try {
            Rules.forTests = { "truncated" }
            library.load()
            library.category("water", "Water")
            library.removePlace(library.places.single().id)
            assertEquals(before, db[key])
            assertEquals(saved, db["saved-places-v1"])
            assertEquals("wc", library.recents.single().category)
        } finally {
            Rules.forTests = door
        }
        library.category("water", "Water")
        assertEquals(2, library.recents.size)
    }

    @Test
    fun optingOutBlocksRecordingAndUndoButLeavesSavedPlacesAndClearAvailable() {
        val db = NativeStorage(app)
        var enabled = true
        val library = Library(db) { enabled }
        library.category("wc", "Public toilets")
        library.category("water", "Water")
        library.forget(library.recents.first().id)
        enabled = false
        val before = db[key]
        assertFalse(library.undoForget())
        library.category("cafe", "Cafe")
        library.remember(place("Private"))
        assertEquals(before, db[key])
        assertTrue(library.savePlace(place("Home"), "home"))
        library.clear()
        val after = Library(db).apply { load() }
        assertNull(db[key])
        assertTrue(after.recents.isEmpty())
        assertEquals("Home", after.places.single().label)
    }

    @Test
    fun repeatedEditsAfterReloadDoNotRestoreClearedData() {
        val db = NativeStorage(app)
        val initial = Library(db)
        repeat(40) { initial.category("key$it", "Category $it") }
        val loaded = Library(db).apply { load() }
        loaded.category("wc", "Public toilets")
        assertEquals("wc", db.json(key).getJSONArray("items").getJSONObject(0).getString("key"))
        loaded.clear()
        assertNull(db[key])
        loaded.category("water", "Drinking water")
        val after = Library(db).apply { load() }
        assertEquals("water", after.recents.single().category)
        after.clear()
        assertNull(db[key])
    }

    @Test
    fun dedupMax40RankingPrivacyForgetAndClear() {
        val db = NativeStorage(app)
        val now = System.currentTimeMillis()
        val seeded = JSONArray()
        // 7 recent entries (will join the newly tapped entry in the newest 8).
        for (i in 1..7) {
            seeded.put(
                JSONObject()
                    .put("id", "new$i")
                    .put("k", "c")
                    .put("t", now - i * 1_000L)
                    .put("s", 0.01)
                    .put("key", "new$i")
                    .put("label", "New $i"),
            )
        }
        // 32 older high-score entries that should stay in the ranked 32.
        for (i in 1..32) {
            seeded.put(
                JSONObject()
                    .put("id", "top$i")
                    .put("k", "c")
                    .put("t", now - 86_400_000L - i * 1_000L)
                    .put("s", 10.0)
                    .put("key", "top$i")
                    .put("label", "Top $i"),
            )
        }
        // 1 weak older entry that should be evicted when a 41st is added.
        seeded.put(
            JSONObject()
                .put("id", "drop")
                .put("k", "c")
                .put("t", now - 2_000_000L)
                .put("s", 0.01)
                .put("key", "drop")
                .put("label", "Drop"),
        )
        db[key] = JSONObject().put("v", 1).put("items", seeded).toString()

        val library = Library(db).apply { load() }
        // Privacy: coordinates and identical origin/destination are never stored.
        val coordPlace = place(name = "Dropped pin", kind = PlaceKind.PLACE_KIND_COORD)
        val poi = place(name = "Station", id = "st:1")
        library.remember(coordPlace)
        library.remember(poi, coordPlace)
        library.remember(poi, poi)
        assertEquals(40, library.recents.size)
        assertTrue(library.recents.any { it.id == "drop" })

        // Adding a 41st entry evicts "drop", keeping the 8 newest and 32 highest-weighted.
        library.category("fresh", "Fresh")
        assertEquals(40, library.recents.size)
        assertFalse(library.recents.any { it.id == "drop" })
        assertTrue(library.recents.any { it.id == "new7" })
        assertEquals(40, db.json(key).getJSONArray("items").length())

        // Re-tapping an existing category >= 15 min old keeps its id and bumps score by 1.0.
        val beforeTop1 = library.recents.single { it.id == "top1" }
        library.category("top1", "Top 1 updated")
        assertEquals(40, library.recents.size)
        val afterTop1 = library.recents.single { it.id == "top1" }
        assertTrue(afterTop1.score > beforeTop1.weight(afterTop1.time) + 0.99)
        assertEquals("Top 1 updated", afterTop1.label)

        // Forget missing is a no-op; forget existing removes synchronously; clear removes key.
        val snapshot = db[key]
        library.forget("does-not-exist")
        assertEquals(snapshot, db[key])
        library.forget("top1")
        assertEquals(39, library.recents.size)
        assertEquals(39, db.json(key).getJSONArray("items").length())
        library.clear()
        assertTrue(library.recents.isEmpty())
        assertNull(db[key])

        // Forgetting the sole remaining entry also sets storage to null.
        library.category("only", "Only")
        val onlyId = library.recents.single().id
        library.forget(onlyId)
        assertTrue(library.recents.isEmpty())
        assertNull(db[key])
    }
}
