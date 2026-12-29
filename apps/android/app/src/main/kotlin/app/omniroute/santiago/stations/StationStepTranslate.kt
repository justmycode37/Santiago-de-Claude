package app.omniroute.santiago.stations

/**
 * Offline German, French and Italian wording for the sentences the station router builds in English
 * ([RouterWords.buildSteps], [StationRouter] labels, notices, closures, construction signs and the assumed start).
 *
 * Only whole known templates are matched; names, platform refs, sectors and distances are kept as they are. Returns
 * `null` for English, other languages, or text that does not fit a template, so callers fall back to `tr()`. Pure and
 * local: nothing is sent anywhere.
 */
internal fun translateStationStep(english: String, language: String): String? {
    val lang = language.lowercase().substringBefore('-').substringBefore('_')
    if (lang != "de" && lang != "fr" && lang != "it") return null
    val text = english.trim()
    if (text.isEmpty()) return null
    StepWords.whole(text, lang)?.let {
        return it
    }
    // a notice: several sentences joined by spaces
    val parts = text.split(Regex("""(?<=\.)\s+(?=[A-Z])"""))
    if (parts.size < 2) return null
    val out = parts.map { StepWords.whole(it, lang) ?: return null }
    return out.joinToString(" ")
}

private object StepWords {
    private const val DIST = """\d+(?:\.\d+)? (?:m|km)"""
    private const val SECTOR = """sectors? [^\s,]+"""
    private val walkRe =
        Regex(
            """^(Keep straight on for|(?:Turn left|Turn right|Bear left|Bear right|Turn around) and walk|Walk) ($DIST)(?: (along|across|through) (.+?))?(?: to ($SECTOR))?$""",
        )
    private val vertRe =
        Regex(
            """^(?:(Turn left|Turn right|Turn around) and )?[Tt]ake (the stairs|the escalator|the ramp|the lift|the steps|the way)(?: (up|down))?(?: to (.+))?$""",
        )
    private val closedRe =
        Regex(
            """^(.+) (is|are) closed(?:, reopens on (\d{1,2}) (Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec))?\.$""",
        )
    private val constructionRe = Regex("""^Construction (in|on|at) (.+?): follow the signs on site(\.?)$""")
    private val worksClosedRe = Regex("""^(Platforms?|Tracks?) (\S+) (?:is|are) closed for works until (.+?)(\.?)$""")
    private val accessRe =
        Regex(
            """^(No wheelchair-accessible way here|No step-free way here|No way here without escalators): this route has (.+)\.$""",
        )
    private val endRe = Regex("""^(from|to) (the stairs|the escalator|the ramp|the lift)(?: at (sector [^\s,]+))?$""")
    private val endSectorRe = Regex("""^(from|to) (sector [^\s,]+)$""")
    private val stayRe = Regex("""^Stay (on platform|at pier|at bay) (.+)$""")
    private val youAreAtRe = Regex("""^You are at (.+)$""")
    private val sameRe = Regex("""^(.+) is (across the same platform|at the same stop)$""")
    private val labelSectorRe = Regex("""^(.+), ($SECTOR)$""")
    // (a name, not a sentence that starts with the word: "Platform changed. Check …")
    private val stopRe = Regex("""^(Platform|Pier|Bay) ((?![a-z]{2,}).+)$""")
    private val worksDateRe = Regex("""^(\d{1,2}) ([A-Za-z]+)(?: (\d{4}))?$""")
    private val worksPeriodRe = Regex("""^(early|mid|late|end of) (\d{4})$""", RegexOption.IGNORE_CASE)

    private val months = listOf("Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec")
    private val fullMonths =
        listOf(
            "january",
            "february",
            "march",
            "april",
            "may",
            "june",
            "july",
            "august",
            "september",
            "october",
            "november",
            "december",
        )
    private val monthNames =
        mapOf(
            "de" to
                listOf(
                    "Januar",
                    "Februar",
                    "März",
                    "April",
                    "Mai",
                    "Juni",
                    "Juli",
                    "August",
                    "September",
                    "Oktober",
                    "November",
                    "Dezember",
                ),
            "fr" to
                listOf(
                    "janvier",
                    "février",
                    "mars",
                    "avril",
                    "mai",
                    "juin",
                    "juillet",
                    "août",
                    "septembre",
                    "octobre",
                    "novembre",
                    "décembre",
                ),
            "it" to
                listOf(
                    "gennaio",
                    "febbraio",
                    "marzo",
                    "aprile",
                    "maggio",
                    "giugno",
                    "luglio",
                    "agosto",
                    "settembre",
                    "ottobre",
                    "novembre",
                    "dicembre",
                ),
        )

    private fun pick(lang: String, de: String, fr: String, it: String) =
        when (lang) {
            "de" -> de
            "fr" -> fr
            else -> it
        }

