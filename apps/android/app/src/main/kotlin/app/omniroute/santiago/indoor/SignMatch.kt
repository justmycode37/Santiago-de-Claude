package app.omniroute.santiago.indoor

import app.omniroute.santiago.indoor.IndoorFilter.Candidate
import app.omniroute.santiago.indoor.IndoorModel.LandmarkKind
import java.text.Normalizer
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sqrt

/**
 * Signs as position evidence, a port of `SIGNLOC` (apps/web/src/signloc.ts). Text read from a sign (one OCR result, or
 * typed) is matched against the station model and turned into candidate places with a strength that says how much the
 * sign really tells about where you stand:
 *
 * platform sign "Gleis 7 Sektor A", "Voie 7", "Binario 7", "7 A" → on platform 7 (near sector A): strong direction sign
 * "Gleise 3–18 →", "Voies 31/32", several numbers → near the way to those platforms: weak exit / passage / shop /
 * service names of the model → near that place: weak to medium departure board line + destination found in the live
 * departures → at that platform: medium (only when every departure it could be leaves from that one platform)
 *
 * Sign words are read in German, French, Italian and English. A sign is evidence, never a fix: nothing here places you
 * on a platform the model does not have, and a sector letter counts only where the model has that sector.
 */
object SignMatch {
    data class Parse(
        val text: String,
        val words: List<String>,
        val platforms: List<String>,
        val ranges: List<Pair<Int, Int>>,
        val sectors: List<String>,
        val exit: Boolean,
        val arrows: Boolean,
        val platformWord: Boolean,
        val bare: Boolean = false,
    )

    enum class Kind {
        PLATFORM,
        DIRECTION,
        EXIT,
        PASSAGE,
        SHOP,
        AMENITY,
        PROP,
        SECTOR,
        BOARD,
    }

    /** One thing a sign says. [refs]: platforms; [name]: the place's name; [places]: how many places share it. */
    data class Observation(
        val kind: Kind,
        val candidates: List<Candidate>,
        val strength: Double,
        val refs: List<String> = emptyList(),
        val sectors: List<String> = emptyList(),
        val name: String = "",
        val places: Int = 1,
        val exitWord: Boolean = false,
        val line: String = "",
    )

    data class Match(val parsed: Parse, val observations: List<Observation>) {
        val strength: Double
            get() = observations.firstOrNull()?.strength ?: 0.0

        val candidates: List<Candidate>
            get() = observations.firstOrNull()?.candidates ?: emptyList()
    }

    /** A live departure at the station, to read departure boards. */
    data class Departure(val platform: String?, val line: String?, val to: String?)

    private val MARKS = Regex("\\p{M}+")
    private val OTHER = Regex("[^a-z0-9→←↑↓\\-–/ ]+")
    private val SPACES = Regex("\\s+")

    /** Lower case, no accents, no punctuation (as SIGNLOC.norm). */
    fun norm(s: String?): String =
        Normalizer.normalize(s ?: "", Normalizer.Form.NFKD)
            .replace(MARKS, "")
            .lowercase()
            .replace('|', 'l')
            .replace(OTHER, " ")
            .replace(SPACES, " ")
            .trim()

    internal fun lev(a: String, b: String): Int {
        if (a == b) return 0
        var prev = IntArray(b.length + 1) { it }
        for (i in 1..a.length) {
            val cur = IntArray(b.length + 1)
            cur[0] = i
            for (j in 1..b.length) cur[j] =
                min(min(prev[j] + 1, cur[j - 1] + 1), prev[j - 1] + if (a[i - 1] == b[j - 1]) 0 else 1)
            prev = cur
        }
        return prev[b.length]
    }

    private fun ratio(a: String, b: String) = 1 - lev(a, b).toDouble() / max(max(a.length, b.length), 1)

    private val PARENS = Regex("\\s*\\([^)]*\\)\\s*")

    /** Does the (OCR'd, normalised) text contain this name, allowing a few misread letters? 0: no, else 0.82..1. */
    fun contains(text: String, name: String): Double {
        val bare = name.replace(PARENS, " ").trim()
        if (bare.isNotEmpty() && bare != name) return max(contains1(text, name), contains1(text, bare))
        return contains1(text, name)
    }

    private fun contains1(text: String, name: String): Double {
        val t = " $text "
        val nn = norm(name)
        if (nn.length < 3) return 0.0
        if (t.contains(" $nn ")) return 1.0
        if (nn.length < 5) return 0.0
        val words = text.split(' ')
        val nw = nn.split(' ').size
        var best = 0.0
        var i = 0
        while (i + nw <= words.size) {
            best = max(best, ratio(words.subList(i, i + nw).joinToString(" "), nn))
            i++
        }
        return if (best >= 0.82) best else 0.0
    }

