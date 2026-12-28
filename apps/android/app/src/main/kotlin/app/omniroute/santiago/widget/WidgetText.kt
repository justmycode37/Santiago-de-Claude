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

    /**
     * Where the widget is in its life, kept as a code in its own prefs ("kind.<id>") so a change of language can say it
     * again.
     */
    enum class Phase(val code: String) {
        LOADING("loading"),
        OK("ok"),
        FAILED("fail"),
        REFUSED("refused");

        companion object {
            /**
             * The phase of a widget from what BoardWidget kept: its own `kind`, or (a widget last drawn by an older
             * app, which kept only the words) its words, failures and time of last answer.
             */
            @JvmStatic
            fun of(kind: String?, said: String?, at: Long, fails: Int): Phase {
                entries
                    .firstOrNull { it.code == kind }
                    ?.let {
                        return it
                    }
                if (said == "Not known to the engine") return REFUSED
                if (fails > 0) return FAILED
                return if (at > 0) OK else LOADING
            }
        }
    }

    /** One language's words. Methods take what is shown verbatim (times, names) and put words around it. */
    class Texts
    internal constructor(
        val language: String,
        private val updating: String,
        private val loading: String,
        private val noStop: String,
        private val noDepartures: String,
        private val couldNotLoad: String,
        private val notKnown: String,
        private val notKnownLong: String,
        private val atWord: String,
        private val noConnection: String,
        private val asAt: String,
        private val cancelled: String,
        private val cancelledSpoken: String,
        private val to: String,
        private val notWord: String,
        private val lateMany: String,
        private val lateOne: String,
        private val departures: String,
        private val refresh: String,
        private val refreshWhen: String,
    ) {
        /** The widget's name (its title before it has a stop), also the fallback for a stop without a name. */
        fun departures(): String = departures

        fun updating(): String = updating

        fun loading(): String = loading

        fun noStop(): String = noStop

        fun noDepartures(): String = noDepartures

        fun couldNotLoad(): String = couldNotLoad

        /** Spoken label of the ↻ button. */
        fun refresh(): String = refresh

        /** "At 05:02": when the departures were asked for ([time] is Swiss time, as the page shows it). */
        fun at(time: String): String = "$atWord $time"

        /** The status line of a widget in [phase] ([time]: when it last had an answer, "" when never). */
        fun status(phase: Phase, time: String): String =
            when (phase) {
                Phase.LOADING -> updating
                Phase.OK -> at(time)
                Phase.FAILED -> if (time.isEmpty()) noConnection else "$noConnection · $asAt $time"
                Phase.REFUSED -> notKnown
            }

        /** What the widget says where its departures would be, or null when it shows departures instead ([hasRows]). */
        fun empty(phase: Phase): String =
            when (phase) {
                Phase.LOADING -> loading
                Phase.OK -> noDepartures
                Phase.FAILED -> couldNotLoad
                Phase.REFUSED -> notKnownLong
            }

        /** "Cancelled", as the note beside a departure reads. */
        fun cancelledNote(): String = cancelled

        /** The note of a late departure ("+5′": the same in every language). */
        fun lateNote(minutes: Int): String = "+${minutes}′"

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
            if (platform.isNotEmpty()) {
                sb.append(", ").append(platform)
                if (moved) sb.append(' ').append(notWord).append(' ').append(planned)
            }
            return sb.toString()
        }

        /** The refresh button's label with its last answer's time, for a screen reader ("" time: just [refresh]). */
        fun refreshWithTime(time: String): String = if (time.isEmpty()) refresh else "$refresh, $refreshWhen $time"
    }

    private val EN =
        Texts(
            language = "en",
            updating = "Updating…",
            loading = "Loading departures…",
            noStop = "Open a stop’s departures in Santiago first: this then shows them.",
            noDepartures = "No departures in the next hours.",
            couldNotLoad = "Departures could not be loaded.",
            notKnown = "Not known to the engine",
            notKnownLong = "Santiago’s engine has no departures for this stop.",
            atWord = "At",
            noConnection = "No connection",
            asAt = "as at",
            cancelled = "Cancelled",
            cancelledSpoken = "cancelled",
            to = "to",
            notWord = "not",
            lateMany = " min late",
            lateOne = "1 min late",
            departures = "Departures",
            refresh = "Ask for the departures again",
            refreshWhen = "last asked at",
        )

    private val DE =
        Texts(
            language = "de",
            updating = "Wird aktualisiert…",
            loading = "Abfahrten werden geladen…",
            noStop = "Öffne zuerst die Abfahrten einer Haltestelle in Santiago: Sie erscheinen dann hier.",
            noDepartures = "Keine Abfahrten in den nächsten Stunden.",
            couldNotLoad = "Abfahrten konnten nicht geladen werden.",
            notKnown = "Dem Dienst unbekannt",
            notKnownLong = "Der Dienst von Santiago hat keine Abfahrten für diese Haltestelle.",
            atWord = "Stand",
            noConnection = "Keine Verbindung",
            asAt = "Stand",
            cancelled = "Fällt aus",
            cancelledSpoken = "fällt aus",
            to = "nach",
            notWord = "statt",
            lateMany = " Minuten Verspätung",
            lateOne = "1 Minute Verspätung",
            departures = "Abfahrten",
            refresh = "Abfahrten erneut abfragen",
            refreshWhen = "zuletzt abgefragt um",
        )

    private val FR =
        Texts(
            language = "fr",
            updating = "Actualisation…",
            loading = "Chargement des départs…",
            noStop = "Ouvrez d’abord les départs d’un arrêt dans Santiago : ils s’afficheront ici.",
            noDepartures = "Aucun départ dans les prochaines heures.",
            couldNotLoad = "Impossible de charger les départs.",
            notKnown = "Inconnu du service",
            notKnownLong = "Le service de Santiago n’a pas de départs pour cet arrêt.",
            atWord = "À",
            noConnection = "Pas de connexion",
            asAt = "à",
            cancelled = "Supprimé",
            cancelledSpoken = "supprimé",
            to = "vers",
            notWord = "au lieu de",
            lateMany = " minutes de retard",
            lateOne = "1 minute de retard",
            departures = "Départs",
            refresh = "Redemander les départs",
            refreshWhen = "dernière demande à",
        )

    private val IT =
        Texts(
            language = "it",
            updating = "Aggiornamento…",
            loading = "Caricamento delle partenze…",
            noStop = "Apri prima le partenze di una fermata in Santiago: le vedrai qui.",
            noDepartures = "Nessuna partenza nelle prossime ore.",
            couldNotLoad = "Impossibile caricare le partenze.",
            notKnown = "Sconosciuta al servizio",
            notKnownLong = "Il servizio di Santiago non ha partenze per questa fermata.",
            atWord = "Alle",
            noConnection = "Nessuna connessione",
            asAt = "alle",
            cancelled = "Soppresso",
            cancelledSpoken = "soppresso",
            to = "per",
            notWord = "anziché",
            lateMany = " minuti di ritardo",
            lateOne = "1 minuto di ritardo",
            departures = "Partenze",
            refresh = "Richiedi di nuovo le partenze",
            refreshWhen = "ultima richiesta alle",
        )
}
