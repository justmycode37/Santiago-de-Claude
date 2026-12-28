package app.omniroute.santiago.terrain

import app.omniroute.santiago.bridges.BridgeFrame
import app.omniroute.santiago.bridges.BridgeGround
import app.omniroute.santiago.bridges.BridgeMesh
import app.omniroute.santiago.bridges.BridgeScene
import app.omniroute.santiago.bridges.BridgeSource
import app.omniroute.santiago.bridges.DeckIndex
import kotlin.math.abs
import kotlin.math.round
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch

/** Fixed spatial buckets keep a pan, a pinch or a stream of elevation tiles from remeshing every frame. */
internal data class BridgeWindow(
    val x: Double,
    val y: Double,
    val radius: Double,
    val demZoom: Int,
    val demVersion: Int,
    val compact: Boolean,
) {
    fun overlaps(other: BridgeWindow) = abs(x - other.x) < radius && abs(y - other.y) < radius

    companion object {
        fun forView(cam: TerrainCamera, demZoom: Int, demVersion: Int, compact: Boolean): BridgeWindow? {
            if (cam.pitchDeg <= 3.0 || cam.zoom < 13.5) return null
            val radius =
                when {
                    cam.zoom < 14.5 -> 4900.0
                    cam.zoom < 15.5 -> 3000.0
                    cam.zoom < 16.5 -> 1600.0
                    else -> 920.0
                } * if (compact) 0.7 else 1.0
            val step = radius * 0.4
            return BridgeWindow(
                round(cam.targetX / step) * step,
                round(cam.targetY / step) * step,
                radius,
                demZoom,
                demVersion,
                compact,
            )
        }
    }
}

/**
 * One buffer for all decks and piers, another for trusses and cables. The mesh already supplies absolute world z
 * including Mercator scale. A zero lift keeps deck ends fixed to the ground.
 */
internal fun bridgeSolids(meshes: List<BridgeMesh>, version: Int): List<TerrainSolid> {
    val faces = FloatArray(meshes.sumOf { it.triangleVertices } * BuildingMesh.STRIDE)
    val wires = FloatArray(meshes.sumOf { it.lineVertices } * BuildingMesh.STRIDE)
    var f = 0
    var w = 0
    for (mesh in meshes) {
        val t = mesh.triangles
        for (i in t.indices step 6) {
            val sun = (-0.45f * t[i + 3] + 0.55f * t[i + 4] + 0.70f * t[i + 5]).coerceIn(0f, 1f)
            faces[f++] = t[i]
            faces[f++] = t[i + 1]
            faces[f++] = t[i + 2]
            faces[f++] = 0f
            faces[f++] = 0.50f + 0.4f * sun
        }
        val line = mesh.lines
        for (i in line.indices step 3) {
            wires[w++] = line[i]
            wires[w++] = line[i + 1]
            wires[w++] = line[i + 2]
            wires[w++] = 0f
            wires[w++] = 0.42f
        }
    }
    return buildList {
        if (f > 0) add(TerrainSolid(faces, version))
        if (w > 0) add(TerrainSolid(wires, version, lines = true))
    }
}

/** Only reads the bundled swissTLM3D bridge tiles. The renderer never waits on disk or meshing. */
internal class BridgeLayer(
    private val scope: CoroutineScope,
    source: BridgeSource,
    private val frame: WorldFrame,
    private val ground: (x: Double, y: Double, zoom: Int) -> Double?,
    private val requestRender: () -> Unit,
) {
    private val builder = BridgeScene(source)
    private val bridgeFrame =
        object : BridgeFrame {
            override fun x(lon: Double) = frame.x(lon)

            override fun y(lat: Double) = frame.y(lat)

            override fun stretch(lat: Double) = Mercator.stretch(lat)
        }
    private var wanted: BridgeWindow? = null
    private var current: BridgeWindow? = null
    private var job: Job? = null
    private var revision = 0
    private var solids: List<TerrainSolid> = emptyList()
    @Volatile
    var decks: DeckIndex? = null
        private set

    @Synchronized
    fun want(camera: TerrainCamera, demZoom: Int, demVersion: Int, compact: Boolean): List<TerrainSolid> {
        val window = BridgeWindow.forView(camera, demZoom, demVersion, compact)
        if (window == wanted) return solids
        job?.cancel()
        val version = ++revision
        wanted = window
        if (window == null || current?.overlaps(window) != true || (compact && current?.compact == false)) {
            solids = emptyList()
            decks = null
            current = null
        }
        if (window == null || current == window) return solids
        job =
            scope.launch(Dispatchers.Default) {
                delay(125)
                val x = window.x
                val y = window.y
                val r = window.radius
                var index: DeckIndex? = null
                val meshes =
                    try {
                        builder.meshes(
                            frame.lon(x - r),
                            frame.lat(y - r),
                            frame.lon(x + r),
                            frame.lat(y + r),
                            BridgeGround { lon, lat -> ground(frame.x(lon), frame.y(lat), demZoom) },
                            bridgeFrame,
                            nearLon = frame.lon(x),
                            nearLat = frame.lat(y),
                            maxBridges = if (compact) 100 else 300,
                            maxBytes = if (compact) 768L * 1024 else 3L * 1024 * 1024,
                            onDeckIndex = { index = it },
                        )
                    } catch (cancelled: CancellationException) {
                        throw cancelled
                    } catch (_: Exception) {
                        // A local tile failure must never take the map with it.
                        emptyList()
                    }
                ensureActive()
                val prepared = bridgeSolids(meshes, version)
                synchronized(this@BridgeLayer) {
                    if (revision != version) return@launch
                    current = window
                    solids = prepared
                    decks = index
                }
                requestRender()
            }
        return solids
    }
}
