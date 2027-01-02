package app.omniroute.santiago.storage

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.community.CommunityEngine
import app.omniroute.santiago.community.CommunitySettings
import app.omniroute.santiago.community.EventFilters
import app.omniroute.santiago.community.PrefsValues
import app.omniroute.santiago.community.communityGroupKeys
import app.omniroute.santiago.community.communityLayersFlow
import app.omniroute.santiago.hiking.FileHikeStore
import app.omniroute.santiago.journeys.T
import app.omniroute.santiago.journeys.hearing
import app.omniroute.santiago.journeys.plan
import app.omniroute.santiago.journeys.ride
import app.omniroute.santiago.journeys.trip
import app.omniroute.santiago.journeys.walk
import app.omniroute.santiago.kante.KanteException
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.now.NowAnswer
import app.omniroute.santiago.now.NowQuery
import app.omniroute.santiago.now.departureJourney
import app.omniroute.santiago.now.refreshSaved
import app.omniroute.santiago.sharing.SharedTrip
import app.omniroute.santiago.sharing.bookmarkFor
import app.omniroute.santiago.sharing.json
import app.omniroute.santiago.sharing.viaOf
import app.omniroute.santiago.sports.Sport
import app.omniroute.santiago.sports.SportsStore
import java.io.File
import kante.v1.JourneySaid
import kante.v1.Place
import kante.v1.PlanOptions
import kante.v1.PlanResponse
import kante.v1.Trip
import kante.v1.WalkKind
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class SettingsLibraryTest {
    @get:org.junit.Rule val rules = SharedRules.use()

    private val app: Context
        get() = ApplicationProvider.getApplicationContext()

    private val places =
        """{"v":1,"items":[{"id":"h1","role":"home","t":1,"p":{"title":"Home","sub":"","kind":"station","origin":"kante","ll":[7.44,46.95]}}]}"""

    @Test
    fun resetKeepsLibraryLanguageIntroAndAddonsButClearsSettings() {
        val db = NativeStorage(app)
        db["saved-places-v1"] = places
        db["onboarding"] = "done"
        db["app-language"] = "de"
        db["theme"] = "dark"
        db["timeMode"] = "arr"
        db["app-extensions"] = """{"v":1,"on":{"ski":true}}"""
        db["app-settings"] = Preferences(wheelchair = true, walkKmh = 3.0).encode().toString()
        val settings = Settings(db).apply { load() }
        assertTrue(settings.prefs.wheelchair)
        settings.reset()
        assertEquals(Preferences(), settings.prefs)
        assertEquals(places, db["saved-places-v1"])
        assertEquals("done", db["onboarding"])
        assertEquals("de", db["app-language"])
        assertNull(db["theme"])
        assertNull(db["timeMode"])
        val reloaded = Settings(db).apply { load() }
        assertTrue(reloaded.onboarded)
        assertEquals(mapOf("ski" to true), reloaded.addons)
        assertEquals(Preferences(), reloaded.prefs)
        assertEquals(1, Library(db).apply { load() }.places.size)
    }

    @Test
    fun resetPreservesTheSearchOptOutAndNeverEnablesTrackingFromMalformedValues() {
        val db = NativeStorage(app)
        db["app-settings"] = """{"searchHistory":"false","fareTracking":"true","alightBuzz":false}"""
        db["theme"] = "unrecognized"
        val settings = Settings(db).apply { load() }
        assertFalse(settings.prefs.searchHistory)
        assertFalse(settings.prefs.fareTracking)
        assertFalse(settings.prefs.alightBuzz)
        assertEquals("system", settings.theme)
        settings.update(settings.prefs.copy(fareTracking = true, women = true))
        settings.reset()
        assertEquals(Preferences(searchHistory = false), Settings(db).apply { load() }.prefs)
        settings.update(settings.prefs.copy(searchHistory = true))
        assertTrue(Settings(db).apply { load() }.prefs.searchHistory)
    }

    @Test
    fun onlyCompletingIntroMarksItFinishedAndKeepsExistingChoices() {
        val db = NativeStorage(app)
        db["onboarding"] = "started"
        db["lastLocation"] = "[7.44,46.95]"
        assertFalse(Settings(db).apply { load() }.onboarded)
        db["onboarding"] = null
        val settings = Settings(db).apply { load() }
        assertFalse(settings.onboarded)
        settings.chooseLanguage("it")
        settings.addon("ski", true)
        settings.addon("events", false)
        settings.completeIntro()
        val reloaded = Settings(NativeStorage(app)).apply { load() }
        assertTrue(reloaded.onboarded)
        assertEquals("it", reloaded.language)
        assertEquals(mapOf("ski" to true, "events" to false), reloaded.addons)
    }

    private fun kept(from: String, to: String, at: Int, rides: String) =
        SharedTrip(
            Place.newBuilder().setName(from).setPos(coord(46.95, 7.44)).build(),
            Place.newBuilder().setName(to).setPos(coord(47.13, 7.24)).build(),
            at,
            rides,
        )

    @Test
    fun unreadableJourneysStayHiddenAndSurviveAnUnrelatedEdit() {
        val db = NativeStorage(app)
        val now = (System.currentTimeMillis() / 1000).toInt()
        val trip = kept("Bern", "Biel", now + 60, "st:1|${now + 60}|st:2|IC1")
        fun entry(id: String, j: JSONObject) =
            JSONObject()
                .put("id", id)
                .put("t", System.currentTimeMillis())
                .put("j", j)
                .put("dep", now + 60)
                .put("arr", now + 3600)
        val old = trip.json().put("rides", "1.TA.91-8-B-j26-1.1.H|2026-12-28|3|5")
        val items = listOf(entry("old", old), entry("other", JSONObject().put("format", 9)), entry("new", trip.json()))
        db["saved-journeys-v1"] = JSONObject().put("v", 1).put("items", org.json.JSONArray(items)).toString()
        val library = Library(db).apply { load() }
        assertEquals(listOf("new"), library.trips.map { it.id })
        assertEquals(trip, library.trips.single().trip)
        // Seen again under a new timetable: the same entry, by its new name.
        val moved = trip.copy(rides = "st:1|${now + 180}|st:2|IC1")
        // (opened by a link, whose places the engine has described)
        val opened = trip.copy(from = trip.from.toBuilder().setDetail("Bern").build())
        library.renewTrip(opened, moved, now + 180, now + 3700)
        assertEquals(moved, Library(db).apply { load() }.trips.single().trip)
        assertEquals(3, db.json("saved-journeys-v1").getJSONArray("items").length())
        assertNull(library.findTrip(trip))
    }

    @Test
    fun savedTripDeduplicationUsesTheActualDestinationAndKeepsTheFirstCurrentCopy() {
        val db = NativeStorage(app)
        val now = (System.currentTimeMillis() / 1000).toInt()
        val original = kept("Bern", "Biel", now, "st:1|100|st:2|IC1")
        val trip = original.copy(to = original.to.toBuilder().setId("st:2").build())
        fun row(id: String) =
            JSONObject()
                .put("id", id)
                .put("t", System.currentTimeMillis())
                .put("j", trip.json())
                .put("dep", now)
                .put("arr", now + 60)
        val rows = org.json.JSONArray().put(row("obsolete").apply { remove("t") }).put(row("first")).put(row("second"))
        db["saved-journeys-v1"] = JSONObject().put("v", 1).put("items", rows).toString()
        val library = Library(db).apply { load() }
        assertEquals("first", library.trips.single().id)
        assertFalse(library.saveTrip(trip, now, now + 60))
        val moved = trip.copy(to = trip.to.toBuilder().setPos(coord(47.2, 7.1)).build())
        assertNull(library.findTrip(moved))
        assertTrue(library.saveTrip(moved, now, now + 60))
        library.renewTrip(trip, moved, now, now + 60)
        assertEquals("first", library.findTrip(trip)?.id)
        assertEquals(2, Library(db).apply { load() }.trips.size)
    }

    @Test
    fun savedJourneysKeepEveryViaAndItsStayWhenTheRideChanges() {
        val now = (System.currentTimeMillis() / 1000).toInt()
        val db = NativeStorage(app)
        val first = viaOf(Place.newBuilder().setName("Park").setPos(coord(47.0, 7.36)).build(), 60)
        val station = Place.newBuilder().setId("st:3").setName("Station").setPos(coord(47.05, 7.3)).build()
        val second = viaOf(station, 300)
        val direct = kept("Bern", "Biel", now, "st:1|${now + 60}|st:2|IC1")
        val trip = direct.copy(vias = listOf(first, second), arriveBy = true)
        val library = Library(db)
        assertTrue(library.saveTrip(trip, now, now + 2400))
        library.load()
        val saved = requireNotNull(library.findTrip(trip))
        assertEquals(trip, saved.trip)
        assertNull(library.findTrip(trip.copy(vias = listOf(first))))
        assertNull(library.findTrip(trip.copy(vias = listOf(second, first))))
        assertNull(library.findTrip(trip.copy(vias = listOf(first, viaOf(station, 600)))))
        val pin = station.toBuilder().clearId().build()
        assertNull(library.findTrip(trip.copy(vias = listOf(first, viaOf(pin, 300)))))
        val relocated = station.toBuilder().setPos(coord(47.06, 7.31)).build()
        assertEquals(saved, library.findTrip(trip.copy(vias = listOf(first, viaOf(relocated, 300)))))

        assertTrue(library.saveTrip(direct, now, now + 2400))
        val moved = trip.copy(rides = "st:1|${now + 180}|st:2|IC1")
        library.renewTrip(trip, moved, now + 180, now + 2600)
        val reloaded = Library(NativeStorage(app)).apply { load() }
        assertEquals(saved.id, reloaded.findTrip(moved)?.id)
        assertEquals(moved, reloaded.findTrip(moved)?.trip)
        assertEquals(direct, reloaded.findTrip(direct)?.trip)
    }

    @Test
    fun removingOneTripNeverDropsAHiddenBookmarkOrItsCard() = runBlocking {
        val now = (System.currentTimeMillis() / 1000).toInt()
        val db = NativeStorage(app)
        val library = Library(db)
        val record = kept("Bern", "Biel", now, "st:1|100|st:2|IC1")
        assertTrue(library.saveTrip(record, now, now + 1200, trip("one", ride("train", 60, 1200))))
        val saved = library.trips.single()
        val door = checkNotNull(Rules.forTests)
        for (broken in listOf(false, true)) {
            val later = now + 259200
            val other = kept("Bern", "Basel", later, "st:1|$later|st:3|IC3")
            assertTrue(library.saveTrip(other, later, later + 1200))
            val laterId = library.trips.last().id
            if (broken) {
                val before = db["saved-journeys-v1"]
                try {
                    Rules.forTests = { "truncated" }
                    library.refreshTrips((now + 172800L) * 1000)
                    library.removeTrip(laterId)
                    assertEquals(2, library.trips.size)
                    assertEquals(before, db["saved-journeys-v1"])
                } finally {
                    Rules.forTests = door
                }
            }
            library.refreshTrips((now + 172800L) * 1000)
            assertEquals(laterId, library.trips.single().id)
            library.removeTrip(laterId)
            assertTrue(library.trips.isEmpty())
            library.load()
            assertEquals(saved.id, library.trips.single().id)
            assertNotNull(library.card(saved))
        }
    }

    @Test
    fun correctingTheClockRestoresTheOfflineCardAsWellAsTheBookmark() = runBlocking {
        val now = (System.currentTimeMillis() / 1000).toInt()
        val library = Library(NativeStorage(app))
        val record = kept("Bern", "Biel", now, "st:1|100|st:2|IC1")
        assertTrue(library.saveTrip(record, now, now + 1200, trip("one", ride("train", 60, 1200))))
        val saved = library.trips.single()
        library.refreshTrips((now + 172800L) * 1000)
        assertTrue(library.trips.isEmpty())
        library.refreshTrips(now * 1000L)
        assertEquals(saved.id, library.trips.single().id)
        assertNotNull(library.card(saved))
    }

    @Test
    fun aLateReplyCannotRestoreADeletedCardOrReplaceANewSave() = runBlocking {
        val now = (System.currentTimeMillis() / 1000).toInt()
        val db = NativeStorage(app)
        val library = Library(db)
        val record = kept("Bern", "Biel", now, "st:1|${now + 60}|st:2|IC1")
        val transfer = walk(600, 150) { setGeometry("private walk geometry") }
        fun journey(id: String) = trip("one", ride(id, 60, 600), transfer, ride("bus", 900, 1200))
        assertTrue(library.saveTrip(record, now, now + 1200, journey("original-id")))
        val old = library.trips.single()
        val card = requireNotNull(Library(NativeStorage(app)).card(old))
        assertEquals(150, card.journey.plan.getLegs(1).walk.durationS)
        assertTrue(card.journey.getLegs(1).walk.geometry.isEmpty())
        assertFalse(db["saved-journeys-v1"].orEmpty().contains("original-id"))
        assertEquals(record, old.trip)
        library.removeTrip(old.id)
        assertTrue(library.saveTrip(record, now, now + 1200, journey("new-id")))
        library.updateCard(old, card)
        assertNull(library.card(old))
        val replacement = requireNotNull(library.card(library.trips.single()))
        assertEquals("new-id", replacement.journey.getLegs(0).ride.tripId)
        val moved = record.copy(rides = "st:1|${now + 180}|st:2|IC1")
        val before = library.trips.single()
        library.renewTrip(record, moved, now + 120, now + 1320, journey("renamed"))
        library.updateCard(before, replacement)
        library.updateCard(before, null)
        val renewed = requireNotNull(library.card(library.trips.single()))
        assertEquals("renamed", renewed.journey.getLegs(0).ride.tripId)
        assertNull(library.card(before))
    }

    @Test
    fun onlyAConfirmedMissRemovesTheCardAndTheWrittenBookmarkSurvives() = runBlocking {
        val now = (System.currentTimeMillis() / 1000).toInt()
        val library = Library(NativeStorage(app))
        val record = kept("Bern", "Biel", now, "st:1|${now + 60}|st:2|IC1")
        assertTrue(library.saveTrip(record, now, now + 1200, trip("one", ride("old", 60, 1200))))
        val saved = library.trips.single()
        val query = NowQuery(record.from, record.to, PlanOptions.getDefaultInstance(), false, saved = record)
        suspend fun poll(plan: NowAnswer?) {
            val card = requireNotNull(library.card(saved))
            val reply = query.refreshSaved(card, now, { throw KanteException(5, "unknown") }) { plan }
            reply.persist(library, saved, card)
        }
        poll(null)
        assertNotNull(library.card(saved))
        poll(NowAnswer(query, PlanResponse.getDefaultInstance(), false, 0))
        val reopened = Library(NativeStorage(app)).apply { load() }
        assertEquals(saved.id, reopened.findTrip(record)?.id)
        assertNull(reopened.card(saved))
    }

    @Test
    fun aStationBookmarkCountsDownToLiveBoardingAndKeepsTheWalksForRefresh() = runBlocking {
        val now = (System.currentTimeMillis() / 1000).toInt()
        val library = Library(NativeStorage(app))
        val gps = kept("Your location", "Biel", now, "st:1|${now + 600}|st:2|IC1")
        val start = now - T
        val access = walk(start, 480, WalkKind.WALK_KIND_ACCESS)
        val first =
            ride("train", start + 600, start + 1200) {
                setFrom(from.toBuilder().setQuay(from.quay.toBuilder().setStationId("st:1").setPos(coord(46.96, 7.44))))
            }
        val transfer = walk(start + 1200, 120)
        val journey = trip("one", access, first, transfer, ride("bus", start + 1500, start + 1800))
        val bookmark = requireNotNull(bookmarkFor(gps, journey))
        assertTrue(library.saveTrip(bookmark.trip, bookmark.dep, bookmark.arr, journey))
        val saved = library.trips.single()
        val card = requireNotNull(library.card(saved))
        val train = card.journey.getLegs(1).ride
        val late =
            Trip.newBuilder()
                .setTripId(train.tripId)
                .setServiceDate(train.serviceDate)
                .addCalls(train.from.toBuilder().setDep(now + 900).setLive(true))
                .addCalls(train.to)
                .build()
        val words = JourneySaid.newBuilder().setLeave(now + 300).setArrive(now + 2400).build()
        val updated = card.journey.hearing(late, said = words, at = now * 1000L)
        library.updateCard(saved, card.copy(journey = updated))
        val extended = library.trips.single()
        assertEquals(saved.copy(arr = now + 2400), extended)
        val current = requireNotNull(library.card(extended))
        assertEquals(now + 900, current.departureJourney().dep)
        assertTrue(current.departureJourney().getLegs(0).hasRide())
        assertEquals(480, current.journey.plan.getLegs(0).walk.durationS)
        assertEquals(120, current.journey.plan.getLegs(2).walk.durationS)
        library.removeTrip(saved.id)
        val pin = kept("Dropped pin", "Biel", now, requireNotNull(gps.rides))
        assertTrue(library.saveTrip(pin, journey.dep, journey.arr, journey))
        val explicit = requireNotNull(library.card(library.trips.single()))
        assertSame(explicit.journey, explicit.departureJourney())
    }

    @Test
    fun aDelayedJourneyExtendsItsExpiryWithoutChangingWhatWasBooked() {
        val db = NativeStorage(app)
        val now = (System.currentTimeMillis() / 1000).toInt()
        val library = Library(db).apply { load() }
        val journey = kept("Bern", "Biel", now + 60, "st:1|${now + 60}|st:2|IC1")
        val arrival = now + 2400
        assertTrue(library.saveTrip(journey, now + 90, arrival))
        val entry = requireNotNull(library.findTrip(journey))
        library.extendTrip("not-this-journey", arrival + 7200)
        assertEquals(entry, library.findTrip(journey))
        library.extendTrip(entry.id, arrival + 3000)
        library.extendTrip(entry.id, arrival + 60)
        val reloaded = Library(db)
        reloaded.refreshTrips((arrival + 7200L) * 1000)
        assertEquals(entry.copy(arr = arrival + 3000), reloaded.findTrip(journey))
        reloaded.refreshTrips((arrival + 10200L) * 1000)
        assertNull(reloaded.findTrip(journey))
        reloaded.extendTrip(entry.id, arrival + 6000)
        assertTrue(reloaded.trips.isEmpty())
    }

    @Test
    fun sportsMeasurementsAndTrackingStayInTheirOwnStore() {
        val sports = SportsStore.of(app)
        val history = """{"2026-07-01":{"down2:-10":{"s":60,"m":300,"dz":-30,"top":25}}}"""
        sports.setHistory(Sport.BIKE, history)
        sports.setBikePreset(2)
        sports.setTracking(Sport.SKI, true)
        Settings(NativeStorage(app)).apply { load() }.reset()
        val reloaded = SportsStore.of(app)
        assertEquals(history, reloaded.history(Sport.BIKE))
        assertEquals(2, reloaded.bikePreset())
        assertTrue(reloaded.tracking(Sport.SKI))
        reloaded.setHistory(Sport.BIKE, null)
        assertNull(sports.history(Sport.BIKE))
    }

    @Test
    fun oneMalformedHikeDoesNotBlockTheOthers() {
        val hikes =
            """[{"name":"Bern","stretch":"","id":"g:b1","points":[[7.4,46.9],[7.5,47.1]]},
            {"name":"Broken","stretch":"","id":"g:x","points":[[999,999]]}]"""
        File(app.filesDir, FileHikeStore.STORE_FILE_NAME).writeText(hikes)
        assertEquals(listOf("Bern"), FileHikeStore(app).load().map { it.name })
    }

    @Test
    fun communityLayersPersistAndSurviveBroadFilterUpdates() = runBlocking {
        app.getSharedPreferences(PrefsValues.FILE, Context.MODE_PRIVATE).edit().clear().commit()
        val community = CommunityEngine.of(app).settings
        community.setFilters(EventFilters(kinds = setOf("sport"), languageCourses = true))
        community.awaitPersisted()

        val db = NativeStorage(app)
        val initialHidden = communityGroupKeys() - setOf("events", "health")
        db["app-settings"] =
            Preferences(lowVision = true).encode().put("mapHidden", org.json.JSONArray(initialHidden)).toString()

        val settings =
            Settings(db, app).apply {
                load()
                applyCommunitySettings(app)
            }
        community.awaitPersisted()
        assertEquals(setOf("events", "health"), communityLayersFlow(app).value.on)
        assertEquals(
            EventFilters(lowVision = true, kinds = setOf("sport"), languageCourses = true),
            community.filters(),
        )

        // Rapid layer toggles update both observable state and the saved hidden layers in order.
        settings.toggleCommunityLayer(app, "toilets")
        settings.toggleCommunityLayer(app, "water")
        settings.toggleCommunityLayer(app, "toilets")
        settings.toggleCommunityLayer(app, "health")
        assertEquals(setOf("events", "water"), communityLayersFlow(app).value.on)

        // Updating broad event filters must not clobber layer toggles.
        settings.update(settings.prefs.copy(newcomer = true, freeFood = true))
        assertEquals(setOf("events", "water"), communityLayersFlow(app).value.on)

        val storedHidden = db.json("app-settings").getJSONArray("mapHidden")
        val hiddenSet = (0 until storedHidden.length()).mapTo(mutableSetOf()) { storedHidden.optString(it) }
        assertEquals((communityGroupKeys() - setOf("events", "water")).toSet(), hiddenSet)

        community.awaitPersisted()
        assertEquals(setOf("events", "water"), CommunitySettings(PrefsValues(app)).layers().on)
        assertEquals(
            EventFilters(
                newcomer = true,
                lowVision = true,
                freeFood = true,
                kinds = setOf("sport"),
                languageCourses = true,
            ),
            CommunitySettings(PrefsValues(app)).filters(),
        )
    }
}

