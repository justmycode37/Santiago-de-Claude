package app.omniroute.santiago.i18n

/**
 * Offline translation of the English walking directions that the Kante walk engine writes (`engine/rust/crates/walk`)
 * into Swiss German, French and Italian.
 *
 * The text is parsed against the engine's exact grammar, never by loose prefix substitution: an optional turn ("Turn
 * left and …"), then one of the fixed step forms with distances (`45 m`), levels (`level −1`, `ground level`), step
 * counts and raw street or stop names. Names are copied byte for byte. Anything that does not match the grammar
 * completely, or a language other than `de`/`fr`/`it` (region tags such as `de-CH` are accepted), returns `null`, so
 * callers fall back to their usual translation. Pure and local: nothing is sent anywhere.
 */
internal fun translateDirection(english: String, language: String): String? {
    val lang =
        when (language.trim().lowercase().substringBefore('-').substringBefore('_')) {
            "de" -> DE
            "fr" -> FR
            "it" -> IT
            else -> return null
        }
    val text = english.trim()
    if (text.isEmpty()) return null
    STANDALONE_TURNS[text]?.let {
        return lang.turn(it)
    }
    val m = TURN_AND.matchEntire(text)
    if (m != null) {
        val turn = STANDALONE_TURNS[m.groupValues[1]] ?: return null
        val rest = m.groupValues[2]
        val step = parseStep(rest.replaceFirstChar { it.uppercaseChar() }) ?: return null
        val base = lang.render(step)
        return lang.turn(turn) + lang.and + (if (base.nameFirst) base.text else lang.mid(base.text))
    }
    val step = parseStep(text) ?: return null
    val base = lang.render(step)
    return if (base.nameFirst) base.text else base.text.replaceFirstChar { it.uppercaseChar() }
}

// ---------------------------------------------------------------- grammar

internal enum class WalkTurn {
    BEAR_LEFT,
    BEAR_RIGHT,
    LEFT,
    RIGHT,
    SHARP_LEFT,
    SHARP_RIGHT,
    AROUND,
    STRAIGHT,
}

private val STANDALONE_TURNS =
    mapOf(
        "Bear left" to WalkTurn.BEAR_LEFT,
        "Bear right" to WalkTurn.BEAR_RIGHT,
        "Turn left" to WalkTurn.LEFT,
        "Turn right" to WalkTurn.RIGHT,
        "Turn sharp left" to WalkTurn.SHARP_LEFT,
        "Turn sharp right" to WalkTurn.SHARP_RIGHT,
        "Turn around" to WalkTurn.AROUND,
        "Keep straight on" to WalkTurn.STRAIGHT,
    )
private val TURN_AND =
    Regex("^(Bear left|Bear right|Turn left|Turn right|Turn sharp left|Turn sharp right|Turn around) and (\\S.*)$")

private const val NUM = "[0-9]+"
private const val LVL = "[−-]?[0-9]+(?:\\.5)?"
private const val DIST = "($NUM m)"

private val COMPASS = listOf("north", "north-east", "east", "south-east", "south", "south-west", "west", "north-west")

/** A floor the engine names: `ground level` (null level) or `level <n>`. */
private data class Floor(val level: String?)

private sealed interface Step {
    data class Start(val level: String?, val heading: Int?, val on: String?) : Step

    data class EnterVia(val tunnel: Boolean, val door: Boolean) : Step

    data class Leave(val tunnel: Boolean) : Step

    data class Continue(val dist: String) : Step

    data class Walk(val dist: String, val tail: Tail, val level: String?) : Step

    data class Platform(val dist: String) : Step

    data class Cross(val street: String?, val how: CrossHow) : Step

    data class Stairs(val dir: Dir, val to: Floor?, val count: Int?) : Step

    data class Ramp(val beside: Boolean, val dir: Dir, val to: Floor?, val dist: String?) : Step

    data class Escalator(val dir: Dir, val to: Floor?) : Step

    data class Walkway(val dist: String) : Step

    data class Lift(val dir: Dir, val to: Floor?, val toName: String?) : Step

    data class Jump(val dir: Dir, val to: Floor?) : Step

    data class Arrive(val level: String?) : Step
}

