package app.omniroute.santiago.i18n

import java.io.File
import java.io.FileNotFoundException
import java.io.InputStream
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

class NativeStringsGapCoverageTest {
    private val languages = listOf("de", "fr", "it")

    private object EmptyAssets : TranslationAssetSource {
        override fun list(path: String): List<String> = emptyList()

        override fun open(path: String): InputStream = throw FileNotFoundException(path)
    }

    @Test
    fun staticAuditGapsResolveInSwissGermanFrenchAndItalian() {
        val expected =
            mapOf(
                // Map chrome & settings
                "Buildings in 3D" to Triple("Gebäude in 3D", "Bâtiments en 3D", "Edifici in 3D"),
                "Events on the map" to Triple("Anlässe auf der Karte", "Événements sur la carte", "Eventi sulla mappa"),
                "Clear all confirmed trips saved on this device?" to
                    Triple(
                        "Alle bestätigten Reisen auf diesem Gerät löschen?",
                        "Effacer tous les trajets confirmés enregistrés sur cet appareil ?",
                        "Cancellare tutti i viaggi confermati salvati su questo dispositivo?",
                    ),
                "You see events matching any option you turn on, and language courses with “New to Switzerland”. With all off, you see every event." to
                    Triple(
                        "Sie sehen Anlässe zu jeder eingeschalteten Option und mit «Neu in der Schweiz» auch Sprachkurse. Sind alle aus, sehen Sie alle Anlässe.",
                        "Vous voyez les événements correspondant à chaque option activée, et les cours de langue avec « Nouveau en Suisse ». Si tout est désactivé, vous voyez tous les événements.",
                        "Vedi gli eventi che corrispondono a ogni opzione attiva e, con «Nuovo in Svizzera», i corsi di lingua. Con tutto disattivato vedi tutti gli eventi.",
                    ),
                // Search verbs (it matches shared/i18n/it.json)
                "See" to Triple("Anzeigen", "Voir", "Vedi"),
                "Show" to Triple("Anzeigen", "Afficher", "Mostra"),
                // Journeys, leeway alternatives, delay speech, ride block (partial web matches preserved)
                "Change to" to Triple("Umsteigen:", "Correspondance vers", "Cambio:"),
                "tight" to Triple("knapp", "juste", "stretto"),
                "there {1}" to Triple("dort {1}", "arrivée {1}", "arrivo {1}"),
                "then" to Triple("dann", "puis", "poi"),
                "also" to Triple("auch", "aussi", "anche"),
                "minute" to Triple("Minute", "minute", "minuto"),
                "minutes" to Triple("Minuten", "minutes", "minuti"),
                "late" to Triple("Verspätung", "de retard", "di ritardo"),
                "early" to Triple("früher", "d’avance", "di anticipo"),
                "and {1} more" to Triple("und {1} weitere", "et {1} de plus", "e altri {1}"),
                "Stop following the trip" to
                    Triple("Reise nicht mehr mitverfolgen", "Ne plus suivre le trajet", "Smetti di seguire il viaggio"),
                "Already on" to Triple("Bereits in", "Déjà à bord de", "Già a bordo di"),
                "since {1}" to Triple("seit {1}", "depuis {1}", "da {1}"),
                "Then stops at" to Triple("Hält danach in", "S’arrête ensuite à", "Poi ferma a"),
                "at" to Triple("in", "à", "a"),
            )

        for (lang in languages) {
            val words = TranslationAssets.immediateOfflineDictionary(lang)
            for ((english, triple) in expected) {
                val want =
                    when (lang) {
                        "de" -> triple.first
                        "fr" -> triple.second
                        else -> triple.third
                    }
                assertEquals("$english [$lang]", want, TranslateRules.resolveTranslation(english, words))
            }
        }
    }

