package app.omniroute.santiago.stations

import androidx.compose.runtime.Composable
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import app.omniroute.santiago.indoor.IndoorSession
import app.omniroute.santiago.ui.currentTranslationSnapshot
import app.omniroute.santiago.ui.tr
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/** Resting detents of the floating station sheet, mirroring `Snap` in `src/station-view.ts`. */
internal enum class StationSheetSnap {
    PEEK, HALF, FULL;

    fun next(): StationSheetSnap = when (this) {
        PEEK -> HALF
        HALF -> FULL
        FULL -> PEEK
    }
}

private val BARE_NUMERIC_LEVEL_RE = Regex("""^(?:level|ebene|niveau|livello)\s*[-−–+]?\d+(?:\.\d+)?$""", RegexOption.IGNORE_CASE)
private val PLATFORM_SPLIT_RE = Regex("""\s*[/–-]\s*""")

/** Formats a level id to one decimal place with proper plus/minus signs (`+1`, `0`, `−0.5`, `−2`), matching web `levelExact`. */
internal fun formatLevelTag(level: Double): String {
    val r = (level * 10.0).roundToInt() / 10.0
    if (abs(r) < 1e-6) return "0"
    val whole = r.roundToInt()
    val mag = if (abs(r - whole) < 1e-6) abs(whole).toString() else abs(r).toString()
    return if (r > 0) "+$mag" else "−$mag"
}

internal fun isBareNumericLevelName(name: String): Boolean =
    BARE_NUMERIC_LEVEL_RE.matches(name.trim())

/**
 * Display text for a 3D floor slab edge label (`0 · Niveau de la rue`, `−1 · Niveau inférieur`, `Niveau 1`).
 * Never stutters `+1 · Niveau 1` when the model's level name is already just `"Level 1"`.
 */
internal fun formatFloorSlabLabel(level: Station3D.Level, language: String): String {
    val tag = formatLevelTag(level.id)
    val raw = level.name.trim()
    if (raw.isEmpty()) {
        val fallback = "Level ${tag.removePrefix("+")}"
        return translateStationLevelName(fallback, language) ?: fallback
    }
    if (isBareNumericLevelName(raw)) {
        return translateStationLevelName(raw, language) ?: raw
    }
    val translated = translateStationLevelName(raw, language) ?: raw
    return "$tag · $translated"
}

/** Display text for a floor chip (`0 · Niveau de la rue`, `−1 · Niveau inférieur`, `Niveau 1`). */
internal fun formatFloorChipLabel(level: Station3D.Level, language: String, levelTemplate: String = "Level {1}"): String {
    val raw = level.name.trim()
    if (raw.isEmpty()) return levelTemplate.replace("{1}", RouterWords.levelShort(level.id))
    val translated = translateStationLevelName(raw, language) ?: raw
    return if (isBareNumericLevelName(raw)) translated else "${formatLevelTag(level.id)} · $translated"
}

/** Real model floor IDs traversed by [route] (including intermediate floors passed by lifts/escalators). */
internal fun routeUsedFloorIds(levels: List<Station3D.Level>, route: StationRouter.Route?): Set<Double> {
    if (route == null || route.points.isEmpty()) return emptySet()
    if (levels.isEmpty()) return route.points.map { it.level.roundToInt().toDouble() }.toSet()
    fun snapId(lv: Double): Double = levels.minByOrNull { abs(it.id - lv) }?.id ?: lv
    val out = LinkedHashSet<Double>()
    val pts = route.points
    for (i in pts.indices) {
        val a = snapId(pts[i].level)
        val b = if (i + 1 < pts.size) snapId(pts[i + 1].level) else a
        val lo = min(a, b) - 0.05
        val hi = max(a, b) + 0.05
        for (l in levels) if (l.id in lo..hi) out.add(l.id)
    }
    return out
}

internal data class RailFloorItem(
    val level: Station3D.Level,
    val tag: String,
    val displayName: String,
    val usedByRoute: Boolean,
    val isFocused: Boolean,
    val isHere: Boolean,
    val probability: Float,
    val isActiveContext: Boolean = false,
)

