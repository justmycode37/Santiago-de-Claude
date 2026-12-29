package app.omniroute.santiago.fares

import android.content.SharedPreferences
import app.omniroute.santiago.kante.coord
import java.time.Instant
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Place
import kante.v1.PlaceKind
import kante.v1.Quay
import kante.v1.RideLeg
import kante.v1.StopCall
import kante.v1.Walk
import kante.v1.WalkKind
import kante.v1.WalkPoint
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test

class FareHistoryStoreTest {
    @get:Rule val rules = FakeRules()

    private class FakeSharedPreferences : SharedPreferences {
        val data = LinkedHashMap<String, Any?>()

        override fun getAll(): MutableMap<String, *> = LinkedHashMap(data)

        override fun getString(key: String?, defValue: String?): String? = (data[key] as? String) ?: defValue

        @Suppress("UNCHECKED_CAST")
        override fun getStringSet(key: String?, defValues: MutableSet<String>?): MutableSet<String>? =
            (data[key] as? MutableSet<String>) ?: defValues

        override fun getInt(key: String?, defValue: Int): Int = (data[key] as? Int) ?: defValue

        override fun getLong(key: String?, defValue: Long): Long = (data[key] as? Long) ?: defValue

        override fun getFloat(key: String?, defValue: Float): Float = (data[key] as? Float) ?: defValue

        override fun getBoolean(key: String?, defValue: Boolean): Boolean = (data[key] as? Boolean) ?: defValue

        override fun contains(key: String?): Boolean = data.containsKey(key)

        override fun edit(): SharedPreferences.Editor = EditorImpl()

        override fun registerOnSharedPreferenceChangeListener(
            listener: SharedPreferences.OnSharedPreferenceChangeListener?,
        ) {}

        override fun unregisterOnSharedPreferenceChangeListener(
            listener: SharedPreferences.OnSharedPreferenceChangeListener?,
        ) {}

        private inner class EditorImpl : SharedPreferences.Editor {
            private val pending = LinkedHashMap<String, Any?>()
            private var clearAll = false

            override fun putString(key: String, value: String?): SharedPreferences.Editor = apply {
                pending[key] = value
            }

            override fun putStringSet(key: String, values: MutableSet<String>?): SharedPreferences.Editor = apply {
                pending[key] = values
            }

            override fun putInt(key: String, value: Int): SharedPreferences.Editor = apply { pending[key] = value }

            override fun putLong(key: String, value: Long): SharedPreferences.Editor = apply { pending[key] = value }

            override fun putFloat(key: String, value: Float): SharedPreferences.Editor = apply { pending[key] = value }

            override fun putBoolean(key: String, value: Boolean): SharedPreferences.Editor = apply {
                pending[key] = value
            }

            override fun remove(key: String): SharedPreferences.Editor = apply { pending[key] = null }

            override fun clear(): SharedPreferences.Editor = apply { clearAll = true }

            override fun commit(): Boolean {
                if (clearAll) data.clear()
                for ((k, v) in pending) {
                    if (v == null) data.remove(k) else data[k] = v
                }
                return true
            }

            override fun apply() {
                commit()
            }
        }
    }

    private fun sampleDoorToDoorJourney(depSec: Int = 1_797_426_240, arrSec: Int = 1_797_429_600): Journey {
        val walkAccess =
            Walk.newBuilder()
                .setKind(WalkKind.WALK_KIND_ACCESS)
                .setFrom(WalkPoint.newBuilder().setName("46.94791, 7.44744").setPos(coord(46.94791, 7.44744)))
                .setTo(WalkPoint.newBuilder().setName("Bern").setPos(coord(46.94883, 7.43912)))
                .setDep(depSec - 300)
                .setArr(depSec)
                .setDurationS(300)
                .setDistanceM(380)
                .setGeometry("_wgn~Zo|m{lCfyg@oddB")
                .build()

        val ride =
            RideLeg.newBuilder()
                .setTripId("trip-ic8")
                .setServiceDate("2026-12-16")
                .setHeadsign("Romanshorn")
                .setLine(
                    Line.newBuilder()
                        .setCategory("IC")
                        .setName("IC8")
                        .setMode(Mode.MODE_RAIL)
                        .setOperator("Schweizerische Bundesbahnen SBB"),
                )
                .setFrom(
                    StopCall.newBuilder()
                        .setSeq(1)
                        .setDep(depSec + 120)
                        .setAimedDep(depSec)
                        .setLive(true)
                        .setQuay(
                            Quay.newBuilder()
                                .setStationId("st:Parentch:1:sloid:7000")
                                .setStationName("Bern")
                                .setLabel("7")
                                .setPos(coord(46.94883, 7.43912)),
                        ),
                )
                .setTo(
                    StopCall.newBuilder()
                        .setSeq(5)
                        .setArr(arrSec + 60)
                        .setAimedArr(arrSec)
                        .setLive(true)
                        .setQuay(
                            Quay.newBuilder()
                                .setStationId("st:Parentch:1:sloid:3000")
                                .setStationName("Zürich HB")
                                .setLabel("31")
                                .setPos(coord(47.37817, 8.54019)),
                        ),
                )
                .build()

        val walkEgress =
            Walk.newBuilder()
                .setKind(WalkKind.WALK_KIND_EGRESS)
                .setFrom(WalkPoint.newBuilder().setName("Zürich HB").setPos(coord(47.37817, 8.54019)))
                .setTo(WalkPoint.newBuilder().setName("Bahnhofstrasse 42").setPos(coord(47.37251, 8.53844)))
                .setDep(arrSec)
                .setArr(arrSec + 420)
                .setDurationS(420)
                .setDistanceM(500)
                .build()

        return Journey.newBuilder()
            .setId("j1")
            .setDep(depSec - 300)
            .setArr(arrSec + 420)
            .addLegs(Leg.newBuilder().setWalk(walkAccess))
            .addLegs(Leg.newBuilder().setRide(ride))
            .addLegs(Leg.newBuilder().setWalk(walkEgress))
            .build()
    }

