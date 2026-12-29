package app.omniroute.santiago.i18n

import android.content.Context
import android.content.SharedPreferences
import app.omniroute.santiago.publicNames
import java.io.InputStream
import java.util.concurrent.ConcurrentHashMap
import org.json.JSONArray
import org.json.JSONObject

/** Abstraction over APK assets so pure JVM unit tests can supply in-memory or repo files without Android mocks. */
interface TranslationAssetSource {
    fun list(path: String): List<String>

    fun open(path: String): InputStream
}

class AndroidAssetSource(context: Context) : TranslationAssetSource {
    private val assets = context.applicationContext.assets

    override fun list(path: String): List<String> = runCatching {
        assets.list(path)?.toList().orEmpty()
    }
        .getOrDefault(emptyList())

    override fun open(path: String): InputStream = assets.open(path)
}

/** Key-value persistence for opt-in state and cached machine translations (`santiago.i18n` prefs on Android). */
interface TranslationKeyValueStore {
    operator fun get(key: String): String?

    fun put(key: String, value: String?)

    fun keys(): Set<String>
}

class SharedPrefsTranslationStore(private val prefs: SharedPreferences) : TranslationKeyValueStore {
    override fun get(key: String): String? = prefs.getString(key, null)

    override fun put(key: String, value: String?) {
        val editor = prefs.edit()
        if (value == null) editor.remove(key) else editor.putString(key, value)
        editor.apply()
    }

    override fun keys(): Set<String> = prefs.all.keys.toSet()
}

/**
 * Built-in static English UI keys for `LanguageScreen`, `Follow` notifications, and system messages, always included in
 * the static allowlist alongside `assets/translation-keys.json`.
 */
internal val BUILTIN_STATIC_UI_KEYS: Set<String> =
    setOf(
        // LanguageScreen
        "Language",
        "Back",
        "Clear",
        "Cancel",
        "Continue",
        "Search languages",
        "Active language",
        "Suggested",
        "Included offline",
        "All languages",
        "Other languages",
        "No language found.",
        "Included in the app · works offline",
        "Static UI labels via Google Translate · cached on this device",
        "Google Translate is off · showing English",
        "Use Google Translate",
        "Use Google Translate?",
        "Turn off Google Translate",
        "English, German, French and Italian are included in the app and work offline. Other languages translate static app labels with Google Translate and cache them on this device. Stop, line and place names and anything you type are never sent.",
        "Languages other than English use Google Translate, so text on the screen is sent to Google. Stop, line and place names stay as written on the signs.",
        "Google Translate can’t be reached right now, so some text is still in English. The app tries again by itself.",
        // FollowText.WORDS & FollowNotifications
        "now",
        "min",
        "Platform",
        "Bay",
        "Stand",
        "Pier",
        "Arrived",
        "Off the route",
        "Missed",
        "Get off at the next stop",
        "Get off now",
        "to",
        "get off at",
        "Change at",
        "Walk to",
        "Arrival",
        "Replan from here?",
        "Next",
        "stops",
        "Leaves",
        "A ride is cancelled",
        "Not enough time to change",
        "On another vehicle?",
        "No connection",
        "Last live update",
        "Trip you follow",
        "Where you are on the trip, and what comes next",
        "Trip alerts",
        "Get off, changes, a ride missed, off the route",
        "Stop",
        "Following your trip",
        // Common Planner & SystemActions messages
        "Could not read earlier settings. They are still on this device.",
        "Choose a starting point or enable location in Android settings.",
        "Could not save this place.",
        "You can save up to 30 places.",
        "Stop not found",
        "Waiting for your location",
        "That connection is no longer available. Here are the alternatives.",
        "No connections found",
        "No connections found. Check the stops and travel options.",
        "This stop or journey is no longer available.",
        "The journey planner is busy. Try again in a moment.",
        "Choose a date within the current timetable.",
        "Could not reach the journey planner. Check your connection.",
        "Not enough free memory for the timetable. Close other apps and try again.",
        "Not enough storage space for the timetable. Free up some space and try again.",
        "Update the app to load the timetable.",
        "Loading the timetable…",
        "Walk estimated",
        "Not checked for stairs",
        "Journey saved",
        "Could not save this journey. You can keep up to 20 at a time.",
        "Journey removed",
        "This shared journey could not be read.",
        "This older link doesn’t say which trains. These leave around its time.",
        "The {1} from {2} no longer runs.",
        "The {1} from {2} is now line {3}",
        "Now leaves {1} at {2} instead of {3}",
        "Settings could not be synchronized. Saved data is still on this device.",
        "No app can open this link",
        "Sharing is unavailable",
        "Reminders are unavailable",
        "Reminder cancelled",
        "This trip leaves in less than a minute",
        "Allow notifications to receive a reminder",
        "Allow alarms in Android settings",
        "Reminder set for {1}",
        "Reminder set for around {1}",
        "Choose at least one mode of transport",
    )

