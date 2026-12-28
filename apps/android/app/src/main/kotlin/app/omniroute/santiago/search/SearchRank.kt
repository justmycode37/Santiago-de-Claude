package app.omniroute.santiago.search

import app.omniroute.santiago.isStation
import app.omniroute.santiago.storage.Recent
import app.omniroute.santiago.storage.SavedPlace
import app.omniroute.santiago.storage.metres
import app.omniroute.santiago.storage.samePlace
import java.text.Normalizer
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import kante.v1.Coord
import kante.v1.Place
import kante.v1.PlaceKind
import kotlin.math.log10
import kotlin.math.min
import kotlin.math.pow

// Pure search helpers: reading what was typed, matching categories in four languages, ranking the engine's
// answers and merging saved places and history into the list. No Android here, so the JVM tests run them as they are.
// The web counterparts: src/app/search-rank.ts, search-fill.ts, search-places.ts and categories.ts.

private val COMBINING_MARKS = Regex("\\p{Mn}+")
private val WHITESPACE_RUN = Regex("\\s+")
private val COMMA_SPACE = Regex("\\s*,\\s*")
private val TRAILING_COMMA_SPACE = Regex("[,\\s]+$")
private val PLACE_DETAIL_RE = Regex("(?:^|· )([1-9]\\d{3} \\p{L}[^·]*)")
private val HOUSE_SUFFIX_RE = Regex("^ ?\\d+ ?[a-z]?$", RegexOption.IGNORE_CASE)
private val HAS_LETTER_RE = Regex("\\p{L}")

/**
 * Allocation-minimal folding identical to [app.omniroute.santiago.storage.folded], avoiding per-call Regex compilation
 * and skipping Unicode NFD normalization on pure ASCII strings.
 */
internal fun foldFast(value: String): String {
    if (value.isEmpty()) return ""
    var ascii = true
    var cleanLower = true
    var prevSpace = true
    for (i in value.indices) {
        val c = value[i]
        if (c.code >= 128) {
            ascii = false
            break
        }
        if (c in 'A'..'Z') cleanLower = false
        if (c.isWhitespace()) {
            if (c != ' ' || prevSpace) cleanLower = false
            prevSpace = true
        } else {
            prevSpace = false
        }
    }
    if (ascii) {
        if (cleanLower && !prevSpace) return value
        val sb = StringBuilder(value.length)
        var space = true
        for (i in value.indices) {
            val c = value[i]
            if (c.isWhitespace()) {
                if (!space) {
                    sb.append(' ')
                    space = true
                }
            } else {
                sb.append(if (c in 'A'..'Z') (c.code + 32).toChar() else c)
                space = false
            }
        }
        if (sb.isNotEmpty() && sb[sb.length - 1] == ' ') sb.setLength(sb.length - 1)
        return sb.toString()
    }
    return Normalizer.normalize(value.lowercase(Locale.ROOT), Normalizer.Form.NFD)
        .replace(COMBINING_MARKS, "")
        .replace("ß", "ss")
        .replace(WHITESPACE_RUN, " ")
        .trim()
}

/** Splits folded text into alphanumeric tokens without allocating Regex instances. */
internal fun tokenizeWords(text: String): List<String> {
    val folded = foldFast(text)
    if (folded.isEmpty()) return emptyList()
    val out = ArrayList<String>(4)
    var start = -1
    for (i in folded.indices) {
        val c = folded[i]
        if (c.isLetterOrDigit()) {
            if (start < 0) start = i
        } else if (start >= 0) {
            out.add(folded.substring(start, i))
            start = -1
        }
    }
    if (start >= 0) out.add(folded.substring(start))
    return out
}

// ---------- What was typed ----------

/** "closest", "nächste", "le plus proche", "near me", "in der Nähe", "qui vicino" … (folded, no accents). */
private val NEAR_START =
    Regex(
        "^(?:(?:find|show|where is|where are|wo ist|wo sind|wo gibt es|ou est|ou sont|dove|dov'e|cerca)\\s+)?" +
            "(?:(?:the|a|an|some|any|der|die|das|ein|eine|einen|le|la|les|un|une|des|il|lo|gli|uno|una)\\s+)?" +
            "(?:closest|nearest|next|nachste[rsn]?|naheste[rsn]?|plus proche|piu vicin[oaie])\\s+",
    )