    private val PLATFORM_WORDS =
        setOf(
            "gleis",
            "gleise",
            "gl",
            "voie",
            "voies",
            "binario",
            "binari",
            "bin",
            "track",
            "tracks",
            "perron",
            "quai",
            "kante",
            "platform",
        )
    private val SECTOR_WORDS = setOf("sektor", "sektoren", "secteur", "secteurs", "settore", "settori", "sector")
    private val EXIT_WORDS =
        setOf("ausgang", "ausgange", "sortie", "sorties", "uscita", "uscite", "exit", "zugang", "acces")
    private val JOINERS = setOf("und", "et", "e", "and", "-", "–")
    private val ARROWS = Regex("[→←↑↓]|->|<-")
    private val NUM = Regex("^(\\d{1,2})(?:[-–/](\\d{1,2}))?$")
    private val LETTER = Regex("^[a-h]$")
    private val LETTER_RANGE = Regex("^[a-h][-–][a-h]$")
    private val SPACED_RANGE = Regex("(?:gleis|gleise|voies?|binari?o?|tracks?)\\s+(\\d{1,2})\\s*[-–]\\s*(\\d{1,2})")

    /** What a sign says (as SIGNLOC.parse). */
    fun parse(text: String): Parse {
        val t = norm(text)
        val words = t.split(' ').filter { it.isNotEmpty() }
        var platforms = mutableListOf<String>()
        val ranges = mutableListOf<Pair<Int, Int>>()
        val sectors = mutableListOf<String>()
        var exit = false
        var platformWord = false
        var bare = false
        for (i in words.indices) {
            val w = words[i]
            if (w in PLATFORM_WORDS) {
                platformWord = true
                for (j in i + 1 until min(words.size, i + 8)) {
                    val m = NUM.matchEntire(words[j])
                    if (m != null) {
                        val a = m.groupValues[1]
                        val b = m.groupValues[2]
                        if (b.isNotEmpty() && words[j].contains('/')) {
                            platforms.add(a)
                            platforms.add(b)
                        } else if (b.isNotEmpty()) ranges.add(Pair(a.toInt(), b.toInt())) else platforms.add(a)
                    } else if (LETTER.matches(words[j]) && w == "kante") platforms.add(words[j].uppercase())
                    else if (words[j] !in JOINERS) break
                }
            }
            if (w in SECTOR_WORDS) {
                for (j in i + 1 until min(words.size, i + 6)) {
                    if (LETTER.matches(words[j])) sectors.add(words[j].uppercase())
                    else if (LETTER_RANGE.matches(words[j]))
                        for (c in words[j][0]..words[j][2]) sectors.add(c.uppercase())
                    else break
                }
            }
            if (w in EXIT_WORDS) exit = true
        }
        // an SBB sector sign without words: a big track number and a sector letter, "7 A" or "A 7 B"
        if (!platformWord && words.size <= 4) {
            val nums = words.filter { Regex("^\\d{1,2}$").matches(it) }
            val lets = words.filter { LETTER.matches(it) }
            if (nums.size == 1 && lets.isNotEmpty()) {
                platforms.add(nums[0])
                lets.forEach { sectors.add(it.uppercase()) }
                bare = true
            }
        }
        val r = SPACED_RANGE.find(t)
        if (r != null && ranges.isEmpty()) {
            ranges.add(Pair(r.groupValues[1].toInt(), r.groupValues[2].toInt()))
            platforms = platforms.filter { it != r.groupValues[1] && it != r.groupValues[2] }.toMutableList()
        }
        return Parse(
            t,
            words,
            platforms.distinct(),
            ranges,
            sectors.distinct(),
            exit,
            ARROWS.containsMatchIn(text),
            platformWord,
            bare,
        )
    }

    private class Sector(val ref: String, val letters: String, val li: Int, val x: Double, val y: Double)

    private class Index(
        val plat: Map<String, List<IndoorModel.Landmark>>,
        val sectors: List<Sector>,
        val named: List<IndoorModel.Landmark>,
        val count: Map<String, Int>,
    )

    private val indexes = java.util.WeakHashMap<IndoorModel, Index>()