private enum class Dir {
    UP,
    DOWN,
    NONE,
}

private enum class CrossHow {
    PLAIN,
    LIGHTS,
    ZEBRA,
}

private enum class Fixed {
    PASSAGE,
    TUNNEL,
    UNDERPASS,
    ARCADES,
    BRIDGE,
    FOOTBRIDGE,
    HALL,
    SQUARE,
    ROAD,
}

private sealed interface Tail {
    data object None : Tail

    data class Named(val prep: Prep, val name: String) : Tail

    data class Place(val place: Fixed) : Tail
}

private enum class Prep {
    THROUGH,
    ACROSS,
    ARCADES_ALONG,
    ALONG,
}

private val FIXED_TAILS =
    mapOf(
        " through the passage" to Fixed.PASSAGE,
        " through the tunnel" to Fixed.TUNNEL,
        " through the underpass" to Fixed.UNDERPASS,
        " under the arcades" to Fixed.ARCADES,
        " across the bridge" to Fixed.BRIDGE,
        " across the footbridge" to Fixed.FOOTBRIDGE,
        " across the hall" to Fixed.HALL,
        " across the square" to Fixed.SQUARE,
        " along the road" to Fixed.ROAD,
    )
private val NAMED_PREPS =
    listOf(
        " under the arcades along " to Prep.ARCADES_ALONG,
        " through " to Prep.THROUGH,
        " across " to Prep.ACROSS,
        " along " to Prep.ALONG,
    )

private val RE_HEAD = Regex("^Head (${COMPASS.joinToString("|")})(?: on (\\S.*))?$")
private val RE_START_LEVEL = Regex("^Start on level ($LVL)(?:, heading (${COMPASS.joinToString("|")}))?$")
private val RE_CONTINUE = Regex("^Continue for $DIST$")
private val RE_PLATFORM = Regex("^Walk $DIST along the platform$")
private val RE_WALK = Regex("^Walk $DIST(.*)$")
private val RE_ON_LEVEL = Regex("^(.*) on level ($LVL)$")
private val RE_STAIRS =
    Regex("^Take the stairs( up| down)?( to ground level| to level $LVL)?(?: \\(($NUM) steps?\\))?$")
private val RE_RAMP =
    Regex("^Take the ramp( beside the stairs)?( up| down)?( to ground level| to level $LVL)?(?: \\($NUM m\\))?$")
private val RE_ESCALATOR = Regex("^Take the escalator( up| down)?( to ground level| to level $LVL)?$")
private val RE_WALKWAY = Regex("^Take the moving walkway \\($DIST\\)$")
private val RE_LIFT = Regex("^Take the lift( up| down)?(?: to (\\S.*))?$")
private val RE_JUMP = Regex("^Go (up|down) to (ground level|level $LVL) \\(stairs or lift not mapped\\)$")
private val RE_ARRIVE = Regex("^Arrive at your destination(?: on level ($LVL))?$")
private val RE_LEVEL_NAME = Regex("^(?:ground level|level ($LVL))$")
private val RE_GENERIC_PLACE = Regex("^(?:the |platforms? |levels? |sectors? )")
private val RE_PAREN_DIST = Regex("\\(($NUM m)\\)$")

private fun dir(s: String?): Dir =
    when (s?.trim()) {
        "up" -> Dir.UP
        "down" -> Dir.DOWN
        else -> Dir.NONE
    }

private fun floor(s: String?): Floor? {
    if (s.isNullOrEmpty()) return null
    val m = RE_LEVEL_NAME.matchEntire(s.removePrefix(" to ")) ?: return null
    return Floor(m.groupValues[1].ifEmpty { null })
}

