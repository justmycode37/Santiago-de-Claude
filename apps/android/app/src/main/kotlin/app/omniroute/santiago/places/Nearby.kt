package app.omniroute.santiago.places

import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import kante.v1.Place
import kante.v1.Vehicle
import kotlin.math.roundToInt

// The sheets' lists that are not search: the stops near a place, and the vehicles you may be riding.

/** Match the one-kilometre ATLAS platform radius used for nearby departures on the web. */
internal fun Place.withinBoardRange() = hasDistM() && distM in 0..1_000

/** The stops to list under a place: not the place itself (a station's own card), within 2 km, nearest first. */
internal fun stopsNear(place: Place, stops: List<Place>, limit: Int = 4): List<Place> =
    stops
        .filter { !it.hasDistM() || it.distM < 2000 }
        .filterNot {
            (place.id.isNotEmpty() && it.id == place.id) || (it.name == place.name && (!it.hasDistM() || it.distM < 60))
        }
        .distinctBy { it.id.ifEmpty { it.name } }
        .sortedBy { if (it.hasDistM()) it.distM else Int.MAX_VALUE }
        .take(limit)

/** Where a vehicle is drawn: its position, or along its hop by how far it is; null when neither is known. */
internal fun vehiclePoint(v: Vehicle): Pair<Double, Double>? =
    when {
        v.hasPoint() -> v.point.lat to v.point.lon
        v.hasFrom() && v.hasTo() -> {
            val f = v.frac.coerceIn(0f, 1f).toDouble().takeIf { it.isFinite() } ?: 0.0
            (v.from.lat + (v.to.lat - v.from.lat) * f) to (v.from.lon + (v.to.lon - v.from.lon) * f)
        }
        else -> null
    }

/** The vehicles one may be riding, nearest first: each trip once, only those that can be followed (a trip id). */
internal fun ridableVehicles(
    data: List<Vehicle>,
    distance: (Pair<Double, Double>) -> Double,
    within: Double = 1200.0,
    limit: Int = 50,
): List<Pair<Vehicle, Int>> =
    data
        .asSequence()
        .filter { it.tripId.isNotBlank() }
        .mapNotNull { v ->
            val at = vehiclePoint(v) ?: return@mapNotNull null
            val d = distance(at)
            if (!d.isFinite() || d > within) null else v to d.roundToInt()
        }
        .sortedBy { it.second }
        .distinctBy { it.first.tripId + "|" + it.first.serviceDate }
        .take(limit)
        .toList()

/** Whether a vehicle fits what was typed: every word of it in the line, direction or next stop (both folded). */
internal fun vehicleMatches(foldedText: String, foldedQuery: String): Boolean =
    foldedQuery.split(' ').filter(String::isNotBlank).all { foldedText.contains(it) }

/** What the journey's start says for a ride picked: "S 3 · Bern". */
internal fun rideLabel(line: String, headsign: String): String =
    listOf(line.trim(), headsign.trim()).filter(String::isNotEmpty).joinToString(" · ")