private val ARTICLE_START = Regex("^(?:the|a|an|some|any|ein|eine|einen|un|une|des|uno|una)\\s+")
private val NEAR_END =
    Regex(
        "\\s+(?:near me|near here|nearby|around me|around here|close by|close to me|" +
            "in der nahe|in meiner nahe|hier in der nahe|in der umgebung|um mich|hier|" +
            "pres de moi|pres d'ici|a proximite|autour de moi|le plus proche|la plus proche|les plus proches|" +
            "vicino a me|qui vicino|nelle vicinanze|piu vicin[oaie]|vicino)$",
    )

/** "open now" in English, German, French and Italian (apps/web/src/places.ts OPEN_NOW). */
private val OPEN_NOW =
    Regex(
        "(?:^|\\s)(?:open now|opened now|open right now|jetzt offen|jetzt geoffnet|offen jetzt|geoffnet jetzt|" +
            "ouvert maintenant|ouvert en ce moment|aperto ora|aperto adesso)(?=\\s|$)|\\s(?:geoffnet|offen|ouvert|aperto)$",
    )

/** Words that say a stop is meant: the engine wants every word in the name, so they go, and its stops lead. */
private val STOP_WORDS =
    Regex(
        "\\b(?:bus ?stop|tram ?stop|train ?station|railway station|bushaltestelle|tramhaltestelle|haltestelle|" +
            "arret|arret de bus|fermata|stop|station)\\b",
    )
/** A platform or stop edge at the end: "Bern Gleis 7", "Lausanne voie 70", "Zytglogge Kante B". */
private val PLATFORM_WORDS =
    Regex(
        "^(.+?)[\\s,]+(?:(?:train|tram|bus)\\s+)?(?:gleis|gl\\.?|track|platform|plattform|quai|voie|v\\.|binario|bin\\.|kante|perron|bay|steig)\\s*(\\d{1,2}[a-z]?|[a-z])$",
    )
/** A Swiss postcode with its town at the end, "…, 8001 Zürich", or alone. */
private val POSTCODE = Regex("(?:^|[\\s,])([1-9]\\d{3})(?:\\s+(\\p{L}[\\p{L} .'-]*))?$")
/**
 * A house number after the street: "12", "12a", "12 bis", "7-9", "29,31", "12/14". Not a number and a word ("Rue du 1
 * Mai", "Route 12 Sud").
 */
private val HOUSE_NUMBER =
    Regex("^(.*\\S)\\s+(\\d+(?:\\s?(?:bis|ter|quater)|[a-z])?(?:\\s*[./,-]\\s*\\d*[a-z]?)*)$", RegexOption.IGNORE_CASE)
private val STREET_WORD =
    Regex(
        "(?:strasse|str\\.?|gasse|weg|platz|allee|rain|ring|halde|matte|rue|avenue|av\\.|chemin|ch\\.|route|rte|place|boulevard|bd|quai|" +
            "via|viale|piazza|vicolo|corso|contrada)\\b",
    )

internal data class QueryIntent(
    /** What the engine is asked: the text without near words and stop words, commas made spaces. */
    val text: String,
    /** "closest …", "… near me": a kind of place around here was asked for. */
    val near: Boolean = false,
    /** "bus stop …", "Haltestelle …": stops first. */
    val stop: Boolean = false,
    /** "Bern Gleis 7": the stop alone ("Bern"), and the platform ("7"). */
    val platformOf: String? = null,
    val platform: String? = null,
    /** "Kramgasse 12", "Bahnhofstrasse 10 8001 Zürich": the house number asked for. */
    val houseNumber: String? = null,
    /** "8001" or "8001 Zürich" at the end. */
    val postcode: String? = null,
)

/** The text without "open now", and whether it was there ("pharmacy open now" -> "pharmacy" to true). */
internal fun splitOpenNow(text: String): Pair<String, Boolean> {
    val f = foldFast(text)
    val match = OPEN_NOW.find(f) ?: return text to false
    val rest =
        (f.substring(0, match.range.first) + " " + f.substring(match.range.last + 1))
            .replace(WHITESPACE_RUN, " ")
            .trim()
    return if (rest.isNotEmpty()) rest to true else text to false
}

internal fun stripNear(text: String): Pair<String, Boolean> {
    val q = foldFast(text)
    var out = q.replace(NEAR_END, "").replace(NEAR_START, "")
    val near = out != q
    out = out.replace(ARTICLE_START, "")
    return out.trim() to near
}

