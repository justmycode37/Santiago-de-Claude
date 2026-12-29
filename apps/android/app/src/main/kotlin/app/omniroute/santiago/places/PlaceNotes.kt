package app.omniroute.santiago.places

import java.util.Locale

// The map builders add these notes next to free-form OSM descriptions. Only
// translate complete generated fields, never a fragment of a contributor's text.
private val mapNotes =
    mapOf(
        "The toilet of this place, in or by the building." to
            Triple(
                "Die Toilette befindet sich im oder beim Gebäude.",
                "Les toilettes se trouvent dans le bâtiment ou juste à côté.",
                "Il bagno si trova all’interno o accanto all’edificio.",
            ),
        "Staffed mountain hut: a toilet for guests is assumed, it is not mapped." to
            Triple(
                "Bewartete Hütte. Eine Gästetoilette wird vermutet, ist aber nicht auf der Karte erfasst.",
                "Cabane gardiennée. Elle dispose probablement de toilettes pour les hôtes, sans indication sur la carte.",
                "Capanna custodita. Si presume che ci sia un bagno per gli ospiti, ma non è indicato sulla mappa.",
            ),
        "Shown at the middle of the station, the exact spot is not recorded." to
            Triple(
                "Der Punkt zeigt die Mitte des Bahnhofs. Der genaue Standort ist unbekannt.",
                "Le repère indique le centre de la gare. L’emplacement exact est inconnu.",
                "Il segnaposto indica il centro della stazione. La posizione esatta è sconosciuta.",
            ),
        "Anyone may use this toilet without buying anything while the business is open." to
            Triple(
                "Während der Öffnungszeiten darfst du die Toilette auch ohne Einkauf benutzen.",
                "Pendant les heures d’ouverture, tout le monde peut utiliser ces toilettes sans obligation d’achat.",
                "Durante gli orari di apertura tutti possono usare questo bagno senza obbligo di acquisto.",
            ),
        "Free for customers." to Triple("Für Gäste gratis.", "Gratuit pour la clientèle.", "Gratis per i clienti."),
    )

// Complements of “Drinking water” and “Showers” from build-amenities.mts.
private val facilitySites =
    mapOf(
        "toilet" to Triple("bei der Toilette", "près des toilettes", "presso i servizi igienici"),
        "shelter" to Triple("beim Unterstand", "à l’abri", "presso il riparo"),
        "watering trough" to Triple("bei der Tränke", "à l’abreuvoir", "presso l’abbeveratoio"),
        "water point" to Triple("an der Wasserstelle", "au point d’eau", "presso il punto d’acqua"),
        "public bath" to Triple("im Bad", "aux bains publics", "presso i bagni pubblici"),
        "mountain hut" to Triple("bei der Berghütte", "à la cabane de montagne", "presso la capanna"),
        "unstaffed hut" to
            Triple("bei der unbewarteten Hütte", "à la cabane non gardiennée", "presso la capanna non custodita"),
        "campsite" to Triple("auf dem Campingplatz", "au camping", "presso il campeggio"),
        "caravan site" to
            Triple("auf dem Wohnmobilstellplatz", "sur l’aire de camping-cars", "nell’area di sosta per camper"),
        "picnic site" to Triple("beim Picknickplatz", "à l’aire de pique-nique", "presso l’area picnic"),
        "well" to Triple("am Brunnen", "au puits", "presso il pozzo"),
        "spring" to Triple("an der Quelle", "à la source", "alla sorgente"),
        "rest area" to Triple("auf dem Rastplatz", "sur l’aire de repos", "nell’area di sosta"),
        "marina" to Triple("im Jachthafen", "au port de plaisance", "al porto turistico"),
        "sports centre" to Triple("im Sportzentrum", "au centre sportif", "presso il centro sportivo"),
        "bathing place" to Triple("bei der Badestelle", "sur le lieu de baignade", "presso l’area balneare"),
        "lido" to Triple("im Strandbad", "à la plage", "al lido"),
    )

internal fun localizedPlaceNote(label: String, value: String, language: String): String {
    if (label != "About" && label != "Fee") return value
    val lang = language.substringBefore('-').substringBefore('_').lowercase(Locale.ROOT)
    if (lang != "de" && lang != "fr" && lang != "it") return value
    fun Triple<String, String, String>.local() =
        when (lang) {
            "fr" -> second
            "it" -> third
            else -> first
        }
    if (label == "Fee") {
        val suffix = "for some of the toilets"
        if (value.endsWith(" $suffix")) return value.removeSuffix(suffix) + (localizedPlaceUi(suffix, lang) ?: suffix)
        return mapNotes[value]?.local() ?: value
    }
    fun note(text: String): String {
        mapNotes[text]?.let {
            return it.local()
        }
        if (!text.endsWith('.')) return text
        val head =
            when {
                text.startsWith("Drinking water of this ") -> Triple("Trinkwasser", "Eau potable", "Acqua potabile")
                text.startsWith("Showers of this ") -> Triple("Duschen", "Douches", "Docce")
                else -> return text
            }
        val site = facilitySites[text.substringAfter(" of this ").dropLast(1)] ?: return text
        return "${head.local()} ${site.local()}."
    }
    return if (" · " in value) value.split(" · ").joinToString(" · ", transform = ::note) else note(value)
}
