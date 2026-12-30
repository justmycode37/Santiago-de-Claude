package app.omniroute.santiago.examples

import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull

/**
 * One text on the screen; [said]: it is not written so, but this is what a screen reader says of it (a line's badge, a
 * platform, a delay).
 */
internal data class Seen(val text: String, val said: Boolean)

/** Everything there is to read below this node, from top to bottom. */
internal fun SemanticsNode.seen(): List<Seen> {
    val own =
        config.getOrNull(SemanticsProperties.Text)?.map { Seen(it.text.trim(), false) }
            ?: config.getOrNull(SemanticsProperties.ContentDescription)?.map { Seen(it.trim(), true) }
    var below = children.flatMap { it.seen() }
    // (what is written on a badge or a platform is in what is said of it)
    own?.singleOrNull()
        ?.takeIf { it.said }
        ?.let { o ->
            // "Pl. 13 D–F" is spoken as "Platform 13, Sectors D–F".
            // Compare the complete visible number and sector range together.
            val spoken = o.text.replace(", Sectors ", " ").replace(", Sector ", " ")
            if (below.all { it.text.removePrefix("Pl. ") in spoken }) below = emptyList()
        }
    return own.orEmpty().filter { it.text.isNotEmpty() } + below
}

internal fun SemanticsNode.all(): Sequence<SemanticsNode> = sequence {
    yield(this@all)
    for (c in children) yieldAll(c.all())
}

internal val SemanticsNode.isRow
    get() = config.contains(SemanticsActions.OnClick) && config.contains(SemanticsProperties.Selected)

private val clock = Regex("""\d\d:\d\d""")
private val span = Regex("""(\d\d:\d\d) – (\d\d:\d\d)""")
private val length = Regex("""\d+ min|\d+ h( \d\d min)?|\d+ s|1 min \d+ s""")
private val far = Regex("""\d+ m|\d+[.,]\d km""")
private val delay = Regex("""(\d+) minutes? (late|early)""")
private val platform = Regex("""((?:Platform|Bay|Pier) .+?)(?:, Sectors? (.+?))?(?:, changed from (.+))?""")
private val changes =
    Regex(
        """(?:(Tight connection|Missed connection) · )?(Direct|\d+ changes?|(?:\d.* · )?On foot)(?: · (?!Board)(.+?))?(?: · Board (\d\d:\d\d))?""",
    )
private val leaving = Regex("""(?:Leaves?|Left) .+|On board|Cancelled""")
private val stops = Regex("""(?:Non-stop|\d+ stops?) · .+""")
private val modes = listOf("Rack railway", "Tram", "Metro", "Boat", "Funicular", "Cable car", "Lift", "Bus", "Train")

/**
 * Reads the texts one after the other. What is only on this app's screens and not compared is named in [own]; a text
 * nobody has expected fails the test, so that nothing new is passed over in silence.
 */
internal class Reader(seen: List<Seen>) {
    private val left = ArrayDeque(seen)
    val next
        get() = left.firstOrNull()

    val isDone
        get() = left.isEmpty()

    fun take(): Seen = left.removeFirst()

    fun takeIf(want: (Seen) -> Boolean): String? = next?.takeIf(want)?.let { take().text }

    fun written(want: Regex) = takeIf { !it.said && want.matches(it.text) }

    fun said(want: Regex) = takeIf { it.said && want.matches(it.text) }

    fun begins(with: String) = takeIf { it.text.startsWith(with) }

    fun word(text: String) = takeIf { it.text == text } != null

    fun must(what: String, want: Regex) = written(want) ?: fail("$what is expected")

    fun any(what: String) = if (isDone) fail("$what is expected") else take().text

    fun fail(why: String): Nothing =
        throw AssertionError("$why, but the screen says: ${left.take(8).joinToString(" / ") { it.text }}")

    fun peek(n: Int) = left.getOrNull(n)

