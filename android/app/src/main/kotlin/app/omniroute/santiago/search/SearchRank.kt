package app.omniroute.santiago.search

import app.omniroute.santiago.storage.Recent
import app.omniroute.santiago.storage.SavedPlace
import app.omniroute.santiago.storage.folded
import app.omniroute.santiago.storage.metres
import app.omniroute.santiago.storage.samePlace
import kante.v1.Coord
import kante.v1.Place
import kante.v1.PlaceKind
import kotlin.math.log10
import kotlin.math.min

// Pure search helpers: reading what was typed, matching categories in four languages, ranking the engine's
// answers and merging saved places and history into the list. No Android here, so the JVM tests run them as they are.
// The web counterparts: src/app/search-rank.ts, search-fill.ts, search-places.ts and categories.ts.

// ---------- What was typed ----------

/** "closest", "nächste", "le plus proche", "near me", "in der Nähe", "qui vicino" … (folded, no accents). */
private val NEAR_START = Regex(
    "^(?:(?:find|show|where is|where are|wo ist|wo sind|wo gibt es|ou est|ou sont|dove|dov'e|cerca)\\s+)?" +
        "(?:(?:the|a|an|some|any|der|die|das|ein|eine|einen|le|la|les|un|une|des|il|lo|gli|uno|una)\\s+)?" +
        "(?:closest|nearest|next|nachste[rsn]?|naheste[rsn]?|plus proche|piu vicin[oaie])\\s+",
)
private val ARTICLE_START = Regex("^(?:the|a|an|some|any|ein|eine|einen|un|une|des|uno|una)\\s+")
private val NEAR_END = Regex(
    "\\s+(?:near me|near here|nearby|around me|around here|close by|close to me|" +
        "in der nahe|in meiner nahe|hier in der nahe|in der umgebung|um mich|hier|" +
        "pres de moi|pres d'ici|a proximite|autour de moi|le plus proche|la plus proche|les plus proches|" +
        "vicino a me|qui vicino|nelle vicinanze|piu vicin[oaie]|vicino)$",
)

/** Words that say a stop is meant: the engine wants every word in the name, so they go, and its stops lead. */
private val STOP_WORDS = Regex(
    "\\b(?:bus ?stop|tram ?stop|train ?station|railway station|bushaltestelle|tramhaltestelle|haltestelle|" +
        "arret|arret de bus|fermata|stop|station)\\b",
)
/** A platform or stop edge at the end: "Bern Gleis 7", "Lausanne voie 70", "Zytglogge Kante B". */
private val PLATFORM_WORDS = Regex(
    "^(.+?)[\\s,]+(?:(?:train|tram|bus)\\s+)?(?:gleis|gl\\.?|track|platform|plattform|quai|voie|v\\.|binario|bin\\.|kante|perron|bay|steig)\\s*(\\d{1,2}[a-z]?|[a-z])$",
)
/** A Swiss postcode with its town at the end, "…, 8001 Zürich", or alone. */
private val POSTCODE = Regex("(?:^|[\\s,])([1-9]\\d{3})(?:\\s+(\\p{L}[\\p{L} .'-]*))?$")
/** A house number after the street: "12", "12a", "12 bis", "7-9", "29,31", "12/14". Not a number and a word
 * ("Rue du 1 Mai", "Route 12 Sud"). */
