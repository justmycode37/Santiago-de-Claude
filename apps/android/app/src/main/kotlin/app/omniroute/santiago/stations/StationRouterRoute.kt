package app.omniroute.santiago.stations

import app.omniroute.santiago.stations.StationRouter.Endpoint
import app.omniroute.santiago.stations.StationRouter.Prefs
import app.omniroute.santiago.stations.StationRouter.Route
import app.omniroute.santiago.stations.StationRouter.SectorTimes

/** The router's entry points: [route] and [sectorTimes]. */
fun StationRouter.route(model: Station3D.Model, from: Endpoint, to: Endpoint, prefs: Prefs = Prefs()): Route? =
    StationRouter.prepare(model).rules.route(from, to, prefs)

/** For each sector of a platform the walk from there to `to` (one backward search from the destination). */
fun StationRouter.sectorTimes(
    model: Station3D.Model,
    from: Endpoint,
    to: Endpoint,
    prefs: Prefs = Prefs(),
): SectorTimes? = StationRouter.prepare(model).rules.sectors(from, to, prefs)