/**
 * Offline Swiss German, French, and Italian fallback entries for Android-native `LanguageScreen`, `Follow`
 * notifications, and system messages. Entries in `public/i18n-<hash>/<lang>.json` always take precedence over these.
 */
internal val SUPPLEMENTARY_OFFLINE_WORDS: Map<String, Map<String, String>> =
    mapOf(
        "de" to
            mapOf(
                "Language" to "Sprache",
                "Settings" to "Einstellungen",
                "Back" to "Zurück",
                "Clear" to "Löschen",
                "Close" to "Schliessen",
                "Cancel" to "Abbrechen",
                "Continue" to "Weiter",
                "Reset" to "Zurücksetzen",
                "Search languages" to "Sprachen suchen",
                "Active language" to "Aktive Sprache",
                "Suggested" to "Vorgeschlagen",
                "Included offline" to "Offline enthalten",
                "All languages" to "Alle Sprachen",
                "Other languages" to "Weitere Sprachen",
                "No language found." to "Keine Sprache gefunden.",
                "Included in the app · works offline" to "In der App enthalten · funktioniert offline",
                "Static UI labels via Google Translate · cached on this device" to
                    "Statische App-Texte über Google Translate · auf diesem Gerät gespeichert",
                "Google Translate is off · showing English" to "Google Translate ist aus · Anzeige auf Englisch",
                "Use Google Translate" to "Google Translate verwenden",
                "Use Google Translate?" to "Google Translate verwenden?",
                "Turn off Google Translate" to "Google Translate ausschalten",
                "English, German, French and Italian are included in the app and work offline. Other languages translate static app labels with Google Translate and cache them on this device. Stop, line and place names and anything you type are never sent." to
                    "Englisch, Deutsch, Französisch und Italienisch sind in der App enthalten und funktionieren offline. Weitere Sprachen übersetzen nur statische App-Beschriftungen mit Google Translate und speichern sie auf diesem Gerät. Haltestellen-, Linien- und Ortsnamen sowie eigene Eingaben werden nie gesendet.",
                "Google Translate can’t be reached right now, so some text is still in English. The app tries again by itself." to
                    "Google Translate ist derzeit nicht erreichbar, deshalb ist ein Teil des Texts noch auf Englisch. Die App versucht es von selbst erneut.",
                "now" to "jetzt",
                "min" to "min",
                "Platform" to "Gleis",
                "Bay" to "Kante",
                "Stand" to "Kante",
                "Pier" to "Steg",
                "Arrived" to "Angekommen",
                "Off the route" to "Abseits der Route",
                "Missed" to "Verpasst",
                "Get off at the next stop" to "Beim nächsten Halt aussteigen",
                "Get off now" to "Jetzt aussteigen",
                "to" to "nach",
                "get off at" to "aussteigen in",
                "Change at" to "Umsteigen in",
                "Walk to" to "Fussweg zu",
                "Arrival" to "Ankunft",
                "Replan from here?" to "Von hier neu planen?",
                "Next" to "Nächster Halt",
                "stops" to "Halte",
                "Leaves" to "Abfahrt",
                "A ride is cancelled" to "Eine Fahrt fällt aus",
                "Not enough time to change" to "Zu wenig Zeit zum Umsteigen",
                "On another vehicle?" to "In einem anderen Fahrzeug?",
                "No connection" to "Keine Verbindung",
                "Last live update" to "Letztes Live-Update",
                "Trip you follow" to "Begleitete Reise",
                "Where you are on the trip, and what comes next" to
                    "Wo du auf der Reise bist und was als Nächstes kommt",
                "Trip alerts" to "Reisehinweise",
                "Get off, changes, a ride missed, off the route" to
                    "Aussteigen, Umstiege, verpasste Fahrt, abseits der Route",
                "Stop" to "Beenden",
                "Following your trip" to "Reise wird begleitet",
                "Travel options" to "Reiseoptionen",
                "Date and time" to "Datum und Uhrzeit",
                "Journey saved" to "Verbindung gespeichert",
                "Journey removed" to "Verbindung entfernt",
                "Reminder cancelled" to "Erinnerung gelöscht",
                "Reminder set for {1}" to "Erinnerung für {1} gesetzt",
                "Reminder set for around {1}" to "Erinnerung für ca. {1} gesetzt",
            ),
        "fr" to
            mapOf(
                "Language" to "Langue",
                "Settings" to "Réglages",
                "Back" to "Retour",
                "Clear" to "Effacer",
                "Close" to "Fermer",
                "Cancel" to "Annuler",
                "Continue" to "Continuer",
                "Reset" to "Réinitialiser",
                "Search languages" to "Rechercher des langues",
                "Active language" to "Langue active",
                "Suggested" to "Suggérées",
                "Included offline" to "Inclus hors ligne",
                "All languages" to "Toutes les langues",
                "Other languages" to "Autres langues",
                "No language found." to "Aucune langue trouvée.",
                "Included in the app · works offline" to "Inclus dans l’application · fonctionne hors ligne",
                "Static UI labels via Google Translate · cached on this device" to
                    "Libellés statiques via Google Traduction · enregistrés sur cet appareil",
                "Google Translate is off · showing English" to "Google Traduction est désactivé · affichage en anglais",
                "Use Google Translate" to "Utiliser Google Traduction",
                "Use Google Translate?" to "Utiliser Google Traduction ?",
                "Turn off Google Translate" to "Désactiver Google Traduction",
                "English, German, French and Italian are included in the app and work offline. Other languages translate static app labels with Google Translate and cache them on this device. Stop, line and place names and anything you type are never sent." to
                    "L’anglais, l’allemand, le français et l’italien sont inclus dans l’application et fonctionnent hors ligne. Les autres langues traduisent uniquement les libellés statiques de l’interface via Google Traduction et les gardent sur cet appareil. Les noms d’arrêts, de lignes et de lieux ainsi que vos saisies ne sont jamais envoyés.",
                "Google Translate can’t be reached right now, so some text is still in English. The app tries again by itself." to
                    "Google Traduction est inaccessible pour le moment, certains textes restent donc en anglais. L’application réessaiera d’elle-même.",
                "now" to "maintenant",
                "min" to "min",
                "Platform" to "Voie",
                "Bay" to "Quai",
                "Stand" to "Quai",
                "Pier" to "Embarcadère",
                "Arrived" to "Arrivé",
                "Off the route" to "Hors de l’itinéraire",
                "Missed" to "Correspondance manquée",
                "Get off at the next stop" to "Descendre au prochain arrêt",
                "Get off now" to "Descendez maintenant",
                "to" to "vers",
                "get off at" to "descendre à",
                "Change at" to "Changer à",
                "Walk to" to "Aller vers",
                "Arrival" to "Arrivée",
                "Replan from here?" to "Replanifier d’ici ?",
                "Next" to "Prochain arrêt",
                "stops" to "arrêts",
                "Leaves" to "Départ",
                "A ride is cancelled" to "Un trajet est supprimé",
                "Not enough time to change" to "Pas assez de temps pour changer",
                "On another vehicle?" to "Dans un autre véhicule ?",
                "No connection" to "Pas de connexion",
                "Last live update" to "Dernière mise à jour en direct",
                "Trip you follow" to "Trajet suivi",
                "Where you are on the trip, and what comes next" to
                    "Votre position sur le trajet et la prochaine étape",
                "Trip alerts" to "Alertes du trajet",
                "Get off, changes, a ride missed, off the route" to
                    "Descente, correspondances, trajet manqué, hors itinéraire",
                "Stop" to "Arrêter",
                "Following your trip" to "Suivi de votre trajet",
                "Travel options" to "Options de voyage",
                "Date and time" to "Date et heure",
                "Journey saved" to "Trajet enregistré",
                "Journey removed" to "Trajet supprimé",
                "Reminder cancelled" to "Rappel annulé",
                "Reminder set for {1}" to "Rappel programmé pour {1}",
                "Reminder set for around {1}" to "Rappel programmé vers {1}",
            ),
        "it" to
            mapOf(
                "Language" to "Lingua",
                "Settings" to "Impostazioni",
                "Back" to "Indietro",
                "Clear" to "Cancella",
                "Close" to "Chiudi",
                "Cancel" to "Annulla",
                "Continue" to "Continua",
                "Reset" to "Reimposta",
                "Search languages" to "Cerca lingue",
                "Active language" to "Lingua attiva",
                "Suggested" to "Suggerite",
                "Included offline" to "Inclusa offline",
                "All languages" to "Tutte le lingue",
                "Other languages" to "Altre lingue",
                "No language found." to "Nessuna lingua trovata.",
                "Included in the app · works offline" to "Inclusa nell’app · funziona offline",
                "Static UI labels via Google Translate · cached on this device" to
                    "Etichette statiche tramite Google Traduttore · salvate su questo dispositivo",
                "Google Translate is off · showing English" to "Google Traduttore è disattivato · testo in inglese",
                "Use Google Translate" to "Usa Google Traduttore",
                "Use Google Translate?" to "Usare Google Traduttore?",
                "Turn off Google Translate" to "Disattiva Google Traduttore",
                "English, German, French and Italian are included in the app and work offline. Other languages translate static app labels with Google Translate and cache them on this device. Stop, line and place names and anything you type are never sent." to
                    "Inglese, tedesco, francese e italiano sono inclusi nell’app e funzionano offline. Le altre lingue traducono solo le etichette statiche dell’app con Google Traduttore salvandole su questo dispositivo. I nomi di fermate, linee e luoghi e ciò che digiti non vengono mai inviati.",
                "Google Translate can’t be reached right now, so some text is still in English. The app tries again by itself." to
                    "Google Traduttore non è raggiungibile al momento, quindi parte del testo è ancora in inglese. L’app riproverà da sola.",
                "now" to "ora",
                "min" to "min",
                "Platform" to "Binario",
                "Bay" to "Corsia",
                "Stand" to "Corsia",
                "Pier" to "Imbarcadero",
                "Arrived" to "Arrivato",
                "Off the route" to "Fuori percorso",
                "Missed" to "Coincidenza persa",
                "Get off at the next stop" to "Scendere alla prossima fermata",
                "Get off now" to "Scendere ora",
                "to" to "per",
                "get off at" to "scendere a",
                "Change at" to "Cambiare a",
                "Walk to" to "A piedi fino a",
                "Arrival" to "Arrivo",
                "Replan from here?" to "Ricalcolare da qui?",
                "Next" to "Prossima fermata",
                "stops" to "fermate",
                "Leaves" to "Partenza",
                "A ride is cancelled" to "Una corsa è soppressa",
                "Not enough time to change" to "Tempo insufficiente per il cambio",
                "On another vehicle?" to "Su un altro veicolo?",
                "No connection" to "Nessuna connessione",
                "Last live update" to "Ultimo aggiornamento in tempo reale",
                "Trip you follow" to "Viaggio seguito",
                "Where you are on the trip, and what comes next" to
                    "Dove ti trovi lungo il viaggio e il prossimo passo",
                "Trip alerts" to "Avvisi di viaggio",
                "Get off, changes, a ride missed, off the route" to "Discesa, cambi, corsa persa, fuori percorso",
                "Stop" to "Termina",
                "Following your trip" to "Viaggio seguito in tempo reale",
                "Travel options" to "Opzioni di viaggio",
                "Date and time" to "Data e ora",
                "Journey saved" to "Viaggio salvato",
                "Journey removed" to "Viaggio rimosso",
                "Reminder cancelled" to "Promemoria annullato",
                "Reminder set for {1}" to "Promemoria impostato per le {1}",
                "Reminder set for around {1}" to "Promemoria impostato intorno alle {1}",
            ),
    )

