package app.omniroute.santiago.sports

/**
 * The ski and mountain bike buttons of an ordinary place card and of a long press on the map
 * (apps/web/src/extensions/ski/index.ts and mtb/index.ts, `place.actions` and `map.press`), as the native place card
 * offers them.
 *
 * - A place card (a search result, a hut, a lift station) inside an area's box, widened by REACH_M: "Ski route" / "Bike
 *   route", the way there from you or from a start to pick (`place.actions`).
 * - A dropped pin (the long press; a typed coordinate) where the router can walk to within REACH_M (ski: a run's point
 *   or a lift's end; bike: along a graded or signposted trail, or a lift's end): "Ski here" / "Ride here" and "Ski from
 *   here" / "Ride from here" (`map.press`). Not when the trip would start outside the area (a start picked in the
 *   valley, or you at home): the core's buttons plan the journey there.
 *
 * Only the sports whose add-on is on are asked, and only areas from the app's own files are read: nothing leaves the
 * device. This file decides and builds the request; the place card pushes it as `Panel.Addon(…, sportsTrip = request)`
 * and the sheet opens it.
 */
class PlaceAction(
    val bike: Boolean,
    val role: TripRole,
    /** The button's words, English (translated where it is drawn). */
    val label: String,
    /** The area to plan in (the nearest of those holding the place); empty: the sheet picks. */
    val areaId: String = "",
) {
    /** What the sheet opens for this button at `at`: a new id each time. */
    fun request(at: LngLat, title: String, id: Long = SportsTripRequest.nextId()): SportsTripRequest =
        when (role) {
            TripRole.FROM_PLACE -> SportsTripRequest.fromPlace(bike, at, title, areaId, id)
            else -> SportsTripRequest.toPlace(bike, at, title, areaId, id)
        }

    /** The add-on's id, as `Panel.Addon` names it. */
    val addon
        get() = if (bike) "mtb" else "ski"
}

object SportsPlaceActions {
    const val SKI_ROUTE = "Ski route"
    const val BIKE_ROUTE = "Bike route"
    const val SKI_HERE = "Ski here"
    const val RIDE_HERE = "Ride here"
    const val SKI_FROM_HERE = "Ski from here"
    const val RIDE_FROM_HERE = "Ride from here"

    /**
     * The buttons for a place at `at`, for one sport, from its `areas` (areas.json) and those of them read so far
     * (`loaded`: only a pin needs them). `pin`: a dropped pin or typed coordinate (the long press's rule). `tripStart`
     * is where the trip being planned starts (the core's picked start), `you` where you are (null: not known): from
     * outside the areas there, a pin gets no buttons. Empty when no area holds the place.
     */
    fun offered(
        sport: Sport,
        areas: List<AreaInfo>,
        loaded: Map<String, Area>,
        at: LngLat,
        pin: Boolean,
        tripStart: LngLat?,
        you: LngLat?,
    ): List<PlaceAction> {
        val bike = sport == Sport.BIKE
        val holding = areasHolding(areas, at)
        if (holding.isEmpty()) return emptyList()
        val ranked = areasAt(holding, loaded, at.lon, at.lat, REACH_M)
        if (!pin)
            return listOf(PlaceAction(bike, TripRole.TO_PLACE, if (bike) BIKE_ROUTE else SKI_ROUTE, ranked.first().id))
        val near =
            (if (bike) {
                ranked.firstOrNull { a ->
                    loaded[a.id]?.let { MtbRouter.nearestOn(it, at.lon, at.lat, onlyRated = true) } != null
                }
            } else {
                // (the nearest area of those read: the one the router starts in)
                ranked.firstOrNull()?.takeIf { a -> loaded[a.id]?.let { SkiRouter.onSlopes(it, at) } == true }
            }) ?: return emptyList()
        if (startOn(holding, null, tripStart, you).outside) return emptyList()
        return listOf(
            PlaceAction(bike, TripRole.TO_PLACE, if (bike) RIDE_HERE else SKI_HERE, near.id),
            PlaceAction(bike, TripRole.FROM_PLACE, if (bike) RIDE_FROM_HERE else SKI_FROM_HERE, near.id),
        )
    }

    /**
     * The buttons of every sport switched on (`ski`, `bike`), ski first, read from the app's files (a pin reads its
     * areas). Off the main thread; a file that cannot be read gives no buttons for that sport.
     */
    internal suspend fun forPlace(
        repo: SportsRepository,
        ski: Boolean,
        bike: Boolean,
        at: LngLat,
        pin: Boolean,
        tripStart: LngLat?,
        you: LngLat?,
    ): List<PlaceAction> {
        val out = ArrayList<PlaceAction>()
        for (sport in listOf(Sport.SKI, Sport.BIKE)) {
            if (if (sport == Sport.SKI) !ski else !bike) continue
            val list = repo.index(sport) ?: continue
            val loaded = HashMap<String, Area>()
            if (pin) for (a in areasHolding(list, at)) repo.area(sport, a.id)?.let { loaded[a.id] = it }
            out += offered(sport, list, loaded, at, pin, tripStart, you)
        }
        return out
    }
}
