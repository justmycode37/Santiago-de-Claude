package app.omniroute.santiago.camera

import java.text.Normalizer
import kotlin.math.max
import kotlin.math.min

private val accents = Regex("[\\u0300-\\u036f]")
private val separators = Regex("[^a-z0-9]+")
private val joinedNumber = Regex("(\\d{1,3})([a-z]{3,})")
private val prefix = Regex("^(?:bus|tram|nfb|nft|b|t)(?=\\d{1,3}[a-z]?$)")
private val abbreviations =
    mapOf(
        "bhf" to "bahnhof",
        "bf" to "bahnhof",
        "bahnhf" to "bahnhof",
        "hbf" to "hauptbahnhof",
        "hb" to "hauptbahnhof",
        "str" to "strasse",
        "pl" to "platz",
        "stn" to "station",
    )

internal fun words(value: String): List<String> {
    val text = Normalizer.normalize(value.lowercase().replace("ß", "ss"), Normalizer.Form.NFKD).replace(accents, "")
    return buildList {
        for (word in text.split(separators)) {
            if (word.isEmpty()) continue
            val pair = joinedNumber.matchEntire(word)
            when {
                pair != null -> {
                    add(pair.groupValues[1])
                    add(pair.groupValues[2])
                }
                word.length > 4 && word.endsWith("bhf") -> {
                    add(word.dropLast(3))
                    add("bahnhof")
                }
                else -> add(abbreviations[word] ?: word)
            }
        }
    }
}

internal fun lineKey(value: String) = words(value).joinToString("").replaceFirst(prefix, "")

private val glyphCost =
    FloatArray(128 * 128) { if (it / 128 == it % 128) 0f else 1f }
        .apply {
            fun pair(chars: String, cost: Float) {
                this[chars[0].code * 128 + chars[1].code] = cost
                this[chars[1].code * 128 + chars[0].code] = cost
            }
            for (chars in listOf("ao", "ce", "ft", "bh", "hn", "uv", "vw", "uw", "mw", "mn", "eo", "co")) pair(
                chars,
                .5f,
            )
            for (chars in listOf("o0", "i1", "l1", "il", "s5", "b8", "z2", "g6")) pair(chars, 0f)
        }

/** One-row edit distance. LED substitutions are for displays only, never for printed stop names. */
internal fun similarity(a: String, b: String, led: Boolean = false): Float {
    if (a == b) return 1f
    if (a.isEmpty() || b.isEmpty()) return 0f
    val costs = FloatArray(b.length + 1) { it.toFloat() }
    for (i in a.indices) {
        var prior = costs[0]
        costs[0] = i + 1f
        val x = a[i].code
        for (j in b.indices) {
            val old = costs[j + 1]
            val y = b[j].code
            val cost =
                when {
                    x == y -> 0f
                    led && x < 128 && y < 128 -> glyphCost[x * 128 + y]
                    else -> 1f
                }
            costs[j + 1] = min(min(old, costs[j]) + 1f, prior + cost)
            prior = old
        }
    }
    return 1f - costs.last() / max(a.length, b.length)
}

/** A sign can omit the locality. A generic suffix alone does not identify a destination. */
private val optionalSuffix = setOf("endstation", "busendstation", "tramendstation", "schleife", "post", "dorf")
private val genericSuffix = optionalSuffix + setOf("zentrum", "bahnhof", "gare", "stazione", "station")

internal data class Variant(val text: String, val weight: Float)

internal fun variants(name: String): List<Variant> = buildList {
    fun put(tokens: List<String>, weight: Float = 1f) {
        val value = tokens.joinToString("")
        if (value.isNotEmpty() && none { it.text == value }) add(Variant(value, weight))
    }
    put(words(name))
    if (',' in name) {
        val town = words(name.substringBefore(','))
        val stop = words(name.substringAfter(','))
        if (town.size >= 2) put(town.drop(1) + stop)
        if (stop.joinToString("") in genericSuffix || stop.all { it in genericSuffix }) {
            if (stop.joinToString("") in optionalSuffix || stop.all { it in optionalSuffix }) put(town, .92f)
            put(stop, .75f)
        } else put(stop)
    }
}

internal data class Display(val line: String, val destination: String) {
    val route = lineKey(line)
    val names = variants(destination)
    val key = route + "|" + names.firstOrNull()?.text.orEmpty()
    val valid
        get() = route.isNotEmpty() && names.isNotEmpty()

    val title
        get() = "$line → $destination"

    fun same(other: Display): Boolean =
        route == other.route &&
            names.any { left ->
                left.weight == 1f &&
                    other.names.any { right ->
                        right.weight == 1f && similarity(left.text, right.text, led = true) >= .90f
                    }
            }
}
