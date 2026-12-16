package app.omniroute.santiago.stations

import androidx.compose.runtime.Composable
import app.omniroute.santiago.ui.currentTranslationSnapshot

/**
 * Offline German, French and Italian wording for the generic English words in station level names
 * ("Street level", "Lower level", "University terrace", "Level -1", "Platforms & Bus") and entrance names
 * ("Bahnhofplatz (station building)", "Bus terminal (Bays A–D)", "South side (west underpass)") as the
 * station models ship them (the stations3d scripts, built from OpenStreetMap and ATLAS).
 *
 * Only whole known generic words are translated, alone or in a list ("&", ",", "/", "and") or in a trailing bracket.
 * Everything else (street, square and building names, operator names, platform refs, station names) stays exactly as
 * it is, so a real place name is never "parsed": a name with no known generic word returns `null`.
 * Display only: the raw model names stay the routing keys and the measurement texts.
 * Returns `null` for English, other languages, or text without any known generic word, so callers keep the raw name.
 * Pure and local: nothing is sent anywhere. Sentences are [translateStationStep]'s job.
 */
internal fun translateStationLevelName(english: String, language: String): String? = StationLabelWords.translate(english, language)

/** An entrance name (the same generic words, plus the building and bus words); see [translateStationLevelName]. */
internal fun translateStationEntranceName(english: String, language: String): String? = StationLabelWords.translate(english, language)

/** A level name for the floor chips and the position line: translated when generic, as it is otherwise. */
@Composable
internal fun trLevelName(name: String): String = translateStationLevelName(name, currentTranslationSnapshot().language) ?: name

/** An entrance name for the start and end pickers: translated when generic, as it is otherwise. */
@Composable
internal fun trEntranceName(name: String): String = translateStationEntranceName(name, currentTranslationSnapshot().language) ?: name

private object StationLabelWords {
    private class W(val de: String, val fr: String, val it: String, val compoundDe: Boolean = false)

    private class Compass(val de: String, val fr: String, val it: String)

    private val compass: Map<String, Compass> = mapOf(
        "north" to Compass("Nord", "nord", "nord"),
        "south" to Compass("Süd", "sud", "sud"),
        "east" to Compass("Ost", "est", "est"),
        "west" to Compass("West", "ouest", "ovest"),
        "north-east" to Compass("Nordost", "nord-est", "nord-est"),
        "north-west" to Compass("Nordwest", "nord-ouest", "nord-ovest"),
        "south-east" to Compass("Südost", "sud-est", "sud-est"),
        "south-west" to Compass("Südwest", "sud-ouest", "sud-ovest"),
        "ne" to Compass("Nordost", "nord-est", "nord-est"),
        "nw" to Compass("Nordwest", "nord-ouest", "nord-ovest"),
        "se" to Compass("Südost", "sud-est", "sud-est"),
        "sw" to Compass("Südwest", "sud-ouest", "sud-ovest"),
    )

    /** Words that stand alone and may also carry a compass point ("west underpass" → "Unterführung West"). */
    private val withCompass: Map<String, W> = mapOf(
        "underpass" to W("Unterführung", "passage souterrain", "sottopassaggio"),
        "passage" to W("Passage", "passage", "passaggio"),
        "footbridge" to W("Passerelle", "passerelle", "passerella"),
        "overpass" to W("Überführung", "passerelle", "sovrappasso"),
        "bridge" to W("Brücke", "pont", "ponte"),
        "side" to W("seite", "côté", "lato", compoundDe = true),
        "wing" to W("flügel", "aile", "ala", compoundDe = true),
        "entrance" to W("Eingang", "entrée", "ingresso"),
        "exit" to W("Ausgang", "sortie", "uscita"),
        "access" to W("Zugang", "accès", "accesso"),
        "approach" to W("Zugang", "accès", "accesso"),
        "hall" to W("Halle", "hall", "atrio"),
        "forecourt" to W("Vorplatz", "parvis", "piazzale"),
        "station forecourt" to W("Bahnhofvorplatz", "parvis de la gare", "piazzale della stazione"),
        "crossing" to W("Überquerung", "traversée", "attraversamento"),
        "stairs" to W("Treppe", "escalier", "scala"),
        "ramp" to W("Rampe", "rampe", "rampa"),
        "lift" to W("Lift", "ascenseur", "ascensore"),
        "station building" to W("Bahnhofgebäude", "bâtiment de la gare", "edificio della stazione"),
    )