private val HOUSE_NUMBER = Regex("^(.*\\S)\\s+(\\d+(?:\\s?(?:bis|ter|quater)|[a-z])?(?:\\s*[./,-]\\s*\\d*[a-z]?)*)$", RegexOption.IGNORE_CASE)
private val STREET_WORD = Regex(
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

internal fun stripNear(text: String): Pair<String, Boolean> {
    val q = folded(text).trim()
    var out = q.replace(NEAR_END, "").replace(NEAR_START, "")
    val near = out != q
    out = out.replace(ARTICLE_START, "")
    return out.trim() to near
}

/** What was typed, read as the web's kanteParse() reads it, plus the house number and postcode of an address. */
internal fun parseQuery(raw: String): QueryIntent {
    val trimmed = raw.replace(Regex("\\s+"), " ").trim().take(200)
    if (trimmed.isEmpty()) return QueryIntent("")
    val q = folded(trimmed)
    val (withoutNear, near) = stripNear(trimmed)
    // keep the text's own case and accents for the engine where nothing was taken away
    var text = if (withoutNear == q) trimmed else withoutNear
    val stop = STOP_WORDS.containsMatchIn(folded(text)) && folded(text).replace(STOP_WORDS, "").isNotBlank()
    if (stop) text = folded(text).replace(STOP_WORDS, " ").replace(Regex("\\s+"), " ").trim()
    val platform = PLATFORM_WORDS.matchEntire(folded(text))
    val postcode = POSTCODE.find(text)?.takeIf { it.range.first > 0 || it.groupValues[2].isNotBlank() || text.length == 4 }
    val street = HOUSE_NUMBER.matchEntire(text.replace(POSTCODE, "").replace(Regex("[,\\s]+$"), ""))
    val house = street?.takeIf { platform == null }?.takeIf { it.groupValues[1].length >= 3 && Regex("\\p{L}").containsMatchIn(it.groupValues[1]) }
        ?.groupValues?.get(2)
    return QueryIntent(
        text = text.replace(Regex("\\s*,\\s*"), " ").trim(),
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
    return intent.houseNumber != null || STREET_WORD.containsMatchIn(folded(text))
}

// ---------- Categories ----------

/** More words for the bundled categories (categories.json), in the four Swiss languages and English, folded.
 * Keyed by the category's label. The bundled words stay; these only add to them. */
private val EXTRA_WORDS: Map<String, List<String>> = mapOf(
    "Restaurants" to listOf("restaurante", "trattoria", "osteria", "brasserie", "beizli", "wirtschaft", "gasthaus",
        "gasthof", "pizzeria", "pizza", "eating", "ristoranti"),
    "Food" to listOf("something to eat", "etwas essen", "zum essen", "da mangiare", "a manger", "nourriture"),
    "Fast food" to listOf("burger", "kebab", "döner", "doner", "take-away", "imbissbude"),
    "Cafés" to listOf("café", "caffe", "caffè", "bar caffe", "coffee shop", "kaffi", "cafe bar", "salon de the"),
    "Bars" to listOf("kneipe", "beiz", "brasserie", "birreria", "cocktail", "cocktails", "wine bar", "weinbar"),
    "Bakeries" to listOf("baker", "backer", "beck", "patisserie", "konditorei", "panificio", "croissant", "gipfeli"),
    "Ice cream" to listOf("glacé", "glace", "gelati", "glaces", "eisdiele"),
    "Supermarkets" to listOf("migros", "coop", "denner", "aldi", "lidl", "spar", "volg", "food shop", "lebensmittelladen",
        "alimentari", "alimentation", "grocery store"),
    "Kiosks" to listOf("kiosque", "chiosco", "edicola", "zeitungen", "newsagent", "k kiosk"),
    "Pharmacies" to listOf("apotheken", "pharmacies", "farmacie", "drogerien", "droguerie", "medikamente", "medicine"),
    "Hospitals" to listOf("spitaler", "notaufnahme", "pronto soccorso", "a&e", "urgence"),
    "Doctors" to listOf("arzte", "hausarzt", "medecins", "medici", "physician", "permanence", "walk-in"),
    "Dentists" to listOf("zahnarzte", "zahnklinik", "dentistes", "dentisti"),
    "Toilets" to listOf("wcs", "toilettes", "bagno", "bagni", "servizi", "klo", "loo", "washroom", "restroom", "toiletten"),
    "Drinking water" to listOf("water", "wasser", "eau potable", "fontana", "acqua potabile", "fountains"),
    "Cash machines" to listOf("cash machines", "geldautomaten", "distributeur", "bancomats", "bankomat", "money"),
    "Banks" to listOf("banken", "banques", "banche"),
    "Post offices" to listOf("post offices", "postamt", "postfilialen", "la poste", "ufficio postale", "bureau de poste"),
    "Town halls & migration offices" to listOf("municipio", "hotel de ville",
        "commune", "permesso", "permis de sejour", "aufenthaltsbewilligung", "migration"),
    "Police" to listOf("polizeiposten", "posto di polizia", "polizeistelle"),
    "Hotels" to listOf("hotels", "hôtel", "alberghi", "pension", "jugendherberge", "auberge", "ostello", "motel",
        "sleep", "ubernachten", "dormir", "dormire"),
    "Museums" to listOf("musees", "musei", "ausstellung", "exhibition", "exposition", "mostra"),
    "Sights" to listOf("sehenswurdigkeiten", "curiosites", "attrazioni", "monument", "denkmal", "landmark", "landmarks",
        "aussichtspunkt", "point de vue"),
    "Parks" to listOf("parks", "parchi", "jardin", "giardino", "stadtpark", "grun", "grunflache"),
    "Playgrounds" to listOf("spielplatze", "parco giochi", "aire de jeux", "kids", "kinder"),
    "Libraries" to listOf("bibliotheken", "bibliotheques", "biblioteche", "stadtbibliothek", "bucherei"),
    "Gyms" to listOf("fitnessstudio", "salle de sport", "palestra", "workout", "crossfit"),
    "Swimming" to listOf("swim", "schwimmen", "nager", "nuotare", "piscines"),
    "Cinemas" to listOf("cinema", "cinemas", "cine", "kinos", "film", "films"),
    "Theatres" to listOf("theatre", "theater", "teatro", "theatres", "oper", "opera", "concerts", "konzerte", "concerto"),
    "Schools" to listOf("schulen", "ecoles", "scuole", "schulhaus"),
    "Universities" to listOf("universitaten", "universites", "universita", "eth", "epfl", "fachhochschule", "campus"),
    "Churches" to listOf("kirchen", "eglises", "chiese", "kathedrale", "cathedrale", "cattedrale", "kapelle",
        "chapelle", "cappella", "mosquee", "moschea", "sinagoga"),
    "Hairdressers" to listOf("coiffeuse", "parrucchiere", "barbiere", "friseursalon", "salon de coiffure", "haare"),
    "Laundry" to listOf("lavanderia", "wascherei", "pressing", "chemische reinigung", "dry cleaning"),
    "Parking" to listOf("parkhauser", "parking lot", "parcheggio", "stationnement", "park and ride", "p+r"),
    "Charging stations" to listOf("charger", "e-auto laden", "ricarica", "borne de recharge", "supercharger"),
    "Petrol stations" to listOf("benzin", "diesel", "essence", "benzina", "distributore", "station-service", "gas"),
    "Bike rental" to listOf("bike", "bikes", "bicycle", "velos", "fahrrad", "fahrradverleih", "location de velos",
        "noleggio bici", "bike share", "donkey republic"),
).mapValues { (_, words) -> words.map(::folded) }

/** All words of a category, bundled and extra. */
internal fun Category.allWords(): List<String> = words + EXTRA_WORDS[label].orEmpty()

/** Singular and plural forms, roughly ("apotheken" → "apotheke", "pharmacies" → "pharmacy", "museums" → "museum"). */
private fun forms(word: String): Set<String> = buildSet {
    add(word)
    if (word.length > 4) {
        if (word.endsWith("ies")) add(word.dropLast(3) + "y")
        if (word.endsWith("en")) { add(word.dropLast(1)); add(word.dropLast(2)) }
        if (word.endsWith("s")) add(word.dropLast(1))
        if (word.endsWith("e") || word.endsWith("i")) add(word.dropLast(1))
    }
}

private fun Category.matches(q: String): Boolean {
    if (q.isEmpty()) return false
    val label = folded(label)
    val all = allWords()
    val qForms = forms(q)
    return q == label || qForms.any { it in all || it == label } || all.any { w -> forms(w).any { it in qForms } }
}

/** A category named by the whole text (without "near me", "closest" and the like), in any of the languages. A brand
 * that is also a category word ("migros") only counts with a near word: "Migros" alone is searched by name. */
internal fun matchCategory(categories: List<Category>, text: String): Category? {
    val (q, near) = stripNear(text)
    if (q.length < 2) return null
    val brand = q in BRANDS
    if (brand && !near) return null
    return categories.firstOrNull { it.matches(q) }
}

/** Shop names that are also category words: searched by name unless "near me" / "closest" goes with them. */
private val BRANDS = setOf("migros", "coop", "denner", "aldi", "lidl", "spar", "volg", "publibike", "postomat", "bancomat", "eth", "epfl")

/** Categories a text being typed may be the start of ("apoth" → Pharmacies), for the suggestion row; a full match first. */
internal fun suggestCategories(categories: List<Category>, text: String, limit: Int = 2): List<Category> {
    val (q, _) = stripNear(text)
    if (q.length < 3) return emptyList()
    val exact = categories.filter { it.matches(q) }
    val prefix = if (q.length < 4) emptyList() else categories.filter { c ->
        c !in exact && (folded(c.label).startsWith(q) || c.allWords().any { it.length > q.length && it.startsWith(q) })
    }
    return (exact + prefix).filterNot { stripNear(text).first in BRANDS && it in prefix }.distinct().take(limit)
}

private val IN_PLACE = Regex("^(.+?)\\s+(?:in der nahe von|in|near|around|bei|beim|nahe|pres de|vers|a cote de|vicino a|presso)\\s+(.{2,})$")

/** "restaurants in Bern", "Apotheke beim Bahnhof", "café près de la gare": a category and where to look. */
internal fun categoryInPlace(categories: List<Category>, text: String): Pair<Category, String>? {
    val q = folded(text).replace(Regex("\\s+"), " ").trim()
    val m = IN_PLACE.matchEntire(q) ?: return null
    val (what, where) = m.destructured
    if (stripNear(where).first.isEmpty()) return null
    val category = matchCategory(categories, what) ?: return null
    // the place keeps the text's own spelling for the engine
    val original = text.trim().takeLast(where.length).takeIf { folded(it) == where } ?: where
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
    val t = folded(title)
    val k = t.lastIndexOf(", ")
    return if (k < 0) listOf(t) else listOf(t, t.substring(k + 2))
}

private val SETTLEMENT = Regex("^(City|Town|Village|Hamlet|Suburb|Quarter|Neighbourhood|Locality|Isolated dwelling)$")

/** A town mapped twice (a node and its area) once: the first. Two shops of one name stay two shops. */
internal fun onceEach(places: List<Place>): List<Place> {
    val seen = HashSet<String>()
    return places.filter { p ->
        val kind = p.detail.split(" · ").first()
        !SETTLEMENT.matches(kind) || seen.add(folded(p.name) + "|" + p.detail)
    }
}

/** The same place once: the first of each (the engine's), an offline stop only if the engine has not got it. */
internal fun distinctPlaces(places: List<Place>): List<Place> {
    val out = ArrayList<Place>(places.size)
    for (p in places) if (out.none { samePlace(it, p) }) out.add(p)
    return out
}

/** How well a result's name fits the text: 0 the very name, 1 a name that starts with it, 2 every word, 3 else. */
internal fun nameFit(name: String, text: String): Int {
    val q = folded(text)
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
 * - a small pull towards where you are (GPS only, never the map centre), as on the web: nothing moves more than one place.
 * A list of a kind of place (`nearestFirst`) is nearest first already and stays as it is.
 */
internal fun rankResults(
    text: String, places: List<Place>, here: Coord?, nearestFirst: Boolean = false,
): List<Place> {
    val list = onceEach(distinctPlaces(places))
    if (nearestFirst || list.size < 2) return list
    val intent = parseQuery(text)
    val typed = folded(intent.platformOf ?: intent.text)
    val house = intent.houseNumber?.let(::folded)
    fun km(p: Place) = if (here == null || !p.hasPos()) Double.NaN else metres(here, p.pos) / 1000.0
    val named = list.filter { typed.isNotEmpty() && typed in namesOf(it.name) }
    val nearestNamed = named.map(::km).filterNot(Double::isNaN).minOrNull() ?: Double.POSITIVE_INFINITY
    val scored = list.mapIndexed { i, p ->
        val d = km(p)
        val exact = typed.isNotEmpty() && folded(p.name) == typed && !(d > SAME_NAME_KM && nearestNamed < d / 10)
        var s = i + if (exact || d.isNaN()) 0.0 else nearPull(d)
        val station = p.kind == PlaceKind.PLACE_KIND_STATION || p.id.startsWith("st:")
        if (station && exact) s -= 100.0
        if (intent.stop && station) s -= 50.0
        if (house != null && p.kind == PlaceKind.PLACE_KIND_ADDRESS) {
            val number = HOUSE_NUMBER.matchEntire(p.name)?.groupValues?.get(2)?.let(::folded)
            if (number == house) s -= 40.0 else if (number != null && number.startsWith(house)) s -= 20.0
        }
        if (intent.postcode != null && p.detail.contains(intent.postcode)) s -= 1.0
        Triple(p, i, s)
    }
    return scored.sortedWith(compareBy<Triple<Place, Int, Double>> { it.third }.thenBy { it.second }).map { it.first }
}

// ---------- Filling the box (↖) ----------

private val DIGITS = Regex("\\d+")

/** What ↖ puts in the box for a suggestion (web search-fill.ts fillText()): an address without its house number while
 * no number of your own is typed yet, ready for the one you want; else the whole name. Always with a space after it. */
internal fun fillText(title: String, address: Boolean, typed: String): String {
    val name = title.replace(Regex("\\s+"), " ").trim()
    if (name.isEmpty()) return typed
    val m = if (address) HOUSE_NUMBER.matchEntire(name) else null
    if (m != null && m.groupValues[1].length >= 2 && Regex("\\p{L}").containsMatchIn(m.groupValues[1])) {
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
    return Regex("(?:^|· )([1-9]\\d{3} \\p{L}[^·]*)").find(detail.replace(Regex("\\s+"), " "))?.groupValues?.get(1)?.trim()
}

/** Whether `text` still begins with the filled `street`. */
internal fun onStreet(text: String, street: String): Boolean {
    val t = text.replace(Regex("\\s+"), " ").trim()
    val st = street.replace(Regex("\\s+"), " ").trim()
    return st.isNotEmpty() && t.length >= st.length && t.substring(0, st.length).equals(st, ignoreCase = true)
}

/** After ↖ put a street from `place` in the box, a house number alone after it is searched in that town
 * ("Bahnhofstrasse 10" → "Bahnhofstrasse 10 8001 Zürich"): else another town's street of that name may lead. */
internal fun withPlace(text: String, street: String, place: String): String {
    val t = text.replace(Regex("\\s+"), " ").trim()
    val st = street.replace(Regex("\\s+"), " ").trim()
    if (st.isEmpty() || t.length <= st.length || !onStreet(t, st)) return text
    return if (Regex("^ ?\\d+ ?[a-z]?$", RegexOption.IGNORE_CASE).matches(t.substring(st.length))) "$t $place" else text
}

// ---------- Saved places and history while typing ----------

/** Every typed word starts a word of the name, accents ignored ("zur hb" → "Zürich HB"). */
internal fun typedMatch(name: String, text: String): Boolean {
    val words = folded(text).split(Regex("[\\s,]+")).filter(String::isNotEmpty)
    if (words.isEmpty()) return false
    val nameWords = folded(name).split(Regex("[^\\p{L}\\p{N}]+")).filter(String::isNotEmpty)
    return words.all { w -> nameWords.any { it.startsWith(w) } }
}

private val ROLE_WORDS = mapOf(
    "home" to listOf("home", "zuhause", "zu hause", "daheim", "heim", "maison", "chez moi", "casa"),
    "work" to listOf("work", "arbeit", "buro", "geschaft", "office", "travail", "bureau", "lavoro", "ufficio"),
)

/** Saved places the text matches: by the name you gave it, its own name, or "home" / "work" in any language. Home and
 * Work first. Matched here on the device: a saved label never goes into a request. */
internal fun savedMatches(places: List<SavedPlace>, text: String, limit: Int = 3): List<SavedPlace> {
    val q = folded(text)
    if (q.isEmpty()) return emptyList()
    return places.filter { p ->
        typedMatch(p.label, text) || typedMatch(p.place.name, text) ||
            ROLE_WORDS[p.role].orEmpty().any { it.startsWith(q) && q.length >= 2 }
    }.sortedBy { if (it.role == "fav") 1 else 0 }.take(limit)
}

/** History entries the text matches (places and categories, not trips), not those saved or among the results already. */
internal fun recentMatches(
    recents: List<Recent>, text: String, results: List<Place>, saved: List<SavedPlace>, now: Long, limit: Int = 2,
): List<Recent> {
    if (folded(text).length < 2) return emptyList()
    return recents.asSequence()
        .filter { it.origin == null }
        .filter { r ->
            val to = r.destination
            if (to != null) typedMatch(to.name, text) && results.none { samePlace(it, to) } &&
                saved.none { samePlace(it.place, to) }
            else r.category != null && typedMatch(r.label, text)
        }
        .sortedByDescending { it.weight(now) }
        .take(limit).toList()
}

/** The engine's results without the places shown above them as saved places. */
internal fun withoutSaved(results: List<Place>, saved: List<SavedPlace>): List<Place> =
    results.filter { r -> saved.none { samePlace(it.place, r) } }

// ---------- A kind of place ----------

private const val FAME_FROM = 50
private const val FAME_HALF = 15.0

/** A list of a kind of place, nearest first, a well-known one counting as nearer (web search-places.ts fameKey()):
 * each FAME_HALF points of prominence over FAME_FROM halve its distance. The engine's order breaks ties. */
internal fun bestFirst(places: List<Place>): List<Place> = places.withIndex().sortedWith(
    compareBy<IndexedValue<Place>> { (_, p) ->
        val d = if (p.hasDistM()) p.distM.toDouble() else Double.MAX_VALUE / 4
        val fame = if (p.hasProminence()) (p.prominence - FAME_FROM).coerceAtLeast(0) else 0
        d / Math.pow(2.0, fame / FAME_HALF)
    }.thenBy { it.index },
).map { it.value }
