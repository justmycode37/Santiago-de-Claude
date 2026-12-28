package app.omniroute.santiago.community

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class EventRulesTest {
    private val now = parseThrough("2026-12-16T12:00:00+01:00")!!

    private fun events(): List<CommunityEvent> =
        parseEvents(
            eventsFile(
                eventJson("lang", "language", "German conversation café", tags = listOf("language", "newcomers")),
                eventJson("food", "food", "Free dinner", tags = listOf("free-food")),
                eventJson(
                    "old",
                    "community",
                    "Advent gathering",
                    tags = listOf("blind-low-vision"),
                    through = "2026-12-10T23:59:59+01:00",
                ),
                eventJson(
                    "new",
                    "community",
                    "Clay workshop",
                    tags = listOf("blind-low-vision"),
                    through = "2026-12-20T23:59:59+01:00",
                ),
                eventJson("sport", "sport", "Wheelchair basketball", tags = listOf("adaptive-sport")),
                eventJson("plain", "kids", "Story hour", tags = listOf("families")),
            ),
        )

    @Test
    fun `an event is on until its end`() {
        val all = events().associateBy { it.id }
        assertFalse(EventRules.matches(all.getValue("old"), emptyList(), now))
        assertTrue(EventRules.matches(all.getValue("new"), emptyList(), now))
        assertTrue(EventRules.matches(all.getValue("lang"), emptyList(), now))
    }

    @Test
    fun `with no switch on every event but those for newcomers shows`() {
        val shown = EventRules.visible(events(), EventFilters(), now).map { it.id }
        assertEquals(listOf("food", "new", "sport", "plain"), shown)
    }

    @Test
    fun `new to Switzerland brings the language courses and their newcomer tags in, and only those`() {
        val shown = EventRules.visible(events(), EventFilters(newcomer = true), now).map { it.id }
        assertEquals(listOf("lang"), shown)
    }

    @Test
    fun `each switch picks the events with its tags`() {
        assertEquals(listOf("new"), EventRules.visible(events(), EventFilters(lowVision = true), now).map { it.id })
        assertEquals(listOf("food"), EventRules.visible(events(), EventFilters(freeFood = true), now).map { it.id })
        assertEquals(
            listOf("sport"),
            EventRules.visible(events(), EventFilters(adaptiveSport = true), now).map { it.id },
        )
        assertEquals(
            listOf("food", "sport"),
            EventRules.visible(events(), EventFilters(freeFood = true, adaptiveSport = true), now).map { it.id },
        )
        assertEquals(emptyList<String>(), EventRules.visible(events(), EventFilters(women = true), now).map { it.id })
    }

    @Test
    fun `language courses show whatever the switches say`() {
        val filters = EventFilters(languageCourses = true, lowVision = true)
        assertEquals(listOf("lang"), EventRules.visible(events(), filters, now).map { it.id })
    }

    @Test
    fun `kind filters narrow the events for you`() {
        val shown = EventRules.visible(events(), EventFilters(kinds = setOf("community", "kids")), now).map { it.id }
        assertEquals(listOf("new", "plain"), shown)
    }

    @Test
    fun `short dates lose the current year only`() {
        assertEquals("21 Nov · 13:00", EventRules.shortWhen("21 Nov 2026 · 13:00", 2026))
        assertEquals("21 Nov 2026 · 13:00", EventRules.shortWhen("21 Nov 2026 · 13:00", 2025))
        assertEquals("30 Dec 2026 – 2 Jan 2027", EventRules.shortWhen("30 Dec 2026 – 2 Jan 2027", 2026))
        assertEquals("Tuesdays, 09:30–11:30", EventRules.shortWhen("Tuesdays, 09:30–11:30", 2026))
        assertEquals("1. Dez · 14 Uhr", EventRules.shortWhen("1. Dez 2026 · 14 Uhr", 2026))
    }

    @Test
    fun `search finds words in any order and ignores accents and case`() {
        val all = events()
        assertEquals(listOf("lang"), EventRules.search(all, "CAFE german").map { it.id })
        assertEquals(listOf("food"), EventRules.search(all, "dinner").map { it.id })
        assertEquals(listOf("food"), EventRules.search(all, "community meal").map { it.id })
        assertEquals(all.size, EventRules.search(all, "  ").size)
    }

    @Test
    fun `a language course word in German finds the courses`() {
        val all = events()
        assertTrue(EventRules.isLanguageQuery("Deutschkurs"))
        assertTrue(EventRules.isLanguageQuery("language courses"))
        assertFalse(EventRules.isLanguageQuery("dinner"))
        assertEquals(listOf("lang"), EventRules.search(all, "deutschkurs").map { it.id })
    }

    @Test
    fun `support programmes and exact venues come first`() {
        val list =
            parseEvents(
                eventsFile(
                    eventJson("b", tags = listOf("families")),
                    eventJson("a", tags = listOf("newcomers")),
                    eventJson("c", tags = listOf("newcomers")) { put("areaOnly", true) },
                ),
            )
        assertEquals(listOf("a", "c", "b"), list.sortedWith(EventRules.priority).map { it.id })
    }

    @Test
    fun `events at one door are listed soonest end first`() {
        val list =
            parseEvents(
                eventsFile(
                    eventJson("late", through = "2026-12-30T23:59:59+01:00"),
                    eventJson("early", through = "2026-12-18T23:59:59+01:00"),
                    eventJson("open"),
                    eventJson("elsewhere", lon = 7.4),
                ),
            )
        assertEquals(listOf("early", "late", "open"), EventRules.atPin(list, list[0]).map { it.id })
    }

    @Test
    fun `distances are rounded for reading`() {
        assertEquals("<50 m", distanceText(20.0))
        assertEquals("350 m", distanceText(347.0))
        assertEquals("3.4 km", distanceText(3_412.0))
        assertEquals("27 km", distanceText(27_200.0))
    }

    @Test
    fun `haversine matches known distances`() {
        // Bern Bahnhof to Zürich HB is about 95 km as the crow flies
        val m = metersBetween(46.9489, 7.4391, 47.3779, 8.5403)
        assertTrue("was $m", m in 90_000.0..100_000.0)
    }
}
