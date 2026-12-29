package app.omniroute.santiago.map

import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.tracking.FollowState
import kante.v1.Coord
import kante.v1.HopWay
import kante.v1.Line
import kante.v1.LiveInfo
import kante.v1.LiveState
import kante.v1.Mode
import kante.v1.Place
import kante.v1.Trip
import kante.v1.Vehicle
import kotlin.coroutines.CoroutineContext
import kotlin.math.cos
import kotlin.math.roundToInt
import kotlinx.coroutines.CoroutineDispatcher

/** Vehicle tests share a flat projection centred on Bern HB and the same hop encoding. */
internal object MapTestFixtures {
    val originLat = 46.9488
    val originLon = 7.4391
    val ky = METRES_PER_DEG
    val kx = METRES_PER_DEG * cos(Math.toRadians(originLat))

    val tram9Line: Line =
        Line.newBuilder().setMode(Mode.MODE_TRAM).setCategory("T").setName("9").setOperator("BERNMOBIL").build()

    fun atMetres(eastM: Double, northM: Double): Coord = coord(originLat + northM / ky, originLon + eastM / kx)

    fun encodeHopPath(vararg points: Coord): String {
        val sb = StringBuilder()
        var prevLat = 0
        var prevLon = 0
        fun writeVarint(delta: Int) {
            var v = (delta shl 1) xor (delta shr 31)
            while (v >= 0x20) {
                sb.append(((0x20 or (v and 0x1f)) + 63).toChar())
                v = v ushr 5
            }
            sb.append((v + 63).toChar())
        }
        for (p in points) {
            val lat5 = (p.lat * 100_000.0).roundToInt()
            val lon5 = (p.lon * 100_000.0).roundToInt()
            writeVarint(lat5 - prevLat)
            writeVarint(lon5 - prevLon)
            prevLat = lat5
            prevLon = lon5
        }
        return sb.toString()
    }

    fun hopWay(vararg points: Coord): HopWay = HopWay.newBuilder().setPath(encodeHopPath(*points)).build()

    fun pointVehicle(
        id: String,
        eastM: Double,
        northM: Double,
        headsign: String = "Wabern",
    ): Vehicle =
        Vehicle.newBuilder()
            .setTripId(id)
            .setServiceDate("2026-12-17")
            .setLine(tram9Line)
            .setHeadsign(headsign)
            .setPoint(atMetres(eastM, northM))
            .setHeading(90f)
            .setLive(LiveState.LIVE_STATE_OBSERVED)
            .setLiveInfo(LiveInfo.newBuilder().setState(LiveState.LIVE_STATE_OBSERVED))
            .build()

    fun planarProjector(
        pxPerMetre: Float,
        centerLat: Double = originLat,
        centerLon: Double = originLon,
        cx: Float = 320f,
        cy: Float = 320f,
    ): (DoubleArray, DoubleArray) -> Unit = { coords, out ->
        for (i in coords.indices step 2) {
            val eastM = (coords[i + 1] - centerLon) * kx
            val northM = (coords[i] - centerLat) * ky
            out[i] = cx + eastM * pxPerMetre
            out[i + 1] = cy - northM * pxPerMetre
        }
    }

    fun frameFor(
        vehicles: List<Vehicle> = emptyList(),
        vehicleTime: Int? = null,
        dark: Boolean = false,
        satellite: Boolean = false,
        userLocation: Coord? = null,
        heading: Float? = null,
        accuracy: Float? = null,
        follow: FollowState? = null,
        camera: MapCamera? = null,
        topInset: Dp = 0.dp,
        bottomInset: Dp = 0.dp,
        covered: Boolean = false,
        trip: Trip? = null,
        places: List<Place> = emptyList(),
        selectedPlace: Place? = null,
        searchPins: Boolean = false,
        hiking: Boolean = false,
        reducedMotion: Boolean = false,
        onVehicle: (Vehicle) -> Unit = {},
    ): MapFrame =
        MapFrame(
            covered = covered,
            dark = dark,
            satellite = satellite,
            origin = null,
            destination = null,
            route = RouteInput(null, trip, dark, null, SignText()),
            userLocation = userLocation,
            heading = heading,
            vehicles = vehicles,
            places = places,
            selectedPlace = selectedPlace,
            platform = null,
            camera = camera,
            topInset = topInset,
            bottomInset = bottomInset,
            trails = emptyList(),
            vehicleTime = vehicleTime,
            rotateGestures = true,
            buildings = false,
            hiking = hiking,
            stations3d = false,
            relief = false,
            accuracy = accuracy,
            error = "",
            onTap = {},
            onPlace = {},
            onVehicle = onVehicle,
            onViewport = { _, _ -> },
            onGesture = {},
            onFailure = {},
            onLongPress = {},
            onMapReady = {},
            onCameraChanged = { _, _, _, _ -> },
            onPlatform = { _, _ -> },
            onPinMove = null,
            onStationCredits = {},
            explorer = null,
            overlay = null,
            follow = follow,
            reducedMotion = reducedMotion,
            searchPins = searchPins,
        )
}

internal class ControlledWorkDispatcher : CoroutineDispatcher() {
    val tasks = ArrayDeque<Runnable>()
    var dispatched = 0
        private set

    override fun dispatch(context: CoroutineContext, block: Runnable) {
        dispatched++
        tasks.addLast(block)
    }

    fun drain() {
        while (tasks.isNotEmpty()) {
            tasks.removeFirst().run()
        }
    }
}
