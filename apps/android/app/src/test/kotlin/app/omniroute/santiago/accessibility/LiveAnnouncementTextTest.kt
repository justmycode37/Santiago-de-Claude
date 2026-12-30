package app.omniroute.santiago.accessibility

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class LiveAnnouncementTextTest {
    private val tram = RideRef(RideKind.TRAM, "7")
    private val train = RideRef(RideKind.TRAIN, "S44")
    private val at = 1_800_000_600_000L // any expected departure; the clock is Zurich's HH:mm

    @Test
    fun everyLiteralIsListedForTheDictionary() {
        val seen = mutableSetOf<String>()
        LiveAnnouncementText.say(
            listOf(
                LiveChange.Cancelled(tram),
                LiveChange.StopSkipped(train, "Bern"),
                LiveChange.PlatformChanged(train, PlatformNoun.PLATFORM, "3"),
                LiveChange.PlatformChanged(tram, PlatformNoun.STAND, "B"),
                LiveChange.PlatformChanged(RideRef(RideKind.BOAT, "BAT 3"), PlatformNoun.PIER, "2"),
                LiveChange.Timing(RideRef(RideKind.CABLE, "FUN 1"), 3, at),
                LiveChange.Timing(RideRef(RideKind.BUS, "10"), -2, at),
                LiveChange.Timing(train, 0, at),
            ),
        ) {
            seen += it
            it
        }
        assertEquals(LiveAnnouncementText.WORDS.toSet(), seen)
    }

    @Test
    fun theWordsAreTranslatedWholeAndTheDetailsAreOnlyFilledIn() {
        val german =
            mapOf(
                "{1} is cancelled." to "{1} fällt aus.",
                "{1} is {2} min late, leaves at {3}." to "{1} hat {2} Min. Verspätung, fährt um {3}.",
                "Tram" to "Tram",
                "Cable car" to "Seilbahn",
            )
        val say =
            LiveAnnouncementText.say(
                listOf(LiveChange.Cancelled(tram), LiveChange.Timing(RideRef(RideKind.CABLE, "FUN 1"), 4, at)),
            ) {
                german[it] ?: it
            }
        assertTrue(say, say.startsWith("Tram 7 fällt aus. Seilbahn FUN 1 hat 4 Min. Verspätung, fährt um "))
        assertTrue(say, Regex("\\d\\d:\\d\\d\\.$").containsMatchIn(say))
    }

    @Test
    fun nothingNewIsNothingSaid() {
        assertEquals("", LiveAnnouncementText.say(emptyList()) { it })
    }
}
