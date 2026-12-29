package app.omniroute.santiago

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

/**
 * User-initiated fixes, active guidance and opted-in speed measurement outlive panels. A screen with no map or position
 * control needs neither one-second GPS nor the compass.
 */
internal fun needsForegroundPosition(
    panel: Panel?,
    ready: Boolean,
    following: Boolean,
    locating: Boolean,
    measuring: Boolean,
    pickingPin: Boolean,
    showingCategory: Boolean,
): Boolean {
    if (following || locating) return true
    if (!ready) return false
    if (measuring || pickingPin) return true
    return when (panel) {
        Panel.Settings,
        Panel.Addons,
        Panel.Language,
        Panel.Privacy,
        Panel.Intro,
        Panel.Options,
        is Panel.Explore,
        Panel.Saved -> false
        is Panel.Addon -> panel.id != "fares"
        is Panel.Search -> showingCategory
        else -> true
    }
}

/**
 * Keeps 1 s HIGH_ACCURACY whenever the blue dot can be seen (allowing a 5 s HIGH_ACCURACY slowdown only after sustained
 * stillness) and drops to 10 s BALANCED only when the dot is off-screen or covered and no feature needs fresh fixes.
 */
internal fun foregroundPositionMode(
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
): PositionMode {
    if (!needsForegroundPosition(panel, ready, following, locating, measuring, pickingPin, showingCategory)) {
        return PositionMode.OFF
    }
    if (following || locating || measuring) return PositionMode.HIGH_ACCURACY_FAST
    when (panel) {
        Panel.Now -> return PositionMode.HIGH_ACCURACY_AUTO
        is Panel.Station,
        Panel.Nearby,
        Panel.Onboard -> return PositionMode.HIGH_ACCURACY_FAST
        is Panel.Addon -> if (panel.id == "ar") return PositionMode.HIGH_ACCURACY_FAST
        else -> Unit
    }
    if (lockPosition || pickingPin || showingCategory || !hasFix) return PositionMode.HIGH_ACCURACY_AUTO
    val dotOffScreen = bounds != null && fixPoint != null && !bounds.contains(fixPoint)
    return if (terrainOpen || sheetCoversMap || dotOffScreen) {
        PositionMode.BACKGROUND_DOT
    } else {
        PositionMode.HIGH_ACCURACY_AUTO
    }
}

/**
 * The map's compass cone needs the rotation sensor only while a blue dot can be seen on screen (or the camera faces
 * forward). Station 3D and the AR camera read a rotation sensor of their own, and fall back to this heading on a phone
 * where the camera finds none ([cameraHasSensor]).
 */
internal fun needsForegroundCompass(
    panel: Panel?,
    mode: PositionMode,
    hasFix: Boolean,
    fixPoint: Coord?,
    bounds: BBox?,
    lockPosition: Boolean,
    faceForward: Boolean,
    terrainOpen: Boolean,
    sheetCoversMap: Boolean = false,
    cameraHasSensor: Boolean = true,
): Boolean {
    if (mode == PositionMode.OFF) return false
    if (panel is Panel.Station || panel is Panel.Addon && panel.id == "ar") return !cameraHasSensor
    if (!hasFix || terrainOpen || sheetCoversMap) return false
    if (lockPosition || faceForward) return true
    if (bounds != null && fixPoint != null && !bounds.contains(fixPoint)) return false
    return true
}
