package app.omniroute.santiago.map

import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.rendering.MarkerAtlas
import app.omniroute.santiago.rendering.MarkerBatch
import app.omniroute.santiago.rendering.MarkerCamera
import app.omniroute.santiago.rendering.MarkerPen
import app.omniroute.santiago.rendering.markerFrame
import java.io.File
import java.lang.management.ManagementFactory
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.security.MessageDigest
import kante.v1.BBox
import kante.v1.Coord
import kante.v1.HopWay
import kante.v1.Line
import kante.v1.LiveInfo
import kante.v1.LiveState
import kante.v1.Mode
import kante.v1.Motion
import kante.v1.Onward
import kante.v1.Vehicle
import kotlin.math.cos
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.sin
import org.junit.Assert.assertEquals
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

internal object VehicleBenchFixture {
    const val ORIGIN_LAT = 46.9488
    const val ORIGIN_LON = 7.4391
    const val DENSITY = 3.0f
    const val VIEW_W_DP = 412.0
    const val VIEW_H_DP = 915.0
    const val BASE_ENGINE_TIME = 1_000
    const val BASE_NOW_MS = 100_000L

    private val KY = METRES_PER_DEG
    private val KX = METRES_PER_DEG * cos(Math.toRadians(ORIGIN_LAT))

    fun atMetres(eastM: Double, northM: Double): Coord = coord(ORIGIN_LAT + northM / KY, ORIGIN_LON + eastM / KX)

    fun pxPerMetre(zoom: Double, density: Float = DENSITY): Float =
        (density * 2.0.pow(zoom) / 78271.51696 / cos(Math.toRadians(ORIGIN_LAT)).coerceAtLeast(0.1)).toFloat()

    /** Visible geographic bounds for a phone-sized viewport centered at Bern HB at [zoom]. */
    fun visibleBounds(zoom: Double): BBox {
        val metresPerDp = 78271.51696 * cos(Math.toRadians(ORIGIN_LAT)) / 2.0.pow(zoom)
        val halfEast = VIEW_W_DP * 0.5 * metresPerDp
        val halfNorth = VIEW_H_DP * 0.5 * metresPerDp
        return BBox.newBuilder()
            .setSouthWest(atMetres(-halfEast, -halfNorth))
            .setNorthEast(atMetres(halfEast, halfNorth))
            .build()
    }

