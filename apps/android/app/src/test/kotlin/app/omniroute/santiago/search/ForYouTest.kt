package app.omniroute.santiago.search

import app.omniroute.santiago.storage.folded
import org.junit.Assert.*
import org.junit.Test

class ForYouTest {
    @get:org.junit.Rule val rules = app.omniroute.santiago.kante.SharedRules.use()

    private fun category(label: String, vararg words: String) =
        Category(label, words.map(::folded), listOf("tag:" + folded(label)))

    private val bundled =
        listOf(
            category("Restaurants", "restaurant"),
            category("Cafés", "cafe"),
            category("Bars", "bar"),
            category("Bakeries", "bakery"),
            category("Supermarkets", "supermarket"),
            category("Pharmacies", "pharmacy"),
            category("Toilets", "toilet"),
            category("Cash machines", "atm"),
            category("Town halls & migration offices", "town hall", "immigration office"),
            category("Hotels", "hotel"),
            category("Museums", "museum"),
            category("Parks", "park"),
            category("Gyms", "gym"),
        )
    private val none = emptyMap<String, Boolean>()
    private val both = mapOf("events" to true, "hiking" to true)

    private fun labels(items: List<ExploreItem>) = items.map { it.label }

    @Test
    fun swissTimeIsUsedWhateverThePhonesZone() {
        // 2026-12-16 06:30 UTC is 07:30 in Zurich (winter, UTC+1); 2026-07-01 21:30 UTC is 23:30 (summer, UTC+2)
        assertEquals(7, swissHour(1_797_402_600_000L))
        assertEquals(23, swissHour(1_782_941_400_000L))
    }

    @Test
    fun theTimeOfDayOrdersThePlacesAsOnTheWeb() {
        assertEquals("cafes", timeOfDayOrder(5).first())
        assertEquals("cafes", timeOfDayOrder(9).first())
        assertEquals("restaurants", timeOfDayOrder(10).first())
        assertEquals("museums", timeOfDayOrder(14)[3])
        assertEquals("bars", timeOfDayOrder(15)[2])
        assertEquals("bars", timeOfDayOrder(21).first())
        assertEquals("atms", timeOfDayOrder(3)[3])
    }

    @Test
    fun webKeysFindTheBundledCategoriesByLabelOrWord() {
        assertEquals("Cafés", placeCategory(bundled, "cafes")?.label)
        assertEquals("Cash machines", placeCategory(bundled, "atms")?.label)
        assertEquals("Town halls & migration offices", placeCategory(bundled, "offices")?.label)
        val renamed = listOf(category("Coffee", "cafe"))
        assertEquals("Coffee", placeCategory(renamed, "cafes")?.label)
        assertNull(placeCategory(bundled, "nothing"))
    }

    @Test
    fun morningForSomeoneSettledShowsTheHoursEightAndTheRestLater() {
        val forYou = categoriesForYou(bundled, none, newcomer = false, hour = 7)
        assertEquals(
            listOf("Cafés", "Bakeries", "Supermarkets", "Restaurants", "Pharmacies", "Parks", "Hotels", "Museums"),
            labels(forYou.first),
        )
        assertTrue("Town halls & migration offices" in labels(forYou.rest))
        assertTrue("Toilets" in labels(forYou.rest))
        assertEquals(bundled.size, forYou.all.size)
        assertEquals(forYou.all.size, forYou.all.map { it.key }.distinct().size)
    }

    @Test
    fun newcomersGetLanguageCoursesAndTownHallsFirstThenHikes() {
        val forYou = categoriesForYou(bundled, both, newcomer = true, hour = 22)
        assertEquals(
            listOf("Language courses", "Town halls & migration offices", "Hikes", "Bars", "Restaurants"),
            labels(forYou.first).take(5),
        )
        assertTrue(forYou.first.take(2).all { it.newcomer })
        assertFalse("Town halls & migration offices" in labels(forYou.rest))
    }

    @Test
    fun addOnCategoriesNeedTheirAddOn() {
        val settled = categoriesForYou(bundled, both, newcomer = false, hour = 12)
        assertEquals("Hikes", settled.first.first().label)
        assertFalse("Language courses" in labels(settled.all))
        val off = categoriesForYou(bundled, none, newcomer = true, hour = 12)
        assertFalse(off.all.any { it is ExploreItem.Addon })
        assertEquals("Town halls & migration offices", off.first.first().label)
    }

    @Test
    fun typingWandernOrDeutschkursNamesTheAddOn() {
        assertEquals(HIKES, addonForText(both, "wandern"))
        assertEquals(HIKES, addonForText(both, "Randonnée"))
        assertEquals(HIKES, addonForText(both, "wande"))
        assertEquals(LANGUAGE_COURSES, addonForText(both, "Deutschkurs"))
        assertEquals(LANGUAGE_COURSES, addonForText(both, "sprachkurse in der Nähe"))
        assertEquals(LANGUAGE_COURSES, addonForText(both, "language courses"))
        assertTrue(HIKES.namedBy("Wandern"))
        assertFalse(HIKES.namedBy("wande"))
        assertTrue(LANGUAGE_COURSES.namedBy("deutschkurs"))
    }

    @Test
    fun ordinarySearchesAreLeftAlone() {
        assertNull(addonForText(both, "Bern"))
        assertNull(addonForText(both, "Bahnhofstrasse 10"))
        assertNull(addonForText(both, "wa"))
        assertNull(addonForText(mapOf("events" to true), "wandern"))
        assertNull(addonForText(mapOf("hiking" to true), "Deutschkurs"))
        assertNull(addonForText(none, "Deutschkurs"))
    }
}