/** What was typed, read as the web's kanteParse() reads it, plus the house number and postcode of an address. */
internal fun parseQuery(raw: String): QueryIntent {
    val trimmed = raw.replace(WHITESPACE_RUN, " ").trim().take(200)
    if (trimmed.isEmpty()) return QueryIntent("")
    val q = foldFast(trimmed)
    val (withoutNear, near) = stripNear(trimmed)
    // keep the text's own case and accents for the engine where nothing was taken away
    var text = if (withoutNear == q) trimmed else withoutNear
    val foldedText = foldFast(text)
    val stop = STOP_WORDS.containsMatchIn(foldedText) && foldedText.replace(STOP_WORDS, "").isNotBlank()
    if (stop) text = foldedText.replace(STOP_WORDS, " ").replace(WHITESPACE_RUN, " ").trim()
    val currentFolded = if (stop) text else foldedText
    val platform = PLATFORM_WORDS.matchEntire(currentFolded)
    val postcode =
        POSTCODE.find(text)?.takeIf { it.range.first > 0 || it.groupValues[2].isNotBlank() || text.length == 4 }
    val street = HOUSE_NUMBER.matchEntire(text.replace(POSTCODE, "").replace(TRAILING_COMMA_SPACE, ""))
    val house =
        street
            ?.takeIf { platform == null }
            ?.takeIf { it.groupValues[1].length >= 3 && HAS_LETTER_RE.containsMatchIn(it.groupValues[1]) }
            ?.groupValues
            ?.get(2)
    return QueryIntent(
        text = text.replace(COMMA_SPACE, " ").trim(),
        near = near,
        stop = stop,
        platformOf = platform?.groupValues?.get(1)?.trim(),
        platform = platform?.groupValues?.get(2),
        houseNumber = house,
        postcode = postcode?.groupValues?.get(1),
    )
}

/** Whether a text looks like an address being typed: a street word, or a word then a house number. */
internal fun looksLikeAddress(text: String): Boolean {
    val intent = parseQuery(text)
    return intent.houseNumber != null || STREET_WORD.containsMatchIn(foldFast(text))
}

// ---------- Categories ----------

/**
 * More words for the bundled categories (categories.json), in the four Swiss languages and English, folded. Keyed by
 * the category's label. The bundled words stay; these only add to them.
 */
