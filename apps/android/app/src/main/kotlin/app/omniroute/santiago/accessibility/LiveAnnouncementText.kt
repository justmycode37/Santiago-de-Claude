package app.omniroute.santiago.accessibility

import app.omniroute.santiago.i18n.TranslateRules
import app.omniroute.santiago.tracking.FollowText

/**
 * The sentences live-say.ts puts together, in the app's language. Every literal passed through [say] is listed in
 * [WORDS], so the dictionaries can carry them and `tr` can find them: a word or a `{1}` template, translated whole and
 * filled afterwards (what was typed by the engine, a line, a platform, a time, never goes to a translator).
 */
internal object LiveAnnouncementText {
    const val CANCELLED = "{1} is cancelled."
    const val SKIPPED = "{1} no longer stops at {2}"
    const val PLATFORM = "{1} now leaves from platform {2}."
    const val STAND = "{1} now leaves from stand {2}."
    const val PIER = "{1} now leaves from pier {2}."
    const val LATE = "{1} is {2} min late, leaves at {3}."
    const val EARLY = "{1} leaves {2} min early, at {3}."
    const val ON_TIME = "{1} is on time again, leaves at {2}."

    /** Every English literal [say] translates. */
    val WORDS: List<String> =
        listOf(CANCELLED, SKIPPED, PLATFORM, STAND, PIER, LATE, EARLY, ON_TIME) +
            RideKind.entries.mapNotNull { it.word }

    private fun name(ride: RideRef, translate: (String) -> String): String =
        ride.kind.word?.let { "${translate(it)} ${ride.label}" } ?: ride.label

    private fun sentence(change: LiveChange, translate: (String) -> String): String {
        val name = name(change.ride, translate)
        return when (change) {
            is LiveChange.Cancelled -> TranslateRules.formatTemplate(CANCELLED, translate, name)
            is LiveChange.StopSkipped -> TranslateRules.formatTemplate(SKIPPED, translate, name, change.station) + "."
            is LiveChange.PlatformChanged ->
                TranslateRules.formatTemplate(
                    when (change.noun) {
                        PlatformNoun.PLATFORM -> PLATFORM
                        PlatformNoun.STAND -> STAND
                        PlatformNoun.PIER -> PIER
                    },
                    translate,
                    name,
                    change.platform,
                )
            is LiveChange.Timing -> {
                val at = FollowText.clock(change.departureMs)
                when {
                    change.lateMin >= 1 -> TranslateRules.formatTemplate(LATE, translate, name, change.lateMin, at)
                    change.lateMin <= -1 -> TranslateRules.formatTemplate(EARLY, translate, name, -change.lateMin, at)
                    else -> TranslateRules.formatTemplate(ON_TIME, translate, name, at)
                }
            }
        }
    }

    /**
     * All the changes of one poll as one text (the web joins them with a space, so a screen reader reads them at once).
     */
    fun say(changes: List<LiveChange>, translate: (String) -> String): String =
        changes.joinToString(" ") { sentence(it, translate) }
}
