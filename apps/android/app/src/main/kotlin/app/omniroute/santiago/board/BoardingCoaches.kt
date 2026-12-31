package app.omniroute.santiago.board

/**
 * What the station 3D view needs to place a train at a platform: the coaches in order with their sectors, the
 * recommended ones for the traveller, and the sectors to walk to. Pure data, no source details.
 */
data class BoardingCoaches(
    val stationUic: String?,
    val platformLabel: String,
    /** Sectors the train occupies (from coaches, else the timetable's "7A-D"). */
    val sectors: List<String>,
    /** Sector letters of the recommended coaches, sorted; empty when none is recommended. */
    val pickSectors: List<String>,
    /** Coaches front to back: number (or null), class 1/2/12/null, sectors, whether recommended. */
    val coaches: List<BoardingCoach>,
    /** Coach order known, platform sectors not. */
    val unplaced: Boolean,
    /** Whom the coaches are recommended to. */
    val travelClass: Int = 2,
    val wheelchair: Boolean = false,
)

data class BoardingCoach(
    val number: Int?,
    val travelClass: Int?,
    val sectors: List<String>,
    val recommended: Boolean,
    val wheelchair: Boolean,
    val bike: Boolean,
    val closed: Boolean,
    val kind: CoachKind = CoachKind.COACH,
    val lengthM: Float = 0f,
    val declassed: Boolean = false,
    val family: Boolean = false,
)

internal fun boardingCoachesOf(
    view: StopFormationView,
    stationUic: String?,
    platformLabel: String,
    travelClass: Int,
    wheelchair: Boolean,
): BoardingCoaches {
    val list = view.coaches ?: view.unplacedCoaches.orEmpty()
    val picks = if (view.coaches != null) coachesFor(view.coaches, travelClass, wheelchair).picks else emptySet()
    return BoardingCoaches(
        stationUic = stationUic,
        platformLabel = platformLabel,
        sectors = view.sectors,
        pickSectors = picks.flatMap { list[it].sectors }.distinct().sorted(),
        coaches = list.mapIndexed { i, c -> c.atPlatform(recommended = i in picks) },
        unplaced = view.coaches == null && view.unplacedCoaches != null,
        travelClass = travelClass,
        wheelchair = wheelchair,
    )
}

internal fun TrainCoach.atPlatform(recommended: Boolean) =
    BoardingCoach(
        number,
        travelClass,
        sectors,
        recommended,
        wheelchair,
        bike,
        closed,
        kind,
        lengthM,
        declassed,
        family,
    )

/** The call in [trip] matching an external platform/station hint (quay id, sloid, station id or UIC). */
internal fun callSeqForHint(trip: kante.v1.Trip, hint: String?): Int? {
    val h = hint?.trim().orEmpty()
    if (h.isEmpty()) return null
    val calls = trip.callsList.filterNot { it.skipped }
    calls
        .firstOrNull { it.hasQuay() && (it.quay.id == h || it.quay.sloid == h) }
        ?.let {
            return it.seq
        }
    val uic = uicOf(h)
    return calls
        .firstOrNull { c ->
            c.hasQuay() &&
                (c.quay.stationId == h || (uic != null && uicOf(c.quay.stationId, c.quay.sloid, c.quay.id) == uic))
        }
        ?.seq
}