/**
 * Selects the floors shown in the right-hand floor rail, ordered from highest to lowest, mirroring `floorsRail` in
 * `src/station-view.ts`: when a route is active on a multi-storey complex, prioritizes the route's floors (plus any
 * focused, active-context, or indoor-detected floor) so relevant floors are always immediately reachable without
 * scrolling past unused upper terraces.
 */
internal fun selectRailFloors(
    levels: List<Station3D.Level>,
    route: StationRouter.Route?,
    focusLevel: Double?,
    indoorShown: IndoorSession.Shown?,
    showAll: Boolean = false,
    language: String = "en",
    levelTemplate: String = "Level {1}",
    activeFloorLevel: Double? = null,
): List<RailFloorItem> {
    if (levels.isEmpty()) return emptyList()
    val used = routeUsedFloorIds(levels, route)
    val hereId = indoorShown?.level?.let { lv -> levels.minByOrNull { abs(it.id - lv) }?.id }
    val activeId = activeFloorLevel?.let { lv -> levels.minByOrNull { abs(it.id - lv) }?.id }
    val probs = indoorShown?.levelProbs.orEmpty()
    val sorted = levels.sortedByDescending { it.id }
    val items = sorted.map { lv ->
        val raw = lv.name.trim()
        val trName = if (raw.isEmpty()) "" else (translateStationLevelName(raw, language) ?: raw)
        val fullName = when {
            trName.isEmpty() -> levelTemplate.replace("{1}", formatLevelTag(lv.id))
            isBareNumericLevelName(raw) -> trName
            else -> "${levelTemplate.replace("{1}", formatLevelTag(lv.id))}, $trName"
        }
        val prob = probs.firstOrNull { abs(it.first - lv.id) < 0.35 }?.second?.toFloat()?.coerceIn(0f, 1f) ?: 0f
        val focused = focusLevel != null && abs(focusLevel - lv.id) < 0.05
        RailFloorItem(
            level = lv,
            tag = formatLevelTag(lv.id),
            displayName = fullName,
            usedByRoute = lv.id in used,
            isFocused = focused,
            isHere = hereId != null && abs(hereId - lv.id) < 0.05,
            probability = prob,
            isActiveContext = !focused && activeId != null && abs(activeId - lv.id) < 0.05,
        )
    }
    if (showAll || route == null || used.isEmpty() || items.size <= 4) return items
    val filtered = items.filter { it.usedByRoute || it.isFocused || it.isHere || it.isActiveContext }
    return filtered.ifEmpty { items }
}

/**
 * Builds 3D floor labels placed at the outer west-most corner of each floor's largest slab (falling back to floor/platform
 * areas when slabs are absent), mirroring `.sx-level` in `src/station3d-solid.ts` so stacked floors read clearly.
 */
internal fun buildFloorSlabLabels(
    model: Station3D.Model,
    solid: StationSolid?,
    language: String,
): List<SceneLabel> {
    val out = ArrayList<SceneLabel>(model.levels.size)
    for (lv in model.levels) {
        val slabRing = solid?.slabs
            ?.filter { abs(it.level - lv.id) < 0.26 && (it.rings.firstOrNull()?.size ?: 0) >= 3 }
            ?.maxByOrNull { it.rings[0].size }
            ?.rings?.firstOrNull()
        val ring = slabRing ?: model.areas
            .filter { abs(it.level - lv.id) < 0.26 && it.ring.size >= 3 }
            .maxByOrNull { it.ring.size }
            ?.ring
            ?: continue
        val corner = ring.minByOrNull { it.x - it.y } ?: continue
        out.add(SceneLabel(formatFloorSlabLabel(lv, language), "level", corner.x, lv.z + 0.6, -corner.y, lv.id))
    }
    return out
}

internal data class DisplayLabel(
    val rawText: String,
    val displayText: String,
    val visualKind: String,
    val x: Double,
    val y: Double,
    val z: Double,
    val level: Double,
    val priority: Int,
    val maxDistance: Double,
    val distToRouteM: Double,
)

