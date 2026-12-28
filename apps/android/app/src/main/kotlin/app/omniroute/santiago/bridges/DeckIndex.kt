package app.omniroute.santiago.bridges

import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.hypot
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * Where a vehicle's way lies on a drawn bridge: the deck height (m over the sea, real metres, not exaggerated, not
 * scaled to the world) of the bridge meshes [BridgeScene] built, found as the web's `nearestBridge` finds a drawn
 * bridge for a train or a car (apps/web/src/bridge-decks.ts, vehicle-3d.ts drawnDeck): the nearest bridge within
 * [MATCH_M] whose piece there runs the way's way (within 45°, so a road under or over it that crosses is not on it),
 * looked for among the rail bridges for a railway and among the others for a road.
 *
 * Only bridges that were meshed with all their ground in (not [BridgeMesh.partial]) are in it, so it never states a
 * deck the drawn bridge does not have; its deck is the very [DeckProfile] the mesh was cut from. Immutable and safe to
 * read from any thread; a query costs one hash lookup and a few segment tests, no allocation but the result.
 */
class DeckIndex
private constructor(
    private val entries: Array<Entry>,
    private val cells: HashMap<Long, IntArray>,
) {
    /** How many bridges it holds. */
    val size
        get() = entries.size

    /** The bridge ids it holds (for tests and for telling which of a view's bridges are in it). */
    fun ids(): Set<Int> = entries.mapTo(HashSet()) { it.id }

    private class Entry(val id: Int, val rail: Boolean, val b: RealBridge, val deck: DeckProfile) {
        val west = b.west
        val east = b.east
        val south = b.south
        val north = b.north
    }

    /**
     * The bridge a point lies on ([DeckHit.bridgeId]), how far along it ([DeckHit.s] m) and its deck there
     * ([DeckHit.metres]).
     */
    class DeckHit(val bridgeId: Int, val s: Double, val metres: Double)

    /**
     * The deck at ([lon], [lat]) for a way of a [rail]way or a road, running [bearingDeg] (compass degrees, 0 north, 90
     * east; either way along it) when it is known. Null: no drawn bridge there, or not surely one: another bridge with
     * a deck over 2 m apart lies nearly as near (a stacked crossing). Without a bearing the direction test is left out
     * (as the web's with a zero-length way), so a way that crosses a bridge of its own kind is not told from one on it:
     * give the bearing for anything driving.
     */
    fun hit(lon: Double, lat: Double, rail: Boolean, bearingDeg: Double? = null): DeckHit? {
        if (entries.isEmpty() || !(lon.isFinite() && lat.isFinite())) return null
        val near = cells[key(cell(lon), cell(lat))] ?: return null
        val kx = cos(lat * PI / 180) * M_PER_DEG
        var dx = 0.0
        var dy = 0.0
        var dl = 0.0
        if (bearingDeg != null && bearingDeg.isFinite()) {
            val r = bearingDeg * PI / 180
            dx = sin(r)
            dy = cos(r)
            dl = 1.0
        }
        val padX = MATCH_M / kx
        val padY = MATCH_M / M_PER_DEG
        var d1 = MATCH_M
        var e1: Entry? = null
        var s1 = 0.0
        var d2 = MATCH_M
        var e2: Entry? = null
        var s2 = 0.0
        for (i in near) {
            val e = entries[i]
            if (e.rail != rail) continue
            if (lon < e.west - padX || lon > e.east + padX || lat < e.south - padY || lat > e.north + padY) continue
            val b = e.b
            var best = MATCH_M
            var bestS = 0.0
            var found = false
            for (k in 1 until b.size) {
                val ax = b.lon[k - 1]
                val ay = b.lat[k - 1]
                val sx = (b.lon[k] - ax) * kx
                val sy = (b.lat[k] - ay) * M_PER_DEG
                val l2 = sx * sx + sy * sy
                if (dl > 0 && l2 > 0 && abs(sx * dx + sy * dy) < COS_WAY * sqrt(l2) * dl) continue
                val u =
                    if (l2 > 0) (((lon - ax) * kx * sx + (lat - ay) * M_PER_DEG * sy) / l2).coerceIn(0.0, 1.0) else 0.0
                val d = hypot((ax - lon) * kx + u * sx, (ay - lat) * M_PER_DEG + u * sy)
                if (d < best) {
                    best = d
                    bestS = b.along[k - 1] + u * (b.along[k] - b.along[k - 1])
                    found = true
                }
            }
            if (!found) continue
            if (best < d1) {
                d2 = d1
                e2 = e1
                s2 = s1
                d1 = best
                e1 = e
                s1 = bestS
            } else if (best < d2) {
                d2 = best
                e2 = e
                s2 = bestS
            }
        }
        val e = e1 ?: return null
        val z = e.deck.at(s1)
        if (!z.isFinite()) return null
        val other = e2
        if (other != null && d2 < d1 + AMBIGUOUS_M) {
            val z2 = other.deck.at(s2)
            if (!z2.isFinite() || abs(z2 - z) > AMBIGUOUS_DH) return null
        }
        return DeckHit(e.id, s1, z)
    }

    /** Collects meshed bridges, then freezes them into a [DeckIndex]. */
    class Builder {
        private val list = ArrayList<Entry>()

        /**
         * Adds [b] with the [deck] its mesh was made from; false (left out) where that deck was made with ground
         * missing.
         */
        fun add(b: RealBridge, deck: DeckProfile, partial: Boolean = deck.partial): Boolean {
            if (partial || deck.partial || b.size < 2 || !(b.length > 0.5)) return false
            list += Entry(b.id, b.rail || b.cls == "transit", b, deck)
            return true
        }

        fun build(): DeckIndex {
            val map = HashMap<Long, ArrayList<Int>>()
            for ((i, e) in list.withIndex()) {
                val b = e.b
                for (k in 1 until b.size) {
                    // each piece's box, MATCH_M more on every side: any point within MATCH_M of it is in its cells
                    val kx = maxOf(cos(maxOf(abs(b.lat[k - 1]), abs(b.lat[k])) * PI / 180) * M_PER_DEG, 1.0)
                    val padX = MATCH_M / kx
                    val padY = MATCH_M / M_PER_DEG
                    val x0 = cell(minOf(b.lon[k - 1], b.lon[k]) - padX)
                    val x1 = cell(maxOf(b.lon[k - 1], b.lon[k]) + padX)
                    val y0 = cell(minOf(b.lat[k - 1], b.lat[k]) - padY)
                    val y1 = cell(maxOf(b.lat[k - 1], b.lat[k]) + padY)
                    for (cx in x0..x1) for (cy in y0..y1) {
                        val l = map.getOrPut(key(cx, cy)) { ArrayList(2) }
                        if (l.isEmpty() || l[l.size - 1] != i) l += i
                    }
                }
            }
            val cells = HashMap<Long, IntArray>(map.size * 2)
            for ((k, v) in map) cells[k] = v.toIntArray()
            return DeckIndex(list.toTypedArray(), cells)
        }
    }

    companion object {
        /**
         * The distance (m) within which a way is on a bridge: the web's nearestBridge default, which drawnDeck uses.
         */
        const val MATCH_M = 8.0
        /** A bridge's piece counts as running the way's way within 45° (nearestBridge's 0.7). */
        private const val COS_WAY = 0.7
        /**
         * Another bridge within this (m) of as near, its deck over [AMBIGUOUS_DH] m away from the nearest's: not sure.
         */
        private const val AMBIGUOUS_M = 2.0
        private const val AMBIGUOUS_DH = 2.0
        /** Grid cell (degrees): about 220 m north-south. */
        private const val CELL_DEG = 0.002

        val EMPTY = Builder().build()

        private fun cell(deg: Double) = floor(deg / CELL_DEG).toInt()

        private fun key(cx: Int, cy: Int) = (cx.toLong() shl 32) xor (cy.toLong() and 0xffffffffL)
    }
}

/**
 * The deck height (real metres over the sea) of the drawn bridge a [rail]way or road is on at ([lon], [lat]), or null
 * where it is on none or not surely. [bearingDeg]: the way's compass bearing (0 north, 90 east, either way along it);
 * give it for anything that moves, or a road or railway that crosses a bridge of its own kind would be put on it.
 */
fun DeckIndex.metres(lon: Double, lat: Double, rail: Boolean, bearingDeg: Double? = null): Double? =
    hit(lon, lat, rail, bearingDeg)?.metres