private val EXTRA_WORDS: Map<String, List<String>> =
    mapOf(
            "Restaurants" to
                listOf(
                    "restaurante",
                    "trattoria",
                    "osteria",
                    "brasserie",
                    "beizli",
                    "wirtschaft",
                    "gasthaus",
                    "gasthof",
                    "pizzeria",
                    "pizza",
                    "eating",
                    "ristoranti",
                ),
            "Food" to listOf("something to eat", "etwas essen", "zum essen", "da mangiare", "a manger", "nourriture"),
            "Fast food" to listOf("burger", "kebab", "döner", "doner", "take-away", "imbissbude"),
            "Cafés" to
                listOf("café", "caffe", "caffè", "bar caffe", "coffee shop", "kaffi", "cafe bar", "salon de the"),
            "Bars" to listOf("kneipe", "beiz", "brasserie", "birreria", "cocktail", "cocktails", "wine bar", "weinbar"),
            "Bakeries" to
                listOf("baker", "backer", "beck", "patisserie", "konditorei", "panificio", "croissant", "gipfeli"),
            "Ice cream" to listOf("glacé", "glace", "gelati", "glaces", "eisdiele"),
            "Supermarkets" to
                listOf(
                    "migros",
                    "coop",
                    "denner",
                    "aldi",
                    "lidl",
                    "spar",
                    "volg",
                    "food shop",
                    "lebensmittelladen",
                    "alimentari",
                    "alimentation",
                    "grocery store",
                ),
            "Kiosks" to listOf("kiosque", "chiosco", "edicola", "zeitungen", "newsagent", "k kiosk"),
            "Pharmacies" to
                listOf("apotheken", "pharmacies", "farmacie", "drogerien", "droguerie", "medikamente", "medicine"),
            "Hospitals" to listOf("spitaler", "notaufnahme", "pronto soccorso", "a&e", "urgence"),
            "Doctors" to listOf("arzte", "hausarzt", "medecins", "medici", "physician", "permanence", "walk-in"),
            "Dentists" to listOf("zahnarzte", "zahnklinik", "dentistes", "dentisti"),
            "Toilets" to
                listOf(
                    "wcs",
                    "toilettes",
                    "bagno",
                    "bagni",
                    "servizi",
                    "klo",
                    "loo",
                    "washroom",
                    "restroom",
                    "toiletten",
                    "public toilet",
                    "public toilets",
                    "offentliches wc",
                    "offentliche toilette",
                    "offentliche toiletten",
                    "toilettes publiques",
                    "wc pubblico",
                    "bagni pubblici",
                ),
            "Drinking water" to listOf("water", "wasser", "eau potable", "fontana", "acqua potabile", "fountains"),
            "Cash machines" to
                listOf("cash machines", "geldautomaten", "distributeur", "bancomats", "bankomat", "money"),
            "Banks" to listOf("banken", "banques", "banche"),
            "Post offices" to
                listOf("post offices", "postamt", "postfilialen", "la poste", "ufficio postale", "bureau de poste"),
            "Town halls & migration offices" to
                listOf(
                    "municipio",
                    "hotel de ville",
                    "commune",
                    "permesso",
                    "permis de sejour",
                    "aufenthaltsbewilligung",
                    "migration",
                ),
            "Police" to listOf("polizeiposten", "posto di polizia", "polizeistelle"),
            "Hotels" to
                listOf(
                    "hotels",
                    "hôtel",
                    "alberghi",
                    "pension",
                    "jugendherberge",
                    "auberge",
                    "ostello",
                    "motel",
                    "sleep",
                    "ubernachten",
                    "dormir",
                    "dormire",
                ),
            "Museums" to listOf("musees", "musei", "ausstellung", "exhibition", "exposition", "mostra"),
            "Sights" to
                listOf(
                    "sehenswurdigkeiten",
                    "curiosites",
                    "attrazioni",
                    "monument",
                    "denkmal",
                    "landmark",
                    "landmarks",
                    "aussichtspunkt",
                    "point de vue",
                ),
            "Parks" to listOf("parks", "parchi", "jardin", "giardino", "stadtpark", "grun", "grunflache"),
            "Playgrounds" to listOf("spielplatze", "parco giochi", "aire de jeux", "kids", "kinder"),
            "Libraries" to listOf("bibliotheken", "bibliotheques", "biblioteche", "stadtbibliothek", "bucherei"),
            "Gyms" to listOf("fitnessstudio", "salle de sport", "palestra", "workout", "crossfit"),
            "Swimming" to listOf("swim", "schwimmen", "nager", "nuotare", "piscines"),
            "Cinemas" to listOf("cinema", "cinemas", "cine", "kinos", "film", "films"),
            "Theatres" to
                listOf("theatre", "theater", "teatro", "theatres", "oper", "opera", "concerts", "konzerte", "concerto"),
            "Schools" to listOf("schulen", "ecoles", "scuole", "schulhaus"),
            "Universities" to
                listOf("universitaten", "universites", "universita", "eth", "epfl", "fachhochschule", "campus"),
            "Churches" to
                listOf(
                    "kirchen",
                    "eglises",
                    "chiese",
                    "kathedrale",
                    "cathedrale",
                    "cattedrale",
                    "kapelle",
                    "chapelle",
                    "cappella",
                    "mosquee",
                    "moschea",
                    "sinagoga",
                ),
            "Hairdressers" to
                listOf("coiffeuse", "parrucchiere", "barbiere", "friseursalon", "salon de coiffure", "haare"),
            "Laundry" to listOf("lavanderia", "wascherei", "pressing", "chemische reinigung", "dry cleaning"),
            "Parking" to listOf("parkhauser", "parking lot", "parcheggio", "stationnement", "park and ride", "p+r"),
            "Charging stations" to listOf("charger", "e-auto laden", "ricarica", "borne de recharge", "supercharger"),
            "Petrol stations" to
                listOf("benzin", "diesel", "essence", "benzina", "distributore", "station-service", "gas"),
            "Bike rental" to
                listOf(
                    "bike",
                    "bikes",
                    "bicycle",
                    "velos",
                    "fahrrad",
                    "fahrradverleih",
                    "location de velos",
                    "noleggio bici",
                    "bike share",
                    "donkey republic",
                ),
        )
        .mapValues { (_, words) -> words.map(::foldFast) }

/** Singular and plural forms, roughly ("apotheken" → "apotheke", "pharmacies" → "pharmacy", "museums" → "museum"). */
private fun forms(word: String): Set<String> = buildSet {
    add(word)
    if (word.length > 4) {
        if (word.endsWith("ies")) add(word.dropLast(3) + "y")
        if (word.endsWith("en")) {
            add(word.dropLast(1))
            add(word.dropLast(2))
        }
        if (word.endsWith("s")) add(word.dropLast(1))
        if (word.endsWith("e") || word.endsWith("i")) add(word.dropLast(1))
    }
}

internal fun stemPhrase(word: String): String {
    if (' ' !in word) return stemSingle(word)
    return word.split(' ').joinToString(" ", transform = ::stemSingle)
}

private fun stemSingle(w: String): String =
    when {
        w.length > 4 && w.endsWith("ies") -> w.dropLast(3) + "y"
        w.length > 3 && w.endsWith("s") && !w.endsWith("ss") -> w.dropLast(1)
        else -> w
    }