private fun parseStep(t: String): Step? {
    when (t) {
        "Start" -> return Step.Start(null, null, null)
        "Go through the entrance into the building" -> return Step.EnterVia(tunnel = false, door = true)
        "Go through the entrance into the underpass" -> return Step.EnterVia(tunnel = true, door = true)
        "Enter the building" -> return Step.EnterVia(tunnel = false, door = false)
        "Enter the underpass" -> return Step.EnterVia(tunnel = true, door = false)
        "Exit the building" -> return Step.Leave(tunnel = false)
        "Leave the underpass" -> return Step.Leave(tunnel = true)
        "Change floor here (stairs or lift not mapped)" -> return Step.Jump(Dir.NONE, null)
    }
    RE_HEAD.matchEntire(t)?.let {
        return Step.Start(null, COMPASS.indexOf(it.groupValues[1]), it.groupValues[2].ifEmpty { null })
    }
    RE_START_LEVEL.matchEntire(t)?.let {
        val h = it.groupValues[2]
        return Step.Start(it.groupValues[1], if (h.isEmpty()) null else COMPASS.indexOf(h), null)
    }
    RE_CONTINUE.matchEntire(t)?.let {
        return Step.Continue(it.groupValues[1])
    }
    RE_PLATFORM.matchEntire(t)?.let {
        return Step.Platform(it.groupValues[1])
    }
    RE_WALK.matchEntire(t)?.let { m ->
        var rest = m.groupValues[2]
        var level: String? = null
        RE_ON_LEVEL.matchEntire(rest)?.let {
            rest = it.groupValues[1]
            level = it.groupValues[2]
        }
        val tail: Tail =
            when {
                rest.isEmpty() -> Tail.None
                rest in FIXED_TAILS -> Tail.Place(FIXED_TAILS.getValue(rest))
                else -> {
                    val (p, prep) = NAMED_PREPS.firstOrNull { rest.startsWith(it.first) } ?: return null
                    val name = rest.substring(p.length)
                    if (name.isBlank() || name != name.trim()) return null
                    // English generic places ("the main hall", "platform 1/2") are the station router's wording,
                    // not street names: leave them to translateStationStep instead of copying English through.
                    if (RE_GENERIC_PLACE.containsMatchIn(name)) return null
                    Tail.Named(prep, name)
                }
            }
        return Step.Walk(m.groupValues[1], tail, level)
    }
    if (t.startsWith("Cross ")) {
        var what = t.removePrefix("Cross ")
        var how = CrossHow.PLAIN
        when {
            what.endsWith(" at the traffic lights") -> {
                how = CrossHow.LIGHTS
                what = what.removeSuffix(" at the traffic lights")
            }
            what.endsWith(" at the zebra crossing") -> {
                how = CrossHow.ZEBRA
                what = what.removeSuffix(" at the zebra crossing")
            }
        }
        if (what.isBlank() || what != what.trim()) return null
        return Step.Cross(if (what == "the street") null else what, how)
    }
    RE_STAIRS.matchEntire(t)?.let {
        return Step.Stairs(dir(it.groupValues[1]), floor(it.groupValues[2]), it.groupValues[3].toIntOrNull())
    }
    RE_RAMP.matchEntire(t)?.let {
        val d = if (t.endsWith(")")) RE_PAREN_DIST.find(t)?.groupValues?.get(1) else null
        return Step.Ramp(it.groupValues[1].isNotEmpty(), dir(it.groupValues[2]), floor(it.groupValues[3]), d)
    }
    RE_ESCALATOR.matchEntire(t)?.let {
        return Step.Escalator(dir(it.groupValues[1]), floor(it.groupValues[2]))
    }
    RE_WALKWAY.matchEntire(t)?.let {
        return Step.Walkway(it.groupValues[1])
    }
    RE_JUMP.matchEntire(t)?.let {
        return Step.Jump(dir(it.groupValues[1]), floor(" to " + it.groupValues[2]))
    }
    RE_ARRIVE.matchEntire(t)?.let {
        return Step.Arrive(it.groupValues[1].ifEmpty { null })
    }
    RE_LIFT.matchEntire(t)?.let {
        val target = it.groupValues[2]
        val f = if (target.isEmpty()) null else floor(" to $target")
        val name = if (target.isNotEmpty() && f == null) target else null
        if (name != null && name != name.trim()) return null
        return Step.Lift(dir(it.groupValues[1]), f, name)
    }
    return null
}

// ---------------------------------------------------------------- languages

private data class Out(val text: String, val nameFirst: Boolean = false)

private abstract class WalkLang {
    abstract val and: String

    abstract fun turn(t: WalkTurn): String

    abstract fun render(s: Step): Out

