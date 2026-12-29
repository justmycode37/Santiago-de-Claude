package app.omniroute.santiago.map.levels

import app.omniroute.santiago.stations.Station3D
import app.omniroute.santiago.stations.StationRouter
import app.omniroute.santiago.stations.StationSolid
import app.omniroute.santiago.stations.XY
import app.omniroute.santiago.stations.translateStationEntranceName
import app.omniroute.santiago.stations.translateStationLevelName
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max

/**
 * Sign categories displayed on an opened station level, ported from iOS `LevelSigns.swift` + `LevelSignPlaces.swift`.
 */
internal enum class LevelSignKind(val id: String) {
    /** Paired island platform badge (e.g. "41/42") shown from zoom 16.2 until individual edge numbers appear. */
    ISLAND("island"),
    /** Single platform number badge (tappable to open departures). */
    PLATFORM("platform"),
    /** Platform sector letter ("A", "B", "C") at close zoom. */
    SECTOR("sector"),
    /** Named hall, passage, or underpass. */
    PLACE("place"),
    /** Station entrance / street exit. */
    EXIT("exit"),
    /** Shop or point of interest inside the level. */
    SHOP("shop"),
}

internal data class LevelSign(
    val kind: LevelSignKind,
    val text: String,
    /** Local metres in the station model frame. */
    val xy: XY,
    val lat: Double,
    val lon: Double,
    /** Primary departure platform ref for [LevelSignKind.PLATFORM] / [LevelSignKind.ISLAND]. */
    val ref: String = "",
    /** All platform refs represented by this badge (two for an island pair like "41/42"). */
    val refs: List<String> = emptyList(),
    /** Minimum zoom at which the sign appears. */
    val minZoom: Double,
    /** Optional maximum zoom (exclusive) for island summaries replaced by individual edge badges. */
    val maxZoom: Double? = null,
    val uic: String = "",
)

/**
 * Extracts and de-clutters all signs for a single offered station floor:
 * - Paired island platform badges ("41/42") for medium zoom (16.2..18.0) and individual edge badges for close zoom
 *   (18.0+; or 16.2+ when a platform has only one ref), staggered along long platforms to prevent overlaps.
 * - Platform sectors, passages/halls, street exits, and shops/POIs.
 */
