package app.omniroute.santiago.explore

import app.omniroute.santiago.community.EventFilters
import app.omniroute.santiago.community.parseEvents
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.places.visitIntervals
import java.io.File
import java.time.Instant
import java.time.LocalDate
import java.time.LocalDateTime
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test

class ExploreTest {
    @get:Rule val rules = SharedRules.use()

    private val files =
        generateSequence(File(".").canonicalFile) { it.parentFile }
            .map { File(it, "data/explore") }
            .first(File::isDirectory)

    private fun read(name: String) = File(files, name).readText()

    private val photos by lazy { Photos(read("photos.json")) }
    private val all = mapOf("hiking" to true, "ski" to true, "mtb" to true, "events" to true)

    private fun catalogue(addons: Map<String, Boolean> = all, free: Boolean = false) =
        Catalogue(destinations(::read, 46.948, 7.4474, addons, emptyList(), EventFilters()), photos, free)

    @Test
    fun realCataloguesKeepCoordinatesAndLinksAndOnlyCreditPackagedImages() {
        val data = catalogue()
        assertEquals(Topic.entries.toSet() - Topic.Events, data.rows.map { it.topic }.toSet())
        assertEquals(data.rows.size, data.rows.map { it.id }.distinct().size)
        for ((topic, file) in listOf(Topic.Ski to "ski.json", Topic.Bike to "mtb.json")) {
            val areas = data.list(topic, "")
            assertEquals(org.json.JSONArray(read(file)).length(), areas.size)
            val last = areas.last()
            assertFalse(last.hasDoor)
            assertTrue(last in data.list(topic, last.name))
        }
        val museum = data.list(Topic.Trips, "naturama aarau").single().place()
        assertEquals(47.39249, museum.pos.lat, 0.000001)
        assertEquals(8.05158, museum.pos.lon, 0.000001)
        assertEquals("https://www.naturama.ch/", museum.info.website)
        assertEquals("Tu-Su 10:00-17:00", museum.info.openingHours)
        assertEquals("", museum.info.wheelchair)
        assertEquals("yes", data.list(Topic.Trips, "maison gruyere").single().place().info.wheelchair)
        assertTrue(photos.credits.isNotEmpty())
        for (photo in photos.credits) {
            assertTrue(photo.page.startsWith("https://"))
            assertTrue(File(files, photo.file.removePrefix("public/explore/")).length() > 0)
        }
        assertNull(photos.pick(data.rows.first { it.name == "Naturama" }, LocalDate.of(2026, 7, 1)))
    }

    @Test
    fun eveningRollsToTomorrowThenWeekendWithoutRepeatingOrUsingDisabledAddons() {
        val data = catalogue(emptyMap())
        val monday = LocalDateTime.parse("2026-12-28T23:30")
        val cards = checkNotNull(data.ideas(monday))
        assertEquals(setOf("2026-12-29", "2027-01-02", "2027-01-03"), cards.map { it.date.toString() }.toSet())
        assertEquals(cards.size, cards.distinctBy { it.destination.id }.size)
        assertTrue(cards.all { it.destination.topic == Topic.Trips })
        assertEquals(cards, data.ideas(monday))
        val sunday = LocalDateTime.parse("2027-01-03T08:00")
        val next = checkNotNull(data.ideas(sunday))
        assertTrue(next.any { it.date == sunday.toLocalDate() })
        assertTrue(next.all { it.date <= sunday.toLocalDate().plusDays(1) })
    }

    @Test
    fun stepFreeFiltersBothTheListsAndSuggestedCards() {
        val data = catalogue(free = true)
        val cards = checkNotNull(data.ideas(LocalDateTime.parse("2026-07-08T08:00")))
        assertTrue(cards.isNotEmpty())
        assertTrue(cards.all { it.destination.facts.getBoolean("accessible") })
        assertTrue(data.list(Topic.Ski, "").isEmpty())
        assertTrue(data.list(Topic.Trips, "").all { it.wheelchair == "yes" })
        assertTrue(data.list(Topic.Hikes, "").all { it.facts.getBoolean("accessible") })
    }

    @Test
    fun onlyDatedEventsAtAnExactVenueCanPromiseAnArrivalAndKeepTheirEventPin() {
        val event =
            parseEvents(
                    """{"events":[{"id":"concert","title":"Concert","cat":"community","lat":46.95,
            "lon":7.44,"when":"28 Mar 2027 · 10:00–12:00","tags":["women"]}]}""",
                )
                .single()
        val filters = EventFilters(women = true)
        assertNull(event.copy(areaOnly = true).schedule(filters))
        assertNull(event.copy(whenText = "Thursdays, 10:00").schedule(filters))
        val rows = destinations({ "[]" }, 46.948, 7.4474, all, listOf(event), filters)
        val data = Catalogue(rows, Photos("{}"), false)
        val idea = checkNotNull(data.ideas(LocalDateTime.parse("2027-03-27T22:00"))).single()
        assertEquals("ev:concert", idea.destination.place().id)
        // 10:00 Zurich on the first summer-time day, not 10:00 using Saturday's offset.
        val at = Instant.parse("2027-03-28T08:00:00Z").epochSecond
        assertEquals(at.toInt() to true, idea.directions(at - 60))
        assertEquals(null to false, idea.directions(at + 60))
    }