/** Horizontal distance in metres from model point `(mx, my)` to [route]'s polyline. */
internal fun horizontalDistanceToRouteM(mx: Double, my: Double, route: StationRouter.Route?): Double {
    val pts = route?.points ?: return Double.POSITIVE_INFINITY
    if (pts.isEmpty()) return Double.POSITIVE_INFINITY
    if (pts.size == 1) return hypot(mx - pts[0].x, my - pts[0].y)
    var best = Double.POSITIVE_INFINITY
    for (i in 0 until pts.size - 1) {
        val a = pts[i]
        val b = pts[i + 1]
        val dx = b.x - a.x
        val dy = b.y - a.y
        val l2 = dx * dx + dy * dy
        val t = if (l2 > 1e-9) (((mx - a.x) * dx + (my - a.y) * dy) / l2).coerceIn(0.0, 1.0) else 0.0
        val d = hypot(mx - (a.x + dx * t), my - (a.y + dy * t))
        if (d < best) best = d
    }
    return best
}

private fun platformLabelTokens(text: String): List<String> =
    text.split(PLATFORM_SPLIT_RE).map { StationRouter.platformKey(it.trim()) }.filter { it.isNotEmpty() }

/**
 * Classifies, translates, filters, and prioritizes 3D scene labels so:
 * - route endpoints (e.g. destination `7 / 8` for `Voie 8`), selected/recommended coaches, sectors, and rail platforms
 *   on route-used floors always win screen space;
 * - stacked floors carry clear floor names (`level`);
 * - bus/tram bays on unused roofs (`W, V, U, T, S, R` on Bern Level +2) and distant entrances on unrelated buildings
 *   (`Generationenhaus (edge F)` 78 m across Bahnhofplatz) do not clutter an indoor rail route;
 * - generic English words in entrance and place signs translate offline while shop/brand proper nouns (`room`) stay untouched.
 */