internal object LevelSignBuilder {
    fun build(
        levelId: Double,
        model: Station3D.Model,
        solid: StationSolid,
        language: String,
    ): List<LevelSign> {
        val out = ArrayList<LevelSign>()
        val primaryUic = model.uics.firstOrNull().orEmpty()
        val trainStops = model.stops.filter { it.isTrain && it.ref.isNotEmpty() && abs(it.level - levelId) < 0.05 }
        val stopByRef = LinkedHashMap<String, Station3D.Stop>()
        for (s in trainStops) stopByRef.putIfAbsent(s.ref, s)

        val pairedRefs = HashSet<String>()
        val platformAreas =
            model.areas.filter { abs(it.level - levelId) < 0.05 && it.kind == Station3D.AreaKind.PLATFORM }

        // 1. Island platform badges ("41/42") for platforms carrying exactly two train refs.
        for (area in platformAreas) {
            val refs =
                area.refs.map { it.trim() }.filter { it.isNotEmpty() }.distinct().sortedWith(::comparePlatformRefs)
            if (refs.size == 2) {
                val center = centroid(area.ring) ?: continue
                val (lat, lon) = model.toLatLng(center)
                val uic = stopByRef[refs[0]]?.uic?.ifEmpty { primaryUic } ?: primaryUic
                pairedRefs.addAll(refs)
                out.add(
                    LevelSign(
                        kind = LevelSignKind.ISLAND,
                        text = "${refs[0]}/${refs[1]}",
                        xy = center,
                        lat = lat,
                        lon = lon,
                        ref = refs[0],
                        refs = refs,
                        minZoom = 16.2,
                        maxZoom = 18.0,
                        uic = uic,
                    ),
                )
            }
        }

        // 2. Individual platform edge numbers (staggered along platform axis when neighbouring badges sit < 9 m apart).
        val rawEdges = ArrayList<Pair<Station3D.Stop, XY>>()
        for ((ref, stop) in stopByRef) {
            val pos = stop.at ?: stop.xy
            rawEdges.add(stop to pos)
        }
        // Also cover platform areas whose refs have no matching Stop entry.
        for (area in platformAreas) {
            val center = centroid(area.ring) ?: continue
            for (ref in area.refs.map { it.trim() }.filter { it.isNotEmpty() }.distinct()) {
                if (ref in stopByRef) continue
                val synthetic =
                    Station3D.Stop(
                        uic = primaryUic,
                        ref = ref,
                        mode = "train",
                        name = model.name,
                        level = levelId,
                        xy = center,
                        node = -1,
                    )
                rawEdges.add(synthetic to center)
            }
        }
        val placedEdges = ArrayList<XY>(rawEdges.size)
        for ((stop, basePos) in
            rawEdges.sortedWith(compareBy({ comparePlatformKey(it.first.ref) }, { it.first.ref }))) {
            var pos = basePos
            // If another edge sign sits within 8 m, nudge along the station's dominant axis to keep both readable.
            if (placedEdges.any { hypot(it.x - pos.x, it.y - pos.y) < 8.0 }) {
                val axis = platformAxis(stop.ref, platformAreas)
                val shift = if (placedEdges.size % 2 == 0) 6.5 else -6.5
                pos = XY(pos.x + axis.x * shift, pos.y + axis.y * shift)
            }
            placedEdges.add(pos)
            val (lat, lon) = model.toLatLng(pos)
            val isPaired = stop.ref in pairedRefs
            out.add(
                LevelSign(
                    kind = LevelSignKind.PLATFORM,
                    text = stop.ref,
                    xy = pos,
                    lat = lat,
                    lon = lon,
                    ref = stop.ref,
                    refs = listOf(stop.ref),
                    minZoom = if (isPaired) 18.0 else 16.2,
                    maxZoom = null,
                    uic = stop.uic.ifEmpty { primaryUic },
                ),
            )
        }

        // 3. Sectors on this level's platforms (zoom >= 18.4).
        val levelRefs = stopByRef.keys + platformAreas.flatMap { it.refs }
        val placedSectors = ArrayList<XY>()
        for (sec in model.sectors) {
            val p = sec.xy ?: continue
            if (sec.name.isBlank() || (levelRefs.isNotEmpty() && sec.ref.isNotEmpty() && sec.ref !in levelRefs))
                continue
            if (placedSectors.any { hypot(it.x - p.x, it.y - p.y) < 7.0 }) continue
            placedSectors.add(p)
            val (lat, lon) = model.toLatLng(p)
            out.add(
                LevelSign(
                    kind = LevelSignKind.SECTOR,
                    text = sec.name.trim(),
                    xy = p,
                    lat = lat,
                    lon = lon,
                    ref = sec.ref,
                    minZoom = 18.4,
                ),
            )
        }

        // 4. Named passages, halls, and concourses (zoom >= 17.2).
        val placedPlaces = ArrayList<XY>()
        for (area in model.areas) {
            if (abs(area.level - levelId) > 0.05) continue
            if (area.kind != Station3D.AreaKind.FLOOR && area.kind != Station3D.AreaKind.PLAZA) continue
            val raw = area.name.trim()
            if (raw.isEmpty() || raw.equals(model.name, ignoreCase = true)) continue
            val c = centroid(area.ring) ?: continue
            if (placedPlaces.any { hypot(it.x - c.x, it.y - c.y) < 16.0 }) continue
            placedPlaces.add(c)
            val label = translateStationLevelName(raw, language) ?: raw
            val (lat, lon) = model.toLatLng(c)
            out.add(
                LevelSign(
                    kind = LevelSignKind.PLACE,
                    text = label,
                    xy = c,
                    lat = lat,
                    lon = lon,
                    minZoom = 17.2,
                ),
            )
        }

        // 5. Exits / entrances on this level (zoom >= 17.6).
        val placedExits = ArrayList<XY>()
        for (ent in model.entrances) {
            if (abs(ent.level - levelId) > 0.05) continue
            val raw = ent.name.trim()
            if (raw.isEmpty()) continue
            if (placedExits.any { hypot(it.x - ent.xy.x, it.y - ent.xy.y) < 14.0 }) continue
            placedExits.add(ent.xy)
            val label = translateStationEntranceName(raw, language) ?: raw
            val (lat, lon) = model.toLatLng(ent.xy)
            out.add(
                LevelSign(
                    kind = LevelSignKind.EXIT,
                    text = label,
                    xy = ent.xy,
                    lat = lat,
                    lon = lon,
                    minZoom = 17.6,
                ),
            )
        }

        // 6. Shops & POIs on this level (zoom >= 18.4, deduplicated by 11 m spacing).
        val placedShops = ArrayList<XY>()
        for (pin in solid.pins) {
            if (abs(pin.level - levelId) > 0.05 || pin.name.isBlank()) continue
            val p = XY(pin.x, pin.y)
            if (placedShops.any { hypot(it.x - p.x, it.y - p.y) < 11.0 }) continue
            placedShops.add(p)
            val (lat, lon) = model.toLatLng(p)
            out.add(
                LevelSign(
                    kind = LevelSignKind.SHOP,
                    text = pin.name.trim(),
                    xy = p,
                    lat = lat,
                    lon = lon,
                    minZoom = 18.4,
                ),
            )
        }
        for (poi in model.pois) {
            if (abs(poi.level - levelId) > 0.05 || poi.name.isBlank()) continue
            if (placedShops.any { hypot(it.x - poi.xy.x, it.y - poi.xy.y) < 11.0 }) continue
            placedShops.add(poi.xy)
            val (lat, lon) = model.toLatLng(poi.xy)
            out.add(
                LevelSign(
                    kind = LevelSignKind.SHOP,
                    text = poi.name.trim(),
                    xy = poi.xy,
                    lat = lat,
                    lon = lon,
                    minZoom = 18.4,
                ),
            )
        }

        return out
    }

    private fun centroid(ring: List<XY>): XY? {
        if (ring.isEmpty()) return null
        var sx = 0.0
        var sy = 0.0
        for (p in ring) {
            sx += p.x
            sy += p.y
        }
        return XY(sx / ring.size, sy / ring.size)
    }

    private fun platformAxis(ref: String, areas: List<Station3D.Area>): XY {
        val area = areas.firstOrNull { ref in it.refs } ?: return XY(1.0, 0.0)
        var bestDx = 1.0
        var bestDy = 0.0
        var bestLen = 0.0
        val r = area.ring
        for (i in r.indices) {
            val a = r[i]
            val b = r[(i + 1) % r.size]
            val dx = b.x - a.x
            val dy = b.y - a.y
            val len = hypot(dx, dy)
            if (len > bestLen) {
                bestLen = len
                bestDx = dx / len
                bestDy = dy / len
            }
        }
        return XY(bestDx, bestDy)
    }

    private fun comparePlatformKey(ref: String): Int = StationRouter.platformKey(ref).toIntOrNull() ?: Int.MAX_VALUE

    private fun comparePlatformRefs(a: String, b: String): Int {
        val ia = comparePlatformKey(a)
        val ib = comparePlatformKey(b)
        return if (ia != ib) ia.compareTo(ib) else a.compareTo(b)
    }
}