internal object TranslationAssets {
    // Build each bundled offline dictionary on demand instead of constructing de, fr, and it together.
    private val bundledNativeWords = ConcurrentHashMap<String, Map<String, String>>()

    /** Bundled words available synchronously, before any asset IO: native dictionary plus supplement. */
    fun immediateOfflineDictionary(language: String): Map<String, String> {
        if (language !in OFFLINE_DICTIONARY_LANGUAGES) return emptyMap()
        return bundledNativeWords.computeIfAbsent(language) { lang ->
            // Native-screen dictionary (`NativeOfflineDictionary`) first; the hand-written supplement wins over it.
            LinkedHashMap(NativeOfflineDictionary.words(lang)).apply {
                putAll(SUPPLEMENTARY_OFFLINE_WORDS[lang].orEmpty())
            }
        }
    }

    /** Drops cached offline dictionaries for languages other than [keepLanguage]. */
    fun trimInactive(keepLanguage: String) {
        bundledNativeWords.keys.removeIf { it != keepLanguage }
    }

    /** Reads `assets/languages.json`, falling back to [DEFAULT_LANGUAGES] if unavailable. */
    fun loadLanguages(assets: TranslationAssetSource): Map<String, String> {
        val text =
            runCatching {
                assets.open("languages.json").bufferedReader(Charsets.UTF_8).use { it.readText() }
            }
                .getOrNull() ?: return DEFAULT_LANGUAGES
        return parseLanguagesJson(text)
    }