/** Precomputed normalized tables per [Category] so typing and cold-open never re-fold or re-allocate word lists. */
internal class CategoryIndex(category: Category) {
    val foldedLabel: String = foldFast(category.label)
    val allWords: List<String> = category.words.map(::foldFast) + EXTRA_WORDS[category.label].orEmpty()
    val wordSet: Set<String> = HashSet<String>(allWords.size + 1).apply { addAll(allWords) }
    val matchForms: Set<String> =
        HashSet<String>((allWords.size + 1) * 2).apply {
            add(foldedLabel)
            for (w in allWords) addAll(forms(w))
        }
    val stemmedNames: Set<String> =
        HashSet<String>(allWords.size + 1).apply {
            for (w in allWords) add(stemPhrase(w))
            add(stemPhrase(foldedLabel))
        }
    val asksCustomer: Boolean = stemmedNames.any { it.contains("customer") }
}

private val categoryIndices = ConcurrentHashMap<Category, CategoryIndex>(64)

internal fun Category.index(): CategoryIndex =
    categoryIndices[this]
        ?: CategoryIndex(this).also {
            if (categoryIndices.size > 256) categoryIndices.clear()
            categoryIndices[this] = it
        }

/** All words of a category, bundled and extra. */
internal fun Category.allWords(): List<String> = index().allWords

private fun Category.matches(q: String): Boolean {
    if (q.isEmpty()) return false
    val idx = index()
    if (q == idx.foldedLabel || q in idx.matchForms) return true
    return forms(q).any { it in idx.matchForms }
}

/**
 * A category named by the whole text (without "near me", "closest", "open now" and the like), in any of the languages.
 * A brand that is also a category word ("migros") only counts with a near word: "Migros" alone is searched by name.
 */
internal fun matchCategory(categories: List<Category>, text: String): Category? {
    val (withoutOpen, _) = splitOpenNow(text)
    val (q, near) = stripNear(withoutOpen)
    if (q.length < 2) return null
    val brand = q in BRANDS
    if (brand && !near) return null
    return categories.firstOrNull { it.matches(q) }
}

/** Shop names that are also category words: searched by name unless "near me" / "closest" goes with them. */
private val BRANDS =
    setOf(
        "migros",
        "coop",
        "denner",
        "aldi",
        "lidl",
        "spar",
        "volg",
        "publibike",
        "postomat",
        "bancomat",
        "eth",
        "epfl",
    )

/**
 * Categories a text being typed may be the start of ("apoth" → Pharmacies), for the suggestion row; a full match first.
 */
internal fun suggestCategories(categories: List<Category>, text: String, limit: Int = 2): List<Category> {
    val (withoutOpen, _) = splitOpenNow(text)
    val (q, _) = stripNear(withoutOpen)
    if (q.length < 3) return emptyList()
    val exact = categories.filter { it.matches(q) }
    val prefix =
        if (q.length < 4) emptyList()
        else
            categories.filter { c ->
                val idx = c.index()
                c !in exact &&
                    (idx.foldedLabel.startsWith(q) || idx.allWords.any { it.length > q.length && it.startsWith(q) })
            }
    return (exact + prefix).filterNot { q in BRANDS && it in prefix }.distinct().take(limit)
}

private val IN_PLACE =
    Regex(
        "^(.+?)\\s+(?:in der nahe von|in|near|around|bei|beim|nahe|pres de|vers|a cote de|vicino a|presso)\\s+(.{2,})$",
    )

/** "restaurants in Bern", "Apotheke beim Bahnhof", "café près de la gare": a category and where to look. */
internal fun categoryInPlace(categories: List<Category>, text: String): Pair<Category, String>? {
    val (withoutOpen, _) = splitOpenNow(text)
    val q = foldFast(withoutOpen)
    val m = IN_PLACE.matchEntire(q) ?: return null
    val (what, where) = m.destructured
    if (stripNear(where).first.isEmpty()) return null
    val category = matchCategory(categories, what) ?: return null
    // the place keeps the text's own spelling for the engine
    val cleaned = withoutOpen.trim()
    val original = cleaned.takeLast(where.length).takeIf { foldFast(it) == where } ?: where
    return category to original
}

// ---------- Ranking ----------

/** At most this many places down for being far away (web search-rank.ts NEAR_PULL). */
internal const val NEAR_PULL = 1.5
private const val FAR_KM = 200.0
private const val SAME_NAME_KM = 30.0

internal fun nearPull(km: Double): Double {
    if (!(km > 0)) return 0.0
    return NEAR_PULL * min(1.0, log10(1 + km) / log10(1 + FAR_KM))
}

