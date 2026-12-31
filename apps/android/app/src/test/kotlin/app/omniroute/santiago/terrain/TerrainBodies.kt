package app.omniroute.santiago.terrain

import app.omniroute.santiago.map.FleetView
import app.omniroute.santiago.map.TunnelNetwork
import app.omniroute.santiago.tracking.OwnVehicle
import kante.v1.Vehicle
import kante.v1.VehiclesResponse
import kotlinx.coroutines.runBlocking

/** The terrain's vehicles without a screen, of somebody who sits in none of them unless [own] says so. */
internal fun terrainVehicles(limit: Int = 120, own: OwnVehicle = OwnVehicle({ 0.0 }, { 0.0 }, { 0L })) =
    TerrainVehicles(own, limit) { null }

internal fun TerrainVehicles.told(vehicles: List<Vehicle>, time: Int = 130, received: Long = 0L) = apply {
    val answer = VehiclesResponse.newBuilder().setT(time).addAllVehicles(vehicles).build()
    runBlocking { take(answer, received, vehicles.first().from) }
}

internal fun TerrainVehicles.at(now: Double, nowMs: Long, tunnels: TunnelNetwork? = null): List<FleetBody> {
    step(FleetView(null, 16.0, nowMs, now, tunnels = tunnels))
    return bodies
}

/** One answer and one picture. */
internal fun terrainBodies(
    vehicles: List<Vehicle>,
    time: Int = 130,
    now: Double = time.toDouble(),
    tunnels: TunnelNetwork? = null,
) = terrainVehicles().told(vehicles, time).at(now, 1_000L, tunnels)