internal fun prepareDisplayLabels(
    sceneLabels: List<SceneLabel>,
    trainLabels: List<SceneLabel>,
    floorLabels: List<SceneLabel>,
    model: Station3D.Model?,
    route: StationRouter.Route?,
    from: StationPoint?,
    to: StationPoint?,
    focusLevel: Double?,
    allFloors: Boolean,
    frameWhole: Boolean,
    step: Int?,
    playing: Boolean,
    pov: Boolean,
    language: String,
    boardingFloor: Double? = null,
): List<DisplayLabel> {
    val levels = model?.levels.orEmpty()
    val trainKeys: Set<String> = model?.platformRefs
        .orEmpty()
        .map { StationRouter.platformKey(it) }
        .filter { it.isNotEmpty() }
        .toSet()

    val endpointPlatformKeys = LinkedHashSet<String>()
    (from as? StationPoint.Platform)?.ref?.let { StationRouter.platformKey(it) }?.takeIf { it.isNotEmpty() }?.let(endpointPlatformKeys::add)
    (to as? StationPoint.Platform)?.ref?.let { StationRouter.platformKey(it) }?.takeIf { it.isNotEmpty() }?.let(endpointPlatformKeys::add)
    route?.fromStop?.ref?.let { StationRouter.platformKey(it) }?.takeIf { it.isNotEmpty() }?.let(endpointPlatformKeys::add)
    route?.toStop?.ref?.let { StationRouter.platformKey(it) }?.takeIf { it.isNotEmpty() }?.let(endpointPlatformKeys::add)

    val endpointEntrances = setOfNotNull(
        (from as? StationPoint.Entrance)?.name?.takeIf { it.isNotBlank() },
        (to as? StationPoint.Entrance)?.name?.takeIf { it.isNotBlank() },
    )

    val usedFloors = routeUsedFloorIds(levels, route)
    val hasActiveRoute = route != null && !route.same && !frameWhole && focusLevel == null
    fun isOnUsedFloor(lv: Double): Boolean {
        if (usedFloors.isEmpty()) return true
        val snapped = levels.minByOrNull { abs(it.id - lv) }?.id ?: lv
        return usedFloors.any { abs(it - snapped) < 0.26 }
    }

    val out = ArrayList<DisplayLabel>(sceneLabels.size + trainLabels.size + floorLabels.size)
    for (l in sceneLabels + floorLabels + trainLabels) {
        if (l.text.isBlank()) continue
        if (pov && l.kind == "level") continue
        // The train view keeps the decks beneath the platform visible. Their
        // projected shop signs must not appear to be labels on the coaches.
        if (boardingFloor != null && (l.kind == "room" || abs(l.level - boardingFloor) > 0.25)) continue
        val mx = l.x
        val my = -l.z
        val distM = horizontalDistanceToRouteM(mx, my, route)
        val onUsedFloor = isOnUsedFloor(l.level)

        when (l.kind) {
            "coach-selected" -> out.add(
                DisplayLabel(l.text, l.text, "coach-selected", l.x, l.y, l.z, l.level, priority = 100, maxDistance = 600.0, distToRouteM = distM),
            )
            "coach-pick" -> out.add(
                DisplayLabel(l.text, l.text, "coach-pick", l.x, l.y, l.z, l.level, priority = 92, maxDistance = 560.0, distToRouteM = distM),
            )
            "sector" -> out.add(
                DisplayLabel(l.text, l.text, "sector", l.x, l.y, l.z, l.level, priority = 86, maxDistance = 500.0, distToRouteM = distM),
            )
            "coach" -> out.add(
                DisplayLabel(l.text, l.text, "coach", l.x, l.y, l.z, l.level, priority = 48, maxDistance = 260.0, distToRouteM = distM),
            )
            "platform" -> {
                val tokens = platformLabelTokens(l.text)
                val isEndpoint = tokens.any { it in endpointPlatformKeys }
                val isTrainPlat = when {
                    trainKeys.isNotEmpty() -> tokens.any { it in trainKeys }
                    else -> tokens.any { tok -> tok.any { it.isDigit() } }
                }
                if (isEndpoint) {
                    out.add(
                        DisplayLabel(l.text, l.text, "platform-selected", l.x, l.y, l.z, l.level, priority = 96, maxDistance = 1e9, distToRouteM = 0.0),
                    )
                } else if (isTrainPlat) {
                    if (playing && !onUsedFloor) continue
                    val prio = if (onUsedFloor) 78 else 56
                    out.add(
                        DisplayLabel(l.text, l.text, "platform", l.x, l.y, l.z, l.level, priority = prio, maxDistance = 1e9, distToRouteM = distM),
                    )
                } else {
                    // Non-train bus/tram bay letters (e.g. Bern PostAuto W..R on Level +2, Bahnhofplatz A..N):
                    // never allowed to clutter or override rail platforms on an active route.
                    if (hasActiveRoute && (!onUsedFloor || distM > 38.0)) continue
                    if (playing || step != null) continue
                    out.add(
                        DisplayLabel(l.text, l.text, "bay", l.x, l.y, l.z, l.level, priority = 24, maxDistance = 210.0, distToRouteM = distM),
                    )
                }
            }
            "level" -> {
                if (hasActiveRoute && !allFloors && !onUsedFloor) continue
                val prio = if (onUsedFloor) 66 else 44
                out.add(
                    DisplayLabel(l.text, l.text, "level", l.x, l.y, l.z, l.level, priority = prio, maxDistance = 1400.0, distToRouteM = distM),
                )
            }
            "entrance" -> {
                val isEndpoint = l.text in endpointEntrances
                if (!isEndpoint) {
                    if (playing) continue
                    if (hasActiveRoute && (!onUsedFloor || distM > 48.0)) continue
                }
                val text = translateStationEntranceName(l.text, language) ?: l.text
                val prio = if (isEndpoint) 95 else if (onUsedFloor) 35 else 26
                out.add(
                    DisplayLabel(l.text, text, if (isEndpoint) "entrance-selected" else "entrance", l.x, l.y, l.z, l.level, priority = prio, maxDistance = if (isEndpoint) 1e9 else 520.0, distToRouteM = if (isEndpoint) 0.0 else distM),
                )
            }
            "place" -> {
                if (playing) continue
                if (hasActiveRoute && (!onUsedFloor || distM > 46.0)) continue
                val text = translateStationLevelName(l.text, language) ?: l.text
                out.add(
                    DisplayLabel(l.text, text, "place", l.x, l.y, l.z, l.level, priority = if (onUsedFloor) 38 else 28, maxDistance = 460.0, distToRouteM = distM),
                )
            }
            else -> {
                // Shops and rooms: proper brand names stay untouched and only show close up.
                if (playing || (hasActiveRoute && (!onUsedFloor || distM > 32.0))) continue
                out.add(
                    DisplayLabel(l.text, l.text, "room", l.x, l.y, l.z, l.level, priority = 14, maxDistance = 145.0, distToRouteM = distM),
                )
            }
        }
    }

    return out.sortedWith(
        compareByDescending<DisplayLabel> { it.priority }
            .thenBy { if (it.distToRouteM.isFinite()) it.distToRouteM else 1e9 },
    )
}