    private fun index(m: IndoorModel): Index =
        synchronized(indexes) {
            indexes.getOrPut(m) {
                val plat = LinkedHashMap<String, MutableList<IndoorModel.Landmark>>()
                val sectors = ArrayList<Sector>()
                val named = ArrayList<IndoorModel.Landmark>()
                for (l in m.landmarks) when {
                    l.kind == LandmarkKind.PLATFORM -> plat.getOrPut(l.text) { mutableListOf() }.add(l)
                    l.kind == LandmarkKind.SECTOR -> {
                        val parts = l.text.split(':', limit = 2)
                        sectors.add(Sector(parts[0], parts.getOrElse(1) { "" }, l.li, l.x, l.y))
                    }
                    l.text.isNotEmpty() -> named.add(l)
                }
                val count = HashMap<String, Int>()
                val groups = HashSet<String>()
                for (l in named) {
                    val g = l.group
                    if (g != null && !groups.add(g)) continue
                    val key = norm(l.text)
                    count[key] = (count[key] ?: 0) + 1
                }
                Index(plat, sectors, named, count)
            }
        }

    // The far ends of the stairs / escalators / lifts that leave a platform's floor near it: where signs to it hang
    private fun accessesTo(m: IndoorModel, ref: String): List<Candidate> {
        val res = ArrayList<Candidate>()
        for (p in index(m).plat[ref].orEmpty()) for (c in m.nearEdges(p.x, p.y, p.li, 160.0)) {
            val e = c.e
            val k = m.ek[e]
            if (k < IndoorModel.STAIRS || k > IndoorModel.ELEVATOR) continue
            val a = m.ea[e]
            val b = m.eb[e]
            if (m.li[a] == m.li[b]) continue
            val other = if (m.li[a] == p.li) b else if (m.li[b] == p.li) a else -1
            if (other < 0) continue
            res.add(Candidate(m.x[other], m.y[other], m.li[other], 25.0, 1.0, "way to platform $ref"))
        }
        return res
    }

    /** Match one sign's text against the station (as SIGNLOC.match). Strongest observation first. */
    fun match(text: String, m: IndoorModel, departures: List<Departure> = emptyList()): Match {
        val p = parse(text)
        val ix = index(m)
        val obs = ArrayList<Observation>()
        fun known(r: String) = ix.plat.containsKey(r)
        val listed = p.platforms.filter(::known).toMutableList()
        for ((a, b) in p.ranges) for (r in a..b) if (known(r.toString()) && r.toString() !in listed)
            listed.add(r.toString())
        val isDirection = p.arrows || p.ranges.isNotEmpty() || listed.size > 2
        if (listed.isNotEmpty() && !isDirection) {
            val cands = ArrayList<Candidate>()
            for (ref in listed) {
                var c =
                    ix.sectors
                        .filter { s ->
                            s.ref == ref && (p.sectors.isEmpty() || p.sectors.any { s.letters.contains(it) })
                        }
                        .map { s ->
                            Candidate(
                                s.x,
                                s.y,
                                s.li,
                                if (p.sectors.isNotEmpty()) 15.0 else 35.0,
                                1.0,
                                "platform $ref" + if (s.letters.isNotEmpty()) " sector ${s.letters}" else "",
                            )
                        }
                if (c.isEmpty()) c = ix.plat[ref]!!.map { Candidate(it.x, it.y, it.li, 40.0, 1.0, "platform $ref") }
                cands.addAll(c)
            }
            // a sector letter the model does not have on that platform: the letter says nothing (no sector evidence
            // invented)
            val sectorsSeen = p.sectors.filter { l -> ix.sectors.any { it.ref in listed && it.letters.contains(l) } }
            val one = listed.size == 1
            obs.add(
                Observation(
                    Kind.PLATFORM,
                    cands,
                    (if (sectorsSeen.isNotEmpty()) 0.9 else 0.75) * (if (one) 1.0 else 0.7),
                    refs = listed.toList(),
                    sectors = sectorsSeen,
                ),
            )
        } else if (listed.isNotEmpty()) {
            val cands = ArrayList<Candidate>()
            for (ref in listed) cands.addAll(accessesTo(m, ref))
            if (cands.isNotEmpty())
                obs.add(Observation(Kind.DIRECTION, thin(cands, 40.0), 0.35, refs = listed.toList()))
        }
        val seen = HashSet<String>()
        val named = ix.named.sortedByDescending { it.text.length }
        for (l in named) {
            val key = norm(l.text)
            if (key in seen || key.length < 3 || key.all { it.isDigit() }) continue
            val score = contains(p.text, l.text)
            if (score == 0.0) continue
            seen.add(key)
            val all = named.filter { norm(it.text) == key }
            val cnt = ix.count[key] ?: 1
            val kind =
                when (l.kind) {
                    LandmarkKind.EXIT -> Kind.EXIT
                    LandmarkKind.PASSAGE -> Kind.PASSAGE
                    LandmarkKind.SHOP -> Kind.SHOP
                    LandmarkKind.PROP -> Kind.PROP
                    else -> Kind.AMENITY
                }
            val sigma =
                when (kind) {
                    Kind.EXIT -> if (p.exit) 60.0 else 30.0
                    Kind.PASSAGE -> 40.0
                    else -> 25.0
                }
            val strength =
                (if (kind == Kind.EXIT && p.exit) 0.3 else if (kind == Kind.PASSAGE) 0.55 else 0.5) * score /
                    sqrt(cnt.toDouble())
            obs.add(
                Observation(
                    kind,
                    all.map { Candidate(it.x, it.y, it.li, sigma, 1.0, it.text) },
                    strength,
                    name = l.text,
                    places = cnt,
                    exitWord = p.exit,
                ),
            )
        }
        // a departure board: every departure the text could be. Only when they all leave from one platform the model
        // has is it evidence; the same train listed at two platforms, or a board matching trains at different (or
        // unknown) platforms, says nothing
        val boards = departures.filter { dep ->
            val to = dep.to ?: return@filter false
            val line = norm(dep.line ?: "")
            contains(p.text, to) > 0 && (line.isEmpty() || line in p.words || p.text.contains(line))
        }
        val boardPlatforms = boards.map { it.platform?.trim().orEmpty() }.distinct()
        if (boardPlatforms.size == 1 && known(boardPlatforms[0])) {
            val plat = boardPlatforms[0]
            val dep = boards.first()
            obs.add(
                Observation(
                    Kind.BOARD,
                    ix.plat[plat]!!.map { Candidate(it.x, it.y, it.li, 45.0) },
                    0.5,
                    refs = listOf(plat),
                    name = dep.to ?: "",
                    line = dep.line ?: "",
                ),
            )
        }
        obs.sortByDescending { it.strength }
        return Match(p, obs)
    }

