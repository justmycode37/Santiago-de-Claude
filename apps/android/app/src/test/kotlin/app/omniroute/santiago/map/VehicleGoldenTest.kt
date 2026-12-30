package app.omniroute.santiago.map

import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.rendering.MarkerBatch
import app.omniroute.santiago.rendering.MarkerCamera
import app.omniroute.santiago.rendering.MarkerPen
import app.omniroute.santiago.rendering.markerFrame
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * Bit-exact golden check for [VehicleDrawing.step], [MarkerScene], and [MarkerBatch] (flat and tilted) across the
 * benchmark fleets (60, 150, 300 vehicles at zoom 14, 16, 17.5). Generated from base commit `b8755730d` via
 * `VehicleStepBenchmarkTest` with `SANTIAGO_BENCH_GOLDEN=1`.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], manifest = Config.NONE)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class VehicleGoldenTest {
    @get:Rule val rules = SharedRules.use()

    private data class Case(
        val size: Int,
        val zoom: Double,
        val step: String,
        val scene: String,
        val flat: String,
        val tilt: String,
    )

    private val cases =
        listOf(
            Case(
                60,
                14.0,
                "true,true,true,41.453751,14000",
                "a05a1068ec4732c85c0e4d5352dc1f96fc7b552b396c3530acf6b6870ed9519f",
                "c2ae44d08d1bc8e7da67d2c88ecb663930cb3416d0f9499568ddfbd894b4e904",
                "c2ae44d08d1bc8e7da67d2c88ecb663930cb3416d0f9499568ddfbd894b4e904",
            ),
            Case(
                60,
                16.0,
                "true,true,true,41.453751,14000",
                "4857cef1c554dde07a8cf24ca5c15bf10af72bca319dd8d8ab305d83b8c4015f",
                "fd6ef9a89eec863c5a864d45f8e43a5d218c63701dbdf65af9c803e159323f9a",
                "8e3c3821b0d0349e8eae5930ae0df155ae0bf49565ad9293bc437c205154eba8",
            ),
            Case(
                60,
                17.5,
                "true,true,true,22.000000,14000",
                "bfdc088d403604f60d0180a2a730f3318f1f317c849659fd5046e1304994f8d3",
                "7eb8f0d01e6e3237c8a4b34619064a2ed53b54f45fa2a395a59a8da760bec6e9",
                "26d65bc031386a0d4083bc7ea651647c6e6c1d49c28dc0e7a14a4f6aadbd6af6",
            ),
            Case(
                150,
                14.0,
                "true,true,true,209.648300,14000",
                "2ba6c9356ab94b723515b8d143fd5f9926c65f26256036190326b0bd9e3fc8b0",
                "be1f7a1d97746fb7d21455453111fed5bbf03a455be540882295abc384d1d68d",
                "be1f7a1d97746fb7d21455453111fed5bbf03a455be540882295abc384d1d68d",
            ),
            Case(
                150,
                16.0,
                "true,true,true,209.648300,14000",
                "274d8d055f5b6fe4c5a6db0b40dc7f27b66549b3f3accaf061c3070be00b37b4",
                "eae9b10a0f716a2b9dc0b72dad5c1448371ab1ff5dc7cd33b428b466a9a70b48",
                "b487ab3057afdcefb99d66db523c45856a6c55441305a1a3497a5cf082579334",
            ),
            Case(
                150,
                17.5,
                "true,true,true,209.648300,14000",
                "1ac5ac671fe1340b19f96871599380ea081d2d7ab7ee2ce5d6597aa3c3d95ade",
                "838c99e4491a31b7ebc7f44952ae1ea1063d056f7b9424cdd195c67a682089e3",
                "3ab393b6cc07729601b8ecc58823bfa0a4f253187bea6a46e98ce0b005b0ff74",
            ),
            Case(
                300,
                14.0,
                "true,true,true,41.451382,14000",
                "71fa110cdcb9b7a17cc424ba31510695c959adea1dcb29632df7b7bd1025b29d",
                "c42412bcee655cca5d7e2883e9e6937ecae9d1077a2c0562100afd2371924bb0",
                "c42412bcee655cca5d7e2883e9e6937ecae9d1077a2c0562100afd2371924bb0",
            ),
            Case(
                300,
                16.0,
                "true,true,true,41.451382,14000",
                "236905cb13556036c80c37960d23d94dbcf184b0f1db0c6a747e68179324b4b5",
                "613b8a80193a7b6f292a9da8432f8917b6fef9dd70435ad41ec23a117a005fd4",
                "8a57cf1442aaf07ec47b5c39df6cee1082901925e7b337b2052b3e30e65f3d38",
            ),
            Case(
                300,
                17.5,
                "true,true,true,41.451382,14000",
                "73f94abcad7b9346bdba70d3b1dddf4bcb834459023c787bbf66f05383a51854",
                "1f83e3480c8dc71124567eb9a2ba25e40f4126e2f27c6fa96449c295e3640aa2",
                "7cc2dc72b597aec433ad1abf701d0022608ccd153c3127ce3ed1a5658db34fa4",
            ),
        )

    @Test
    fun benchmarkFleetsProduceBitExactSceneAndBatch() {
        val motionsBySize = HashMap<Int, List<VehicleMotion>>()
        val batchFlat = MarkerBatch()
        val batchTilt = MarkerBatch()
        for (c in cases) {
            val motions = motionsBySize.getOrPut(c.size) { VehicleBenchFixture.buildMotions(c.size) }
            val layout = FleetLayout()
            val drawing = VehicleDrawing(motions, VehicleBenchFixture.BASE_NOW_MS, layout)
            val sprites = VehicleBenchFixture.WarmSprites()
            val scene = MarkerScene()
            val bounds = VehicleBenchFixture.visibleBounds(c.zoom)
            val pxPerM = VehicleBenchFixture.pxPerMetre(c.zoom)
            scene.begin(
                VehicleBenchFixture.ORIGIN_LON,
                VehicleBenchFixture.ORIGIN_LAT,
                dark = false,
                atlasGeneration = 0,
            )
            val step =
                drawing.step(
                    scene,
                    sprites,
                    bounds,
                    c.zoom,
                    pxPerM,
                    VehicleBenchFixture.DENSITY,
                    dark = false,
                    tunnels = null,
                    nowMs = VehicleBenchFixture.BASE_NOW_MS + 1000L,
                    engineNowS = VehicleBenchFixture.BASE_ENGINE_TIME + 1.0,
                )
            val table = sprites.makeTable()
            val camFlat =
                MarkerCamera().apply {
                    set(
                        markerFrame(
                            c.zoom,
                            VehicleBenchFixture.ORIGIN_LON,
                            VehicleBenchFixture.ORIGIN_LAT,
                            VehicleBenchFixture.VIEW_W_DP,
                            VehicleBenchFixture.VIEW_H_DP,
                        ),
                    )
                    ratio = VehicleBenchFixture.DENSITY.toDouble()
                }
            batchFlat.clear()
            scene.paint(MarkerPen(camFlat, batchFlat), sprites.atlas, table)

            val camTilt =
                MarkerCamera().apply {
                    set(
                        markerFrame(
                            c.zoom,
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
            batchTilt.clear()
            scene.paint(MarkerPen(camTilt, batchTilt), sprites.atlas, table)

            val tag = "size=${c.size} z=${c.zoom}"
            assertEquals("$tag step", c.step, VehicleBenchFixture.hashStep(step))
            assertEquals("$tag scene", c.scene, VehicleBenchFixture.hashScene(scene))
            assertEquals("$tag flat batch", c.flat, VehicleBenchFixture.hashBatch(batchFlat))
            assertEquals("$tag tilt batch", c.tilt, VehicleBenchFixture.hashBatch(batchTilt))
        }
    }
}