    fun late(): Int? =
        said(delay)?.let {
            val (n, how) = delay.matchEntire(it)!!.destructured
            val written = if (how == "late") "+$n min" else "−$n min"
            if (!word(written) && !word(written.removeSuffix(" min"))) fail("\"$written\" is expected for \"$it\"")
            if (how == "late") n.toInt() else -n.toInt()
        }

    fun MutableMap<String, Any?>.platform() {
        val m = platform.matchEntire(said(platform) ?: return)!!
        put("platform", m.groupValues[1])
        m.groupValues[2].takeIf { it.isNotEmpty() }?.let { put("sectors", it) }
        m.groupValues[3].takeIf { it.isNotEmpty() }?.let { put("was", it) }
    }

    fun chain(): List<String> = buildList {
        while (next?.said == true && !platform.matches(next!!.text) && !delay.matches(next!!.text)) {
            val it = take().text
            add(
                if (it.startsWith("Walk ")) {
                    val warning = ", Longer than your maximum walk"
                    "walk " +
                        it.removePrefix("Walk ").removeSuffix(warning).removeSuffix(" min") +
                        if (it.endsWith(warning)) " (too long)" else ""
                } else if (it.startsWith("Via ")) "via " + it.removePrefix("Via ") else badge(it),
            )
        }
    }
}

/** A badge says "Tram 9" and has "9" on it. */
private fun badge(said: String) =
    modes.firstOrNull { said.startsWith("$it ") }?.let { said.removePrefix("$it ") } ?: said

private fun shape(build: MutableMap<String, Any?>.() -> Unit): Map<String, Any?> =
    linkedMapOf<String, Any?>().apply(build).filterValues { it != null && it != "" && it != emptyList<Any>() }

/** A row of the list. */
internal fun Reader.row(day: String?): Map<String, Any?> = shape {
    put("day", day)
    put("chain", chain())
    put("lasts", must("how long it takes", length))
    put("leaves", must("when it leaves", clock))
    put("arrives", must("when it arrives", clock))
    put("nights", written(Regex("""\+\d+""")))
    platform()
    put("says", written(leaving))
    put("late", late())
    val (flag, many, gap, boards) = changes.matchEntire(must("how many changes", changes))!!.destructured
    put("changes", many)
    put("flag", flag)
    put("gap", gap)
    put("boards", boards)
    val notes = mutableListOf<String>()
    while (!isDone) take().text.let { if (it.startsWith("No longer stops at ")) put("trouble", it) else notes += it }
    put("notes", notes)
}

/** The card of the way on foot, on its own tab. */
internal fun Reader.card(): Map<String, Any?> = shape {
    put("lasts", must("how long it takes", length))
    put("far", must("how far it is", far))
    val (leaves, arrives) = span.matchEntire(must("from when to when", span))!!.destructured
    put("leaves", leaves)
    put("arrives", arrives)
    if (!word("Walking directions") || !isDone) fail("nothing more is expected than the way to the directions")
}

/** The trip opened, from its first line to its last. */
internal fun Reader.opened(): Map<String, Any?> = shape {
    if (!word("All journeys")) fail("the way back to the list is expected")
    put("day", written(Regex("""Tomorrow|Yesterday|[A-Za-z]+ \d+ [A-Za-z]+(?: \d{4})?""")))
    val (leaves, arrives) = span.matchEntire(must("from when to when", span))!!.destructured
    put("leaves", leaves)
    put("arrives", arrives)
    put("nights", written(Regex("""\+\d+""")))
    val summary = any("how long and how many changes").split(" · ")
    put("lasts", summary.first())
    put("changes", summary.drop(1).joinToString(" · "))
    chain()
    if (next?.said == false && next?.text?.let { clock.matches(it) || length.matches(it) } == false) {
        var says = take().text
        if (says == "Missed connection" && next?.said == false && leaving.matches(next!!.text))
            says += " " + take().text
        put("says", says)
    }
    late()?.let { put("says", "${this["says"]} ${if (it > 0) "+" else "−"}${kotlin.math.abs(it)} min") }
    platform()
    // (its card "This journey can't be made", with what to do instead)
    val alerts = mutableListOf<String>()
    while (next != null && !(clock.matches(next!!.text) || length.matches(next!!.text))) take().text.let {
        if (it != "All journeys") alerts += it
    }
    put("alerts", alerts)
    val steps = mutableListOf<Map<String, Any?>>()
    while (!isDone && !next!!.text.startsWith("Total walking: ")) steps +=
        step(first = steps.isEmpty(), before = steps.lastOrNull())
    put("steps", steps)
    if (!isDone) take()
    if (!isDone) fail("nothing more is expected")
}

