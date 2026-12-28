package app.omniroute.santiago.explore

import app.omniroute.santiago.community.EventFilters
import app.omniroute.santiago.community.parseEvents
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import java.io.File
import java.time.Instant
import java.time.LocalDate
import java.time.LocalDateTime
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
            )
        assertEquals("sights/isos/1", data.single().id)
    }

    @Test
    fun withoutTheNativeLibraryTheLocalListsStillWork() {
        Rules.forTests = { null }
        val data = catalogue(emptyMap())
        assertNull(data.ideas(LocalDateTime.parse("2026-12-28T10:00")))
        assertEquals("Naturama", data.list(Topic.Trips, "Naturama").single().name)
    }
}