    @Test
    fun recordTripUsesPrivateStorageNeverSavesPreciseCoordinatesOrAssumesFares() {
        val prefs = FakeSharedPreferences()
        val store = FareHistoryStore(SharedPreferencesFareStore(prefs))

        val gpsOrigin =
            Place.newBuilder()
                .setKind(PlaceKind.PLACE_KIND_COORD)
                .setName("46.94791, 7.44744")
                .setPos(coord(46.94791, 7.44744))
                .build()
        val homeAddressDest =
            Place.newBuilder()
                .setKind(PlaceKind.PLACE_KIND_ADDRESS)
                .setName("Bahnhofstrasse 42, Zürich")
                .setPos(coord(47.37251, 8.53844))
                .build()

        val journey = sampleDoorToDoorJourney()
        val outcome = recordTrip(store, journey, gpsOrigin, homeAddressDest)
        assertEquals(ConfirmOutcome.SAVED, outcome)

        val saved = store.list()
        assertEquals(1, saved.size)
        val trip = saved.single()
        assertEquals("Bern", trip.from)
        assertEquals("Zürich HB", trip.to)
        assertNull(trip.fare)
        assertNull(trip.halfFare)

        // Inspect raw stored JSON directly to prove zero precise coordinates or private addresses exist
        val rawJson = prefs.getString(TRIPS_STORAGE_KEY, "")!!
        assertTrue(rawJson.isNotEmpty())
        for (forbidden in
            listOf(
                "46.94791",
                "7.44744",
                "46.94883",
                "7.43912",
                "47.37817",
                "8.54019",
                "47.37251",
                "8.53844",
                "469479100",
                "74474400",
                "Bahnhofstrasse",
                "_wgn~Z",
                "lat",
                "lon",
            )) {
            assertFalse("Raw storage must not contain $forbidden: $rawJson", rawJson.contains(forbidden))
        }
    }

    @Test
    fun recordTripIgnoresWalkOnlyJourneysAndPreservesExistingManualFaresOnRepeatStart() {
        val store = FareHistoryStore(InMemoryFareStore())
        val walkOnly =
            Journey.newBuilder()
                .setDep(1_797_426_000)
                .setArr(1_797_426_600)
                .addLegs(
                    Leg.newBuilder()
                        .setWalk(
                            Walk.newBuilder().setKind(WalkKind.WALK_KIND_DIRECT).setDurationS(600).setDistanceM(750),
                        ),
                )
                .build()
        val a = Place.newBuilder().setKind(PlaceKind.PLACE_KIND_COORD).setPos(coord(46.94, 7.44)).build()
        val b =
            Place.newBuilder()
                .setKind(PlaceKind.PLACE_KIND_ADDRESS)
                .setName("Kramgasse 10")
                .setPos(coord(46.948, 7.45))
                .build()

        assertEquals(ConfirmOutcome.UNAVAILABLE, recordTrip(store, walkOnly, a, b))
        assertTrue(store.list().isEmpty())

        // Record transit trip, enter manual fares, then trigger recordTrip again (e.g. re-tapping Start)
        val journey = sampleDoorToDoorJourney()
        assertEquals(ConfirmOutcome.SAVED, recordTrip(store, journey, a, b))
        val id = store.list().single().id

        assertTrue(store.updateFares(id, fare = 56.0, halfFare = 28.0))
        assertEquals(56.0, store.list().single().fare!!, 0.001)
        assertEquals(28.0, store.list().single().halfFare!!, 0.001)

        // Second recordTrip must keep existing 56.0 / 28.0 instead of wiping them to null
        assertEquals(ConfirmOutcome.DUPLICATE, recordTrip(store, journey, a, b))
        assertEquals(1, store.list().size)
        assertEquals(56.0, store.list().single().fare!!, 0.001)
        assertEquals(28.0, store.list().single().halfFare!!, 0.001)
    }