internal fun labelCapForState(
    hasRoute: Boolean,
    frameWhole: Boolean,
    step: Int?,
    playing: Boolean,
    pov: Boolean,
): Int = when {
    playing || pov -> 10
    step != null -> 16
    hasRoute && !frameWhole -> 22
    else -> 36
}

/** Converts an overlay widget's root bounds into viewport-local pixel space and inflates by [clearancePx]. */
internal fun expandObstacleRect(
    boundsInRoot: Rect,
    viewportOriginInRoot: Offset,
    clearancePx: Float,
): Rect {
    if (boundsInRoot.width <= 0.5f || boundsInRoot.height <= 0.5f) return Rect.Zero
    return Rect(
        left = boundsInRoot.left - viewportOriginInRoot.x - clearancePx,
        top = boundsInRoot.top - viewportOriginInRoot.y - clearancePx,
        right = boundsInRoot.right - viewportOriginInRoot.x + clearancePx,
        bottom = boundsInRoot.bottom - viewportOriginInRoot.y + clearancePx,
    )
}

/**
 * True when [rect] lies wholly inside the viewport (respecting [edgePadPx]) AND does not overlap any floating UI
 * control, header, floor rail, or bottom card in [obstacles].
 */
internal fun labelFitsInViewport(
    rect: Rect,
    width: Float,
    height: Float,
    edgePadPx: Float = 0f,
    obstacles: List<Rect> = emptyList(),
): Boolean {
    if (width <= 2f * edgePadPx || height <= 2f * edgePadPx) return false
    if (!labelFits(rect.left - edgePadPx, rect.top - edgePadPx, rect.right + edgePadPx, rect.bottom + edgePadPx, width, height)) {
        return false
    }
    return obstacles.none { !it.isEmpty && it.overlaps(rect) }
}

internal data class FloorChangeChipData(
    val kind: StationRouter.StepKind,
    val dir: String?,
    val toLevel: Double,
    val toLevelTag: String,
)

internal fun routeFloorChanges(route: StationRouter.Route): List<FloorChangeChipData> =
    route.steps
        .filter { it.kind != StationRouter.StepKind.WALK && it.kind != StationRouter.StepKind.ARRIVE && it.level.roundToInt() != it.toLevel.roundToInt() }
        .map { s ->
            val dir = s.dir ?: if (s.toLevel > s.level) "up" else "down"
            FloorChangeChipData(s.kind, dir, s.toLevel, formatLevelTag(s.toLevel))
        }

internal fun formatFloorChangeSummary(
    count: Int,
    language: String,
    allOnOneFloorText: String,
): String {
    if (count <= 0) return allOnOneFloorText
    val lang = language.lowercase().substringBefore('-').substringBefore('_')
    return when (lang) {
        "de" -> "$count Ebenenwechsel"
        "fr" -> if (count == 1) "1 changement d'étage" else "$count changements d'étage"
        "it" -> if (count == 1) "1 cambio di piano" else "$count cambi di piano"
        else -> if (count == 1) "1 change of floor" else "$count changes of floor"
    }
}

/**
 * True when the guidance/overlay card should dock as a side panel at BottomStart instead of spanning the bottom:
 * - landscape phones (including compact displays / large display scale): width >= 480dp and width > height * 1.15f;
 * - desk, tablet, and unfolded inner screens: width >= 640dp.
 */
internal fun isHorizontalStationLayout(viewportWidthDp: Float, viewportHeightDp: Float): Boolean =
    (viewportWidthDp >= 480f && viewportWidthDp > viewportHeightDp * 1.15f) || viewportWidthDp >= 640f