    /**
     * Loads the bundled offline dictionary for `"de"`, `"fr"`, or `"it"`, combining [NativeOfflineDictionary] and
     * [SUPPLEMENTARY_OFFLINE_WORDS] with `public/i18n-<hash>/<language>.json` (where the JSON asset wins).
     */
    fun loadOfflineDictionary(assets: TranslationAssetSource, language: String): Map<String, String> {
        if (language !in OFFLINE_DICTIONARY_LANGUAGES) return emptyMap()
        val merged = HashMap<String, String>(immediateOfflineDictionary(language))
        // The build's table names the folder; list() only when that finds nothing.
        val jsonText =
            readFirstExisting(assets, publicDictionaryPaths(publicNames(assets::open), language))
                ?: readFirstExisting(assets, candidateDictionaryPaths(assets, language))
                ?: return merged
        val words = runCatching { JSONObject(jsonText) }.getOrNull() ?: return merged
        val keys = words.keys()
        while (keys.hasNext()) {
            val key = keys.next()
            val value = words.optString(key, "")
            if (key.isNotEmpty() && value.isNotEmpty()) {
                merged[key] = value
            }
        }
        return merged
    }

    /**
     * Loads the static English UI key allowlist generated by `bundleTranslationKeys(root, assets)`
     * (`assets/translation-keys.json`). Falls back to the keys of the bundled `de.json`
     * dictionary + [BUILTIN_STATIC_UI_KEYS] if `translation-keys.json` has not been generated yet.
     */
    fun loadStaticAllowlist(assets: TranslationAssetSource): Set<String> {
        val out = LinkedHashSet<String>()
        for (key in BUILTIN_STATIC_UI_KEYS) {
            if (TranslateRules.isSafeStaticKey(key)) out.add(key)
        }
        // Static native UI keys we translate offline are equally safe to machine-translate for other languages.
        for (key in NativeOfflineDictionary.keys) {
            if (TranslateRules.isSafeStaticKey(key)) out.add(key)
        }
        val raw = readFirstExisting(assets, listOf("translation-keys.json"))
        if (raw != null) {
            parseKeyListJson(raw, out)
        } else {
            // Safe static fallback: keys of the bundled offline dictionary asset itself.
            for (key in loadOfflineDictionary(assets, "de").keys) {
                if (TranslateRules.isSafeStaticKey(key)) out.add(key)
            }
        }
        return out
    }