    private val fixed =
        mapOf(
            "This route goes as close as it can." to
                Triple(
                    "Diese Route führt so nah wie möglich heran.",
                    "Cet itinéraire va aussi près que possible.",
                    "Questo percorso arriva il più vicino possibile.",
                ),
            "The way out goes through the closed part." to
                Triple(
                    "Der Weg hinaus führt durch den gesperrten Teil.",
                    "La sortie passe par la partie fermée.",
                    "L'uscita passa per la parte chiusa.",
                ),
            "The way there is closed: this route ends as near as it can get." to
                Triple(
                    "Der Weg dorthin ist gesperrt: Diese Route endet so nah wie möglich.",
                    "Le chemin est fermé : cet itinéraire s'arrête au plus près possible.",
                    "Il percorso è chiuso: questo itinerario arriva il più vicino possibile.",
                ),
            "As close as the route can get" to
                Triple(
                    "So nah wie die Route herankommt",
                    "Aussi près que l'itinéraire le permet",
                    "Il più vicino possibile",
                ),
            "Arrive" to Triple("Ankunft", "Arrivée", "Arrivo"),
            "Exit" to Triple("Ausgang", "Sortie", "Uscita"),
            "from the end of the platform nearest your way" to
                Triple(
                    "vom Ende des Perrons, das Ihrem Weg am nächsten liegt",
                    "depuis l'extrémité du quai la plus proche de votre chemin",
                    "dall'estremità del marciapiede più vicina al tuo percorso",
                ),
            "from the end of the stop nearest your way" to
                Triple(
                    "vom Ende der Haltestelle, das Ihrem Weg am nächsten liegt",
                    "depuis l'extrémité de l'arrêt la plus proche de votre chemin",
                    "dall'estremità della fermata più vicina al tuo percorso",
                ),
            "to the end of the platform you reach first" to
                Triple(
                    "zum Ende des Perrons, das Sie zuerst erreichen",
                    "jusqu'à l'extrémité du quai que vous atteignez en premier",
                    "fino all'estremità del marciapiede che raggiungi per prima",
                ),
            "to the end of the stop you reach first" to
                Triple(
                    "zum Ende der Haltestelle, das Sie zuerst erreichen",
                    "jusqu'à l'extrémité de l'arrêt que vous atteignez en premier",
                    "fino all'estremità della fermata che raggiungi per prima",
                ),
            "The underground passage between the station and the m2 is closed until 18 December 2026: follow the signs to the m2 on the surface." to
                Triple(
                    "Der unterirdische Durchgang zwischen dem Bahnhof und der m2 ist bis 18. Dezember 2026 gesperrt: Bitte der Signalisation zur m2 an der Oberfläche folgen.",
                    "Le passage souterrain entre la gare et le m2 est fermé jusqu'au 18 décembre 2026 : suivez la signalétique vers le m2 en surface.",
                    "Il passaggio sotterraneo tra la stazione e la m2 è chiuso fino al 18 dicembre 2026: seguire la segnaletica per la m2 in superficie.",
                ),
            "Step-free to the east underpass: lift of platform 1" to
                Triple(
                    "Stufenlos zur Unterführung Ost: Lift von Gleis 1",
                    "Accès sans marches au passage souterrain est : ascenseur de la voie 1",
                    "Senza gradini verso il sottopassaggio est: ascensore del binario 1",
                ),
            "Tracks 21/22: the Sihl stairs are closed through 22 December." to
                Triple(
                    "Gleise 21/22: Die Treppe Sihl ist bis 22. Dezember gesperrt.",
                    "Voies 21/22 : l'escalier Sihl est fermé jusqu'au 22 décembre.",
                    "Binari 21/22: la scala Sihl è chiusa fino al 22 dicembre.",
                ),
            "Both escalators are open." to
                Triple(
                    "Beide Rolltreppen sind offen.",
                    "Les deux escalators sont ouverts.",
                    "Entrambe le scale mobili sono aperte.",
                ),
            "Building works on Bahnhofplatz: several bus lines leave from other stops than usual until 13 December 2026; lines 11 and 18 end at Pilatusplatz" to
                Triple(
                    "Bauarbeiten auf dem Bahnhofplatz: Mehrere Buslinien fahren bis 13. Dezember 2026 ab anderen Haltestellen; die Linien 11 und 18 enden am Pilatusplatz",
                    "Travaux sur Bahnhofplatz : plusieurs lignes de bus partent d'autres arrêts jusqu'au 13 décembre 2026 ; les lignes 11 et 18 se terminent à Pilatusplatz",
                    "Lavori su Bahnhofplatz: diverse linee bus partono da altre fermate fino al 13 dicembre 2026; le linee 11 e 18 terminano a Pilatusplatz",
                ),
            "New bus network from 13 December 2026: on Bahnhofplatz edge A becomes B and edge B becomes C, new edges C to H at the Torbogen and A on Pilatusstrasse" to
                Triple(
                    "Neues Busnetz ab 13. Dezember 2026: Auf dem Bahnhofplatz wird Kante A zu B und Kante B zu C, neue Kanten C bis H beim Torbogen und A an der Pilatusstrasse",
                    "Nouveau réseau de bus dès le 13 décembre 2026 : sur Bahnhofplatz le quai A devient B et le quai B devient C, nouveaux quais C à H au Torbogen et A sur Pilatusstrasse",
                    "Nuova rete bus dal 13 dicembre 2026: su Bahnhofplatz la corsia A diventa B e la corsia B diventa C, nuove corsie da C a H al Torbogen e A in Pilatusstrasse",
                ),
        )

