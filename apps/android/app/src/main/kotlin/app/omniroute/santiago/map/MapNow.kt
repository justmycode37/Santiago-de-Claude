package app.omniroute.santiago.map

import android.graphics.PointF
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import kante.v1.BBox
import kante.v1.Coord

/** What the map looks at. Degrees, but for the zoom. NaN: as it is; as a pitch: as the map was chosen to lie there. */
data class MapEngineLook(
    val lon: Double = Double.NaN,
    val lat: Double = Double.NaN,
    val zoom: Double = Double.NaN,
    val bearing: Double = Double.NaN,
    val pitch: Double = Double.NaN,
) {
    internal fun numbers() = doubleArrayOf(lon, lat, zoom, bearing, pitch)
}

/** How far the engine has got (`state` in kante_map.h). */
enum class MapState {
    WAITS,
    DRAWS,
    WHOLE,
    HELD_UP,
    LOST,
    FAILED,
}

/**
 * The map as it was after a frame. Where a place is, what is in sight, which view shows some places: the engine answers
 * all of that from these numbers (`KanteMapNow` in kante_map.h), on any thread and without the map. Here lengths are
 * pixels, there they are points.
 */
class MapNow internal constructor(private val n: DoubleArray, private val density: Double) {
    val look
        get() = MapEngineLook(n[0], n[1], n[2], n[3], n[4])

    val zoom
        get() = n[2]

    val bearing
        get() = n[3]

    val pitch
        get() = n[4]

    val centre: Coord
        get() = coord(n[1], n[0])

    /** What covers the map at its edges: left, top, right, bottom. */
    val covered
        get() = DoubleArray(4) { n[COVERED + it] * density }

    /** From near it lies tilted, by choice. */
    val tilted
        get() = n[TILT] > 0

    val state
        get() = MapState.entries[n[STATE].toInt()]

    /** Fingers have the map. */
    val held
        get() = n[FLAGS].toInt() and HELD != 0

    internal val due
        get() = n[DUE]

    /** West, south, east and north of all ground in sight. */
    val box: BBox
        get() {
            val b = DoubleArray(4)
            MapEngineLibrary.nowBounds(n, b)
            return BBox.newBuilder().setSouthWest(coord(b[1], b[0])).setNorthEast(coord(b[3], b[2])).build()
        }

    /** None behind the eye. */
    fun spot(p: Coord): PointF? {
        val at = DoubleArray(2)
        if (!MapEngineLibrary.nowSpot(n, p.lon, p.lat, at)) return null
        return PointF((at[0] * density).toFloat(), (at[1] * density).toFloat())
    }

    /** None over the horizon. */
    fun place(x: Float, y: Float): Coord? {
        val at = DoubleArray(2)
        return if (MapEngineLibrary.nowPlace(n, x / density, y / density, at)) coord(at[1], at[0]) else null
    }

    /** Whether what a search has found, the best first, has to be fitted between [insets]. */
    fun misses(found: List<Coord>, insets: IntArray) = MapEngineLibrary.nowMisses(n, numbers(found), points(insets))

    /** The view that shows them all between [insets], no nearer than [nearest]. */
    fun fit(places: List<Coord>, insets: IntArray, nearest: Double, bearing: Double): MapEngineLook? {
        val to = DoubleArray(5)
        if (!MapEngineLibrary.nowFit(n, numbers(places), points(insets), nearest, bearing, to)) return null
        return MapEngineLook(to[0], to[1], to[2], to[3], to[4])
    }

    /** The same map of another size, or covered by something else, for what is asked before its next frame. */
    fun with(width: Int, height: Int, covered: IntArray? = null): MapNow {
        val to = n.copyOf()
        to[WIDTH] = width / density
        to[WIDTH + 1] = height / density
        covered?.forEachIndexed { i, v -> to[COVERED + i] = v / density }
        return MapNow(to, density)
    }

    private fun points(insets: IntArray) = DoubleArray(4) { insets[it] / density }

    private fun numbers(places: List<Coord>) =
        DoubleArray(places.size * 2) { if (it % 2 == 0) places[it / 2].lon else places[it / 2].lat }

    override fun equals(other: Any?) = other is MapNow && n.contentEquals(other.n) && density == other.density

    override fun hashCode() = n.contentHashCode()

    internal companion object {
        const val NUMBERS = 17
        private const val WIDTH = 5
        private const val COVERED = 7
        private const val TILT = 12
        private const val STATE = 14
        private const val FLAGS = 15
        private const val DUE = 16
        private const val HELD = 2
    }
}

/**
 * Whether the map may be called ready, and why not. The ground and its names are the engine's, the layers over them a
 * style of their own: one of the two is no map yet.
 */
internal class MapReadiness(private val say: (Says) -> Unit) {
    enum class Says {
        READY,
        /** Its files cannot be had now. */
        NO_FILES,
        /** This device cannot draw it. */
        NO_MAP,
    }

    private var overlay = false
    private var engine = MapState.WAITS
    private var said: Says? = null

    fun overlay(loaded: Boolean) {
        overlay = loaded
        // (said again when it is there after all)
        if (!loaded) said = null
        next()
    }

    fun engine(state: MapState) {
        engine = state
        next()
    }

    /** It has been [MapState.HELD_UP] for a while. Once it was ready, what is missing at its edge is no failure. */
    fun late() {
        if (engine == MapState.HELD_UP && said == null) tell(Says.NO_FILES)
    }

    private fun next() {
        if (engine == MapState.FAILED) tell(Says.NO_MAP) else if (overlay && engine == MapState.WHOLE) tell(Says.READY)
    }

    private fun tell(what: Says) {
        if (said == what) return
        said = what
        say(what)
    }
}