/** Responsive max height (in dp) of the guidance sheet across portrait, landscape phones, and desk/tablet detents. */
internal fun computeSheetMaxHeightDp(
    viewportHeightDp: Float,
    topReservedDp: Float,
    snap: StationSheetSnap,
    isHorizontal: Boolean,
): Float {
    val ceiling = (viewportHeightDp - topReservedDp).coerceAtLeast(136f)
    if (isHorizontal) {
        val desk = viewportHeightDp >= 600f
        return when (snap) {
            StationSheetSnap.PEEK -> min(ceiling, if (desk) min(260f, max(viewportHeightDp * 0.32f, 168f)) else max(viewportHeightDp * 0.44f, 148f))
            StationSheetSnap.HALF -> min(ceiling, if (desk) min(520f, max(viewportHeightDp * 0.62f, 260f)) else max(viewportHeightDp * 0.72f, 210f))
            StationSheetSnap.FULL -> ceiling
        }
    }
    return when (snap) {
        StationSheetSnap.PEEK -> min(ceiling, max(viewportHeightDp * 0.30f, 184f))
        StationSheetSnap.HALF -> min(ceiling, max(viewportHeightDp * 0.48f, 276f))
        StationSheetSnap.FULL -> min(ceiling, max(viewportHeightDp * 0.84f, 320f))
    }
}

/**
 * Fraction of the viewport height reserved at the bottom when framing the 3D camera, mirroring `view.setInsets` in
 * `src/station-view.ts` (`Math.min(bottom, R.height * 0.5)`). Side-docked horizontal sheets leave the right canvas open.
 */
internal fun computeCameraBottomShare(
    viewportWidthPx: Float,
    viewportHeightPx: Float,
    bottomOverlayRect: Rect?,
    isHorizontal: Boolean,
): Double {
    if (bottomOverlayRect == null || bottomOverlayRect.isEmpty || viewportHeightPx <= 1f) return 0.0
    if (isHorizontal && bottomOverlayRect.width < viewportWidthPx * 0.62f) return 0.08
    val coveredBottom = (viewportHeightPx - bottomOverlayRect.top).coerceAtLeast(0f)
    return (coveredBottom / viewportHeightPx).toDouble().coerceIn(0.0, 0.55)
}

/**
 * Computes the unobstructed 3D viewport shares ([StationViewportInsets]) below floating top headers/cues and above
 * (or beside, on landscape/desk screens) the foreground guidance/coach/platform card and right-hand rail.
 */
internal fun computeCameraViewportInsets(
    viewportWidthPx: Float,
    viewportHeightPx: Float,
    topStartRect: Rect?,
    topEndRect: Rect?,
    rightRailRect: Rect?,
    bottomCardRect: Rect?,
    isHorizontal: Boolean,
    statusBarTopPx: Float = 0f,
    navBarBottomPx: Float = 0f,
): StationViewportInsets {
    if (viewportWidthPx <= 1f || viewportHeightPx <= 1f) return StationViewportInsets.NONE
    val ts = topStartRect?.takeIf { !it.isEmpty }
    val te = topEndRect?.takeIf { !it.isEmpty }
    val rr = rightRailRect?.takeIf { !it.isEmpty }
    val bc = bottomCardRect?.takeIf { !it.isEmpty }

    // Candidate A: vertical band below top overlays and above bottom sheet/card, clear of right controls rail
    val topA = max(statusBarTopPx, max(ts?.bottom ?: 0f, te?.bottom ?: 0f)).coerceIn(0f, viewportHeightPx * 0.45f)
    val botA = (if (bc != null) max(navBarBottomPx, viewportHeightPx - bc.top) else navBarBottomPx)
        .coerceIn(0f, viewportHeightPx * 0.65f)
    val bandBottomY = viewportHeightPx - botA
    val rightA = if (rr != null && rr.bottom > topA + 8f && rr.top < bandBottomY - 8f) {
        (viewportWidthPx - rr.left).coerceIn(0f, viewportWidthPx * 0.22f)
    } else 0f
    val widthA = (viewportWidthPx - rightA).coerceAtLeast(0f)
    val heightA = (viewportHeightPx - topA - botA).coerceAtLeast(0f)
    val areaA = widthA * heightA

    // Candidate B: open right pane beside a side-docked card (landscape phones, tablets, desktop windows)
    val sideDocked = bc != null && (isHorizontal || bc.right < viewportWidthPx * 0.68f) && bc.right < viewportWidthPx * 0.72f
    if (sideDocked && bc != null) {
        val leftHeaderRight = if (ts != null && ts.right <= viewportWidthPx * 0.62f && ts.bottom > viewportHeightPx * 0.28f) ts.right else 0f
        val leftB = max(bc.right, leftHeaderRight).coerceIn(0f, viewportWidthPx * 0.65f)
        val rightB = if (rr != null) (viewportWidthPx - rr.left).coerceIn(0f, viewportWidthPx * 0.22f) else 0f
        val topB = max(
            statusBarTopPx,
            if (ts != null && ts.right > leftB + 12f) ts.bottom else 0f,
        ).coerceIn(0f, viewportHeightPx * 0.35f)
        val botB = navBarBottomPx.coerceIn(0f, viewportHeightPx * 0.20f)
        val widthB = (viewportWidthPx - leftB - rightB).coerceAtLeast(0f)
        val heightB = (viewportHeightPx - topB - botB).coerceAtLeast(0f)
        if (widthB * heightB > areaA) {
            return StationViewportInsets(
                topShare = (topB / viewportHeightPx).toDouble(),
                bottomShare = (botB / viewportHeightPx).toDouble(),
                leftShare = (leftB / viewportWidthPx).toDouble(),
                rightShare = (rightB / viewportWidthPx).toDouble(),
            ).sanitized()
        }
    }

    return StationViewportInsets(
        topShare = (topA / viewportHeightPx).toDouble(),
        bottomShare = (botA / viewportHeightPx).toDouble(),
        leftShare = 0.0,
        rightShare = (rightA / viewportWidthPx).toDouble(),
    ).sanitized()
}