    @Test
    fun unknownHoursAreDifferentFromAnExplicitClosureAndSplitVisitsKeepTheirLunchBreak() {
        val tuesday = LocalDate.of(2026, 12, 29)
        assertNull(openingIntervals("by appointment", tuesday))
        assertNull(openingIntervals("09:00-17:00", LocalDate.of(2026, 12, 26)))
        assertEquals("[]", openingIntervals("Mo 09:00-17:00", tuesday).toString())
        val spans = openingIntervals("Tu 10:00-12:00,13:30-17:00", tuesday)
        assertEquals("[[600,720],[810,1020]]", spans.toString())
        val eve = LocalDate.of(2026, 12, 24)
        assertNull(openingIntervals("Tu-Su 10:00-17:00; PH off", eve))
        assertEquals("[[600,1020]]", openingIntervals("Tu-Su,PH 10:00-17:00", eve).toString())
    }

    @Test
    fun realSeasonalHoursApplyToTheVisitDayAndNeverReplaceTheMappedHours() {
        val data = catalogue(emptyMap())
        fun today(name: String, at: String): Idea? {
            val row = data.rows.single { it.name == name }.copy(km = 10.0)
            val date = LocalDateTime.parse(at)
            val ideas = Catalogue(listOf(row), photos, false).ideas(date)
            return checkNotNull(ideas).singleOrNull { it.date == date.toLocalDate() }
        }
        val winter = "2027-01-12T09:00"
        assertNull(today("Napoleonmuseum", winter))
        assertNull(today("Museum Wolfhalden", "2027-01-10T09:00"))
        assertNull(today("Kraftwerk Höngg", winter))
        assertNull(today("Festung Fürigen", winter))
        val visit = checkNotNull(today("Sammlung Rosengart", winter))
        assertEquals(660, visit.minute)
        assertEquals(1020, visit.closes)
        assertFalse(visit.checkHours)
        assertTrue(visit.destination.place().info.openingHours.contains("Apr-Oct"))
        assertEquals(600, today("Sammlung Rosengart", "2027-07-06T09:00")?.minute)
    }

    @Test
    fun anOldSelectionCannotBypassNewFiltersOrKeepAnExpiredOffer() {
        val data = catalogue()
        val date = LocalDate.of(2026, 12, 29)
        val museum = Idea(data.list(Topic.Trips, "Naturama").single(), date, 600, true, false)
        assertNull(catalogue(free = true).current(museum, date, null))
        assertNull(data.current(museum, date, emptyList()))
        assertEquals(museum, data.current(museum, date, null))
        assertNull(
            catalogue(emptyMap()).current(museum.copy(destination = data.list(Topic.Ski, "").first()), date, null),
        )
    }

    @Test
    fun backFromADestinationRestoresTheFilteredListBeforeLeavingExplore() {
        val state = ExploreState()
        val date = LocalDate.of(2026, 12, 28)
        state.topic = Topic.Trips
        state.query = "Aarau"
        val list = state.results
        state.selection = Idea(catalogue().list(Topic.Trips, state.query).first(), date, 0, false, false)
        assertTrue(state.back())
        assertNull(state.selection)
        assertSame(list, state.results)
        assertEquals("Aarau", state.query)
        assertTrue(state.back())
        assertNull(state.topic)
        assertFalse(state.back())
    }

    @Test
    fun aBrokenFileAndRowsWithoutADoorDoNotLoseValidSights() {
        var unavailable = 0
        val data =
            destinations(
                { file ->
                    when (file) {
                        "ski.json" -> """[["area","Area",10,24,"bern"]]"""
                        "sights.json" -> """[null,["isos/1","town","Aarau","",47.39282,8.04376,0]]"""
                        else -> "broken"
                    }
                },
                46.948,
                7.4474,
                all,
                emptyList(),
                EventFilters(),
                { unavailable++ },
            )
        assertEquals(3, unavailable)
        assertEquals("sights/isos/1", data.single { it.hasDoor }.id)
        val area = data.single { !it.hasDoor }
        assertEquals("ski/area", area.id)
        assertThrows(IllegalStateException::class.java) { area.place() }
        val offers = Catalogue(listOf(area), photos, false).ideas(LocalDateTime.parse("2026-12-29T08:00"))
        assertTrue(checkNotNull(offers).isEmpty())
    }

    @Test
    fun missingRulesLeaveTheCatalogueIntactWithoutGuessingResults() {
        Rules.forTests = { null }
        val data = catalogue(emptyMap())
        assertNull(data.ideas(LocalDateTime.parse("2026-12-28T10:00")))
        assertTrue(data.rows.any { it.name == "Naturama" })
        assertTrue(data.list(Topic.Trips, "Naturama").isEmpty())
    }
}

private fun openingIntervals(hours: String, date: LocalDate): JSONArray? =
    visitIntervals(JSONObject().put("place", hours), date)?.optJSONArray("place")