    /** Base phrase as it continues after "<turn> and". */
    open fun mid(s: String): String = s.replaceFirstChar { it.lowercaseChar() }
}

private object DE : WalkLang() {
    override val and = " und "
    private val compass =
        listOf("Norden", "Nordosten", "Osten", "Südosten", "Süden", "Südwesten", "Westen", "Nordwesten")
    // Bases that start with a capitalised noun keep it; only function words are lowered after "und".
    private val lowerAfterUnd = setOf("Losgehen", "Richtung", "Auf", "Durch", "Hier", "Zu", "Am")

    override fun mid(s: String): String {
        val first = s.substringBefore(' ')
        return if (first in lowerAfterUnd) s.replaceFirstChar { it.lowercaseChar() } else s
    }

    override fun turn(t: WalkTurn) =
        when (t) {
            WalkTurn.BEAR_LEFT -> "Leicht links halten"
            WalkTurn.BEAR_RIGHT -> "Leicht rechts halten"
            WalkTurn.LEFT -> "Links abbiegen"
            WalkTurn.RIGHT -> "Rechts abbiegen"
            WalkTurn.SHARP_LEFT -> "Scharf links abbiegen"
            WalkTurn.SHARP_RIGHT -> "Scharf rechts abbiegen"
            WalkTurn.AROUND -> "Umkehren"
            WalkTurn.STRAIGHT -> "Geradeaus weitergehen"
        }

    private fun to(f: Floor?) =
        when {
            f == null -> ""
            f.level == null -> " zum Erdgeschoss"
            else -> " zu Ebene ${f.level}"
        }

    private fun move(d: Dir, walk: Boolean) =
        when (d) {
            Dir.UP -> if (walk) "hinaufgehen" else "hinauffahren"
            Dir.DOWN -> if (walk) "hinuntergehen" else "hinunterfahren"
            Dir.NONE -> "nehmen"
        }

    override fun render(s: Step): Out =
        when (s) {
            is Step.Start ->
                Out(
                    when {
                        s.level != null && s.heading != null ->
                            "Auf Ebene ${s.level} starten, Richtung ${compass[s.heading]}"
                        s.level != null -> "Auf Ebene ${s.level} starten"
                        s.heading != null && s.on != null -> "Richtung ${compass[s.heading]} auf ${s.on} gehen"
                        s.heading != null -> "Richtung ${compass[s.heading]} gehen"
                        else -> "Losgehen"
                    },
                )
            is Step.EnterVia ->
                Out(
                    when {
                        s.door && s.tunnel -> "Durch den Eingang in die Unterführung gehen"
                        s.door -> "Durch den Eingang ins Gebäude gehen"
                        s.tunnel -> "Unterführung betreten"
                        else -> "Gebäude betreten"
                    },
                )
            is Step.Leave -> Out(if (s.tunnel) "Unterführung verlassen" else "Gebäude verlassen")
            is Step.Continue -> Out("${s.dist} weitergehen")
            is Step.Walk -> {
                val where =
                    when (val t = s.tail) {
                        Tail.None -> ""
                        is Tail.Named ->
                            when (t.prep) {
                                Prep.THROUGH -> " durch ${t.name}"
                                Prep.ACROSS -> " über ${t.name}"
                                Prep.ARCADES_ALONG -> " unter den Arkaden auf ${t.name}"
                                Prep.ALONG -> " auf ${t.name}"
                            }
                        is Tail.Place ->
                            when (t.place) {
                                Fixed.PASSAGE -> " durch die Passage"
                                Fixed.TUNNEL -> " durch den Tunnel"
                                Fixed.UNDERPASS -> " durch die Unterführung"
                                Fixed.ARCADES -> " unter den Arkaden"
                                Fixed.BRIDGE -> " über die Brücke"
                                Fixed.FOOTBRIDGE -> " über die Fussgängerbrücke"
                                Fixed.HALL -> " durch die Halle"
                                Fixed.SQUARE -> " über den Platz"
                                Fixed.ROAD -> " der Strasse entlang"
                            }
                    }
                val lvl = if (s.level != null) " auf Ebene ${s.level}" else ""
                Out("${s.dist}$where$lvl gehen")
            }
            is Step.Platform -> Out("${s.dist} dem Perron entlang gehen")
            is Step.Cross -> {
                val how =
                    when (s.how) {
                        CrossHow.PLAIN -> ""
                        CrossHow.LIGHTS -> " beim Lichtsignal"
                        CrossHow.ZEBRA -> " auf dem Fussgängerstreifen"
                    }
                if (s.street == null) Out("Strasse$how überqueren")
                else Out("${s.street}$how überqueren", nameFirst = true)
            }
            is Step.Stairs -> {
                val c =
                    when (s.count) {
                        null,
                        0 -> ""
                        1 -> " (1 Stufe)"
                        else -> " (${s.count} Stufen)"
                    }
                Out("Treppe${to(s.to)} ${move(s.dir, true)}$c")
            }
            is Step.Ramp ->
                Out(
                    "Rampe${if (s.beside) " neben der Treppe" else ""}${to(s.to)} ${move(s.dir, true)}${s.dist?.let { " ($it)" } ?: ""}",
                )
            is Step.Escalator -> Out("Rolltreppe${to(s.to)} ${move(s.dir, false)}")
            is Step.Walkway -> Out("Rollband nehmen (${s.dist})")
            is Step.Lift ->
                Out(
                    if (s.toName != null) "Lift Richtung ${s.toName} ${move(s.dir, false)}"
                    else "Lift${to(s.to)} ${move(s.dir, false)}",
                )
            is Step.Jump ->
                Out(
                    when (s.dir) {
                        Dir.UP -> "Zu ${floorName(s.to)} hinaufgehen (Treppe oder Lift nicht erfasst)"
                        Dir.DOWN -> "Zu ${floorName(s.to)} hinuntergehen (Treppe oder Lift nicht erfasst)"
                        Dir.NONE -> "Hier Stockwerk wechseln (Treppe oder Lift nicht erfasst)"
                    },
                )
            is Step.Arrive -> Out(if (s.level != null) "Ankunft am Ziel auf Ebene ${s.level}" else "Ankunft am Ziel")
        }

