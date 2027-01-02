package app.omniroute.santiago.widget

import android.content.Context
import java.util.Locale

/**
 * The words of the departures widget (BoardWidget.java) in the app's language: German, French, Italian and English, all
 * inside the APK.
 *
 * The widget runs in a broadcast receiver, possibly before the app was ever opened in this process, so it cannot rely
 * on [app.omniroute.santiago.i18n.AppLocalization] (which loads dictionary assets and may be in another state). It
 * reads the one setting it needs, the app language (`santiago.shared` / `app-language`, written by the storage layer),
 * and has its few sentences here. Any other language, no setting, or a setting it cannot read: English (the app's own
 * default). Nothing is ever sent anywhere: a language that is not bundled is NOT machine translated here.
 *
 * Stop names, line labels, times, platforms and ids are never passed through this: callers hand them in verbatim.
 */
object WidgetText {
    const val PREFS = "santiago.shared"
    const val LANGUAGE_KEY = "app-language"

    /**
     * `"de"`, `"fr"`, `"it"` or `"en"` for a stored app-language value (`"de-CH"`, `"FR"`, `"\"it\""`, `"es"`, null).
     */
    @JvmStatic
    fun resolve(stored: String?): String {
        val tag = stored?.trim()?.trim('"', '\'')?.replace('_', '-')?.lowercase(Locale.ROOT).orEmpty()
        if (tag.length !in 2..16) return "en"
        return when (tag.substringBefore('-')) {
            "de",
            "gsw",
            "wae" -> "de" // (Swiss German tags: the page's own fallback, apps/web/src/translate.ts)
            "fr" -> "fr"
            "it" -> "it"
            else -> "en"
        }
    }

    /**
     * The app language the widget uses right now, read from the app's own settings (no engine, no assets, no IO but one
     * pref).
     */
    @JvmStatic
    fun languageOf(ctx: Context): String =
        try {
            resolve(
                ctx.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString(LANGUAGE_KEY, null),
            )
        } catch (_: Exception) {
            "en"
        }

    /** The widget's words in the app's language. */
    @JvmStatic fun of(ctx: Context): Texts = of(languageOf(ctx))

    @JvmStatic
    fun of(language: String): Texts =
        when (resolve(language)) {
            "de" -> DE
            "fr" -> FR
            "it" -> IT
            else -> EN
        }

    /** One language's words. Methods take what is shown verbatim (times, names) and put words around it. */
    class Texts
    internal constructor(
        private val openBoard: String,
        private val noStop: String,
        private val atWord: String,
        private val cancelled: String,
        private val cancelledSpoken: String,
        private val to: String,
        private val notWord: String,
        private val lateMany: String,
        private val lateOne: String,
        private val earlyMany: String,
        private val earlyOne: String,
        private val departures: String,
    ) {
        /** The widget's name (its title before it has a stop), also the fallback for a stop without a name. */
        fun departures(): String = departures

        fun noStop(): String = noStop

        fun openBoard(): String = openBoard

        /** "At 05:02": when the departures were asked for ([time] is Swiss time, as the page shows it). */
        fun at(time: String): String = "$atWord $time"

        /** "Cancelled", as the note beside a departure reads. */
        fun cancelledNote(): String = cancelled

        /** The note of a late or early departure ("+5′", "−2′": the same in every language). */
        fun lateNote(minutes: Int): String = if (minutes < 0) "−${-minutes}′" else "+${minutes}′"

        /**
         * What a screen reader says of one departure row: "05:02, S7 to Thun, 5 min late, 12 not 11". [time], [line],
         * [dest], [platform], [planned] are the engine's own words, said as they are.
         */
        fun spoken(
            time: String,
            line: String,
            dest: String,
            cancelled: Boolean,
            lateMinutes: Int,
            platform: String,
            planned: String,
            moved: Boolean,
        ): String {
            val sb = StringBuilder(time).append(", ").append(line).append(' ').append(to).append(' ').append(dest)
            if (cancelled) sb.append(", ").append(cancelledSpoken)
            else if (lateMinutes > 0) sb.append(", ").append(if (lateMinutes == 1) lateOne else "$lateMinutes$lateMany")
            else if (lateMinutes < 0) {
                val early = -lateMinutes
                sb.append(", ").append(if (early == 1) earlyOne else "$early$earlyMany")
            }
            if (platform.isNotEmpty()) {
                sb.append(", ").append(platform)
                if (moved) sb.append(' ').append(notWord).append(' ').append(planned)
            }
            return sb.toString()
        }
    }

    private val EN =
        Texts(
            openBoard = "Tap for current departures",
            noStop = "Open a stop’s departures in Santiago first: this then shows them.",
            atWord = "At",
            cancelled = "Cancelled",
            cancelledSpoken = "cancelled",
            to = "to",
            notWord = "not",
            lateMany = " min late",
            lateOne = "1 min late",
            earlyMany = " min early",
            earlyOne = "1 min early",
            departures = "Departures",
        )

    private val DE =
        Texts(
            openBoard = "Für aktuelle Abfahrten antippen",
            noStop = "Öffne zuerst die Abfahrten einer Haltestelle in Santiago: Sie erscheinen dann hier.",
            atWord = "Stand",
            cancelled = "Fällt aus",
            cancelledSpoken = "fällt aus",
            to = "nach",
            notWord = "statt",
            lateMany = " Minuten Verspätung",
            lateOne = "1 Minute Verspätung",
            earlyMany = " Minuten früher",
            earlyOne = "1 Minute früher",
            departures = "Abfahrten",
        )

    private val FR =
        Texts(
            openBoard = "Touchez pour voir les prochains départs",
            noStop = "Ouvrez d’abord les départs d’un arrêt dans Santiago : ils s’afficheront ici.",
            atWord = "À",
            cancelled = "Supprimé",
            cancelledSpoken = "supprimé",
            to = "vers",
            notWord = "au lieu de",
            lateMany = " minutes de retard",
            lateOne = "1 minute de retard",
            earlyMany = " minutes d’avance",
            earlyOne = "1 minute d’avance",
            departures = "Départs",
        )

    private val IT =
        Texts(
            openBoard = "Tocca per vedere le prossime partenze",
            noStop = "Apri prima le partenze di una fermata in Santiago: le vedrai qui.",
            atWord = "Alle",
            cancelled = "Soppresso",
            cancelledSpoken = "soppresso",
            to = "per",
            notWord = "anziché",
            lateMany = " minuti di ritardo",
            lateOne = "1 minuto di ritardo",
            earlyMany = " minuti di anticipo",
            earlyOne = "1 minuto di anticipo",
            departures = "Partenze",
        )
}