private fun namesOf(title: String): List<String> {
    val t = foldFast(title)
    val k = t.lastIndexOf(", ")
    return if (k < 0) listOf(t) else listOf(t, t.substring(k + 2))
}

private val SETTLEMENT = Regex("^(City|Town|Village|Hamlet|Suburb|Quarter|Neighbourhood|Locality|Isolated dwelling)$")
private val NON_DEST_ICONS = setOf("city", "village", "mountain", "water", "nature", "postcode")

/**
 * Whether a result is a destination place whose card opens on tap and which "See N places on the map" shows (web
 * search.ts isPlaceResult()): POIs such as restaurants, pharmacies, shops, toilets, museums and parks — not stations,
 * addresses, coordinates, settlements, postcodes, mountains or lakes.
 */
internal fun isPlaceDestination(place: Place): Boolean {
    if (place.isStation || place.kind != PlaceKind.PLACE_KIND_POI) return false
    if (place.id.startsWith("swisstopo:")) return false
    if (place.id.startsWith("pl:") || place.id.startsWith("ev:")) return true
    if (place.category.equals("Postcode", ignoreCase = true)) return false
    if (place.icon.lowercase(Locale.ROOT) in NON_DEST_ICONS) return false
    val head = place.detail.substringBefore(" · ").trim()
    if (head.equals("Municipality", ignoreCase = true) || head.startsWith("Postcode", ignoreCase = true)) return false
    return !SETTLEMENT.matches(head)
}

/** A town mapped twice (a node and its area) once: the first. Two shops of one name stay two shops. */
internal fun onceEach(places: List<Place>): List<Place> {
    val seen = HashSet<String>(places.size)
    return places.filter { p ->
        val kind = p.detail.substringBefore(" · ")
        !SETTLEMENT.matches(kind) || seen.add(foldFast(p.name) + "|" + p.detail)
    }
}

private fun isToiletPlace(place: Place): Boolean {
    if (place.isStation || place.kind != PlaceKind.PLACE_KIND_POI) return false
    val ic = place.icon.lowercase(Locale.ROOT)
    if (ic == "toilet" || ic == "toilets" || ic == "wc") return true
    val cat = foldFast(place.category.ifBlank { place.detail.substringBefore(" · ") })
    return cat == "toilets" || cat == "toilet" || cat.contains("toilet") || cat == "wc"
}

/**
 * Whether two results represent the same physical place, including across sources (Kante `poi:`/`st:`/`addr:`, bundled
 * `pl:`, swisstopo `swisstopo:`, or blank IDs). Distinct non-blank IDs from the same non-station source stay distinct
 * (e.g. separate OSM toilets).
 */
internal fun sameSearchPlace(a: Place, b: Place): Boolean {
    if (samePlace(a, b)) return true
    if (!a.hasPos() || !b.hasPos()) return false
    val sameSource =
        a.id.isNotBlank() &&
            b.id.isNotBlank() &&
            a.id.substringBefore(':') == b.id.substringBefore(':') &&
            !(a.isStation && b.isStation)
    if (sameSource) return false
    val dist = metres(a.pos, b.pos)
    // A station can span several platforms. At street scale that same radius
    // would hide separate facilities, or even a different house number.
    if (a.isStation || b.isStation)
        return a.isStation && b.isStation && dist < 150 && foldFast(a.name) == foldFast(b.name)
    if (isToiletPlace(a) || isToiletPlace(b)) return dist < 5 && isToiletPlace(a) && isToiletPlace(b)
    if (a.kind == PlaceKind.PLACE_KIND_ADDRESS || b.kind == PlaceKind.PLACE_KIND_ADDRESS)
        return dist < 30 && foldFast(a.name) == foldFast(b.name)
    return dist < 10 && foldFast(a.name) == foldFast(b.name)
}

/** The same place once: the first of each (the engine's), an offline stop only if the engine has not got it. */
internal fun distinctPlaces(places: List<Place>): List<Place> {
    if (places.size <= 1) return places
    val out = ArrayList<Place>(places.size)
    for (p in places) if (out.none { sameSearchPlace(it, p) }) out.add(p)
    return out
}

/** How well a result's name fits the text: 0 the very name, 1 a name that starts with it, 2 every word, 3 else. */
internal fun nameFit(name: String, text: String): Int {
    val q = foldFast(text)
    if (q.isEmpty()) return 3
    val names = namesOf(name)
    return when {
        names.any { it == q } -> 0
        names.any { it.startsWith(q) } -> 1
        typedMatch(name, text) -> 2
        else -> 3
    }
}