    // AssetManager can enumerate directory names or the entries below them
    // (notably when reading a test APK). Do not append the file name twice.
    private fun publicDictionaryPaths(names: List<String>, language: String): List<String> =
        names
            .asSequence()
            .map { it.substringBefore('/') }
            .filter { it.startsWith("i18n-") }
            .distinct()
            .map { "public/$it/$language.json" }
            .toList()

    private fun candidateDictionaryPaths(assets: TranslationAssetSource, language: String): List<String> =
        publicDictionaryPaths(assets.list("public"), language) +
            listOf("i18n/$language.json", "public/src/i18n/$language.json", "src/i18n/$language.json")

    private fun readFirstExisting(assets: TranslationAssetSource, paths: List<String>): String? {
        for (path in paths) {
            val content = runCatching {
                assets.open(path).bufferedReader(Charsets.UTF_8).use { it.readText() }
            }
                .getOrNull()
            if (!content.isNullOrBlank()) return content
        }
        return null
    }

    internal fun parseKeyListJson(json: String, out: MutableSet<String>) {
        val trimmed = json.trim()
        val array: JSONArray? =
            when {
                trimmed.startsWith("[") -> runCatching { JSONArray(trimmed) }.getOrNull()
                trimmed.startsWith("{") -> runCatching { JSONObject(trimmed).optJSONArray("keys") }.getOrNull()
                else -> null
            }
        if (array == null) return
        for (i in 0 until array.length()) {
            val key = array.optString(i, "").trim()
            if (TranslateRules.isSafeStaticKey(key)) out.add(key)
        }
    }
}
