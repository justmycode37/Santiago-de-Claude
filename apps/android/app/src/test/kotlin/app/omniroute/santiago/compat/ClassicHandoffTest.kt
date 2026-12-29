package app.omniroute.santiago.compat

import java.io.File
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class ClassicHandoffTest {

    @Test
    fun inboundPanelsRoundTripAndMalformedIdsCannotSelectAnAsset() {
        for (target in
            listOf(
                ClassicTarget.Settings,
                ClassicTarget.AddOns,
                ClassicTarget.Hikes,
                ClassicTarget.Hike("s:71852"),
                ClassicTarget.Hike("g:a_b"),
                ClassicTarget.Event("event-2"),
            )) {
            val fragment = ClassicHandoff.fragment(target)!!
            assertEquals(target, ClassicHandoff.screen(fragment))
            assertEquals(target, ClassicHandoff.screen(fragment.drop(1)))
        }
        for (hash in
            listOf(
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
            assertNull(hash, ClassicHandoff.screen(hash))
        }
    }

    /** The cases apps/android/tools/test-classic-handoff.mjs reads back through the web's own readers. */
    private fun cases(): List<JSONObject> {
        val rel = "app/omniroute/santiago/compat/classic-handoff-cases.json"
        val file =
            listOf("src/test/kotlin/$rel", "app/src/test/kotlin/$rel", "apps/android/app/src/test/kotlin/$rel")
                .map(::File)
                .first { it.isFile }
        val list = JSONObject(file.readText(Charsets.UTF_8)).getJSONArray("cases")
        return (0 until list.length()).map(list::getJSONObject)
    }

    private fun targetOf(c: JSONObject): ClassicTarget =
        when (c.getString("kind")) {
            "hikes" -> ClassicTarget.Hikes
            "hike" -> ClassicTarget.Hike(c.getString("id"))
            "event" -> ClassicTarget.Event(c.getString("id"))
            "board" -> ClassicTarget.Board(c.getString("uic"))
            "destination" ->
                ClassicTarget.Destination(
                    c.getDouble("lat"),
                    c.getDouble("lon"),
                    if (c.isNull("name")) null else c.getString("name"),
                )
            "settings" -> ClassicTarget.Settings
            "addons" -> ClassicTarget.AddOns
            else -> error("unknown kind")
        }

    @Test
    fun everySharedCaseMakesItsFragment() {
        val all = cases()
        assertEquals(10, all.size)
        for (c in all) assertEquals(c.toString(), c.getString("fragment"), ClassicHandoff.fragment(targetOf(c)))
    }

    @Test fun noTargetKeepsTodaysBehaviour() = assertNull(ClassicHandoff.fragment(null))

    @Test
    fun invalidIdsAreRefusedRatherThanSent() {
        for (id in
            listOf(
                "",
                "s:",
                "x:1",
                "s:2 09",
                "s:a/b",
                "s:'+alert(1)+'",
                "g:" + "a".repeat(81),
                "s:2.09#hikes",
            )) assertNull(id, ClassicHandoff.fragment(ClassicTarget.Hike(id)))
        for (id in listOf("", "-x", "a b", "a/b", "a\"b", "é")) assertNull(
            id,
            ClassicHandoff.fragment(ClassicTarget.Event(id)),
        )
        for (uic in listOf("", "850700", "85070000", "85o7000", " 8507000")) assertNull(
            uic,
            ClassicHandoff.fragment(ClassicTarget.Board(uic)),
        )
    }

    @Test
    fun pointsOutsideSwitzerlandOrNotNumbersAreRefused() {
        for ((lat, lon) in
            listOf(
                0.0 to 0.0,
                48.2 to 7.4,
                46.9 to 11.0,
                Double.NaN to 7.4,
                46.9 to Double.POSITIVE_INFINITY,
            )) assertNull("$lat,$lon", ClassicHandoff.fragment(ClassicTarget.Destination(lat, lon, "x")))
    }

    @Test
    fun aLabelIsOneShortLineOrNone() {
        assertNull(ClassicHandoff.label("  \n\t "))
        assertNull(ClassicHandoff.label("12 34"))
        assertEquals("A B", ClassicHandoff.label("A\u0000‎\r\nB"))
        assertEquals(80, ClassicHandoff.label("x".repeat(200))!!.length)
        // (not cut inside a surrogate pair)
        val emoji = "a".repeat(79) + "😀"
        assertEquals("a".repeat(79), ClassicHandoff.label(emoji))
        assertEquals(
            "#go=share&text=geo%3A46.900000%2C7.400000",
            ClassicHandoff.fragment(ClassicTarget.Destination(46.9, 7.4, "\n 9 ")),
        )
    }

    @Test
    fun encodingLeavesOnlyUnreservedCharacters() {
        assertEquals("a-_.~%20%23%26%3D%2F%3F%25%27%22%3C%C3%A9", ClassicHandoff.encode("a-_.~ #&=/?%'\"<é"))
    }

    @Test
    fun aStationsFirstSevenDigitUicOpensItsBoard() {
        assertEquals(
            ClassicTarget.Board("8507000"),
            ClassicHandoff.board(listOf(null, "", "123", " 8507000 ", "8503000")),
        )
        assertNull(ClassicHandoff.board(emptyList()))
    }
}