    fun whole(s: String, lang: String): String? {
        fixed[s]?.let {
            return pick(lang, it.first, it.second, it.third)
        }
        walkRe.matchEntire(s)?.let {
            return walk(it, lang)
        }
        vertRe.matchEntire(s)?.let {
            return vertical(it, lang)
        }
        closedRe.matchEntire(s)?.let {
            return closed(it, lang)
        }
        constructionRe.matchEntire(s)?.let {
            return construction(it, lang)
        }
        worksClosedRe.matchEntire(s)?.let {
            return worksClosed(it, lang)
        }
        accessRe.matchEntire(s)?.let {
            return access(it, lang)
        }
        endRe.matchEntire(s)?.let { m ->
            val n = Thing.of(m.groupValues[2]) ?: return null
            val sec = m.groupValues[3].takeIf { it.isNotEmpty() }?.let { sector(it, lang) }
            val from = m.groupValues[1] == "from"
            val base =
                when (lang) {
                    "de" ->
                        (if (from) "von " + n.deDat else "zu " + n.deDat).let {
                            it.replace("von dem ", "vom ").replace("zu dem ", "zum ").replace("zu der ", "zur ")
                        }
                    "fr" -> if (from) contractFr("depuis", n.fr) else contractFr("jusqu'à", n.fr)
                    else -> if (from) contractIt("da", n.it) else contractIt("fino a", n.it)
                }
            return base + (sec?.let { pick(lang, " bei $it", " au $it", " al $it") } ?: "")
        }
        endSectorRe.matchEntire(s)?.let { m ->
            val sec = sector(m.groupValues[2], lang)
            val from = m.groupValues[1] == "from"
            return pick(
                lang,
                if (from) "von $sec" else "zu $sec",
                if (from) "depuis le $sec" else "jusqu'au $sec",
                if (from) "dal $sec" else "fino al $sec",
            )
        }
        return label(s, lang)
    }

    // ---- arrive labels -------------------------------------------------------------------------------------------

    private fun label(s: String, lang: String): String? {
        stayRe.matchEntire(s)?.let { m ->
            val ref = m.groupValues[2]
            return when (m.groupValues[1]) {
                "on platform" ->
                    pick(lang, "Auf Gleis $ref bleiben", "Rester sur la voie $ref", "Restare al binario $ref")
                "at pier" -> pick(lang, "Am Steg $ref bleiben", "Rester au débarcadère $ref", "Restare al pontile $ref")
                else -> pick(lang, "An Kante $ref bleiben", "Rester au quai $ref", "Restare alla corsia $ref")
            }
        }
        youAreAtRe.matchEntire(s)?.let { m ->
            val what = m.groupValues[1]
            val w =
                when (what) {
                    "the stop" -> pick(lang, "an der Haltestelle", "à l'arrêt", "alla fermata")
                    "the destination" -> pick(lang, "am Ziel", "à destination", "a destinazione")
                    else ->
                        stop(what, lang)?.let { pick(lang, "bei $it", "à $it", "a $it") }
                            ?: pick(lang, "bei $what", "à $what", "a $what")
                }
            return pick(lang, "Sie sind $w", "Vous êtes $w", "Sei $w")
        }
        sameRe.matchEntire(s)?.let { m ->
            val who = stop(m.groupValues[1], lang) ?: m.groupValues[1]
            return if (m.groupValues[2].startsWith("across"))
                pick(
                    lang,
                    "$who liegt gegenüber am selben Perron",
                    "$who est en face, sur le même quai",
                    "$who è di fronte, sullo stesso marciapiede",
                )
            else pick(lang, "$who ist an derselben Haltestelle", "$who est au même arrêt", "$who è alla stessa fermata")
        }
        labelSectorRe.matchEntire(s)?.let { m ->
            val head = m.groupValues[1]
            val h = fixed[head]?.let { pick(lang, it.first, it.second, it.third) } ?: stop(head, lang) ?: head
            return "$h, ${sector(m.groupValues[2], lang)}"
        }
        return stop(s, lang)
    }

    /** "Platform 7" → "Gleis 7"; "Pier 2", "Bay A". */
    private fun stop(s: String, lang: String): String? {
        val m = stopRe.matchEntire(s) ?: return null
        val ref = m.groupValues[2]
        return when (m.groupValues[1]) {
            "Platform" -> pick(lang, "Gleis $ref", "Voie $ref", "Binario $ref")
            "Pier" -> pick(lang, "Steg $ref", "Débarcadère $ref", "Pontile $ref")
            else -> pick(lang, "Kante $ref", "Quai $ref", "Corsia $ref")
        }
    }

