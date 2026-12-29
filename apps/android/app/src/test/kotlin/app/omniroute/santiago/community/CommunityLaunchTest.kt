package app.omniroute.santiago.community

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class CommunityLaunchTest {
    @Test
    fun `the language courses request is taken once`() {
        CommunityLaunch.clear()
        assertFalse(CommunityLaunch.takeLanguageCourses())
        CommunityLaunch.openLanguageCourses()
        assertTrue(CommunityLaunch.takeLanguageCourses())
        assertFalse(CommunityLaunch.takeLanguageCourses())
        CommunityLaunch.openLanguageCourses()
        CommunityLaunch.clear()
        assertFalse(CommunityLaunch.takeLanguageCourses())
    }

    @Test
    fun `the category shows language courses without saving them`() {
        val saved = EventFilters(women = true)
        assertTrue(effectiveFilters(saved, languageCategory = true, query = "").languageCourses)
        assertTrue(effectiveFilters(saved, languageCategory = false, query = "Deutschkurs").languageCourses)
        assertEquals(saved, effectiveFilters(saved, languageCategory = false, query = "Bern"))
    }

    @Test
    fun `a switch changed in the category keeps the saved choice and the category`() {
        val saved = EventFilters()
        val shown = effectiveFilters(saved, true, "")
        val (save, stays) = changeWhileCategory(saved, shown.copy(newcomer = true), languageCategory = true)
        assertEquals(EventFilters(newcomer = true), save)
        assertTrue(stays)
    }

    @Test
    fun `taking the language chip off leaves the category`() {
        val saved = EventFilters(lowVision = true)
        val (save, stays) =
            changeWhileCategory(saved, effectiveFilters(saved, true, "").copy(languageCourses = false), true)
        assertEquals(saved, save)
        assertFalse(stays)
    }

    @Test
    fun `outside the category a change is saved as it is`() {
        val next = EventFilters(languageCourses = true, freeFood = true)
        assertEquals(next to false, changeWhileCategory(EventFilters(), next, languageCategory = false))
    }

    @Test
    fun `with the category the events sheet lists every language course`() {
        val now = parseThrough("2026-12-16T12:00:00+01:00")!!
        val all =
            parseEvents(
                eventsFile(
                    eventJson("lang", "language", "German conversation café", tags = listOf("language", "newcomers")),
                    eventJson("plain", "kids", "Story hour", tags = listOf("families")),
                ),
            )
        val shown = EventRules.visible(all, effectiveFilters(EventFilters(), true, ""), now).map { it.id }
        assertEquals(listOf("lang"), shown)
        assertEquals(
            listOf("plain"),
            EventRules.visible(all, effectiveFilters(EventFilters(), false, ""), now).map { it.id },
        )
    }
}