    private fun floorName(f: Floor?) = if (f?.level == null) "Erdgeschoss" else "Ebene ${f.level}"
}

private object FR : WalkLang() {
    override val and = " et "
    private val towards =
        listOf(
            "du nord",
            "du nord-est",
            "de l'est",
            "du sud-est",
            "du sud",
            "du sud-ouest",
            "de l'ouest",
            "du nord-ouest",
        )

    override fun turn(t: WalkTurn) =
        when (t) {
            WalkTurn.BEAR_LEFT -> "Tournez légèrement à gauche"
            WalkTurn.BEAR_RIGHT -> "Tournez légèrement à droite"
            WalkTurn.LEFT -> "Tournez à gauche"
            WalkTurn.RIGHT -> "Tournez à droite"
            WalkTurn.SHARP_LEFT -> "Tournez franchement à gauche"
            WalkTurn.SHARP_RIGHT -> "Tournez franchement à droite"
            WalkTurn.AROUND -> "Faites demi-tour"
            WalkTurn.STRAIGHT -> "Continuez tout droit"
        }

    private fun to(f: Floor?) =
        when {
            f == null -> ""
            f.level == null -> " jusqu'au rez-de-chaussée"
            else -> " jusqu'au niveau ${f.level}"
        }

    private fun dir(d: Dir) =
        when (d) {
            Dir.UP -> " pour monter"
            Dir.DOWN -> " pour descendre"
            Dir.NONE -> ""
        }