    private fun sector(s: String, lang: String): String {
        val plural = s.startsWith("sectors ")
        val v = s.substringAfter(' ')
        return if (plural) pick(lang, "Sektoren $v", "secteurs $v", "settori $v")
        else pick(lang, "Sektor $v", "secteur $v", "settore $v")
    }

    private fun dist(d: String) = if (d.endsWith("km")) d.replace('.', ',') else d

    // ---- walking -------------------------------------------------------------------------------------------------

    private fun turnPre(t: String, lang: String): String =
        when (t) {
            "Turn left" -> pick(lang, "Links abbiegen", "Tourner à gauche", "Svoltare a sinistra")
            "Turn right" -> pick(lang, "Rechts abbiegen", "Tourner à droite", "Svoltare a destra")
            "Bear left" -> pick(lang, "Leicht links halten", "Légèrement à gauche", "Tenere la sinistra")
            "Bear right" -> pick(lang, "Leicht rechts halten", "Légèrement à droite", "Tenere la destra")
            else -> pick(lang, "Umkehren", "Faire demi-tour", "Fare inversione")
        }

    private fun walk(m: MatchResult, lang: String): String? {
        val head = m.groupValues[1]
        val d = dist(m.groupValues[2])
        val prep = m.groupValues[3]
        val place = if (prep.isEmpty()) null else (Place.phrase(m.groupValues[4], prep, lang) ?: return null)
        val sec = m.groupValues[5].takeIf { it.isNotEmpty() }?.let { sector(it, lang) }
        val straight = head.startsWith("Keep straight")
        val turn = if (!straight && head != "Walk") turnPre(head.removeSuffix(" and walk"), lang) else null
        return when (lang) {
            "de" -> {
                val mid = listOfNotNull(d, place, sec?.let { "bis $it" }).joinToString(" ")
                val core = if (straight) "$mid geradeaus weitergehen" else "$mid gehen"
                if (turn != null) "$turn und $core" else core.replaceFirstChar { it.uppercase() }
            }
            "fr" -> {
                val tail =
                    listOfNotNull(place, sec?.let { "jusqu'au $it" }).joinToString(" ").let {
                        if (it.isEmpty()) "" else " $it"
                    }
                when {
                    straight -> "Continuer tout droit sur $d$tail"
                    turn != null -> "$turn et marcher $d$tail"
                    else -> "Marcher $d$tail"
                }
            }
            else -> {
                val tail =
                    listOfNotNull(place, sec?.let { "fino al $it" }).joinToString(" ").let {
                        if (it.isEmpty()) "" else " $it"
                    }
                when {
                    straight -> "Proseguire dritto per $d$tail"
                    turn != null -> "$turn e camminare per $d$tail"
                    else -> "Camminare per $d$tail"
                }
            }
        }
    }

    private class Thing(val deAcc: String, val deDat: String, val fr: String, val it: String) {
        companion object {
            fun of(en: String) =
                when (en) {
                    "the stairs" -> Thing("die Treppe", "der Treppe", "l'escalier", "le scale")
                    "the escalator" -> Thing("die Rolltreppe", "der Rolltreppe", "l'escalator", "la scala mobile")
                    "the ramp" -> Thing("die Rampe", "der Rampe", "la rampe", "la rampa")
                    "the lift" -> Thing("den Lift", "dem Lift", "l'ascenseur", "l'ascensore")
                    "the steps" -> Thing("die Stufen", "den Stufen", "les marches", "i gradini")
                    "the way" -> Thing("den Weg", "dem Weg", "le chemin", "il percorso")
                    else -> null
                }
        }
    }

    private fun vertical(m: MatchResult, lang: String): String? {
        val turn = m.groupValues[1].takeIf { it.isNotEmpty() }?.let { turnPre(it, lang) }
        val n = Thing.of(m.groupValues[2]) ?: return null
        val dir = m.groupValues[3]
        val dest = m.groupValues[4].takeIf { it.isNotEmpty() }?.let { Place.phrase(it, "to", lang) ?: return null }
        val core =
            when (lang) {
                "de" ->
                    listOfNotNull(
                            n.deAcc,
                            when (dir) {
                                "up" -> "nach oben"
                                "down" -> "nach unten"
                                else -> null
                            },
                            dest,
                            "nehmen",
                        )
                        .joinToString(" ")
                "fr" ->
                    listOfNotNull(
                            "prendre ${n.fr}",
                            when (dir) {
                                "up" -> "pour monter"
                                "down" -> "pour descendre"
                                else -> null
                            },
                            dest,
                        )
                        .joinToString(" ")
                else ->
                    listOfNotNull(
                            "prendere ${n.it}",
                            when (dir) {
                                "up" -> "per salire"
                                "down" -> "per scendere"
                                else -> null
                            },
                            dest,
                        )
                        .joinToString(" ")
            }
        return if (turn != null) "$turn ${pick(lang, "und", "et", "e")} $core"
        else core.replaceFirstChar { it.uppercase() }
    }