    @Test
    fun dynamicCallSiteKeysAndNumberMaskedTemplatesResolveOffline() {
        val dynamicExpected =
            mapOf(
                // MapChrome CornerMenuSlot.Events accessibility labels
                "Show events" to Triple("Anlässe zeigen", "Afficher les événements", "Mostra eventi"),
                "Show places" to Triple("Orte zeigen", "Afficher les lieux", "Mostra luoghi"),
                "Show events and places" to
                    Triple("Events und Orte anzeigen", "Afficher événements et lieux", "Mostra eventi e luoghi"),
                // AddonsScreen remembered descriptions (hiking, ski, mtb)
                "Swiss hiking routes and your GPX hikes, with the journey to the start." to
                    Triple(
                        "Schweizer Wanderrouten und eigene GPX-Wanderungen, mit der Verbindung zum Start.",
                        "Les itinéraires de randonnée suisses et vos randonnées GPX, avec le trajet jusqu’au départ.",
                        "I percorsi escursionistici svizzeri e le tue escursioni GPX, con il viaggio fino alla partenza.",
                    ),
                "Pistes, lifts and the quickest way on skis to a hut or a lift." to
                    Triple(
                        "Pisten, Lifte und der schnellste Weg auf Ski zu einer Hütte oder einem Lift.",
                        "Pistes, remontées et le chemin le plus rapide à skis vers une cabane ou une remontée.",
                        "Piste, impianti e la via più rapida con gli sci verso un rifugio o un impianto.",
                    ),
                "Bike trails, the lifts that carry bikes and the quickest way by bike to a hut, a shop or a lift." to
                    Triple(
                        "Biketrails, die Lifte, die Velos mitnehmen, und der schnellste Weg mit dem Velo zu einer Hütte, einem Laden oder einem Lift.",
                        "Sentiers VTT, remontées qui prennent les vélos et le chemin le plus rapide à vélo vers une cabane, un magasin ou une remontée.",
                        "Sentieri per bici, impianti che trasportano le bici e la via più rapida in bici verso un rifugio, un negozio o un impianto.",
                    ),
                // RideBlock compass directions
                "north" to Triple("Norden", "nord", "nord"),
                "north-east" to Triple("Nordosten", "nord-est", "nord-est"),
                "east" to Triple("Osten", "est", "est"),
                "south-east" to Triple("Südosten", "sud-est", "sud-est"),
                "south" to Triple("Süden", "sud", "sud"),
                "south-west" to Triple("Südwesten", "sud-ouest", "sud-ovest"),
                "west" to Triple("Westen", "ouest", "ovest"),
                "north-west" to Triple("Nordwesten", "nord-ouest", "nord-ovest"),
                // MapPlacePopup mixed-fee row (French gap in web dictionary; de and it match web)
                "for some of the toilets" to
                    Triple("bei einigen WC-Anlagen", "pour une partie des toilettes", "per alcuni servizi igienici"),
                // Search POI diet tags
                "Vegan" to Triple("Vegan", "Végane", "Vegana"),
                "Vegetarian" to Triple("Vegetarisch", "Végétarien", "Vegetariana"),
            )

        val allowlist = TranslationAssets.loadStaticAllowlist(EmptyAssets)
        for (lang in languages) {
            val words = TranslationAssets.immediateOfflineDictionary(lang)
            for ((english, triple) in dynamicExpected) {
                val want =
                    when (lang) {
                        "de" -> triple.first
                        "fr" -> triple.second
                        else -> triple.third
                    }
                assertEquals("$english [$lang]", want, TranslateRules.resolveTranslation(english, words))
                assertTrue("Expected in static allowlist: $english", english in allowlist)
            }
        }

        val de = TranslationAssets.immediateOfflineDictionary("de")
        val fr = TranslationAssets.immediateOfflineDictionary("fr")
        val itWords = TranslationAssets.immediateOfflineDictionary("it")

        // Number-masked resolution for saved trip counts, extra chain items, and Swiss grid coordinates
        assertEquals("1 gespeicherte Reise", TranslateRules.resolveTranslation("1 saved trip", de))
        assertEquals("4 gespeicherte Reisen", TranslateRules.resolveTranslation("4 saved trips", de))
        assertEquals("1 trajet enregistré", TranslateRules.resolveTranslation("1 saved trip", fr))
        assertEquals("4 trajets enregistrés", TranslateRules.resolveTranslation("4 saved trips", fr))
        assertEquals("1 viaggio salvato", TranslateRules.resolveTranslation("1 saved trip", itWords))
        assertEquals("4 viaggi salvati", TranslateRules.resolveTranslation("4 saved trips", itWords))

        assertEquals("und 2 weitere", TranslateRules.resolveTranslation("and 2 more", de))
        assertEquals("et 2 de plus", TranslateRules.resolveTranslation("and 2 more", fr))
        assertEquals("e altri 2", TranslateRules.resolveTranslation("and 2 more", itWords))

        assertEquals(
            "Landeskoordinaten 2600000 / 1200000",
            TranslateRules.resolveTranslation("Swiss grid 2600000 / 1200000", de),
        )
        assertEquals(
            "Coordonnées nationales 2600000 / 1200000",
            TranslateRules.resolveTranslation("Swiss grid 2600000 / 1200000", fr),
        )
        assertEquals(
            "Coordinate nazionali 2600000 / 1200000",
            TranslateRules.resolveTranslation("Swiss grid 2600000 / 1200000", itWords),
        )

        // Formatted templates preserve dynamic stop names and times without putting interpolated values in the table
        assertEquals(
            "seit Bern",
            TranslateRules.formatTemplate("since {1}", { TranslateRules.resolveTranslation(it, de) ?: it }, "Bern"),
        )
        assertEquals(
            "arrivée 14:32",
            TranslateRules.formatTemplate("there {1}", { TranslateRules.resolveTranslation(it, fr) ?: it }, "14:32"),
        )
        assertNotNull(TranslateRules.allowlistedQueryKey("4 saved trips", allowlist))
    }