    @Test
    fun supportsManualEntryDeletionClearingRouteFareHintAndRejectsCoordinateLabels() {
        val backing = InMemoryFareStore()
        val store = FareHistoryStore(backing)
        val now = Instant.parse("2026-12-16T15:00:00Z").toEpochMilli()

        // Coordinate-like station names must be rejected
        assertEquals(
            ConfirmOutcome.UNAVAILABLE,
            store.addManualTrip("46.94883, 7.43912", "Zürich HB", "2026-12-15", 56.0, 28.0, now),
        )
        assertEquals(
            ConfirmOutcome.UNAVAILABLE,
            store.addManualTrip("46°56'55\"N 7°26'20\"E", "Zürich HB", "2026-12-15", 56.0, 28.0, now),
        )

        // Valid station-pair manual entries
        assertEquals(
            ConfirmOutcome.SAVED,
            store.addManualTrip("Bern", "Zürich HB", "2026-12-10", 52.0, 26.0, now),
        )
        assertEquals(
            ConfirmOutcome.SAVED,
            store.addManualTrip("Bern", "Zürich HB", "2026-12-14", 56.0, 28.0, now),
        )
        assertEquals(2, store.list().size)

        // the last price of a way is asked with all the trips kept
        rules.answers["last-paid"] = JSONObject().put("fare", 56).put("date", "2026-12-14")
        assertEquals(RouteSavedFare(56.0, null, "2026-12-14"), store.routeFare("bern", "ZÜRICH HB", now))
        val asked = rules.asked.single().second
        assertEquals("bern", asked.getString("from"))
        assertEquals("ZÜRICH HB", asked.getString("to"))
        assertEquals(now, asked.getLong("now"))
        assertEquals(2, asked.getJSONArray("trips").length())

        // Delete one trip
        val firstId = store.list().first().id
        assertTrue(store.remove(firstId))
        assertEquals(1, store.list().size)
        assertEquals("2026-12-10", store.list().single().date)

        // Clear all trips
        assertTrue(store.clear())
        assertTrue(store.list().isEmpty())
        assertNull(backing.getString(TRIPS_STORAGE_KEY))
    }

    @Test
    fun canonicalizesLegacyOffsetTripIdsAndKeepsTheProfileAsSaid() {
        // Same instant written as +0100 vs .000Z must produce identical canonical IDs
        val legacyId =
            """["Bern","Zürich HB","2026-11-23T12:31:00+0100",[["IC 8","Bern","Zürich HB","2026-11-23T12:31:00+0100"]]]"""
        val modernId =
            """["Bern","Zürich HB","2026-11-23T11:31:00.000Z",[["IC 8","Bern","Zürich HB","2026-11-23T11:31:00.000Z"]]]"""
        assertEquals(modernId, canonicalizeSavedTripId(legacyId))

        val backing = InMemoryFareStore()
        // Legacy record without separate `departure` field gets `departure` derived from `id`
        backing.putString(
            TRIPS_STORAGE_KEY,
            JSONArray()
                .put(
                    JSONObject()
                        .put("id", legacyId)
                        .put("from", "Bern")
                        .put("to", "Zürich HB")
                        .put("date", "2026-11-23")
                        .put("fare", 56),
                )
                .toString(),
        )
        val store = FareHistoryStore(backing)
        val loaded = store.list().single()
        assertEquals(modernId, loaded.id)
        assertEquals("2026-11-23T11:31:00.000Z", loaded.departure)
        assertEquals(56.0, loaded.fare!!, 0.001)

        // The profile stays as it was said: which values count is for the rules. Of another kind they are not said.
        val said = PricingProfile(age = 12, months = 15, hasHalfFare = true, hasGA = true, saver = SaverQuotes(0.0))
        assertTrue(store.saveProfile(said))
        assertEquals(said, store.profile())
        assertTrue(store.setHalfFare(false))
        assertEquals(said.copy(hasHalfFare = false), store.profile())
        backing.putString(PROFILE_STORAGE_KEY, """{"age":"old","months":1.5,"covered":1,"allUnder25":true}""")
        assertEquals(PricingProfile(allUnder25 = true), store.profile())
        assertNull(store.profile().card)
        assertTrue(store.saveProfile(PricingProfile()))
        assertNull(backing.getString(PROFILE_STORAGE_KEY))
    }
}