    // ---- closures, construction signs and accessibility ------------------------------------------------------------

    private fun construction(m: MatchResult, lang: String): String? {
        val prep = m.groupValues[1]
        val where = Place.phrase(m.groupValues[2], prep, lang) ?: return null
        val dot = m.groupValues[3]
        return when (lang) {
            "de" -> "Bauarbeiten $where: Bitte der Signalisation vor Ort folgen$dot"
            "fr" -> "Travaux $where : suivez la signalétique sur place$dot"
            else -> "Lavori $where: seguire la segnaletica sul posto$dot"
        }
    }

    private fun monthIndex(raw: String): Int {
        val low = raw.lowercase()
        val full = fullMonths.indexOf(low)
        if (full >= 0) return full
        return months.indexOfFirst { it.equals(raw, ignoreCase = true) }
    }

    private fun untilWorksDate(raw: String, lang: String): String? {
        worksDateRe.matchEntire(raw)?.let { m ->
            val day = m.groupValues[1]
            val idx = monthIndex(m.groupValues[2])
            if (idx < 0) return null
            val mon = monthNames.getValue(lang)[idx]
            val yr = m.groupValues[3].takeIf { it.isNotEmpty() }?.let { " $it" } ?: ""
            return when (lang) {
                "de" -> "bis $day. $mon$yr"
                "fr" -> "jusqu'au ${if (day == "1") "1er" else day} $mon$yr"
                else -> "fino al $day $mon$yr"
            }
        }
        worksPeriodRe.matchEntire(raw)?.let { m ->
            val kind = m.groupValues[1].lowercase()
            val yr = m.groupValues[2]
            return when (kind) {
                "early" -> pick(lang, "bis Anfang $yr", "jusqu'à début $yr", "fino a inizio $yr")
                "mid" -> pick(lang, "bis Mitte $yr", "jusqu'à mi-$yr", "fino a metà $yr")
                else -> pick(lang, "bis Ende $yr", "jusqu'à fin $yr", "fino a fine $yr")
            }
        }
        return null
    }

    private fun worksClosed(m: MatchResult, lang: String): String? {
        val plural = m.groupValues[1].lowercase().endsWith("s")
        val ref = m.groupValues[2]
        val until = untilWorksDate(m.groupValues[3], lang) ?: return null
        val dot = m.groupValues[4]
        return when (lang) {
            "de" ->
                if (plural) "Die Gleise $ref sind wegen Bauarbeiten $until gesperrt$dot"
                else "Gleis $ref ist wegen Bauarbeiten $until gesperrt$dot"
            "fr" ->
                if (plural) "Les voies $ref sont fermées pour travaux $until$dot"
                else "La voie $ref est fermée pour travaux $until$dot"
            else ->
                if (plural) "I binari $ref sono chiusi per lavori $until$dot"
                else "Il binario $ref è chiuso per lavori $until$dot"
        }
    }

    private fun closed(m: MatchResult, lang: String): String? {
        val what = m.groupValues[1]
        val subj = closedSubject(what, lang) ?: return null
        val pl = subj.second
        val day = m.groupValues[3]
        val until =
            if (day.isEmpty()) ""
            else {
                val mon = monthNames.getValue(lang)[months.indexOf(m.groupValues[4])]
                pick(lang, ", wieder offen ab $day. $mon", ", réouverture le $day $mon", ", riapre il $day $mon")
            }
        val verb =
            when (lang) {
                "de" -> if (pl) "sind gesperrt" else "ist gesperrt"
                "fr" -> if (pl) "sont fermés" else if (subj.third) "est fermée" else "est fermé"
                else ->
                    if (pl) (if (subj.third) "sono chiuse" else "sono chiusi")
                    else if (subj.third) "è chiusa" else "è chiuso"
            }
        return "${subj.first} $verb$until."
    }

    /** The subject of a closure sentence: (text, plural, feminine). */
    private fun closedSubject(what: String, lang: String): Triple<String, Boolean, Boolean>? {
        when (what) {
            "This stop" ->
                return Triple(pick(lang, "Diese Haltestelle", "Cet arrêt", "Questa fermata"), false, lang == "it")
            "This entrance" ->
                return Triple(pick(lang, "Dieser Eingang", "Cette entrée", "Questo ingresso"), false, lang == "fr")
            "Part of the station" ->
                return Triple(
                    pick(lang, "Ein Teil des Bahnhofs", "Une partie de la gare", "Una parte della stazione"),
                    false,
                    lang != "de",
                )
            "A passage on the way" ->
                return Triple(
                    pick(
                        lang,
                        "Ein Durchgang auf dem Weg",
                        "Un passage sur le chemin",
                        "Un passaggio lungo il percorso",
                    ),
                    false,
                    false,
                )
        }
        if (what.startsWith("The entrance ")) {
            val n = what.removePrefix("The entrance ")
            return Triple(pick(lang, "Der Eingang $n", "L'entrée $n", "L'ingresso $n"), false, lang == "fr")
        }
        stop(what, lang)?.let {
            return Triple(it, false, lang == "fr")
        }
        val things =
            listOf(
                "The stairs" to Triple(Triple("Die Treppe", "L'escalier", "Le scale"), lang == "it", lang == "it"),
                "The escalator" to
                    Triple(Triple("Die Rolltreppe", "L'escalator", "La scala mobile"), false, lang == "it"),
                "The lift" to Triple(Triple("Der Lift", "L'ascenseur", "L'ascensore"), false, false),
                "The ramp" to Triple(Triple("Die Rampe", "La rampe", "La rampa"), false, lang != "de"),
            )
        for ((en, t) in things) {
            if (what == en || what.startsWith("$en ")) {
                var rest = what.removePrefix(en)
                val onWay = rest.endsWith(" on the way")
                rest = rest.removeSuffix(" on the way")
                val tail = rest + if (onWay) pick(lang, " auf dem Weg", " sur le chemin", " lungo il percorso") else ""
                return Triple(pick(lang, t.first.first, t.first.second, t.first.third) + tail, t.second, t.third)
            }
        }
        return null // a free area name: leave it to tr()
    }