/**
 * Frame-0 offline fallback for station UI keys sourced from `src/i18n/{de,fr,it}.json`, so station controls never
 * flash English while bundled JSON assets are still loading on IO (or in isolated JVM Compose UI tests).
 */
private val STATION_WEB_STRINGS: Map<String, Triple<String, String, String>> = mapOf(
    "Start" to Triple("Start", "Départ", "Partenza"),
    "Next" to Triple("Weiter", "Suivant", "Avanti"),
    "Previous step" to Triple("Vorheriger Schritt", "Étape précédente", "Passo precedente"),
    "All steps" to Triple("Alle Schritte", "Toutes les étapes", "Tutti i passi"),
    "Hide all steps" to Triple("Alle Schritte ausblenden", "Masquer toutes les étapes", "Nascondi tutti i passi"),
    "all on one floor" to Triple("alles auf einer Ebene", "tout sur un seul étage", "tutto sullo stesso piano"),
    "The way to {1}" to Triple("Der Weg nach {1}", "Le chemin vers {1}", "Il percorso verso {1}"),
    "You are already there." to Triple("Sie sind schon da.", "Vous y êtes déjà.", "Sei già arrivato."),
    "Escalator" to Triple("Rolltreppe", "Escalator", "Scala mobile"),
    "Stairs" to Triple("Treppe", "Escalier", "Scale"),
    "Lift" to Triple("Lift", "Ascenseur", "Ascensore"),
    "Ramp" to Triple("Rampe", "Rampe", "Rampa"),
    "Level {1}" to Triple("Ebene {1}", "Niveau {1}", "Livello {1}"),
    "Platform {1}" to Triple("Gleis {1}", "Voie {1}", "Binario {1}"),
    "· sector {1}" to Triple("· Sektor {1}", "· secteur {1}", "· settore {1}"),
    "Step-free" to Triple("Stufenlos", "Sans marches", "Senza gradini"),
    "Close" to Triple("Schliessen", "Fermer", "Chiudi"),
    "Close the 3D view" to Triple("3D-Ansicht schliessen", "Fermer la vue 3D", "Chiudi la vista 3D"),
    "Show more of the card" to Triple("Mehr Infos zeigen", "Afficher plus de la fiche", "Mostra di più della scheda"),
    "Show less of the card" to Triple("Weniger Infos zeigen", "Afficher moins de la fiche", "Mostra meno della scheda"),
    "Show the whole station" to Triple("Den ganzen Bahnhof zeigen", "Afficher toute la gare", "Mostra tutta la stazione"),
    "The whole way" to Triple("Der ganze Weg", "Tout le chemin", "Tutto il percorso"),
    "The whole station" to Triple("Der ganze Bahnhof", "Toute la gare", "Tutta la stazione"),
    "Then:" to Triple("Danach:", "Puis :", "Poi:"),
    "Start here" to Triple("Hier starten", "Départ ici", "Partenza da qui"),
    "Go here" to Triple("Hierhin", "Aller ici", "Vai qui"),
    "Clear" to Triple("Löschen", "Effacer", "Cancella"),
    "Change" to Triple("Ändern", "Modifier", "Modifica"),
    "From" to Triple("Von", "De", "Da"),
    "To" to Triple("Nach", "À", "A"),
    "Sector" to Triple("Sektor", "Secteur", "Settore"),
    "Play the way through" to Triple("Weg abspielen", "Lire le parcours", "Riproduci il percorso"),
    "Pause the play-through" to Triple("Wiedergabe pausieren", "Mettre le parcours en pause", "Metti in pausa la riproduzione"),
    "Walk it in first person" to Triple("In der Ich-Perspektive gehen", "Parcourir à la première personne", "Percorrilo in prima persona"),
    "Leave first person" to Triple("Ich-Perspektive verlassen", "Quitter la première personne", "Esci dalla prima persona"),
    "Coach {1}" to Triple("Wagen {1}", "Voiture {1}", "Carrozza {1}"),
    "Coach" to Triple("Wagen", "Voiture", "Carrozza"),
    "Class {1}" to Triple("{1}. Klasse", "Classe {1}", "Classe {1}"),
    "Closed" to Triple("Geschlossen", "Fermé", "Chiuso"),
    "Station" to Triple("Bahnhof", "Gare", "Stazione"),
    "Loading the station…" to Triple("Bahnhof wird geladen…", "Chargement de la gare…", "Caricamento della stazione…"),
    "3D view of" to Triple("3D-Ansicht von", "Vue 3D de", "Vista 3D di"),
    "Drag to turn, pinch to zoom" to Triple("Ziehen zum Drehen, mit zwei Fingern zoomen", "Glisser pour tourner, pincer pour zoomer", "Trascinare per ruotare, pizzicare per ingrandire"),
    "Turn left" to Triple("Links abbiegen", "Tourner à gauche", "Svoltare a sinistra"),
    "Turn right" to Triple("Rechts abbiegen", "Tourner à droite", "Svoltare a destra"),
    "Bear left" to Triple("Leicht links halten", "Légèrement à gauche", "Tenere la sinistra"),
    "Bear right" to Triple("Leicht rechts halten", "Légèrement à droite", "Tenere la destra"),
    "Turn around" to Triple("Umkehren", "Faire demi-tour", "Fare inversione"),
    "There is no 3D view of this station." to Triple("Für diesen Bahnhof gibt es keine 3D-Ansicht.", "Il n’y a pas de vue 3D pour cette gare.", "Nessuna vista 3D per questa stazione."),
    "The 3D view could not be loaded." to Triple("Die 3D-Ansicht konnte nicht geladen werden.", "La vue 3D n’a pas pu être chargée.", "Impossibile caricare la vista 3D."),
    "The 3D view could not be shown" to Triple("Die 3D-Ansicht konnte nicht angezeigt werden", "La vue 3D n’a pas pu être affichée", "Impossibile mostrare la vista 3D"),
    "No way found inside the station for this walk." to Triple("Für diesen Fussweg wurde im Bahnhof kein Weg gefunden.", "Aucun chemin trouvé dans la gare pour ce parcours.", "Nessun percorso trovato nella stazione per questo tragitto."),
)

@Composable
internal fun trStation(english: String): String {
    val resolved = tr(english)
    if (resolved != english) return resolved
    val lang = currentTranslationSnapshot().language.lowercase().substringBefore('-').substringBefore('_')
    if (lang != "de" && lang != "fr" && lang != "it") return resolved
    val row = STATION_WEB_STRINGS[english] ?: return resolved
    return when (lang) {
        "de" -> row.first
        "fr" -> row.second
        else -> row.third
    }
}