    /** Feed every observation of a match into the filter. null: there was none. */
    fun apply(filter: IndoorFilter, match: Match, at: Double): IndoorFilter.Estimate? {
        var est: IndoorFilter.Estimate? = null
        for (o in match.observations) est = filter.landmark(at, o.candidates, o.strength)
        return est
    }

    private fun thin(cands: List<Candidate>, dist: Double): List<Candidate> {
        val res = ArrayList<Candidate>()
        for (c in cands) if (res.none { it.li == c.li && hypot(it.x - c.x, it.y - c.y) < dist }) res.add(c)
        return res
    }

    private fun compact(refs: List<String>) =
        if (refs.size > 3) "${refs.first()}–${refs.last()}" else refs.joinToString(", ")

    /**
     * What an observation says, in your language: [tr] translates the fixed English phrases (the app's `tr`); platform
     * numbers, sector letters and place names stay as the station writes them.
     */
    fun describe(o: Observation, tr: (String) -> String): String =
        when (o.kind) {
            Kind.PLATFORM ->
                (if (o.refs.size == 1) tr("On platform") + " " + o.refs[0]
                else tr("On one of the platforms") + " " + o.refs.joinToString(", ")) +
                    (if (o.sectors.isNotEmpty()) ", " + tr("sector") + " " + o.sectors.joinToString("") else "")
            Kind.DIRECTION ->
                (if (o.refs.size > 1) tr("Sign to platforms") else tr("Sign to platform")) +
                    " " +
                    compact(o.refs) +
                    ": " +
                    tr("near the way there")
            Kind.EXIT -> (if (o.exitWord) tr("Sign to exit") else tr("Exit")) + " “" + o.name + "”" + places(o, tr)
            Kind.PASSAGE -> tr("Passage") + " “" + o.name + "”" + places(o, tr)
            Kind.BOARD ->
                tr("Departure board") +
                    ": " +
                    o.line +
                    " → " +
                    o.name +
                    ", " +
                    tr("platform") +
                    " " +
                    o.refs.joinToString()
            else -> tr("Shop or service") + " “" + o.name + "”" + places(o, tr)
        }

    private fun places(o: Observation, tr: (String) -> String) =
        if (o.places > 1) " (" + o.places + " " + tr("places") + ")" else ""

    /** Every observation, or that nothing matched. */
    fun explain(m: Match, tr: (String) -> String): String =
        if (m.observations.isEmpty()) tr("Nothing on this sign matches this station.")
        else m.observations.joinToString(" · ") { describe(it, tr) }
}