    private val words: Map<String, W> = withCompass + mapOf(
        // levels
        "street level" to W("Strassenebene", "niveau de la rue", "livello della strada"),
        "ground level" to W("Erdgeschoss", "rez-de-chaussée", "pianterreno"),
        "ground floor" to W("Erdgeschoss", "rez-de-chaussée", "pianterreno"),
        "first floor" to W("erstes Obergeschoss", "premier étage", "primo piano"),
        "upper floor" to W("Obergeschoss", "étage supérieur", "piano superiore"),
        "lower floor" to W("Untergeschoss", "étage inférieur", "piano inferiore"),
        "upper level" to W("obere Ebene", "niveau supérieur", "livello superiore"),
        "lower level" to W("untere Ebene", "niveau inférieur", "livello inferiore"),
        "platform level" to W("Perronebene", "niveau des quais", "livello dei binari"),
        "track level" to W("Gleisebene", "niveau des voies", "livello dei binari"),
        "concourse level" to W("Hallenebene", "niveau du hall", "livello dell'atrio"),
        "mezzanine level" to W("Zwischengeschoss", "mezzanine", "mezzanino"),
        "gallery level" to W("Galerieebene", "niveau de la galerie", "livello della galleria"),
        "shopping level" to W("Einkaufsebene", "niveau des commerces", "livello dei negozi"),
        "terrace level" to W("Terrassenebene", "niveau de la terrasse", "livello della terrazza"),
        "upper deck" to W("Oberdeck", "pont supérieur", "ponte superiore"),
        "lower deck" to W("Unterdeck", "pont inférieur", "ponte inferiore"),
        "upper street" to W("obere Strasse", "rue supérieure", "strada superiore"),
        "lower plaza" to W("untere Plaza", "place inférieure", "piazza inferiore"),
        "terrace" to W("Terrasse", "terrasse", "terrazza"),
        "university terrace" to W("Universitätsterrasse", "terrasse de l'université", "terrazza dell'università"),
        "mezzanine" to W("Zwischengeschoss", "mezzanine", "mezzanino"),
        "gallery" to W("Galerie", "galerie", "galleria"),
        "basement" to W("Untergeschoss", "sous-sol", "seminterrato"),
        // passages
        "underpasses" to W("Unterführungen", "passages souterrains", "sottopassaggi"),
        "main underpass" to W("Hauptunterführung", "passage souterrain principal", "sottopassaggio principale"),
        "central underpass" to W("zentrale Unterführung", "passage souterrain central", "sottopassaggio centrale"),
        "station underpass" to W("Bahnhofunterführung", "passage souterrain de la gare", "sottopassaggio della stazione"),
        "underground passage" to W("unterirdischer Gang", "passage souterrain", "passaggio sotterraneo"),
        "passages" to W("Passagen", "passages", "passaggi"),
        "lower passages" to W("untere Passagen", "passages inférieurs", "passaggi inferiori"),
        "footbridges" to W("Passerellen", "passerelles", "passerelle"),
        "tunnel" to W("Tunnel", "tunnel", "galleria"),
        // platforms and transport
        "platform" to W("Perron", "quai", "marciapiede"),
        "platforms" to W("Perrons", "quais", "marciapiedi"),
        "tram" to W("Tram", "tram", "tram"),
        "bus" to W("Bus", "bus", "bus"),
        "tram/bus" to W("Tram/Bus", "tram/bus", "tram/bus"),
        "bus station" to W("Busbahnhof", "gare routière", "autostazione"),
        "bus terminal" to W("Busterminal", "terminal de bus", "terminal bus"),
        "bus terminals" to W("Busterminals", "terminaux de bus", "terminal bus"),
        "bus hub" to W("Busknoten", "pôle de bus", "nodo bus"),
        "bus stop" to W("Bushaltestelle", "arrêt de bus", "fermata dell'autobus"),
        "bus stops" to W("Bushaltestellen", "arrêts de bus", "fermate dell'autobus"),
        "bus bay" to W("Buskante", "quai de bus", "corsia bus"),
        "coach terminal" to W("Carterminal", "terminal des cars", "terminal dei pullman"),
        "ferry pier" to W("Schiffsteg", "débarcadère", "pontile"),
        "harbour" to W("Hafen", "port", "porto"),
        "cable car" to W("Seilbahn", "télécabine", "funivia"),
        "car park" to W("Parkhaus", "parking", "parcheggio"),
        "parking" to W("Parkplatz", "parking", "parcheggio"),
        "forecourt" to W("Vorplatz", "parvis", "piazzale"),
        // building
        "main hall" to W("Haupthalle", "hall principal", "atrio principale"),
        "station hall" to W("Bahnhofhalle", "hall de la gare", "atrio della stazione"),
        "station concourse" to W("Bahnhofhalle", "hall de la gare", "atrio della stazione"),
        "concourse" to W("Halle", "hall", "atrio"),
        "atrium" to W("Atrium", "atrium", "atrio"),
        "main entrance" to W("Haupteingang", "entrée principale", "ingresso principale"),
        "historic station building" to W("historisches Bahnhofgebäude", "bâtiment historique de la gare", "edificio storico della stazione"),
        "station access" to W("Bahnhofzugang", "accès à la gare", "accesso alla stazione"),
        "lifts" to W("Lifte", "ascenseurs", "ascensori"),
        "escalator" to W("Rolltreppe", "escalator", "scala mobile"),
        "footpath" to W("Fussweg", "chemin piéton", "sentiero pedonale"),
        "cycle path" to W("Radweg", "piste cyclable", "pista ciclabile"),
        "zebra crossing" to W("Fussgängerstreifen", "passage pour piétons", "passaggio pedonale"),
        "town centre" to W("Stadtzentrum", "centre-ville", "centro città"),
        "lake side" to W("Seeseite", "côté lac", "lato lago"),
        "hillside" to W("Hangseite", "côté colline", "lato collina"),
        "path from the north" to W("Weg von Norden", "chemin depuis le nord", "percorso da nord"),
        "path from the south" to W("Weg von Süden", "chemin depuis le sud", "percorso da sud"),
    )

