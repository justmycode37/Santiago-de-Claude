package app.omniroute.santiago

import app.omniroute.santiago.map.contains
import kante.v1.BBox
import kante.v1.Coord

internal enum class PositionMode { OFF, PASSIVE_DOT, HIGH_ACCURACY }

/** User-initiated fixes, active guidance and opted-in speed measurement outlive panels.
 * A screen with no map or position control needs neither one-second GPS nor the compass. */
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
        Panel.Settings, Panel.Addons, Panel.Language, Panel.Intro, Panel.Options, Panel.Saved -> false
        is Panel.Addon -> panel.id != "fares"
        is Panel.Search -> showingCategory
        else -> true
    }
}

/**
 * Only active guidance, explicit locate requests, speed tracking, camera lock, indoor 3D, AR and
 * nearby/onboard pickers need 1 s high-accuracy GNSS. Showing a resting blue dot uses balanced power.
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
): PositionMode {
    if (!needsForegroundPosition(panel, ready, following, locating, measuring, pickingPin, showingCategory)) {
        return PositionMode.OFF
    }
    if (following || locating || measuring || lockPosition) return PositionMode.HIGH_ACCURACY
    return when (panel) {
        is Panel.Station, Panel.Nearby, Panel.Onboard -> PositionMode.HIGH_ACCURACY
        is Panel.Addon -> if (panel.id == "ar") PositionMode.HIGH_ACCURACY else PositionMode.PASSIVE_DOT
        else -> PositionMode.PASSIVE_DOT
    }
}

/**
 * The map's compass cone needs the rotation sensor only while a blue dot can be seen on screen
 * (or the camera faces forward). Station 3D and AR camera own their own rotation sensors.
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
): Boolean {
    if (mode == PositionMode.OFF || !hasFix || terrainOpen) return false
    if (panel is Panel.Station) return false
    if (panel is Panel.Addon && panel.id == "ar") return false
    if (lockPosition || faceForward) return true
    if (bounds != null && fixPoint != null && !bounds.contains(fixPoint)) return false
    return true
}