private fun Reader.step(first: Boolean, before: Map<String, Any?>?): Map<String, Any?> =
    when {
        next!!.text == "Change to" -> ladder()
        before?.containsKey("at") == true -> ride(boards = false)
        length.matches(next!!.text) -> walk()
        clock.matches(next!!.text) && (first || before?.containsKey("walk") == true) && isPlace() ->
            shape {
                put("time", take().text)
                put("place", take().text)
            }
        clock.matches(next!!.text) -> ride(boards = true)
        else -> fail("a step of the way is expected")
    }

/** A time and a name, and then a walk or nothing: no platform, no train. */
private fun Reader.isPlace(): Boolean =
    peek(2).let { it == null || length.matches(it.text) || it.text.startsWith("Total walking: ") }

private val spare =
    Regex(
        """.* to spare.*|Tight connection|Missed change — .*|Change may be missed.*|Missed|Longer than your maximum walk.*""",
    )
/** What only this app says beside a walk or a ride. */
private val own =
    listOf(
        Regex("""Walking directions \(\d+\)"""),
        Regex("Then stops at .+"),
        Regex("Leaves towards the [a-z-]+"),
        Regex("Sectors? [A-Z](?:–?[A-Z])*"),
        Regex("""Level [−-]?\d+"""),
        Regex("(?:On .+, )?(?:[Nn]orth|[Ee]ast|[Ss]outh|[Ww]est)(?:-east|-west)? side of .+"),
        Regex("""Changed today: (?:Platform|Bay|Pier) \S+ \(was \S+\)"""),
        Regex("""Platform or bay unknown\. Map pin shows the stop\."""),
    )
private val line = Regex("""[A-Z]+|(?:[A-Z]+ ?)?\d+""")
private val tail = Regex("""(?:[A-Z]+|(?:[A-Z]+ ?)?\d+) (?:goes on to|ends at) .+""")

private fun Reader.own(): String? {
    // (other lines that go there too)
    if (word("Or")) {
        while (next?.let { it.said && line.matches(badge(it.text)) } == true) take()
        return "Or"
    }
    return takeIf { s -> own.any { it.matches(s.text) } }
}

private fun Reader.walk(): Map<String, Any?> = shape {
    val lasts = take().text
    val title = any("where to walk")
    val isChange = title.startsWith("Change")
    put(
        if (isChange) "change" else "walk",
        if (title.startsWith("Change to ") || title.startsWith("Walk to ")) "to " + title.substringAfter(" to ")
        else title,
    )
    put("lasts", lasts)
    while (said(platform) != null) Unit // (from which platform to which: both stand in the rides too)
    val notes = mutableListOf<String>()
    val way = mutableListOf<String>()
    while (
        !isDone &&
            !(clock.matches(next!!.text) ||
                length.matches(next!!.text) ||
                next!!.text == "Change to" ||
                next!!.text.startsWith("Total walking: "))
    ) {
        if (own() != null) continue
        if (word("Hide directions")) {
            while (next?.said == false && !clock.matches(next!!.text)) take()
            continue
        }
        val text = take().text
        val parts = text.split(" · ")
        when {
            far.matches(parts[0]) && "far" !in this -> {
                put("far", parts[0])
                parts.firstOrNull { spare.matches(it) }?.let { put("spare", it) }
                way += parts.drop(1).filterNot { spare.matches(it) }
            }
            text == "Step-free" -> way += text
            spare.matches(text) && "spare" !in this -> put("spare", text)
            else -> notes += text
        }
    }
    put("way", way)
    put("notes", notes)
}

