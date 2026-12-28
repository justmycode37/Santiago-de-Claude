package app.omniroute.santiago.incoming

// Match the forms used in the Swiss address index, including 42 bis, 12–14 and 12/14.
private const val HOUSE = """\d{1,4}\s*[a-z]?(?:\s*(?:bis|ter))?(?:\s*[-/–]\s*\d{1,4}\s*[a-z]?)?"""
private val streetName = Regex("""^\p{L}.*?\p{L}{3}\.?\s+$HOUSE$""", RegexOption.IGNORE_CASE)
private val numberFirst =
    Regex(
        """(^|,\s*)($HOUSE)\s*,?\s+((?:rue|ruelle|place|pl\.|avenue|av\.|chemin|ch\.|route|rte\.?|boulevard|bd|quai|allée|impasse|passage|promenade|sentier|via|viale|piazza|vicolo|strada)(?=\s)[^,]*)""",
        RegexOption.IGNORE_CASE,
    )
private val postcode = Regex("""(?<![\p{L}\d.])(?:CH-)?[1-9]\d{3}\s+\p{L}""")
private val comma = Regex("""\s*,\s*""")
private val floorNote = Regex("""^(?:Stock(?:werk)?|[EÉ]tage|Piano|Floor)\s+\d+""", RegexOption.IGNORE_CASE)

private data class AddressLine(
    val text: String,
    val town: String?,
    val before: String?,
    val hasStreet: Boolean,
)

private fun addressLine(line: String): AddressLine? {
    // The index expects the street number at the end, including for a French / Italian share.
    val normalized =
        numberFirst.replace(line) {
            it.groupValues[1] + it.groupValues[3].trim() + " " + it.groupValues[2].trim()
        }
    val parts = normalized.split(comma)
    val post = parts.map { postcode.find(it)?.range?.first }
    val firstPost = post.indexOfFirst { it != null }
    val streets = parts.mapIndexed { i, value ->
        // "Stock 3" after the postcode looks like another street, but is a floor note.
        val floor = firstPost > 0 && i > firstPost && floorNote.containsMatchIn(value)
        !floor && (streetName.matches(value) || (post[i] ?: 0) > 0)
    }
    val first = parts.indices.firstOrNull { streets[it] || post[it] != null } ?: return null
    val lastPost = post.indexOfLast { it != null }
    val lastStreet = streets.lastIndexOf(true)
    val end = if (lastPost < 0) parts.size else maxOf(lastPost, lastStreet) + 1
    val from = if (lastStreet < 0) 0 else first
    val address = parts.subList(from, end).joinToString(", ")
    val town = if (firstPost >= 0) parts.subList(firstPost, end).joinToString(", ") else null
    val before = if (from > 0) parts.subList(0, from).joinToString(", ") else null
    return AddressLine(address, town, before, lastStreet >= 0)
}

/**
 * Search by the address when possible. Preserve a venue name on its own line, or a prefix that isn't a time/date.
 * Prefer a postcode plus town to earlier text that could be a house number.
 */
internal fun findAddress(lines: List<String>): Pair<String?, String?> {
    val found = lines.map(::addressLine)
    val town = found.indexOfFirst { it?.town != null }
    val first =
        when {
            town < 0 -> found.indexOfFirst { it?.hasStreet == true }
            town > 0 && found[town]?.hasStreet == false && found[town - 1]?.hasStreet == true -> town - 1
            else -> town
        }
    val chosen = found.getOrNull(first)
    val query =
        when {
            chosen == null -> null
            town > first -> chosen.text + ", " + found[town]?.town
            else -> chosen.text
        }?.let(::tidy)
    val name =
        lines.indices.firstOrNull { it != first && found[it]?.town == null }?.let { lines[it] }
            ?: chosen?.before?.takeIf { it.isNotBlank() && it.none(Char::isDigit) }
    return query to name
}
