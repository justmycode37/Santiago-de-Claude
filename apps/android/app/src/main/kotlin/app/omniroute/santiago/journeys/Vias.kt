package app.omniroute.santiago.journeys

import kante.v1.Via

/** The engine goes through so many places on the way, and stays so long in all of them. */
internal const val MAX_VIAS = 3
private const val LONGEST_STAY_S = 43_200
private val STAYS_S = listOf(0, 5, 10, 15, 20, 30, 45, 60, 90, 120, 180).map { it * 60 }

/** What a search or a pin is for that sets another place on the way, beside "home", "work" and "fav". */
internal const val VIA_ROLE = "via"

/** The stays to choose from at one of them: what the others leave of the longest, and the one it has. */
internal fun List<Via>.stays(at: Int): List<Int> {
    val room = LONGEST_STAY_S - withIndex().sumOf { (i, via) -> if (i == at) 0 else via.stayS }
    return (STAYS_S.filter { it <= room } + this[at].stayS).distinct().sorted()
}

internal fun List<Via>.staying(at: Int, seconds: Int): List<Via> = mapIndexed { i, via ->
    if (i == at) via.toBuilder().setStayS(seconds).build() else via
}

internal fun List<Via>.moved(from: Int, to: Int): List<Via> = toMutableList().apply { add(to, removeAt(from)) }