    private fun access(m: MatchResult, lang: String): String? {
        val lead =
            when (m.groupValues[1]) {
                "No wheelchair-accessible way here" ->
                    pick(
                        lang,
                        "Kein rollstuhlgängiger Weg hierher",
                        "Pas de chemin accessible en fauteuil roulant",
                        "Nessun percorso accessibile in sedia a rotelle",
                    )
                "No step-free way here" ->
                    pick(
                        lang,
                        "Kein stufenloser Weg hierher",
                        "Pas de chemin sans marches",
                        "Nessun percorso senza gradini",
                    )
                else ->
                    pick(
                        lang,
                        "Kein Weg hierher ohne Rolltreppen",
                        "Pas de chemin sans escalators",
                        "Nessun percorso senza scale mobili",
                    )
            }
        val items =
            m.groupValues[2].split(" and ").map {
                when (it) {
                    "stairs" -> pick(lang, "Treppen", "des escaliers", "scale")
                    "an escalator" -> pick(lang, "eine Rolltreppe", "un escalator", "una scala mobile")
                    "a part marked not suitable for wheelchairs" ->
                        pick(
                            lang,
                            "einen als nicht rollstuhlgängig markierten Abschnitt",
                            "une partie signalée comme inadaptée aux fauteuils roulants",
                            "un tratto segnalato come non adatto alle sedie a rotelle",
                        )
                    "a steep slope" -> pick(lang, "ein steiles Gefälle", "une pente raide", "una pendenza ripida")
                    else -> return null
                }
            }
        return "$lead: " +
            pick(lang, "diese Route hat ", "cet itinéraire comporte ", "questo percorso ha ") +
            items.joinToString(pick(lang, " und ", " et ", " e ")) +
            "."
    }
}

/** Places as the router names them ("the underpass", "platform 7", "level −3", "Shopville") with a preposition. */
private object Place {
    /** German noun and gender (m, f, n, p), French and Italian with their definite article. */
    private class Noun(val de: String, val g: Char, val fr: String, val it: String)