    override fun render(s: Step): Out =
        Out(
            when (s) {
                is Step.Start ->
                    when {
                        s.level != null && s.heading != null ->
                            "commencez au niveau ${s.level}, en direction ${towards[s.heading]}"
                        s.level != null -> "commencez au niveau ${s.level}"
                        s.heading != null && s.on != null -> "partez en direction ${towards[s.heading]} sur ${s.on}"
                        s.heading != null -> "partez en direction ${towards[s.heading]}"
                        else -> "partez"
                    }
                is Step.EnterVia ->
                    when {
                        s.door && s.tunnel -> "passez par l'entrée dans le passage souterrain"
                        s.door -> "passez par l'entrée dans le bâtiment"
                        s.tunnel -> "entrez dans le passage souterrain"
                        else -> "entrez dans le bâtiment"
                    }
                is Step.Leave -> if (s.tunnel) "sortez du passage souterrain" else "sortez du bâtiment"
                is Step.Continue -> "continuez sur ${s.dist}"
                is Step.Walk -> {
                    val where =
                        when (val t = s.tail) {
                            Tail.None -> ""
                            is Tail.Named ->
                                when (t.prep) {
                                    Prep.THROUGH -> " par ${t.name}"
                                    Prep.ACROSS -> " en traversant ${t.name}"
                                    Prep.ARCADES_ALONG -> " sous les arcades de ${t.name}"
                                    Prep.ALONG -> " sur ${t.name}"
                                }
                            is Tail.Place ->
                                when (t.place) {
                                    Fixed.PASSAGE -> " par le passage"
                                    Fixed.TUNNEL -> " par le tunnel"
                                    Fixed.UNDERPASS -> " par le passage souterrain"
                                    Fixed.ARCADES -> " sous les arcades"
                                    Fixed.BRIDGE -> " sur le pont"
                                    Fixed.FOOTBRIDGE -> " sur la passerelle"
                                    Fixed.HALL -> " à travers le hall"
                                    Fixed.SQUARE -> " à travers la place"
                                    Fixed.ROAD -> " le long de la route"
                                }
                        }
                    "marchez ${s.dist}$where${if (s.level != null) " au niveau ${s.level}" else ""}"
                }
                is Step.Platform -> "marchez ${s.dist} le long du quai"
                is Step.Cross ->
                    "traversez ${s.street ?: "la rue"}" +
                        when (s.how) {
                            CrossHow.PLAIN -> ""
                            CrossHow.LIGHTS -> " aux feux"
                            CrossHow.ZEBRA -> " au passage pour piétons"
                        }
                is Step.Stairs ->
                    "prenez l'escalier${dir(s.dir)}${to(s.to)}" +
                        when (s.count) {
                            null,
                            0 -> ""
                            1 -> " (1 marche)"
                            else -> " (${s.count} marches)"
                        }
                is Step.Ramp ->
                    "prenez la rampe${if (s.beside) " à côté de l'escalier" else ""}${dir(s.dir)}${to(s.to)}${s.dist?.let { " ($it)" } ?: ""}"
                is Step.Escalator -> "prenez l'escalier roulant${dir(s.dir)}${to(s.to)}"
                is Step.Walkway -> "prenez le tapis roulant (${s.dist})"
                is Step.Lift ->
                    "prenez l'ascenseur${dir(s.dir)}" + (if (s.toName != null) " vers ${s.toName}" else to(s.to))
                is Step.Jump ->
                    when (s.dir) {
                        Dir.UP -> "montez${to(s.to)} (escalier ou ascenseur non cartographié)"
                        Dir.DOWN -> "descendez${to(s.to)} (escalier ou ascenseur non cartographié)"
                        Dir.NONE -> "changez d'étage ici (escalier ou ascenseur non cartographié)"
                    }
                is Step.Arrive ->
                    if (s.level != null) "arrivée à destination au niveau ${s.level}" else "arrivée à destination"
            },
        )
}

private object IT : WalkLang() {
    override val and = " e "
    private val compass = listOf("nord", "nord-est", "est", "sud-est", "sud", "sud-ovest", "ovest", "nord-ovest")

    override fun turn(t: WalkTurn) =
        when (t) {
            WalkTurn.BEAR_LEFT -> "Tieni la sinistra"
            WalkTurn.BEAR_RIGHT -> "Tieni la destra"
            WalkTurn.LEFT -> "Svolta a sinistra"
            WalkTurn.RIGHT -> "Svolta a destra"
            WalkTurn.SHARP_LEFT -> "Svolta decisamente a sinistra"
            WalkTurn.SHARP_RIGHT -> "Svolta decisamente a destra"
            WalkTurn.AROUND -> "Torna indietro"
            WalkTurn.STRAIGHT -> "Prosegui dritto"
        }

    private fun to(f: Floor?) =
        when {
            f == null -> ""
            f.level == null -> " fino al pianterreno"
            else -> " fino al livello ${f.level}"
        }