    private fun encodeHopPath(points: List<Coord>): String {
        val sb = StringBuilder(points.size * 6)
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

    private fun curvedPoints(
        cx: Double,
        cy: Double,
        headingRad: Double,
        lengthM: Double,
        curveAmpM: Double,
        segments: Int,
    ): List<Coord> {
        val ux = cos(headingRad)
        val uy = sin(headingRad)
        val nx = -uy
        val ny = ux
        val pts = ArrayList<Coord>(segments + 1)
        for (s in 0..segments) {
            val t = s.toDouble() / segments
            val along = (t - 0.5) * lengthM
            val across = sin(t * Math.PI) * curveAmpM
            pts.add(atMetres(cx + ux * along + nx * across, cy + uy * along + ny * across))
        }
        return pts
    }

    private fun hopWay(points: List<Coord>, lenM: Float, accel: Float, brake: Float, cruise: Float): HopWay =
        HopWay.newBuilder()
            .setPath(encodeHopPath(points))
            .setMotion(Motion.newBuilder().setLenM(lenM).setAccel(accel).setBrake(brake).setCruise(cruise))
            .build()

    private val lineSpecs =
        arrayOf(
            Line.newBuilder().setMode(Mode.MODE_TRAM).setCategory("T").setName("9").setOperator("BERNMOBIL").build(),
            Line.newBuilder().setMode(Mode.MODE_TRAM).setCategory("T").setName("6").setOperator("BERNMOBIL").build(),
            Line.newBuilder().setMode(Mode.MODE_TRAM).setCategory("T").setName("7").setOperator("BERNMOBIL").build(),
            Line.newBuilder().setMode(Mode.MODE_RAIL).setCategory("IC").setName("IC61").setOperator("SBB").build(),
            Line.newBuilder().setMode(Mode.MODE_RAIL).setCategory("S").setName("S1").setOperator("BLS").build(),
            Line.newBuilder().setMode(Mode.MODE_RAIL).setCategory("IR").setName("IR15").setOperator("SBB").build(),
            Line.newBuilder().setMode(Mode.MODE_BUS).setCategory("B").setName("10").setOperator("BERNMOBIL").build(),
            Line.newBuilder().setMode(Mode.MODE_BUS).setCategory("B").setName("12").setOperator("BERNMOBIL").build(),
            Line.newBuilder().setMode(Mode.MODE_BUS).setCategory("B").setName("101").setOperator("PostAuto").build(),
        )

    private val headsigns =
        arrayOf(
            "Wabern",
            "Bern Bahnhof",
            "Bümpliz",
            "Ostring",
            "Fischermätteli",
            "Basel SBB",
            "Zürich HB",
            "Thun",
            "Köniz Schliern",
            "Ostermundigen",
        )

    /** Deterministic fleet of [count] vehicles mixing trams, multi-car trains, buses, standing, queued & off-screen. */
    fun buildMotions(count: Int): List<VehicleMotion> {
        val out = ArrayList<VehicleMotion>(count)
        // Deterministic LCG so golden hashes are stable across JVM runs.
        var seed = 0x5EED_CAFE_1234L xor count.toLong()
        fun nextDouble(): Double {
            seed = seed * 6364136223846793005L + 1442695040888963407L
            return ((seed ushr 11) and ((1L shl 53) - 1)).toDouble() / (1L shl 53).toDouble()
        }

        // First two vehicles form a tram queue at Bern HB platform (0, 0).
        val hubStop = atMetres(0.0, 0.0)
        val hubPrev = atMetres(-300.0, 0.0)
        val hubNext = atMetres(300.0, 0.0)
        for (q in 0 until minOf(2, count)) {
            val v =
                Vehicle.newBuilder()
                    .setTripId("queue-$q")
                    .setServiceDate("2026-12-22")
                    .setLine(lineSpecs[q])
                    .setHeadsign(headsigns[q])
                    .setFrom(hubStop)
                    .setTo(hubStop)
                    .setPoint(hubStop)
                    .setDep(BASE_ENGINE_TIME + 20 + q * 35)
                    .setNextSeq(4)
                    .setBehind(hopWay(curvedPoints(-150.0, 0.0, 0.0, 300.0, 0.0, 6), 300f, 1.2f, 1.2f, 10f))
                    .setOnward(
                        Onward.newBuilder()
                            .setNextSeq(5)
                            .setTo(hubNext)
                            .setDep(BASE_ENGINE_TIME + 20 + q * 35)
                            .setArr(BASE_ENGINE_TIME + 80 + q * 35)
                            .setWay(hopWay(curvedPoints(150.0, 0.0, 0.0, 300.0, 0.0, 6), 300f, 1.2f, 1.2f, 10f)),
                    )
                    .setLive(LiveState.LIVE_STATE_OBSERVED)
                    .setLiveInfo(LiveInfo.newBuilder().setState(LiveState.LIVE_STATE_OBSERVED))
                    .build()
            out.add(VehicleMotion(v, engineTime = BASE_ENGINE_TIME, selected = (q == 0), receivedAt = BASE_NOW_MS))
        }

        for (i in out.size until count) {
            val line = lineSpecs[i % lineSpecs.size]
            val headsign = headsigns[i % headsigns.size]
            val standing = (i % 5 == 0)
            // Spread: 45% central (~350 m), 35% mid (~1100 m), 20% far off-screen (~2500-4500 m).
            val bucket = i % 20
            val radiusM =
                when {
                    bucket < 9 -> 40.0 + nextDouble() * 310.0
                    bucket < 16 -> 450.0 + nextDouble() * 750.0
                    else -> 2500.0 + nextDouble() * 2000.0
                }
            val angle = nextDouble() * Math.PI * 2.0
            val cx = cos(angle) * radiusM
            val cy = sin(angle) * radiusM
            val headingRad = nextDouble() * Math.PI * 2.0
            val hopLenM = if (line.mode == Mode.MODE_RAIL) 800.0 else 360.0
            val curveM = (nextDouble() - 0.5) * 18.0
            val pts = curvedPoints(cx, cy, headingRad, hopLenM, curveM, segments = 10)
            val from = pts.first()
            val to = pts.last()
            val cruise =
                when (line.mode) {
                    Mode.MODE_RAIL -> 22f
                    Mode.MODE_TRAM -> 11f
                    else -> 12f
                }
            val duration = (hopLenM / (cruise * 0.78)).roundToInt().coerceAtLeast(30)
            val frac = (0.1 + nextDouble() * 0.8).toFloat()
            val dep = BASE_ENGINE_TIME - (duration * frac).roundToInt()
            val arr = dep + duration

            val vb =
                Vehicle.newBuilder()
                    .setTripId("v-$i")
                    .setServiceDate("2026-12-22")
                    .setLine(line)
                    .setHeadsign(headsign)
                    .setHeading(((Math.toDegrees(headingRad) % 360.0) + 360.0).toFloat() % 360f)
                    .setLive(LiveState.LIVE_STATE_OBSERVED)
                    .setLiveInfo(LiveInfo.newBuilder().setState(LiveState.LIVE_STATE_OBSERVED))

            if (standing) {
                val mid = pts[pts.size / 2]
                val nextPts =
                    curvedPoints(
                        cx + cos(headingRad) * (hopLenM * 0.5),
                        cy + sin(headingRad) * (hopLenM * 0.5),
                        headingRad,
                        hopLenM,
                        0.0,
                        segments = 6,
                    )
                vb.setFrom(mid)
                    .setTo(mid)
                    .setPoint(mid)
                    .setDep(BASE_ENGINE_TIME + 15 + (i % 45))
                    .setArr(BASE_ENGINE_TIME + 15 + (i % 45))
                    .setNextSeq(3)
                    .setBehind(hopWay(pts.subList(0, pts.size / 2 + 1), (hopLenM * 0.5).toFloat(), 1.1f, 1.2f, cruise))
                    .setOnward(
                        Onward.newBuilder()
                            .setNextSeq(4)
                            .setTo(nextPts.last())
                            .setDep(BASE_ENGINE_TIME + 15 + (i % 45))
                            .setArr(BASE_ENGINE_TIME + 15 + (i % 45) + duration)
                            .setWay(hopWay(nextPts, hopLenM.toFloat(), 1.1f, 1.2f, cruise)),
                    )
            } else {
                vb.setFrom(from)
                    .setTo(to)
                    .setDep(dep)
                    .setArr(arr)
                    .setFrac(frac)
                    .setNextSeq(3)
                    .setWay(hopWay(pts, hopLenM.toFloat(), 1.1f, 1.2f, cruise))
            }
            out.add(VehicleMotion(vb.build(), engineTime = BASE_ENGINE_TIME, receivedAt = BASE_NOW_MS))
        }
        return out
    }

    /** Pre-warmed realistic `MarkerAtlas` + lambda wrapper matching `MapMarkers.vehicleSprites`. */
    class WarmSprites(val atlas: MarkerAtlas = MarkerAtlas(1024)) : VehicleSprites {
        private var nextSlot = 0
        private val dummy = android.graphics.Bitmap.createBitmap(1, 1, android.graphics.Bitmap.Config.ARGB_8888)

        private fun slot(key: Any): Int {
            val existing = atlas.peek(key)
            if (existing >= 0) return existing
            return atlas.slot(key) {
                nextSlot++
                Triple(dummy, 36f, 26f)
            }
        }

        fun makeTable(): MarkerAtlas.Table = atlas.table

        override fun badge(key: VehicleBadgeKey): Int = slot(key)

        override fun headsign(key: VehicleHeadsignKey): Int = slot(key)

        override fun sector(key: VehicleSectorKey): Int = slot(key)
    }

    /** SHA-256 hex digest of every float/int field in [scene]. */
    fun hashScene(scene: MarkerScene): String {
        val md = MessageDigest.getInstance("SHA-256")
        val buf = ByteBuffer.allocate(8192).order(ByteOrder.LITTLE_ENDIAN)
        fun flush() {
            buf.flip()
            md.update(buf)
            buf.clear()
        }
        fun putInt(v: Int) {
            if (buf.remaining() < 4) flush()
            buf.putInt(v)
        }
        fun putFloat(v: Float) = putInt(v.toRawBits())
        fun putDouble(v: Double) {
            if (buf.remaining() < 8) flush()
            buf.putDouble(v)
        }
        putInt(scene.atlasGeneration)
        putInt(if (scene.dark) 1 else 0)
        putDouble(scene.originX)
        putDouble(scene.originY)
        putInt(scene.cars)
        for (c in 0 until scene.cars) {
            val i = c * MarkerScene.CAR_I
            val n = scene.carI[i]
            putInt(n)
            putInt(scene.carI[i + 1])
            putInt(scene.carI[i + 2])
            putInt(scene.carI[i + 3])
            val f = c * MarkerScene.CAR_F
            for (k in 0 until 2 * n) putFloat(scene.carF[f + k])
            for (k in 16 until MarkerScene.CAR_F) putFloat(scene.carF[f + k])
        }
        putInt(scene.bellows)
        for (k in 0 until scene.bellows * MarkerScene.BELLOWS_F) putFloat(scene.bellowsF[k])
        putInt(scene.discs)
        for (k in 0 until scene.discs * MarkerScene.DISC_F) putFloat(scene.discF[k])
        for (k in 0 until scene.discs * MarkerScene.DISC_I) putInt(scene.discI[k])
        putInt(scene.focuses)
        for (k in 0 until scene.focuses * MarkerScene.FOCUS_F) putFloat(scene.focusF[k])
        for (k in 0 until scene.focuses) putInt(scene.focusI[k])
        putInt(scene.sectors)
        for (k in 0 until scene.sectors * MarkerScene.SECTOR_F) putFloat(scene.sectorF[k])
        for (k in 0 until scene.sectors) putInt(scene.sectorI[k])
        putInt(scene.badges)
        for (k in 0 until scene.badges * MarkerScene.BADGE_F) putFloat(scene.badgeF[k])
        for (k in 0 until scene.badges * MarkerScene.BADGE_I) putInt(scene.badgeI[k])
        flush()
        return md.digest().joinToString("") { "%02x".format(it) }
    }

    /** SHA-256 hex digest of every int in [batch] (`0 until count * STRIDE`). */
    fun hashBatch(batch: MarkerBatch): String {
        val md = MessageDigest.getInstance("SHA-256")
        val buf = ByteBuffer.allocate(8192).order(ByteOrder.LITTLE_ENDIAN)
        buf.putInt(batch.count)
        val total = batch.count * MarkerBatch.STRIDE
        val data = batch.data
        for (i in 0 until total) {
            if (buf.remaining() < 4) {
                buf.flip()
                md.update(buf)
                buf.clear()
            }
            buf.putInt(data[i])
        }
        buf.flip()
        md.update(buf)
        return md.digest().joinToString("") { "%02x".format(it) }
    }

    fun hashStep(step: VehicleStep): String =
        "${step.hasVisibleVehicles},${step.hasAnyActiveVehicles},${step.hasVisibleMoving}," +
            "${"%.6f".format(step.maxVisibleSpeedMps)},${step.nextStaticEventMs}"
}

/**
 * Opt-in JVM microbenchmark for live-vehicle `step`, `fingerprint`, and `paint` (flat and tilted). Excluded from the
 * normal test run; run with `-Dsantiago.bench.vehicles=true`.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], manifest = Config.NONE)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class VehicleStepBenchmarkTest {
    @get:Rule val rules = SharedRules.use()

    private val threadMx = ManagementFactory.getThreadMXBean() as com.sun.management.ThreadMXBean
    private val tid = Thread.currentThread().id

    private fun measure(warmup: Int, iters: Int, block: () -> Unit): Pair<Double, Double> {
        repeat(warmup) { block() }
        val trials = 5
        val chunk = maxOf(1, iters / trials)
        var bestUs = Double.POSITIVE_INFINITY
        var bestBytes = Double.POSITIVE_INFINITY
        repeat(trials) {
            val alloc0 = threadMx.getThreadAllocatedBytes(tid)
            val t0 = System.nanoTime()
            repeat(chunk) { block() }
            val dtNs = System.nanoTime() - t0
            val alloc = threadMx.getThreadAllocatedBytes(tid) - alloc0
            val us = dtNs / 1000.0 / chunk
            val bytes = alloc.toDouble() / chunk
            if (us < bestUs) bestUs = us
            if (bytes < bestBytes) bestBytes = bytes
        }
        return bestUs to bestBytes
    }

    @Test
    fun benchmarkAndDumpGoldens() {
        val enabled =
            java.lang.Boolean.getBoolean("santiago.bench.vehicles") || System.getenv("SANTIAGO_BENCH_VEHICLES") == "1"
        assumeTrue("Skipped unless -Dsantiago.bench.vehicles=true or SANTIAGO_BENCH_VEHICLES=1", enabled)
        val sizes = intArrayOf(60, 150, 300)
        val zooms = doubleArrayOf(14.0, 16.0, 17.5)
        val dumpGolden =
            java.lang.Boolean.getBoolean("santiago.bench.golden") || System.getenv("SANTIAGO_BENCH_GOLDEN") == "1"
        val report = StringBuilder()
        val goldens = StringBuilder()
        fun emit(line: String) {
            println(line)
            report.appendLine(line)
        }

        // Real-style MarkerAtlas wrapper with lambda matching MapMarkers.vehicleSprites.
        emit("=== VEHICLE STEP & PAINT BENCHMARK (warm, us/op, bytes/op) ===")
        for (size in sizes) {
            val motions = VehicleBenchFixture.buildMotions(size)
            for (zoom in zooms) {
                val layout = FleetLayout()
                val drawing = VehicleDrawing(motions, VehicleBenchFixture.BASE_NOW_MS, layout)
                val sprites = VehicleBenchFixture.WarmSprites()
                val scene = MarkerScene()
                val bounds = VehicleBenchFixture.visibleBounds(zoom)
                val pxPerM = VehicleBenchFixture.pxPerMetre(zoom)

                // Prime layout & sprite table once (simulates steady-state live fleet).
                var nowMs = VehicleBenchFixture.BASE_NOW_MS
                var engineNowS = VehicleBenchFixture.BASE_ENGINE_TIME.toDouble()
                scene.begin(
                    VehicleBenchFixture.ORIGIN_LON,
                    VehicleBenchFixture.ORIGIN_LAT,
                    dark = false,
                    atlasGeneration = 0,
                )
                drawing.step(
                    scene,
                    sprites,
                    bounds,
                    zoom,
                    pxPerM,
                    VehicleBenchFixture.DENSITY,
                    dark = false,
                    tunnels = null,
                    nowMs = nowMs,
                    engineNowS = engineNowS,
                )
                val table = sprites.makeTable()

                val stepIters = if (size == 300) 200 else 400
                val paintIters = if (size == 300) 200 else 400

                var lastStep: VehicleStep? = null
                val (stepUs, stepBytes) =
                    measure(warmup = 80, iters = stepIters) {
                        nowMs += 33L
                        engineNowS += 0.033
                        scene.begin(
                            VehicleBenchFixture.ORIGIN_LON,
                            VehicleBenchFixture.ORIGIN_LAT,
                            dark = false,
                            atlasGeneration = 0,
                        )
                        lastStep =
                            drawing.step(
                                scene,
                                sprites,
                                bounds,
                                zoom,
                                pxPerM,
                                VehicleBenchFixture.DENSITY,
                                dark = false,
                                tunnels = null,
                                nowMs = nowMs,
                                engineNowS = engineNowS,
                            )
                    }

                // Fingerprint benchmark on the exact steady-state scene.
                var fpSink = 0L
                val (fpUs, fpBytes) =
                    measure(warmup = 100, iters = 1000) {
                        fpSink = fpSink xor scene.fingerprint()
                    }

                // Paint flat (pitch=0) and raised (pitch=45).
                val camFlat =
                    MarkerCamera().apply {
                        set(
                            markerFrame(
                                zoom,
                                VehicleBenchFixture.ORIGIN_LON,
                                VehicleBenchFixture.ORIGIN_LAT,
                                VehicleBenchFixture.VIEW_W_DP,
                                VehicleBenchFixture.VIEW_H_DP,
                            ),
                        )
                        ratio = VehicleBenchFixture.DENSITY.toDouble()
                    }
                val batchFlat = MarkerBatch()
                val penFlat = MarkerPen(camFlat, batchFlat)
                val (paintFlatUs, paintFlatBytes) =
                    measure(warmup = 80, iters = paintIters) {
                        batchFlat.clear()
                        scene.paint(penFlat, sprites.atlas, table)
                    }

                val camTilt =
                    MarkerCamera().apply {
                        set(
                            markerFrame(
                                zoom,
                                VehicleBenchFixture.ORIGIN_LON,
                                VehicleBenchFixture.ORIGIN_LAT,
                                VehicleBenchFixture.VIEW_W_DP,
                                VehicleBenchFixture.VIEW_H_DP,
                                pitch = 45.0,
                                lift = 2.0,
                            ),
                        )
                        ratio = VehicleBenchFixture.DENSITY.toDouble()
                    }
                val batchTilt = MarkerBatch()
                val penTilt = MarkerPen(camTilt, batchTilt)
                val (paintTiltUs, paintTiltBytes) =
                    measure(warmup = 80, iters = paintIters) {
                        batchTilt.clear()
                        scene.paint(penTilt, sprites.atlas, table)
                    }

                emit(
                    ("size=%3d z=%4.1f cars=%3d bel=%3d bdg=%3d verts=%5d/%5d | " +
                            "step=%7.1f us %7.0f B | fp=%5.1f us %4.0f B | " +
                            "paint0=%7.1f us %6.0f B | paint45=%7.1f us %6.0f B")
                        .format(
                            size,
                            zoom,
                            scene.cars,
                            scene.bellows,
                            scene.badges,
                            batchFlat.count,
                            batchTilt.count,
                            stepUs,
                            stepBytes,
                            fpUs,
                            fpBytes,
                            paintFlatUs,
                            paintFlatBytes,
                            paintTiltUs,
                            paintTiltBytes,
                        ),
                )
                assertEquals(true, lastStep?.hasVisibleVehicles)

                if (dumpGolden) {
                    // Single deterministic step at t = BASE + 1000 ms on a fresh layout.
                    val gLayout = FleetLayout()
                    val gDrawing = VehicleDrawing(motions, VehicleBenchFixture.BASE_NOW_MS, gLayout)
                    val gSprites = VehicleBenchFixture.WarmSprites()
                    val gScene = MarkerScene()
                    gScene.begin(
                        VehicleBenchFixture.ORIGIN_LON,
                        VehicleBenchFixture.ORIGIN_LAT,
                        dark = false,
                        atlasGeneration = 0,
                    )
                    val gStep =
                        gDrawing.step(
                            gScene,
                            gSprites,
                            bounds,
                            zoom,
                            pxPerM,
                            VehicleBenchFixture.DENSITY,
                            dark = false,
                            tunnels = null,
                            nowMs = VehicleBenchFixture.BASE_NOW_MS + 1000L,
                            engineNowS = VehicleBenchFixture.BASE_ENGINE_TIME + 1.0,
                        )
                    val gTable = gSprites.makeTable()
                    batchFlat.clear()
                    gScene.paint(penFlat, gSprites.atlas, gTable)
                    batchTilt.clear()
                    gScene.paint(penTilt, gSprites.atlas, gTable)
                    val gLine =
                        "GOLDEN size=$size zoom=$zoom step=[${VehicleBenchFixture.hashStep(gStep)}] " +
                            "scene=${VehicleBenchFixture.hashScene(gScene)} " +
                            "flat=${VehicleBenchFixture.hashBatch(batchFlat)} " +
                            "tilt=${VehicleBenchFixture.hashBatch(batchTilt)}"
                    emit(gLine)
                    goldens.appendLine(gLine)
                }
            }
        }
        val reportDir = File("build/reports")
        reportDir.mkdirs()
        File(reportDir, "vehicle-bench.txt").writeText(report.toString())
        if (dumpGolden) {
            File(reportDir, "vehicle-golden.txt").writeText(goldens.toString())
        }
    }
}