    private val nouns: Map<String, Noun> =
        mapOf(
            "underpass" to Noun("Unterführung", 'f', "le passage souterrain", "il sottopassaggio"),
            "subway" to Noun("Unterführung", 'f', "le passage souterrain", "il sottopassaggio"),
            "main underpass" to
                Noun("Hauptunterführung", 'f', "le passage souterrain principal", "il sottopassaggio principale"),
            "central underpass" to
                Noun("zentrale Unterführung", 'f', "le passage souterrain central", "il sottopassaggio centrale"),
            "station underpass" to
                Noun(
                    "Bahnhofunterführung",
                    'f',
                    "le passage souterrain de la gare",
                    "il sottopassaggio della stazione",
                ),
            "east underpass" to Noun("Unterführung Ost", 'f', "le passage souterrain est", "il sottopassaggio est"),
            "west underpass" to
                Noun("Unterführung West", 'f', "le passage souterrain ouest", "il sottopassaggio ovest"),
            "north underpass" to Noun("Unterführung Nord", 'f', "le passage souterrain nord", "il sottopassaggio nord"),
            "south underpass" to Noun("Unterführung Süd", 'f', "le passage souterrain sud", "il sottopassaggio sud"),
            "overpass" to Noun("Überführung", 'f', "la passerelle", "il sovrappasso"),
            "footbridge" to Noun("Passerelle", 'f', "la passerelle", "la passerella"),
            "gallery footbridge" to
                Noun("Galerie-Passerelle", 'f', "la passerelle de la galerie", "la passerella della galleria"),
            "bridge" to Noun("Brücke", 'f', "le pont", "il ponte"),
            "platform" to Noun("Perron", 'n', "le quai", "il marciapiede"),
            "platforms" to Noun("Perrons", 'p', "les quais", "i marciapiedi"),
            "platform level" to Noun("Perronebene", 'f', "le niveau des quais", "il livello dei binari"),
            "track level" to Noun("Gleisebene", 'f', "le niveau des voies", "il livello dei binari"),
            "street level" to Noun("Strassenebene", 'f', "le niveau de la rue", "il livello della strada"),
            "ground level" to Noun("Erdgeschoss", 'n', "le rez-de-chaussée", "il pianterreno"),
            "ground floor" to Noun("Erdgeschoss", 'n', "le rez-de-chaussée", "il pianterreno"),
            "first floor" to Noun("erste Obergeschoss", 'n', "le premier étage", "il primo piano"),
            "upper floor" to Noun("Obergeschoss", 'n', "l'étage supérieur", "il piano superiore"),
            "lower floor" to Noun("Untergeschoss", 'n', "l'étage inférieur", "il piano inferiore"),
            "upper level" to Noun("obere Ebene", 'f', "le niveau supérieur", "il livello superiore"),
            "lower level" to Noun("untere Ebene", 'f', "le niveau inférieur", "il livello inferiore"),
            "basement" to Noun("Untergeschoss", 'n', "le sous-sol", "il seminterrato"),
            "concourse" to Noun("Bahnhofshalle", 'f', "le hall", "l'atrio"),
            "concourse level" to Noun("Hallenebene", 'f', "le niveau du hall", "il livello dell'atrio"),
            "hall" to Noun("Halle", 'f', "le hall", "l'atrio"),
            "station hall" to Noun("Bahnhofshalle", 'f', "le hall de la gare", "l'atrio della stazione"),
            "main hall" to Noun("Haupthalle", 'f', "le hall principal", "l'atrio principale"),
            "ticket hall" to Noun("Schalterhalle", 'f', "la salle des guichets", "la sala biglietteria"),
            "passage" to Noun("Passage", 'f', "le passage", "il passaggio"),
            "passageway" to Noun("Durchgang", 'm', "le passage", "il passaggio"),
            "lower passages" to Noun("untere Passagen", 'p', "les passages inférieurs", "i passaggi inferiori"),
            "tunnel" to Noun("Tunnel", 'm', "le tunnel", "il tunnel"),
            "mezzanine" to Noun("Zwischengeschoss", 'n', "la mezzanine", "il mezzanino"),
            "mezzanine level" to Noun("Zwischengeschoss", 'n', "la mezzanine", "il mezzanino"),
            "gallery" to Noun("Galerie", 'f', "la galerie", "la galleria"),
            "gallery level" to Noun("Galerieebene", 'f', "le niveau de la galerie", "il livello della galleria"),
            "shops" to Noun("Geschäfte", 'p', "les commerces", "i negozi"),
            "shopping level" to Noun("Einkaufsebene", 'f', "le niveau des commerces", "il livello dei negozi"),
            "mall" to Noun("Einkaufszentrum", 'n', "le centre commercial", "il centro commerciale"),
            "shopping centre" to Noun("Einkaufszentrum", 'n', "le centre commercial", "il centro commerciale"),
            "car park" to Noun("Parkhaus", 'n', "le parking", "il parcheggio"),
            "parking" to Noun("Parkhaus", 'n', "le parking", "il parcheggio"),
            "parking deck" to Noun("Parkdeck", 'n', "le niveau parking", "il ponte parcheggio"),
            "bus station" to Noun("Busbahnhof", 'm', "la gare routière", "l'autostazione"),
            "tram stop" to Noun("Tramhaltestelle", 'f', "l'arrêt de tram", "la fermata del tram"),
            "forecourt" to Noun("Vorplatz", 'm', "le parvis", "il piazzale"),
            "square" to Noun("Platz", 'm', "la place", "la piazza"),
            "station square" to Noun("Bahnhofplatz", 'm', "la place de la gare", "la piazza della stazione"),
            "terrace" to Noun("Terrasse", 'f', "la terrasse", "la terrazza"),
            "terrace level" to Noun("Terrassenebene", 'f', "le niveau de la terrasse", "il livello della terrazza"),
            "university terrace" to
                Noun("Universitätsterrasse", 'f', "la terrasse de l'université", "la terrazza dell'università"),
            "deck" to Noun("Deck", 'n', "le pont", "il ponte"),
            "upper deck" to Noun("Oberdeck", 'n', "le pont supérieur", "il ponte superiore"),
            "lower deck" to Noun("Unterdeck", 'n', "le pont inférieur", "il ponte inferiore"),
            "roof" to Noun("Dach", 'n', "le toit", "il tetto"),
            "east wing" to Noun("Ostflügel", 'm', "l'aile est", "l'ala est"),
            "west wing" to Noun("Westflügel", 'm', "l'aile ouest", "l'ala ovest"),
        )

    private val platformRe = Regex("""^platform (\S+)$""")
    private val levelRe = Regex("""^level (\S+)$""")

