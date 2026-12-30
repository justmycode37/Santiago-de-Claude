package app.omniroute.santiago.incoming

import app.omniroute.santiago.SITE
import app.omniroute.santiago.kante.SharedRules
import java.time.LocalDate
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Rule
import org.junit.Test

class PanelLinkTest {
    @get:Rule val rules = SharedRules.use()

    @Test
    fun widgetActionsRequireExactlyThePublishedParameters() {
        assertEquals("8507000", approvedLink(SITE + "#go=board&id=8507000")?.id)
        assertEquals("home", approvedLink(SITE + "#go=home")?.kind)
        assertEquals("recent", approvedLink(SITE + "#go=recent&id=m1abc00")?.kind)
        for (bad in listOf("go=board&id=bad", "go=recent&id=a&x=1", "go=home&x=1", "go=departures&id=123")) {
            assertNull(bad, approvedLink(SITE + "#" + bad))
        }
    }

    @Test
    fun publishedPanelsOpenWithOrWithoutTheHash() {
        for ((hash, target) in
            listOf(
                "settings" to PanelLink.Settings,
                "settings/language" to PanelLink.Language,
                "settings/addons" to PanelLink.AddOns,
                "hikes" to PanelLink.Hikes,
                "hike/s%3A71852" to PanelLink.Hike("s:71852"),
                "hike/g:a_b" to PanelLink.Hike("g:a_b"),
                "event/event-2" to PanelLink.Event("event-2"),
                "skiday/adelboden-lenk" to PanelLink.SkiDay("adelboden-lenk", null),
                "skiday/adelboden%2Dlenk/2027-01-16" to PanelLink.SkiDay("adelboden-lenk", LocalDate.of(2027, 1, 16)),
            )) {
            assertEquals(hash, target, panelLink(hash))
            assertEquals(hash, target, panelLink("#$hash"))
        }
    }

    @Test
    fun malformedIdsAndDatesCannotSelectAnAsset() {
        for (hash in
            listOf(
                "skiday/../2027-01-16",
                "skiday/a%2Fb",
                "skiday/area/",
                "skiday/area/2027-02-29",
                "skiday/area/2027-03-12/extra",
                "event/",
                "event/%",
                "event/..%2Fski",
                "hike/s%3A1%00",
                "hike/g:../../gps",
                "hike/host:7",
                "settings/addons?enable=ar",
                "r=value",
                "EVENT/id",
                "event/" + "x".repeat(500),
            )) {
            assertNull(hash, panelLink(hash))
        }
    }

    @Test
    fun acceptOnlyThePublishedSiteAndPreferJourneysInSharedText() {
        assertEquals("settings/language", appFragment(SITE + "#settings/language"))
        assertNull(appFragment(SITE + "other#settings"))
        assertNull(appFragment(SITE.replace("https://", "https://evil@") + "#settings"))
        assertNull(appFragment(SITE.replace("https://", "http://") + "#settings"))
        assertNull(embeddedJourney(SITE + "#settings"))
        assertEquals("Jsru3aQDnx5", embeddedJourney("https://maps.google.com/ then ${SITE}#Jsru3aQDnx5."))
    }
}