    private fun dir(d: Dir) =
        when (d) {
            Dir.UP -> " per salire"
            Dir.DOWN -> " per scendere"
            Dir.NONE -> ""
        }

    override fun render(s: Step): Out =
        Out(
            when (s) {
                is Step.Start ->
                    when {
                        s.level != null && s.heading != null ->
                            "parti dal livello ${s.level}, in direzione ${compass[s.heading]}"
                        s.level != null -> "parti dal livello ${s.level}"
                        s.heading != null && s.on != null -> "dirigiti verso ${compass[s.heading]} su ${s.on}"
                        s.heading != null -> "dirigiti verso ${compass[s.heading]}"
                        else -> "parti"
                    }
                is Step.EnterVia ->
                    when {
                        s.door && s.tunnel -> "passa dall'ingresso nel sottopassaggio"
                        s.door -> "passa dall'ingresso nell'edificio"
                        s.tunnel -> "entra nel sottopassaggio"
                        else -> "entra nell'edificio"
                    }
                is Step.Leave -> if (s.tunnel) "esci dal sottopassaggio" else "esci dall'edificio"
                is Step.Continue -> "prosegui per ${s.dist}"
                is Step.Walk -> {
                    val where =
                        when (val t = s.tail) {
                            Tail.None -> ""
                            is Tail.Named ->
                                when (t.prep) {
                                    Prep.THROUGH -> " attraverso ${t.name}"
                                    Prep.ACROSS -> " attraversando ${t.name}"
                                    Prep.ARCADES_ALONG -> " sotto i portici lungo ${t.name}"
                                    Prep.ALONG -> " lungo ${t.name}"
                                }
                            is Tail.Place ->
                                when (t.place) {
                                    Fixed.PASSAGE -> " attraverso il passaggio"
                                    Fixed.TUNNEL -> " attraverso la galleria"
                                    Fixed.UNDERPASS -> " attraverso il sottopassaggio"
                                    Fixed.ARCADES -> " sotto i portici"
                                    Fixed.BRIDGE -> " sul ponte"
                                    Fixed.FOOTBRIDGE -> " sulla passerella"
                                    Fixed.HALL -> " attraverso l'atrio"
                                    Fixed.SQUARE -> " attraverso la piazza"
                                    Fixed.ROAD -> " lungo la strada"
                                }
                        }
                    "cammina per ${s.dist}$where${if (s.level != null) " al livello ${s.level}" else ""}"
                }
                is Step.Platform -> "cammina per ${s.dist} lungo il marciapiede"
                is Step.Cross ->
                    "attraversa ${s.street ?: "la strada"}" +
                        when (s.how) {
                            CrossHow.PLAIN -> ""
                            CrossHow.LIGHTS -> " al semaforo"
                            CrossHow.ZEBRA -> " sulle strisce pedonali"
                        }
                is Step.Stairs ->
                    "prendi le scale${dir(s.dir)}${to(s.to)}" +
                        when (s.count) {
                            null,
                            0 -> ""
                            1 -> " (1 gradino)"
                            else -> " (${s.count} gradini)"
                        }
                is Step.Ramp ->
                    "prendi la rampa${if (s.beside) " accanto alle scale" else ""}${dir(s.dir)}${to(s.to)}${s.dist?.let { " ($it)" } ?: ""}"
                is Step.Escalator -> "prendi la scala mobile${dir(s.dir)}${to(s.to)}"
                is Step.Walkway -> "prendi il tapis roulant (${s.dist})"
                is Step.Lift ->
                    "prendi l'ascensore${dir(s.dir)}" + (if (s.toName != null) " verso ${s.toName}" else to(s.to))
                is Step.Jump ->
                    when (s.dir) {
                        Dir.UP -> "sali${to(s.to)} (scale o ascensore non mappati)"
                        Dir.DOWN -> "scendi${to(s.to)} (scale o ascensore non mappati)"
                        Dir.NONE -> "cambia piano qui (scale o ascensore non mappati)"
                    }
                is Step.Arrive ->
                    if (s.level != null) "arrivo a destinazione al livello ${s.level}" else "arrivo a destinazione"
            },
        )
}
