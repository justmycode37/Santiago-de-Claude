package app.omniroute.santiago.widget

import android.content.Context
import app.omniroute.santiago.BoardWidget

/**
 * What the rest of the app calls about the departures widget and the launcher shortcuts' words.
 *
 * Call [onLanguageChanged] after the app language was saved (`santiago.shared` / `app-language`), e.g. from
 * `AppLocalization.setLanguage()` or where `Preferences` writes it: every departures widget on the home screen is drawn
 * again in the new language from what it already has (no network, nothing rewritten, no ask to the engine). Cheap and
 * safe to call on any thread, with no widget placed, or more than once.
 */
object WidgetLocalization {
    @JvmStatic
    fun onLanguageChanged(context: Context) {
        try {
            BoardWidget.languageChanged(context.applicationContext)
        } catch (e: Exception) {
            android.util.Log.w("Santiago", "departures widget language: $e")
        }
    }
}

/**
 * The three built-in launcher shortcuts' labels (res/xml/shortcuts.xml: Home, Work, Departures) in the APP language.
 * The XML ones follow the phone's language (values-de/-fr/-it); a launcher shows them in the app language only if the
 * app publishes them as dynamic shortcuts with these labels (ids "home", "work", "departures", the same links).
 */
object ShortcutText {
    data class Label(val short: String, val long: String)

    @JvmStatic
    fun home(language: String): Label =
        when (WidgetText.resolve(language)) {
            "de" -> Label("Heimweg", "Reise nach Hause")
            "fr" -> Label("Maison", "Trajet vers la maison")
            "it" -> Label("Casa", "Viaggio verso casa")
            else -> Label("Home", "Trip home")
        }

    @JvmStatic
    fun work(language: String): Label =
        when (WidgetText.resolve(language)) {
            "de" -> Label("Arbeit", "Reise zur Arbeit")
            "fr" -> Label("Travail", "Trajet vers le travail")
            "it" -> Label("Lavoro", "Viaggio verso il lavoro")
            else -> Label("Work", "Trip to work")
        }

    @JvmStatic
    fun departures(language: String): Label =
        when (WidgetText.resolve(language)) {
            "de" -> Label("Abfahrten", "Abfahrten in deiner Nähe")
            "fr" -> Label("Départs", "Départs près de vous")
            "it" -> Label("Partenze", "Partenze vicino a te")
            else -> Label("Departures", "Departures near you")
        }

    @JvmStatic fun home(context: Context): Label = home(WidgetText.languageOf(context))

    @JvmStatic fun work(context: Context): Label = work(WidgetText.languageOf(context))

    @JvmStatic fun departures(context: Context): Label = departures(WidgetText.languageOf(context))
}