    private const val REF = """(?:[A-Z]|\d+[a-z]?)"""
    private const val REFS = """$REF(?:(?:\s?[/–-]\s?|\s&\s)$REF)*"""
    private val operators = "SBB/BLS|SBB|S-Bahn|BLS|MGB|RBS|SZU|NStCM"
    private val operatorRe = Regex("""^($operators) (.+)$""")
    private val platformRefRe = Regex("""^(?:($operators) )?(platforms?) ($REFS)$""", RegexOption.IGNORE_CASE)
    private val bayRe = Regex("""^(bus )?(bays?) ($REFS)$""", RegexOption.IGNORE_CASE)
    private val busRefRe = Regex("""^bus ($REFS)$""", RegexOption.IGNORE_CASE)
    private val levelRe = Regex("""^level\s*([-−–]?\d+)$""", RegexOption.IGNORE_CASE)
    private val compassRe = Regex("""^(north-east|north-west|south-east|south-west|north|south|east|west|ne|nw|se|sw) (.+)$""", RegexOption.IGNORE_CASE)
    private val parenRe = Regex("""^(.+?) \((.+)\)$""")
    private val loneRef = Regex("""^(?:[A-Z]|\d+[a-z]?)$""")
    private val refTail = Regex("""(?i)\b(?:bays?|bus|platforms?) $REF$""")

    private fun normLang(language: String): String? {
        val l = language.lowercase().substringBefore('-').substringBefore('_')
        return if (l == "de" || l == "fr" || l == "it") l else null
    }

    fun translate(english: String, language: String): String? {
        val lang = normLang(language) ?: return null
        val text = english.trim()
        if (text.isEmpty()) return null
        val out = go(text, lang) ?: return null
        val cap = out.replaceFirstChar { it.uppercase() }
        return if (cap == text) null else cap
    }

    private fun W.pick(lang: String) = when (lang) { "de" -> de; "fr" -> fr; else -> it }
    private fun Compass.pick(lang: String) = when (lang) { "de" -> de; "fr" -> fr; else -> it }

    private fun sep(s: String, lang: String): String = if (s == " and ") when (lang) { "de" -> " und "; "fr" -> " et "; else -> " e " } else s

    /** The translation of [s], or null when it holds no known generic word at all. */
    private fun go(s: String, lang: String): String? {
        val parts = splitTop(s)
        if (parts.size == 1) return single(s, lang)
        var any = false
        val sb = StringBuilder()
        parts.forEachIndexed { i, (sepBefore, part) ->
            if (i > 0) sb.append(sep(sepBefore, lang))
            val t = single(part, lang)
            if (t != null) any = true
            sb.append(t ?: part)
        }
        return if (any) sb.toString() else null
    }