    /** (German bare noun phrase with gender or null for "no article", French phrase, Italian phrase). */
    private fun one(name: String, lang: String): Pair<String, Char?>? {
        platformRe.matchEntire(name)?.let {
            val r = it.groupValues[1]
            return when (lang) {
                "de" -> "Gleis $r" to null
                "fr" -> "la voie $r" to null
                else -> "il binario $r" to null
            }
        }
        levelRe.matchEntire(name)?.let {
            val r = it.groupValues[1]
            return when (lang) {
                "de" -> "Ebene $r" to null
                "fr" -> "le niveau $r" to null
                else -> "il livello $r" to null
            }
        }
        if (name.startsWith("the ")) {
            val bare = name.removePrefix("the ")
            val n = nouns[bare] ?: nouns[bare.lowercase()] ?: return null
            return when (lang) {
                "de" -> n.de to n.g
                "fr" -> n.fr to null
                else -> n.it to null
            }
        }
        nouns[name]?.let { n ->
            return when (lang) {
                "de" -> n.de to n.g
                "fr" -> n.fr to null
                else -> n.it to null
            }
        }
        if (name.isEmpty() || name.first().isLowerCase()) return null
        return name to null // a proper name: kept as it is
    }

    private fun deArticle(noun: String, g: Char?, dative: Boolean): String =
        when (g) {
            null -> noun
            'm' -> (if (dative) "dem " else "den ") + noun
            'f' -> (if (dative) "der " else "die ") + noun
            'n' -> (if (dative) "dem " else "das ") + noun
            else -> (if (dative) "den " else "die ") + noun
        }

    fun phrase(name: String, prep: String, lang: String): String? {
        val parts = name.split(" and ").map { one(it, lang) ?: return null }
        return when (lang) {
            "de" -> {
                val dative = prep == "to" || prep == "in" || prep == "on" || prep == "at"
                val joined = parts.joinToString(" und ") { deArticle(it.first, it.second, dative) }
                val p =
                    when (prep) {
                        "to" -> "zu"
                        "in" -> "in"
                        "on" -> "auf"
                        "at" -> "bei"
                        "through" -> "durch"
                        else -> "über"
                    }
                "$p $joined".replace("zu dem ", "zum ").replace("zu der ", "zur ").replace("in dem ", "im ")
            }
            "fr" -> {
                val p =
                    when (prep) {
                        "to" -> "jusqu'à"
                        "in" -> "dans"
                        "on" -> "sur"
                        "at" -> "à"
                        "through" -> "par"
                        "along" -> "le long de"
                        else -> "à travers"
                    }
                parts.mapIndexed { i, it -> if (i == 0) contractFr(p, it.first) else it.first }.joinToString(" et ")
            }
            else -> {
                val p =
                    when (prep) {
                        "to" -> "fino a"
                        "in" -> "in"
                        "on" -> "su"
                        "at" -> "a"
                        "through" -> "attraverso"
                        "along" -> "lungo"
                        else -> "attraverso"
                    }
                parts.mapIndexed { i, it -> if (i == 0) contractIt(p, it.first) else it.first }.joinToString(" e ")
            }
        }
    }
}

/** "à" + "le quai" → "au quai", "de" + "les quais" → "des quais", "jusqu'à" + "Shopville". */
internal fun contractFr(prep: String, phrase: String): String {
    val endsA = prep.endsWith("à")
    val endsDe = prep.endsWith("de")
    val stem =
        when {
            endsA -> prep.dropLast(1)
            endsDe -> prep.dropLast(2)
            else -> null
        }
    if (stem != null) {
        when {
            phrase.startsWith("le ") -> return stem + (if (endsA) "au " else "du ") + phrase.substring(3)
            phrase.startsWith("les ") -> return stem + (if (endsA) "aux " else "des ") + phrase.substring(4)
        }
        if (endsDe && (phrase.startsWith("l'") || phrase.first().lowercaseChar() in "aeiouhéè"))
            return "${stem}d'$phrase"
    }
    return "$prep $phrase"
}

/**
 * "a" + "il binario 7" → "al binario 7", "da" + "le scale" → "dalle scale", "in" + "il sottopassaggio" → "nel
 * sottopassaggio".
 */
internal fun contractIt(prep: String, phrase: String): String {
    val last = prep.substringAfterLast(' ')
    val head = prep.dropLast(last.length)
    if (last == "in") {
        val arts =
            listOf(
                "il " to "nel ",
                "lo " to "nello ",
                "la " to "nella ",
                "l'" to "nell'",
                "i " to "nei ",
                "gli " to "negli ",
                "le " to "nelle ",
            )
        for ((a, rep) in arts) if (phrase.startsWith(a)) return head + rep + phrase.substring(a.length)
        return "$prep $phrase"
    }
    if (last != "a" && last != "da") return "$prep $phrase"
    val arts =
        listOf(
            "il " to "l ",
            "lo " to "llo ",
            "la " to "lla ",
            "l'" to "ll'",
            "i " to "i ",
            "gli " to "gli ",
            "le " to "lle ",
        )
    for ((a, suf) in arts) if (phrase.startsWith(a)) return head + last + suf + phrase.substring(a.length)
    return "$prep $phrase"
}