class PlanningPreferencesTest {
    @get:org.junit.Rule val rules = SharedRules.use()

    @Test
    fun decodedSettingsReuseTheirRustAnswerAndNeverPlanWithoutIt() {
        val door = checkNotNull(Rules.forTests)
        val choices =
            (0 until 128).flatMap { mask ->
                fun bit(n: Int) = mask and (1 shl n) != 0
                (paces + 5.2).map { speed ->
                    Preferences(
                        walkKmh = speed,
                        stepFree = bit(0),
                        wheelchair = bit(1),
                        fewerStairs = bit(2),
                        noEscalators = bit(3),
                        avoidHills = bit(4),
                        ignoreHills = bit(5),
                        flatterChanges = bit(6),
                        extraChangeMin = if (bit(0)) 4 else 16,
                        maxWalkMin = if (bit(1)) 30 else 70,
                        modes = linkedSetOf("bus", "train"),
                    )
                }
            }
        val expected = choices.map { it.copy().options() }
        try {
            Rules.forTests = { "truncated" }
            assertThrows(IllegalStateException::class.java) { choices.first().options() }
            var reads = 0
            Rules.forTests = {
                reads++
                door(it)
            }
            repeat(2) { assertEquals(expected, choices.map { it.options() }) }
            assertEquals(choices.size, reads)
        } finally {
            Rules.forTests = door
        }
    }

    @Test
    fun rawChoicesSurviveImpliedAccessibilityAndModesFollowCanonicalOrder() {
        val p =
            Preferences.read(
                JSONObject(
                    """{"walkKmh":5.2,"ignoreHills":true,"wheelchair":true,"modes":["bus","train","bus","gone"],"extraChangeMin":16,"maxWalkMin":70}""",
                ),
            )
        assertEquals(5.5, p.walkKmh, 0.001)
        assertFalse(p.stepFree || p.noEscalators || p.fewerStairs)
        assertTrue(p.needsStepFree)
        assertEquals(p, Preferences.read(p.encode()))
        val plan = p.options()
        assertEquals(listOf(1, 8, 3, 10, 11), plan.modesValueList)
        assertEquals(1.528f, plan.walkSpeed, 0.0001f)
        assertEquals(60, plan.transferMarginS)
        assertEquals(20f, plan.maxWalkMin, 0f)
        assertFalse(plan.escalators || plan.flatterChanges)
        val reset = p.copy(wheelchair = false).options()
        assertTrue(reset.escalators)
        assertEquals(0, reset.transferMarginS)
    }
}