private fun Reader.ladder(): Map<String, Any?> = shape {
    take()
    put("change", "to " + badge(any("the line to change to")))
    begins("→ ")?.let { put("to", it.removePrefix("→ ")) }
    val rows = mutableListOf<String>()
    while (next != null && clock.matches(next!!.text)) {
        var row = take().text + " · " + any("the stop to change at")
        while (
            next != null &&
                !clock.matches(next!!.text) &&
                !own.any { it.matches(next!!.text) } &&
                !tail.matches(next!!.text) &&
                !next!!.text.startsWith("Also at ") &&
                !far.matches(next!!.text.substringBefore(" · "))
        ) {
            val text = take().text
            if (spare.matches(text) && "spare" !in this) put("spare", text) else row += " · " + text.removeSuffix(" ·")
        }
        rows += row
        begins("Also at ")?.let { rows += it }
    }
    put("at", rows)
    val notes = mutableListOf<String>()
    // (up to the badge of the train changed to)
    while (next?.said == false) when {
        own() != null -> Unit
        tail.matches(next!!.text) -> put("tail", take().text)
        else -> notes += take().text
    }
    put("notes", notes)
}

private fun Reader.ride(boards: Boolean): Map<String, Any?> = shape {
    if (boards) put("board", stop())
    val notes = mutableListOf<String>()
    if (word("Cancelled")) put("trouble", "Cancelled")
    while (next != null && own() != null) Unit
    if (next?.said != true) fail("the badge of a line is expected")
    put("ride", badge(take().text))
    put("to", any("where it goes"))
    val turns = mutableListOf<String>()
    var isAfterTurn = false
    while (!isDone) {
        if (own() != null) continue
        val text = next!!.text
        when {
            (stops.matches(text) || length.matches(text)) && "stops" !in this -> put("stops", take().text)
            stops.matches(text) || length.matches(text) ->
                if (isAfterTurn) {
                    turns += turns.removeLast() + " · " + take().text
                    isAfterTurn = false
                } else fail("the stops stand here twice")
            text == "Live times" -> take()
            text == "Timetable" -> {
                take()
                put("timetableOnly", true)
            }
            clock.matches(text) && (1..3).any { peek(it)?.text == "Get off at" } -> {
                put("leave", stop())
                break
            }
            clock.matches(text) && peek(1)?.text == "Stay on board" -> {
                isAfterTurn = true
                turns += "${take().text} ${take().text} · ${take().text} · ${badge(take().text)} to ${take().text}"
            }
            text == "Change to" || text.startsWith("Total walking: ") -> break
            else -> notes += take().text
        }
    }
    // (at the stops themselves it says which of them has no train)
    val off =
        listOf("board", "leave").mapNotNull { (this[it] as? MutableMap<*, *>)?.remove("off") as String? }.distinct()
    if (off.size > 1 || off.isNotEmpty() && (this["trouble"] ?: off[0]) != off[0])
        fail("one reason is expected, not $off")
    off.firstOrNull()?.let { put("trouble", it) }
    put("turns", turns)
    put("notes", notes)
}

private fun Reader.stop(): Map<String, Any?> = shape {
    put("time", must("a time", clock))
    put("late", late())
    word("Get off at")
    put("stop", any("the name of a stop"))
    written(Regex("Cancelled|No longer stops at .*"))?.let { put("off", it) }
    put("via", written(Regex("Via( · Stay .+)?")))
    platform()
}
