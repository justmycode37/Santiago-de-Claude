package app.omniroute.santiago

import app.omniroute.santiago.kante.AppWire
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.map.contains
import kante.v1.BBox
import kante.v1.Coord

internal enum class PositionMode {
    OFF,
    /** Dot is off-screen or covered by a full sheet/terrain and no active feature needs 1 s fixes. */
    BACKGROUND_DOT,
    /** Dot is visible (or acquiring first fix): 1 s HIGH_ACCURACY moving, 5 s HIGH_ACCURACY standing still. */
    HIGH_ACCURACY_AUTO,
    /** Active consumer (Follow, Locate, speed tracking, Station 3D, AR, Nearby, Onboard): always 1 s HIGH_ACCURACY. */
    HIGH_ACCURACY_FAST,
}

/** A sheet pulled up to the top leaves nothing of the map to see. In a wide window it stands beside the map. */
internal fun sheetHidesMap(panel: Panel?, exploring: Boolean, windowWidthDp: Float, sheetFraction: Float): Boolean =
    panel != null && panel != Panel.FollowRide && !exploring && windowWidthDp < 700f && sheetFraction >= .9f

/** Keeps the last answer for one owner while the complete demand and rule source stay the same. */
internal class LocationDemandCache {
    private class Entry(
        val demand: AppWire.Demand,
        val rules: ((String) -> String?)?,
        val answer: AppWire.Subscription,
    )

    @Volatile private var last: Entry? = null

    fun ask(demand: AppWire.Demand): AppWire.Subscription {
        val rules = Rules.forTests
        last?.let { cached ->
            if (cached.rules === rules && cached.demand == demand) return cached.answer
        }
        val immutable = demand.copy(needs = demand.needs.toList())
        val answer = AppWire.location(immutable)
        if (Rules.forTests === rules) last = Entry(immutable, rules, answer)
        return answer
    }
}

private fun askLocation(demand: AppWire.Demand, cache: LocationDemandCache?): AppWire.Subscription =
    cache?.ask(demand) ?: AppWire.location(demand)

internal fun positionSubscription(
    panel: Panel?,
    ready: Boolean,
    following: Boolean,
    locating: Boolean,
    measuring: Boolean,
    pickingPin: Boolean,
    showingCategory: Boolean,
    lockPosition: Boolean = false,
    hasFix: Boolean = false,
    fixPoint: Coord? = null,
    bounds: BBox? = null,
    terrainOpen: Boolean = false,
    sheetCoversMap: Boolean = false,
    faceForward: Boolean = false,
    cameraHasSensor: Boolean = true,
    inVehicle: Boolean = false,
    cache: LocationDemandCache? = null,
): Pair<PositionMode, Boolean> {
    val result =
        askLocation(
            AppWire.Demand(
                foreground = true,
                tracking = if (following) AppWire.Tracking.PRECISE else AppWire.Tracking.OFF,
                screen = panel?.screen?.wire ?: "map",
                ready = ready,
                locating = locating,
                measuring = measuring,
                picking = pickingPin,
                category = showingCategory,
                locked = lockPosition,
                facing = faceForward,
                hasFix = hasFix,
                settled = hasFix,
                offscreen = bounds != null && fixPoint != null && !bounds.contains(fixPoint),
                covered = sheetCoversMap || terrainOpen,
                cameraSensor = cameraHasSensor,
                needs = if (inVehicle) listOf("vehicle") else emptyList(),
            ),
            cache,
        )
    val mode =
        when (result.mode) {
            AppWire.Mode.FAST -> PositionMode.HIGH_ACCURACY_FAST
            AppWire.Mode.AUTO -> PositionMode.HIGH_ACCURACY_AUTO
            AppWire.Mode.BALANCED -> PositionMode.BACKGROUND_DOT
            AppWire.Mode.OFF -> PositionMode.OFF
        }
    return mode to result.compass
}