    @Test
    fun interpolatedRuntimeValuesAreNotStoredAsStaticKeys() {
        val bogusInterpolated =
            listOf(
                "north side of Bundesgasse",
                "since Bern",
                "there 14:32",
                "1 saved trip",
                "4 saved trips",
                "and 2 more",
                "Show \${name.lowercase()}",
            )
        for (bogus in bogusInterpolated) {
            assertFalse("Interpolated value must not be a table key: $bogus", bogus in NativeOfflineDictionary.keys)
        }
    }

    @Test
    fun settingsWordsPassedAsVariablesResolveOffline() {
        val expected =
            mapOf(
                "Balanced" to Triple("Ausgewogen", "Équilibré", "Equilibrato"),
                "App theme" to Triple("App-Design", "Thème de l’app", "Tema dell’app"),
                "Done" to Triple("Fertig", "Terminé", "Fatto"),
                // Screen reader state, which must not wait for the full dictionaries.
                "Expanded" to Triple("Ausgeklappt", "Développé", "Espanso"),
                "Collapsed" to Triple("Eingeklappt", "Réduit", "Compresso"),
            )
        val allowlist = TranslationAssets.loadStaticAllowlist(EmptyAssets)
        for (lang in languages) {
            val words = TranslationAssets.immediateOfflineDictionary(lang)
            for ((english, triple) in expected) {
                val want =
                    when (lang) {
                        "de" -> triple.first
                        "fr" -> triple.second
                        else -> triple.third
                    }
                assertEquals("$english [$lang]", want, TranslateRules.resolveTranslation(english, words))
                assertTrue("Expected in static allowlist: $english", english in allowlist)
            }
        }

        // Exact parity with the web dictionaries so switching from immediate offline to loaded web assets never shifts
        // text.
        val root =
            generateSequence(File(System.getProperty("user.dir") ?: ".").absoluteFile) { it.parentFile }
                .firstOrNull { File(it, "shared/i18n/de.json").isFile }
        if (root != null) {
            for (lang in languages) {
                val web = JSONObject(File(root, "shared/i18n/$lang.json").readText(Charsets.UTF_8))
                assertEquals(
                    "Balanced [$lang] must match shared/i18n/$lang.json",
                    web.getString("Balanced"),
                    TranslationAssets.immediateOfflineDictionary(lang)["Balanced"],
                )
            }
        }
    }
}
