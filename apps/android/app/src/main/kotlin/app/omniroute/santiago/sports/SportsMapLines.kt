package app.omniroute.santiago.sports

/**
 * A line for the map before it is a MapTrail: `#rrggbb`, dashed or not, and of a lift whether that is "open" or
 * "closed".
 */
internal data class LineSpec(
    val points: List<LngLat>,
    val color: String,
    val dashed: Boolean = false,
    val lift: String? = null,
)

/**
 * The area on the map: its graded runs or trails in their colours, lifts as dark dashed lines (closed ones grey). Bike
 * roads and tracks for getting about are left out of the map unless `roads`: thousands of lines no one reads.
 */
internal fun areaLines(area: Area, dark: Boolean, status: LiftStatus?, roads: Boolean = false): List<LineSpec> {
    val out = ArrayList<LineSpec>(area.tracks.size + area.lifts.size)
    for (t in area.tracks) {
        val rated = t.grade >= 0 || t.ref.isNotEmpty() || t.name.isNotEmpty() || area.sport == Sport.SKI
        if (!rated && !roads) continue
        out.add(
            LineSpec(
                t.line.points(),
                SportsColors.grade(area.sport, t.grade, dark),
                SportsColors.dashed(area.sport, t.grade),
            ),
        )
    }
    for ((i, l) in area.lifts.withIndex()) {
        val closed = status?.open?.getOrNull(i) == false
        val color = if (closed) SportsColors.ROUTE_OTHER else SportsColors.lift(dark)
        out.add(LineSpec(l.line.points(), color, true, if (closed) "closed" else "open"))
    }
    return out
}

/** The place, lift or run picked, drawn over the area in the highlight colour. */
internal fun pickLines(area: Area, pick: Pick?): List<LineSpec> {
    pick ?: return emptyList()
    return when (pick.type) {
        PickType.TRACK ->
            area.tracks.getOrNull(pick.index)?.let { listOf(LineSpec(it.line.points(), SportsColors.HIGHLIGHT)) }
        PickType.LIFT ->
            area.lifts.getOrNull(pick.index)?.let { listOf(LineSpec(it.line.points(), SportsColors.HIGHLIGHT, true)) }
        PickType.SPOT -> null
    }.orEmpty()
}

/**
 * The routes on the map: the others in grey, the one chosen last in its colours (runs by grade, lifts dashed, walks
 * dashed grey-blue), as the web draws them over the faded area.
 */
internal fun routeLines(sport: Sport, options: List<Route>, chosen: Int, dark: Boolean): List<LineSpec> {
    val out = ArrayList<LineSpec>()
    val otherColor = if (dark) "#8e8e93" else SportsColors.ROUTE_OTHER
    for ((i, r) in options.withIndex()) if (i != chosen) out.add(LineSpec(r.points, otherColor))
    val r = options.getOrNull(chosen) ?: return out
    for (leg in r.legs) {
        if (leg.points.size < 2) continue
        out.add(
            when (leg.kind) {
                LegKind.TRACK ->
                    LineSpec(
                        leg.points,
                        SportsColors.grade(sport, leg.grade, dark),
                        SportsColors.dashed(sport, leg.grade),
                    )
                LegKind.LIFT -> LineSpec(leg.points, SportsColors.lift(dark), true)
                LegKind.WALK -> LineSpec(leg.points, if (dark) "#a1a1a6" else "#8e8e93", true)
            },
        )
    }
    return out
}

/** The camera box of a set of lines. */
internal fun boxOfLines(lines: List<LineSpec>): GeoBox? = boxOf(lines.flatMap { it.points })

/** The lines for the map: the routes when there are some, else the area and what is picked. */
internal fun mapLinesFor(
    area: Area?,
    showRoutes: Boolean,
    options: List<Route>,
    chosen: Int,
    picked: Pick?,
    status: LiftStatus?,
    roads: Boolean,
    dark: Boolean,
): List<LineSpec> {
    area ?: return emptyList()
    return if (showRoutes && options.isNotEmpty()) routeLines(area.sport, options, chosen, dark)
    else areaLines(area, dark, status, roads) + pickLines(area, picked)
}