/**
 * One list from the engine's answer (and the offline stops): the engine's own order leads, with
 * - stops first when a stop was asked for ("bus stop …"), and the station named exactly what was typed on top;
 * - the address with the house number typed before the street's other numbers;
 * - a small pull towards where you are (GPS only, never the map centre), as on the web: nothing moves more than one
 *   place. A list of a kind of place (`nearestFirst`) is nearest first already and stays as it is.
 */
internal fun rankResults(
    text: String,
    places: List<Place>,
    here: Coord?,
    nearestFirst: Boolean = false,
): List<Place> {
    val list = onceEach(distinctPlaces(places))
    if (nearestFirst || list.size < 2) return list
    val intent = parseQuery(text)
    val typed = foldFast(intent.platformOf ?: intent.text)
    val house = intent.houseNumber?.let(::foldFast)
    fun km(p: Place) = if (here == null || !p.hasPos()) Double.NaN else metres(here, p.pos) / 1000.0
    val named = list.filter { typed.isNotEmpty() && typed in namesOf(it.name) }
    val nearestNamed = named.map(::km).filterNot(Double::isNaN).minOrNull() ?: Double.POSITIVE_INFINITY
    val scored = list.mapIndexed { i, p ->
        val d = km(p)
        val exact = typed.isNotEmpty() && foldFast(p.name) == typed && !(d > SAME_NAME_KM && nearestNamed < d / 10)
        var s = i + if (exact || d.isNaN()) 0.0 else nearPull(d)
        val station = p.kind == PlaceKind.PLACE_KIND_STATION || p.id.startsWith("st:")
        if (station && exact) s -= 100.0
        if (intent.stop && station) s -= 50.0
        if (house != null && p.kind == PlaceKind.PLACE_KIND_ADDRESS) {
            val number = HOUSE_NUMBER.matchEntire(p.name)?.groupValues?.get(2)?.let(::foldFast)
            if (number == house) s -= 40.0 else if (number != null && number.startsWith(house)) s -= 20.0
        }
        if (intent.postcode != null && p.detail.contains(intent.postcode)) s -= 1.0
        Triple(p, i, s)
    }
    return scored.sortedWith(compareBy<Triple<Place, Int, Double>> { it.third }.thenBy { it.second }).map { it.first }
}

// ---------- Filling the box (↖) ----------

private val DIGITS = Regex("\\d+")

/**
 * What ↖ puts in the box for a suggestion (web search-fill.ts fillText()): an address without its house number while no
 * number of your own is typed yet, ready for the one you want; else the whole name. Always with a space after it.
 */
internal fun fillText(title: String, address: Boolean, typed: String): String {
    val name = title.replace(WHITESPACE_RUN, " ").trim()
    if (name.isEmpty()) return typed
    val m = if (address) HOUSE_NUMBER.matchEntire(name) else null
    if (m != null && m.groupValues[1].length >= 2 && HAS_LETTER_RE.containsMatchIn(m.groupValues[1])) {
        val inStreet = DIGITS.findAll(m.groupValues[1]).map { it.value }.toList()
        val mine = DIGITS.findAll(typed).map { it.value }.toList()
        val own = mine.size > inStreet.size || mine.withIndex().any { (i, n) -> !inStreet[i].startsWith(n) }
        if (!own) return m.groupValues[1] + " "
    }
    return "$name "
}

/** Where an address lies, from its grey line ("8001 Zürich", also within "Address · 8001 Zürich"); null else. */
internal fun placeOf(address: Boolean, detail: String): String? {
    if (!address) return null
    return PLACE_DETAIL_RE.find(detail.replace(WHITESPACE_RUN, " "))?.groupValues?.get(1)?.trim()
}

/** Whether `text` still begins with the filled `street`. */
internal fun onStreet(text: String, street: String): Boolean {
    val t = text.replace(WHITESPACE_RUN, " ").trim()
    val st = street.replace(WHITESPACE_RUN, " ").trim()
    return st.isNotEmpty() && t.length >= st.length && t.substring(0, st.length).equals(st, ignoreCase = true)
}

/**
 * After ↖ put a street from `place` in the box, a house number alone after it is searched in that town ("Bahnhofstrasse
 * 10" → "Bahnhofstrasse 10 8001 Zürich"): else another town's street of that name may lead.
 */
internal fun withPlace(text: String, street: String, place: String): String {
    val t = text.replace(WHITESPACE_RUN, " ").trim()
    val st = street.replace(WHITESPACE_RUN, " ").trim()
    if (st.isEmpty() || t.length <= st.length || !onStreet(t, st)) return text
    return if (HOUSE_SUFFIX_RE.matches(t.substring(st.length))) "$t $place" else text
}