    private fun single(s: String, lang: String): String? {
        atom(s, lang)?.let { return it }
        val m = parenRe.matchEntire(s) ?: return null
        val head = m.groupValues[1]
        val inner = m.groupValues[2]
        if (inner.count { it == '(' } != inner.count { it == ')' }) return null
        val h = single(head, lang)
        val p = go(inner, lang)
        if (h == null && p == null) return null
        return "${h ?: head} (${p ?: inner})"
    }

    private fun atom(s: String, lang: String): String? {
        val low = s.lowercase()
        words[low]?.let { return it.pick(lang) }
        levelRe.matchEntire(s)?.let {
            val n = it.groupValues[1].replace('-', '−').replace('–', '−')
            return when (lang) { "de" -> "Ebene $n"; "fr" -> "Niveau $n"; else -> "Livello $n" }
        }
        platformRefRe.matchEntire(s)?.let {
            val op = it.groupValues[1].takeIf { o -> o.isNotEmpty() }?.let { o -> "$o " } ?: ""
            val plural = it.groupValues[2].lowercase().endsWith("s")
            val noun = when (lang) {
                "de" -> if (plural) "Gleise" else "Gleis"
                "fr" -> if (plural) "voies" else "voie"
                else -> if (plural) "binari" else "binario"
            }
            return "$op$noun ${it.groupValues[3]}"
        }
        bayRe.matchEntire(s)?.let {
            val bus = it.groupValues[1].isNotEmpty()
            val plural = it.groupValues[2].lowercase().endsWith("s")
            val noun = when (lang) {
                "de" -> (if (bus) "Buskante" else "Kante") + (if (plural) "n" else "")
                "fr" -> (if (bus) "quai de bus" else "quai").let { n -> if (plural) (if (bus) "quais de bus" else "quais") else n }
                else -> (if (bus) "corsia bus" else "corsia").let { n -> if (plural) (if (bus) "corsie bus" else "corsie") else n }
            }
            return "$noun ${it.groupValues[3]}"
        }
        busRefRe.matchEntire(s)?.let { return "${if (lang == "de") "Bus" else "bus"} ${it.groupValues[1]}" }
        compass[low]?.let { return it.pick(lang) }
        operatorRe.matchEntire(s)?.let {
            val rest = atom(it.groupValues[2], lang) ?: return@let
            return "${it.groupValues[1]} $rest"
        }
        compassRe.matchEntire(s)?.let { m ->
            val c = compass[m.groupValues[1].lowercase()] ?: return@let
            val w = withCompass[m.groupValues[2].lowercase()] ?: return@let
            return when (lang) {
                "de" -> if (w.compoundDe) c.de + w.de else "${w.de} ${c.de}"
                "fr" -> "${w.fr} ${c.fr}"
                else -> "${w.it} ${c.it}"
            }
        }
        return null
    }

    /** Top-level list parts with the separator before each ("&", ", ", "/", "and"); brackets and bay/platform ref lists stay whole. */
    private fun splitTop(s: String): List<Pair<String, String>> {
        val seps = listOf(" & ", ", ", " / ", " and ")
        val raw = ArrayList<Pair<String, String>>()
        var depth = 0
        var start = 0
        var sepBefore = ""
        var i = 0
        while (i < s.length) {
            val ch = s[i]
            if (ch == '(') depth++ else if (ch == ')') depth = (depth - 1).coerceAtLeast(0)
            val hit = if (depth == 0) seps.firstOrNull { s.startsWith(it, i) } else null
            if (hit != null) {
                raw.add(sepBefore to s.substring(start, i))
                sepBefore = hit
                i += hit.length
                start = i
            } else i++
        }
        raw.add(sepBefore to s.substring(start))
        // "Bays A & B", "Bus 36, 37", "Platforms 1 & 2": a lone ref belongs to the list before it
        val out = ArrayList<Pair<String, String>>()
        for ((sp, part) in raw) {
            val prev = out.lastOrNull()
            if (prev != null && sp.isNotEmpty() && loneRef.matches(part) && refTail.containsMatchIn(prev.second)) {
                out[out.size - 1] = prev.first to (prev.second + sp + part)
            } else out.add(sp to part)
        }
        return out
    }
}
