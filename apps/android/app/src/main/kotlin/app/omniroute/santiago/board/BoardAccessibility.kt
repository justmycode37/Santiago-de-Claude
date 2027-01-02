package app.omniroute.santiago.board

import androidx.compose.runtime.Composable
import app.omniroute.santiago.ui.tr
import kante.v1.Occupancy
import kante.v1.QuayAccess

/**
 * Spoken descriptions of the board and trip rows. A row is one accessibility node: its visible pieces (time, delay,
 * platform chip, wheelchair badge, crowding meter) must not be read a second time as separate text, so each row is
 * described once here and its children are cleared from the accessibility tree.
 *
 * [BoardWords] holds the translated words; an unknown key reads as itself (English).
 */
internal class BoardWords(private val table: Map<String, String>) {
    operator fun get(key: String): String = table[key] ?: key

    fun access(access: QuayAccess): String? = quayAccessKey(access)?.let(::get)

    fun occupancyLevel(level: kante.v1.OccupancyLevel): String? = occupancyWordKey(level)?.let(::get)
}

@Composable
internal fun rememberBoardWords(): BoardWords =
    BoardWords(
        mapOf(
            "min" to tr("min"),
            "leaving now" to tr("leaving now"),
            "Cancelled" to tr("Cancelled"),
            "not" to tr("not"),
            "Sectors" to tr("Sectors"),
            "via" to tr("via"),
            "Skipped" to tr("Skipped"),
            "On request" to tr("On request"),
            "Live times" to tr("Live times"),
            "Timetable only" to tr("Timetable only"),
            "early" to tr("early"),
            "Extra journey, not in the timetable" to tr("Extra journey, not in the timetable"),
            "Runs about every" to tr("Runs about every"),
            "Expected crowding" to tr("Expected crowding"),
            "1st" to tr("1st"),
            "2nd" to tr("2nd"),
            "low" to tr("low"),
            "moderate" to tr("moderate"),
            "high" to tr("high"),
            "Platform" to tr("Platform"),
            "Pier" to tr("Pier"),
            "Bay" to tr("Bay"),
            "Stop" to tr("Stop"),
            "Step-free boarding" to tr("Step-free boarding"),
            "Boarding with staff help" to tr("Boarding with staff help"),
            "Boarding help must be booked ahead" to tr("Boarding help must be booked ahead"),
            "Not wheelchair accessible" to tr("Not wheelchair accessible"),
        ),
    )

private fun List<String?>.spoken(): String = filter { !it.isNullOrBlank() }.joinToString(", ")

/** "Platform 7, Sectors A-C, not 8": the platform, its sectors and the one it was planned on, when it changed. */
internal fun platformDescription(
    words: BoardWords,
    nounKey: String,
    label: String,
    plannedLabel: String?,
    sectors: String?,
): String? {
    if (label.isBlank()) return null
    val sectorText = sectors?.takeIf { it.isNotBlank() }
    return listOf(
            "${words[nounKey]} $label",
            sectorText?.let { "${words["Sectors"]} $it" },
            plannedLabel?.takeIf { it.isNotBlank() && isPlatformChanged(label, it) }?.let { "${words["not"]} $it" },
        )
        .spoken()
}

/** "Expected crowding: 1st moderate, 2nd low"; [withLabel] false leaves the heading out ("1st moderate, 2nd low"). */
internal fun occupancyDescription(words: BoardWords, occupancy: Occupancy?, withLabel: Boolean = true): String? {
    if (occupancy == null) return null
    val classes =
        listOf(
                words.occupancyLevel(occupancy.first)?.let { "${words["1st"]} $it" },
                words.occupancyLevel(occupancy.second)?.let { "${words["2nd"]} $it" },
            )
            .spoken()
    if (classes.isEmpty()) return null
    return if (withLabel) "${words["Expected crowding"]}: $classes" else classes
}

/**
 * One departure: "IC 1 St. Gallen, via Zürich HB, 15:31, +1 min, Platform 7, not 8, Step-free boarding". The clock time
 * stands for the live minute countdown, which would change the spoken text every few seconds; only "leaving now" is
 * added.
 */
internal fun departureDescription(
    words: BoardWords,
    row: BoardRow,
    expectedTime: String,
    leavingNow: Boolean,
): String {
    val minutes = words["min"]
    val towards = row.towards?.takeIf { it.isNotBlank() && !it.equals(row.headsign, ignoreCase = true) }
    return listOf(
            "${row.lineLabel} ${row.headsign}".trim(),
            towards?.let { "${words["via"]} $it" },
            if (row.cancelled) words["Cancelled"] else null,
            expectedTime,
            if (!row.cancelled && row.lateMin > 0) "+${row.lateMin} $minutes" else null,
            if (!row.cancelled && row.lateMin == 0 && row.earlyMin > 0) "−${row.earlyMin} $minutes ${words["early"]}"
            else null,
            if (!row.cancelled && leavingNow) words["leaving now"] else null,
            if (row.live && !row.cancelled) words["Live times"] else null,
            if (!row.cancelled && row.isExtra) words["Extra journey, not in the timetable"] else null,
            platformDescription(words, row.nounKey, row.platformLabel, row.plannedLabel, row.sectors),
            words.access(row.access),
            row.headwayS?.let { "${words["Runs about every"]} ${(it / 60).coerceAtLeast(1)} $minutes" },
        )
        .spoken()
}

/** One stop of a trip: "Bern, 15:26 – 15:31, +1 min, Platform 7, not 8, step-free boarding, Expected crowding: …". */
internal fun stopDescription(
    words: BoardWords,
    item: TripStopItem,
    arrTime: String?,
    depTime: String?,
): String {
    val both = arrTime != null && depTime != null && arrTime != depTime
    val primaryTime = depTime ?: arrTime
    val primaryDelay = if (depTime != null) item.depDelayMin else item.arrDelayMin
    return listOf(
            item.stationName,
            if (item.skipped) words["Skipped"] else null,
            if (both) "$arrTime – $depTime" else primaryTime,
            when {
                item.skipped || primaryDelay == 0 -> null
                primaryDelay > 0 -> "+$primaryDelay ${words["min"]}"
                else -> "−${-primaryDelay} ${words["min"]} ${words["early"]}"
            },
            if (item.skipped) null
            else platformDescription(words, item.nounKey, item.platformLabel, item.plannedLabel, item.sectors),
            if (item.skipped) null else words.access(item.access),
            if (item.skipped) null else occupancyDescription(words, item.occupancy),
            if (item.onRequest) words["On request"] else null,
        )
        .spoken()
}