// ---------- Saved places and history while typing ----------

internal fun matchesTokens(name: String, queryTokens: List<String>): Boolean {
    if (queryTokens.isEmpty()) return false
    val nameWords = tokenizeWords(name)
    if (nameWords.isEmpty()) return false
    return queryTokens.all { w -> nameWords.any { it.startsWith(w) } }
}

/** Every typed word starts a word of the name, accents ignored ("zur hb" → "Zürich HB"). */
internal fun typedMatch(name: String, text: String): Boolean {
    val words = tokenizeWords(text)
    return matchesTokens(name, words)
}

private val ROLE_WORDS =
    mapOf(
        "home" to listOf("home", "zuhause", "zu hause", "daheim", "heim", "maison", "chez moi", "casa"),
        "work" to listOf("work", "arbeit", "buro", "geschaft", "office", "travail", "bureau", "lavoro", "ufficio"),
    )

/**
 * Saved places the text matches: by the name you gave it, its own name, or "home" / "work" in any language. Home and
 * Work first. Matched here on the device: a saved label never goes into a request.
 */
internal fun savedMatches(places: List<SavedPlace>, text: String, limit: Int = 3): List<SavedPlace> {
    if (places.isEmpty()) return emptyList()
    val q = foldFast(text)
    if (q.isEmpty()) return emptyList()
    val tokens = tokenizeWords(q)
    return places
        .filter { p ->
            matchesTokens(p.label, tokens) ||
                matchesTokens(p.place.name, tokens) ||
                (q.length >= 2 && ROLE_WORDS[p.role].orEmpty().any { it.startsWith(q) })
        }
        .sortedBy { if (it.role == "fav") 1 else 0 }
        .take(limit)
}

/**
 * History entries the text matches (places and categories, not trips), not those saved or among the results already.
 */
internal fun recentMatches(
    recents: List<Recent>,
    text: String,
    results: List<Place>,
    saved: List<SavedPlace>,
    now: Long,
    limit: Int = 2,
): List<Recent> {
    if (recents.isEmpty()) return emptyList()
    val q = foldFast(text)
    if (q.length < 2) return emptyList()
    val tokens = tokenizeWords(q)
    if (tokens.isEmpty()) return emptyList()
    return recents
        .asSequence()
        .filter { it.origin == null }
        .filter { r ->
            val to = r.destination
            if (to != null)
                matchesTokens(to.name, tokens) &&
                    results.none { sameSearchPlace(it, to) } &&
                    saved.none { sameSearchPlace(it.place, to) }
            else r.category != null && matchesTokens(r.label, tokens)
        }
        .sortedByDescending { it.weight(now) }
        .take(limit)
        .toList()
}

/** The engine's results without the places shown above them as saved places. */
internal fun withoutSaved(results: List<Place>, saved: List<SavedPlace>): List<Place> {
    if (results.isEmpty() || saved.isEmpty()) return results
    return results.filter { r -> saved.none { sameSearchPlace(it.place, r) } }
}

// ---------- A kind of place ----------

private const val FAME_FROM = 50
private const val FAME_HALF = 15.0
private const val UNNAMED_M = 250.0

/**
 * An engine place without its own name, called by its kind ("Toilets", "Cash machine (UBS)"): web places.ts UNNAMED_M.
 */
private fun isUnnamedKindPlace(place: Place): Boolean {
    val cat = place.category
    return cat.isNotEmpty() && (place.name == cat || place.name.startsWith("$cat ("))
}

/**
 * A list of a kind of place, nearest first, a well-known one counting as nearer (web search-places.ts fameKey()): each
 * FAME_HALF points of prominence over FAME_FROM halve its distance; unnamed kind entries count slightly farther. The
 * engine's order breaks ties.
 */
internal fun bestFirst(places: List<Place>): List<Place> {
    if (places.size <= 1) return places
    return places
        .withIndex()
        .sortedWith(
            compareBy<IndexedValue<Place>> { (_, p) ->
                    val baseDist = if (p.hasDistM()) p.distM.toDouble() else Double.MAX_VALUE / 4
                    val d = baseDist + if (isUnnamedKindPlace(p)) UNNAMED_M else 0.0
                    val fame = if (p.hasProminence()) (p.prominence - FAME_FROM).coerceAtLeast(0) else 0
                    if (fame == 0) d else d / 2.0.pow(fame / FAME_HALF)
                }
                .thenBy { it.index },
        )
        .map { it.value }
}
