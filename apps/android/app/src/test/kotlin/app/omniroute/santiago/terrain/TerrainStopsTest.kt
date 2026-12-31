package app.omniroute.santiago.terrain

import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.map.Platforms
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Vehicle
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class TerrainStopsTest {
    @get:org.junit.Rule val sceneRules = app.omniroute.santiago.kante.SharedRules.use()

    private val frame = WorldFrame(46.9488, 7.4391)
    private val valleyM = 540.0

    private fun camera(
        lat: Double = 46.9488,
        lon: Double = 7.4391,
        elevM: Double = valleyM,
        zoom: Double = 14.0,
        pitch: Double = 55.0,
        bearing: Double = 0.0,
    ): TerrainCamera {
        val y = frame.y(lat)
        return TerrainCamera(frame.x(lon), y, frame.z(elevM, y), zoom, pitch, bearing)
    }

    private fun projector(
        cam: TerrainCamera,
        widthPx: Int = 1080,
        heightPx: Int = 2200,
        density: Float = 2.75f,
    ): Projector = Projector(cam.viewProjection(widthPx, heightPx, density), widthPx, heightPx)

    // Minimal valid PLF2 pack matching PlatformsTest: Zürich HB (2 rail edges) + Zürich, Bahnhofplatz (1 bus edge).
    private fun samplePack(): ByteArray {
        val columns =
            listOf(
                "Zürich HB\nZürich, Bahnhofplatz".toByteArray(),
                byteArrayOf(-40, -3, -122, 4, 2),
                byteArrayOf(0, 2),
                byteArrayOf(2, 1),
                byteArrayOf(-32, -97, 104, -48, -97, -62, 4, 100, 29, 99, 40),
                byteArrayOf(1, 2, 0),
                byteArrayOf(0, 90, -25, 2),
                byteArrayOf(0, 1, 1),
            )
        val sizes = columns.map { it.size }
        val header = """{"sizes":$sizes,"refs":["","21","22"],"levels":[[0,-1],[1,-1]]}""".toByteArray()
        val bytes = ByteBuffer.allocate(8 + header.size + sizes.sum()).order(ByteOrder.LITTLE_ENDIAN)
        bytes.put("PLF2".toByteArray()).putInt(header.size).put(header)
        columns.forEach { bytes.put(it) }
        return bytes.array()
    }

    @Test
    fun extractsCentroidsInterchangesAndRailShadowsFromDecodedPlatformsAndSeeds() {
        val platforms = Platforms.decode(samplePack())
        val plfFrame = WorldFrame(47.37, 8.54)
        val plfIndex = TerrainStopIndex.fromPlatforms(platforms)
        assertEquals(2, plfIndex.stopCount)

        val camMajor = TerrainCamera(0.0, 0.0, plfFrame.z(408.0, 0.0), zoom = 13.4, pitchDeg = 45.0, bearingDeg = 0.0)
        val reqMajor = requireNotNull(TerrainStopFraming.requiredBounds(camMajor, plfFrame, 1080, 2200, 2.75f))
        val winMajor = plfIndex.queryWindow(TerrainStopFraming.paddedWindow(reqMajor), plfFrame)

        // At zoom 13.4, Zürich HB (rail) is in the major window; Zürich, Bahnhofplatz (< 100 m from rail) is shadowed.
        assertEquals(listOf("st:Parentch:1:sloid:3000"), winMajor.items.map { it.record.id })
        val zh = winMajor.items.single().record
        assertEquals("Zürich HB", zh.name)
        assertTrue(zh.isInterchange)
        assertTrue("rail hub absorbs nearby bus mode into interchange mask", zh.modeCount >= 2)
        // Centroid of edges (47.37, 8.54) and (47.36985, 8.5405)
        assertEquals(47.369925, zh.lat, 1e-4)
        assertEquals(8.54025, zh.lon, 1e-4)

        val zhPlace = zh.toPlace()
        assertEquals("st:Parentch:1:sloid:3000", zhPlace.id)
        assertEquals(Mode.MODE_RAIL, zhPlace.getModes(0))
        assertTrue(zhPlace.modesList.contains(Mode.MODE_BUS))

        // At zoom 16.0, shadowed plaza bus stop also enters the local window.
        val camLocal = camMajor.copy(zoom = 16.0)
        val reqLocal = requireNotNull(TerrainStopFraming.requiredBounds(camLocal, plfFrame, 1080, 2200, 2.75f))
        val winLocal = plfIndex.queryWindow(TerrainStopFraming.paddedWindow(reqLocal), plfFrame)
        assertEquals(
            setOf("st:Parentch:1:sloid:3000", "st:Parentch:1:sloid:3002"),
            winLocal.items.map { it.record.id }.toSet(),
        )

        // Co-named twin stops (e.g. tram + bus sharing "Zürich, Bellevue" 30 m apart + nearby boat pier) merge into 1
        // interchange.
        val twinIndex =
            TerrainStopIndex.fromSeeds(
                listOf(
                    TerrainStopSeed(
                        "st:Parentch:1:sloid:9101",
                        "Zürich, Bellevue",
                        47.3670,
                        8.5450,
                        Mode.MODE_TRAM,
                        quayCount = 3,
                    ),
                    TerrainStopSeed(
                        "st:Parentch:1:sloid:9102",
                        "Zürich, Bellevue",
                        47.3671,
                        8.5451,
                        Mode.MODE_BUS,
                        quayCount = 2,
                    ),
                    TerrainStopSeed(
                        "st:Parentch:1:sloid:9103",
                        "Zürich Bellevue (See)",
                        47.3663,
                        8.5446,
                        Mode.MODE_BOAT,
                        quayCount = 1,
                    ),
                ),
            )
        assertEquals(2, twinIndex.stopCount)
        val bellevueWin = twinIndex.queryWindow(TerrainStopFraming.paddedWindow(reqMajor), plfFrame)
        val bellevue = bellevueWin.items.first { it.record.name == "Zürich, Bellevue" }.record
        assertTrue("3-mode tram+bus+boat square must qualify as major interchange", bellevue.eligibleMajorZoom)
        assertEquals(TerrainStopMode.TRAM, bellevue.primaryMode)
        assertEquals(5, bellevue.quayCount)
    }

    @Test
    fun framingClampsSteepPitchHorizonHoldsOrbitHysteresisAndRefreshesOnDeepZoomIn() {
        assertNull(TerrainStopFraming.requiredBounds(camera(zoom = 12.79), frame, 1080, 2200, 2.75f))

        val steep = camera(zoom = 13.0, pitch = 70.0)
        val req = requireNotNull(TerrainStopFraming.requiredBounds(steep, frame, 1080, 2200, 2.75f))
        // Clamped reach keeps steep-pitch bounds regional (< 0.5 deg), never running 100 km to the horizon.
        assertTrue(req.eastLon - req.westLon < 0.45)
        assertTrue(req.northLat - req.southLat < 0.35)
        assertFalse(req.includeLocal)

        val padded = TerrainStopFraming.paddedWindow(req)
        assertTrue(padded.covers(req))

        // Small pan and modest rotation stay covered without triggering a new background query (any bearing).
        for (bearing in listOf(0.0, 45.0, 90.0)) {
            val base = camera(zoom = 13.0, pitch = 70.0, bearing = bearing)
            val baseReq = requireNotNull(TerrainStopFraming.requiredBounds(base, frame, 1080, 2200, 2.75f))
            val basePadded = TerrainStopFraming.paddedWindow(baseReq)
            assertTrue(basePadded.covers(baseReq))
            val nudged = base.panBy(24.0, -18.0).rotateBy(14.0)
            val nudgedReq = requireNotNull(TerrainStopFraming.requiredBounds(nudged, frame, 1080, 2200, 2.75f))
            assertTrue(
                "hysteresis window should absorb small pans/rotations at bearing $bearing",
                basePadded.covers(nudgedReq),
            )
        }

        // Deep zoom-in from 13.0 to 15.6 invalidates covers() both by span shrinkage and includeLocal transition.
        val zoomedInReq =
            requireNotNull(TerrainStopFraming.requiredBounds(steep.copy(zoom = 15.6), frame, 1080, 2200, 2.75f))
        assertTrue(zoomedInReq.includeLocal)
        assertFalse("zooming in to local tier must trigger a fresh bounded query", padded.covers(zoomedInReq))
    }

    @Test
    fun zoomProgressionShowsRailAndInterchangesFrom12_8AndSparseNearbyStopsFrom15_5() {
        val seeds =
            listOf(
                TerrainStopSeed(
                    "st:Parentch:1:sloid:7000",
                    "Bern",
                    46.9488,
                    7.4391,
                    Mode.MODE_RAIL,
                    quayCount = 16,
                    hasSectors = true,
                ),
                TerrainStopSeed(
                    "st:Parentch:1:sloid:7001",
                    "Bern, Bahnhof",
                    46.9483,
                    7.4401,
                    Mode.MODE_TRAM,
                    quayCount = 4,
                ),
                TerrainStopSeed(
                    "st:Parentch:1:sloid:7010",
                    "Worblaufen",
                    46.9735,
                    7.4455,
                    Mode.MODE_RAIL,
                    quayCount = 6,
                ),
                TerrainStopSeed(
                    "st:Parentch:1:sloid:8100",
                    "Wabern, Gurtenbahn",
                    46.9315,
                    7.4465,
                    Mode.MODE_CABLEWAY,
                    quayCount = 2,
                ),
                TerrainStopSeed(
                    "st:Parentch:1:sloid:8200",
                    "Bern, Hirschengraben",
                    46.9464,
                    7.4390,
                    Mode.MODE_TRAM,
                    quayCount = 4,
                ),
                TerrainStopSeed(
                    "st:Parentch:1:sloid:8201",
                    "Bern, Bierhübeli",
                    46.9533,
                    7.4395,
                    Mode.MODE_BUS,
                    quayCount = 2,
                ),
                TerrainStopSeed(
                    "st:Parentch:1:sloid:8299",
                    "Far Horizon Bus",
                    46.9605,
                    7.4391,
                    Mode.MODE_BUS,
                    quayCount = 1,
                ),
            )
        val index = TerrainStopIndex.fromSeeds(seeds)
        val placer = TerrainStopPlacer()
        val flatZ: (Double, Double) -> Double = { _, wy -> frame.z(valleyM, wy) }

        // 1. Below zoom 12.8: nothing placed.
        val z12_5 = camera(zoom = 12.5, pitch = 45.0)
        val wideBounds =
            TerrainStopFraming.paddedWindow(
                requireNotNull(
                    TerrainStopFraming.requiredBounds(camera(zoom = 12.8, pitch = 45.0), frame, 1080, 2200, 2.75f),
                ),
            )
        val wideWin = index.queryWindow(wideBounds, frame)
        assertEquals(0, placer.plan(wideWin.items, z12_5, projector(z12_5), frame, 2.75f, elevationWorldZ = flatZ))

        // 2. Zoom 12.8..15.49: rail + interchanges appear; routine bus/tram stops and rail-shadowed "Bern, Bahnhof"
        // stay hidden.
        val z13_2 = camera(zoom = 13.2, pitch = 45.0)
        val proj13_2 = projector(z13_2)
        // Confirm excluded stops genuinely project on-screen at z13.2 so assertions test hierarchy, not viewport
        // clipping.
        for (excluded in listOf(46.9483 to 7.4401, 46.9464 to 7.4390, 46.9533 to 7.4395)) {
            val wy = frame.y(excluded.first)
            val p = requireNotNull(proj13_2.project(frame.x(excluded.second), wy, flatZ(0.0, wy)))
            assertTrue(p[0] in 30.0..1050.0 && p[1] in 30.0..2170.0)
        }
        val nMajor = placer.plan(wideWin.items, z13_2, proj13_2, frame, 2.75f, elevationWorldZ = flatZ)
        assertTrue(nMajor >= 2)
        val majorNames = (0 until nMajor).mapNotNull { placer.placed[it].item?.record?.name }.toSet()
        assertTrue(majorNames.contains("Bern"))
        assertTrue(majorNames.contains("Worblaufen") && majorNames.contains("Wabern, Gurtenbahn"))
        assertFalse("subordinate Bern, Bahnhof must not duplicate Bern at z13.2", majorNames.contains("Bern, Bahnhof"))
        assertFalse("local tram stop must not show before z15.5", majorNames.contains("Bern, Hirschengraben"))
        assertFalse("local bus stop must not show before z15.5", majorNames.contains("Bern, Bierhübeli"))

        // 3. Zoom 15.8: nearby local stops appear sparsely around target, while far-off bus stops beyond localRadius
        // stay out.
        val z15_8 = camera(zoom = 15.8, pitch = 60.0)
        val proj15_8 = projector(z15_8)
        val farY = frame.y(46.9605)
        val farProj = requireNotNull(proj15_8.project(frame.x(7.4391), farY, flatZ(0.0, farY)))
        assertTrue(
            "far bus stop must be on-screen at z15.8 so exclusion tests localRadius",
            farProj[0] in 30.0..1050.0 && farProj[1] in 30.0..2170.0,
        )
        val localBounds =
            TerrainStopFraming.paddedWindow(
                requireNotNull(TerrainStopFraming.requiredBounds(z15_8, frame, 1080, 2200, 2.75f)),
            )
        val localWin = index.queryWindow(localBounds, frame)
        val nLocal = placer.plan(localWin.items, z15_8, proj15_8, frame, 2.75f, elevationWorldZ = flatZ)
        val localNames = (0 until nLocal).mapNotNull { placer.placed[it].item?.record?.name }.toSet()
        assertTrue(localNames.contains("Bern"))
        assertTrue("nearby tram stop should appear at z15.8", localNames.contains("Bern, Hirschengraben"))
        assertTrue("nearby bus stop should appear at z15.8", localNames.contains("Bern, Bierhübeli"))
        assertFalse("bus stop 1.3 km away must be excluded by local radius", localNames.contains("Far Horizon Bus"))
    }

    @Test
    fun projectsTrue3dReliefElevationAndHidesStationsOccludedBehindMountainRidges() {
        val lauterFrame = WorldFrame(46.5935, 7.9076)
        val index =
            TerrainStopIndex.fromSeeds(
                listOf(
                    TerrainStopSeed(
                        "st:Parentch:1:sloid:7384",
                        "Lauterbrunnen",
                        46.5935,
                        7.9076,
                        Mode.MODE_RAIL,
                        quayCount = 4,
                    ),
                    TerrainStopSeed(
                        "st:Parentch:1:sloid:7385",
                        "Wengen",
                        46.6054,
                        7.9218,
                        Mode.MODE_RAIL,
                        quayCount = 3,
                    ),
                    TerrainStopSeed(
                        "st:Parentch:1:sloid:7390",
                        "Hidden Valley",
                        46.6320,
                        7.9076,
                        Mode.MODE_RAIL,
                        quayCount = 3,
                    ),
                ),
            )
        val targetY = lauterFrame.y(46.5980)
        val cam =
            TerrainCamera(
                targetX = lauterFrame.x(7.9120),
                targetY = targetY,
                targetZ = lauterFrame.z(900.0, targetY),
                zoom = 13.6,
                pitchDeg = 60.0,
                bearingDeg = 0.0,
            )
        val proj = Projector(cam.viewProjection(1080, 2200, 2.75f), 1080, 2200)
        val bounds =
            TerrainStopFraming.paddedWindow(
                requireNotNull(TerrainStopFraming.requiredBounds(cam, lauterFrame, 1080, 2200, 2.75f)),
            )
        val win = index.queryWindow(bounds, lauterFrame)

        // Synthetic Alpine DEM:
        // - Lauterbrunnen valley floor (lat < 46.600): 797 m
        // - Wengen sun terrace (lat 46.600..46.612): 1,275 m
        // - High ridge wall between 46.614..46.624: 2,450 m blocking Hidden Valley (lat 46.632, 950 m)
        val reliefZ: (Double, Double) -> Double = { _, wy ->
            val lat = lauterFrame.lat(wy)
            val m =
                when {
                    lat in 46.614..46.624 -> 2_450.0
                    lat in 46.600..46.613 -> 1_275.0
                    lat > 46.624 -> 950.0
                    else -> 797.0
                }
            lauterFrame.z(m, wy)
        }

        val placer = TerrainStopPlacer()
        val count =
            placer.plan(
                candidates = win.items,
                cam = cam,
                proj = proj,
                frame = lauterFrame,
                density = 2.75f,
                elevationWorldZ = reliefZ,
                checkRidgeOcclusion = true,
            )
        val byName =
            (0 until count).associateBy(
                keySelector = { placer.placed[it].item!!.record.name },
                valueTransform = { placer.placed[it] },
            )
        assertTrue(byName.containsKey("Lauterbrunnen"))
        assertTrue("terrace station facing the camera must not self-occlude", byName.containsKey("Wengen"))
        assertFalse("station behind 2450 m mountain ridge must be occluded", byName.containsKey("Hidden Valley"))

        // Verify Wengen's projected screen pixel matches exact 1275 m worldZ, NOT flat targetZ (900 m).
        val wengenSlot = byName.getValue("Wengen")
        val wengenItem = wengenSlot.item!!
        val expected3d =
            requireNotNull(
                proj.project(wengenItem.worldX, wengenItem.worldY, lauterFrame.z(1_275.0, wengenItem.worldY)),
            )
        val flatWrong = requireNotNull(proj.project(wengenItem.worldX, wengenItem.worldY, cam.targetZ))
        assertEquals(expected3d[0].toFloat(), wengenSlot.anchorX, 0.5f)
        assertEquals(expected3d[1].toFloat(), wengenSlot.anchorY, 0.5f)
        assertTrue(
            "1275 m terrace must project higher on screen than 900 m targetZ",
            wengenSlot.anchorY < flatWrong[1].toFloat() - 20f,
        )
    }

    @Test
    fun avoidsCollisionsWithOtherLabelsHudChromeRouteEndsAndShiftsAroundVehicleBadges() {
        val dp = 2.75f
        val widthPx = 1080
        val heightPx = 2200
        val cam = camera(zoom = 15.9, pitch = 52.0)
        val proj = projector(cam, widthPx, heightPx, dp)
        val flatZ: (Double, Double) -> Double = { _, wy -> frame.z(valleyM, wy) }

        // Dense grid of 25 stops around Bern center to stress-test thinning, collision padding, and HUD keepouts.
        val seeds = ArrayList<TerrainStopSeed>()
        seeds +=
            TerrainStopSeed(
                "st:Parentch:1:sloid:7000",
                "Bern",
                46.9488,
                7.4391,
                Mode.MODE_RAIL,
                quayCount = 16,
                hasSectors = true,
            )
        for (i in 0 until 24) {
            val dLat = ((i / 5) - 2) * 0.0014
            val dLon = ((i % 5) - 2) * 0.0018
            if (dLat == 0.0 && dLon == 0.0) continue
            seeds +=
                TerrainStopSeed(
                    id = "st:Parentch:1:sloid:${8100 + i}",
                    name = "Bern, Haltestelle $i",
                    lat = 46.9488 + dLat,
                    lon = 7.4391 + dLon,
                    mode = if (i % 3 == 0) Mode.MODE_TRAM else Mode.MODE_BUS,
                    quayCount = 2,
                )
        }
        val index = TerrainStopIndex.fromSeeds(seeds)
        val win =
            index.queryWindow(
                TerrainStopFraming.paddedWindow(
                    requireNotNull(TerrainStopFraming.requiredBounds(cam, frame, widthPx, heightPx, dp)),
                ),
                frame,
            )

        val hud = TerrainStopObstacles.hudKeepouts(widthPx, heightPx, dp, sysTopPx = 66, sysBottomPx = 44)
        // Route starting slightly east of Bern and ending north-west.
        val route =
            listOf(
                TerrainPath(
                    lats = doubleArrayOf(46.9488, 46.9516),
                    lons = doubleArrayOf(7.4427, 7.4355),
                    color = 0xFFD33A2C.toInt(),
                    dashed = false,
                    widthDp = 5f,
                    kind = TerrainPath.Kind.RIDE,
                ),
            )
        val routeBoxes = TerrainStopObstacles.routeEndKeepouts(route, frame, cam, proj, dp) { _, _ -> valleyM }
        val hard = hud + routeBoxes

        // Put a live vehicle badge directly BELOW Bern's anchor so Bern shifts from BELOW to RIGHT/LEFT/ABOVE.
        val bernCenter =
            requireNotNull(proj.project(frame.x(7.4391), frame.y(46.9488), frame.z(valleyM, frame.y(46.9488))))
        val bx = bernCenter[0].toFloat()
        val by = bernCenter[1].toFloat()
        val vehicleBelowBern = listOf(ScreenRect(bx - 30f * dp, by + 8f * dp, bx + 30f * dp, by + 38f * dp))

        val placer = TerrainStopPlacer()
        val count =
            placer.plan(
                candidates = win.items,
                cam = cam,
                proj = proj,
                frame = frame,
                density = dp,
                elevationWorldZ = flatZ,
                checkRidgeOcclusion = false,
                hardObstacles = hard,
                softObstacles = vehicleBelowBern,
            )
        assertTrue(count in 2..TerrainStopRules.maxLabels(cam.zoom, lowMemory = false))

        // Main Bern rail hub wins rank 0 and shifts away from the vehicle badge sitting below it.
        val bernSlot = placer.placed[0]
        assertEquals("Bern", bernSlot.item?.record?.name)
        assertTrue(
            "Bern should pick a clear anchor instead of colliding with vehicle badge below",
            bernSlot.anchor != StopLabelAnchor.BELOW,
        )
        assertFalse(
            "Bern's shifted label text must stay clear of vehicle badge",
            vehicleBelowBern
                .single()
                .intersects(bernSlot.txtLeft, bernSlot.txtTop, bernSlot.txtRight, bernSlot.txtBottom),
        )

        // Zero collisions with HUD chrome or route Start/End markers, and zero label-to-label overlaps.
        for (i in 0 until count) {
            val a = placer.placed[i]
            for (obs in hard) {
                assertFalse(
                    "symbol $i hit HUD/route obstacle $obs",
                    obs.intersects(a.symLeft, a.symTop, a.symRight, a.symBottom),
                )
                assertFalse(
                    "text $i hit HUD/route obstacle $obs",
                    obs.intersects(a.txtLeft, a.txtTop, a.txtRight, a.txtBottom),
                )
            }
            for (j in i + 1 until count) {
                val b = placer.placed[j]
                val symOverlap =
                    a.symLeft < b.symRight && a.symRight > b.symLeft && a.symTop < b.symBottom && a.symBottom > b.symTop
                val txtOverlap =
                    a.txtLeft < b.txtRight && a.txtRight > b.txtLeft && a.txtTop < b.txtBottom && a.txtBottom > b.txtTop
                val cross1 =
                    a.symLeft < b.txtRight && a.symRight > b.txtLeft && a.symTop < b.txtBottom && a.symBottom > b.txtTop
                val cross2 =
                    b.symLeft < a.txtRight && b.symRight > a.txtLeft && b.symTop < a.txtBottom && b.symBottom > a.txtTop
                assertFalse("symbols $i and $j overlapped", symOverlap)
                assertFalse("texts $i and $j overlapped", txtOverlap)
                assertFalse("symbol $i overlapped text $j", cross1)
                assertFalse("symbol $j overlapped text $i", cross2)
            }
        }

        // Until the badges of the vehicles are placed, their names keep clear of where the shared fleet has them.
        val tram =
            Vehicle.newBuilder()
                .setTripId("t1")
                .setLine(Line.newBuilder().setMode(Mode.MODE_TRAM).setName("9"))
                .setFrom(coord(46.9480, 7.4391))
                .setTo(coord(46.9500, 7.4391))
                .setDep(100)
                .setArr(160)
                .setFrac(0.5f)
                .build()
        val kept =
            TerrainStopObstacles.projectVehicleBadgeKeepouts(
                terrainBodies(listOf(tram)),
                frame,
                cam,
                proj,
                dp,
                heightMetres = { _, _ -> null },
            )
        val there = requireNotNull(proj.project(frame.x(7.4391), frame.y(46.9490), cam.targetZ))
        assertEquals(1, kept.size)
        assertEquals(there[0].toFloat(), (kept[0].left + kept[0].right) / 2, 1f)
        assertTrue(there[1].toFloat() in kept[0].top..kept[0].bottom + 20f * dp)
    }

    @Test
    fun guaranteesHighContrastPalettesAcrossTopoNightAndAerialPhotosAndAccurateHitTesting() {
        val dayTopo = TerrainStopRules.palette(dark = false, satellite = false)
        val nightTopo = TerrainStopRules.palette(dark = true, satellite = false)
        val dayPhoto = TerrainStopRules.palette(dark = false, satellite = true)
        val nightPhoto = TerrainStopRules.palette(dark = true, satellite = true)

        for (p in listOf(dayTopo, nightTopo, dayPhoto, nightPhoto)) {
            val textVsHalo = TerrainStopRules.contrastRatio(p.textInkArgb, p.haloStrokeArgb)
            assertTrue("text vs halo contrast must exceed 15:1 (was $textVsHalo)", textVsHalo >= 15.0)
            for (mode in TerrainStopMode.entries) {
                val whiteVsFill = TerrainStopRules.contrastRatio(0xFFFFFFFF.toInt(), p.symbolFillArgb(mode))
                assertTrue("white glyph vs $mode fill must exceed 4.5:1 (was $whiteVsFill)", whiteVsFill >= 4.5)
            }
        }
        assertTrue("aerial photos always use dark halo + bright ink for snow/shadow legibility", dayPhoto.darkGround)

        // Hit-testing on TerrainStops: symbol center, 2-line text block, touch slop padding, Double overload, and
        // clear().
        val dp = 2.75f
        val cam = camera(zoom = 15.8, pitch = 50.0)
        val proj = projector(cam, 1080, 2200, dp)
        val index =
            TerrainStopIndex.fromSeeds(
                listOf(
                    TerrainStopSeed(
                        "st:Parentch:1:sloid:7000",
                        "Bern",
                        46.9488,
                        7.4391,
                        Mode.MODE_RAIL,
                        quayCount = 16,
                    ),
                    TerrainStopSeed(
                        "st:Parentch:1:sloid:8205",
                        "Bern, Hirschengraben",
                        46.9466,
                        7.4390,
                        Mode.MODE_TRAM,
                        quayCount = 4,
                    ),
                ),
            )
        val win =
            index.queryWindow(
                TerrainStopFraming.paddedWindow(
                    requireNotNull(TerrainStopFraming.requiredBounds(cam, frame, 1080, 2200, dp)),
                ),
                frame,
            )
        val stops = TerrainStops()
        val n = stops.placer.plan(win.items, cam, proj, frame, dp, elevationWorldZ = { _, wy -> frame.z(valleyM, wy) })
        assertEquals(2, n)
        stops.updateSnapshot(stops.placer.buildHitSnapshot(dp))

        val s0 = stops.placer.placed[0]
        val s1 = stops.placer.placed[1]
        assertEquals("Bern", s0.item?.record?.name)
        assertEquals("Bern, Hirschengraben", s1.item?.record?.name)
        assertNotNull("comma-prefixed stop name wraps cleanly onto 2 lines", s1.item?.record?.line2)

        // Tap on symbol center
        assertEquals("st:Parentch:1:sloid:7000", stops.hit(s0.anchorX, s0.anchorY)?.id)
        // Tap on wrapped 2-line text box (using Double overload)
        val txtMidX = ((s1.txtLeft + s1.txtRight) * 0.5f).toDouble()
        val txtMidY = ((s1.txtTop + s1.txtBottom) * 0.5f).toDouble()
        assertEquals("st:Parentch:1:sloid:8205", stops.hit(txtMidX, txtMidY)?.id)
        // Tap slightly outside text edge within 10 dp ergonomic touch padding still hits
        assertEquals("st:Parentch:1:sloid:8205", stops.hit(s1.txtRight + 6f * dp, s1.txtTop + 2f)?.id)
        // Tap on empty mountain terrain far from labels returns null
        assertNull(stops.hit(40f, 400f))
        assertNull(stops.hit(Float.NaN, 400f))

        // Clearing (e.g. when zooming below 12.8 or disposing) leaves zero stale hit boxes.
        stops.clear()
        assertNull(stops.hit(s0.anchorX, s0.anchorY))
    }

    @Test
    fun coordinatesLiveFleetBadgesHudRailAndHirschengrabenStopWithoutCoveringLine9Badge() {
        val dp = 2.75f
        val widthPx = 1080
        val heightPx = 2200
        val syncFrame = WorldFrame(46.9488, 7.4391)
        val targetY = syncFrame.y(46.9488)
        val cam =
            TerrainCamera(
                targetX = syncFrame.x(7.4391),
                targetY = targetY,
                targetZ = syncFrame.z(valleyM, targetY),
                zoom = 16.5,
                pitchDeg = 55.0,
                bearingDeg = 0.0,
            )
        val vp = cam.viewProjection(widthPx, heightPx, dp)
        val matrix = FloatArray(16) { vp[it].toFloat() }
        val proj = Projector(vp, widthPx, heightPx)
        val flatZ: (Double, Double) -> Double = { _, wy -> syncFrame.z(valleyM, wy) }

        val index =
            TerrainStopIndex.fromSeeds(
                listOf(
                    TerrainStopSeed(
                        "st:Parentch:1:sloid:7000",
                        "Bern",
                        46.9488,
                        7.4391,
                        Mode.MODE_RAIL,
                        quayCount = 16,
                        hasSectors = true,
                    ),
                    TerrainStopSeed(
                        "st:Parentch:1:sloid:8205",
                        "Bern, Hirschengraben",
                        46.9478,
                        7.4390,
                        Mode.MODE_TRAM,
                        quayCount = 4,
                    ),
                ),
            )
        val win =
            index.queryWindow(
                TerrainStopFraming.paddedWindow(
                    requireNotNull(TerrainStopFraming.requiredBounds(cam, syncFrame, widthPx, heightPx, dp)),
                ),
                syncFrame,
            )
        val hud =
            TerrainStopObstacles.hudKeepouts(
                widthPx = widthPx,
                heightPx = heightPx,
                density = dp,
                sysTopPx = 132,
                sysBottomPx = 66,
                optionalRailButtons = 0,
            )
        TerrainOverlaySync.publishHudKeepouts(syncFrame, widthPx, heightPx, hud, hud)
        assertEquals(hud, TerrainOverlaySync.hardKeepoutsFor(syncFrame, widthPx, heightPx, dp))

        // 1. Baseline without traffic: both Bern and Bern, Hirschengraben render cleanly.
        val placer = TerrainStopPlacer()
        assertEquals(2, placer.plan(win.items, cam, proj, syncFrame, dp, elevationWorldZ = flatZ, hardObstacles = hud))
        TerrainOverlaySync.publishPlacedStops(syncFrame, placer, widthPx, heightPx, dp, sawLiveBadges = true)
        val hirschBefore =
            (0 until placer.count).map { placer.placed[it] }.first { it.item?.record?.id == "st:Parentch:1:sloid:8205" }
        val hirschSymX = hirschBefore.anchorX
        val hirschSymB = hirschBefore.symBottom
        val versionBefore = TerrainOverlaySync.conflictVersionFlow(syncFrame).value

        // 2. Live BERNMOBIL tram 9 arriving at Hirschengraben places its floating line-9 pill over Hirschengraben's
        // stop disc.
        val tram9 =
            Vehicle.newBuilder()
                .setTripId("tram9-hirsch")
                .setLine(
                    Line.newBuilder().setMode(Mode.MODE_TRAM).setCategory("T").setName("9").setOperator("BERNMOBIL"),
                )
                // As with the bus at Bern below, the vehicle is still approaching.
                // Its badge floats above the roof, about 12 m ahead in this view.
                .setFrom(coord(46.94619, 7.4390))
                .setTo(coord(46.94919, 7.4390))
                .setDep(100)
                .setArr(160)
                .setFrac(0.5f)
                .build()
        val fleetMesh = TerrainFleetGeometry()
        val badgePlanner = TerrainFleetBadgePlanner()
        fleetMesh.build(terrainBodies(listOf(tram9)), syncFrame, cam, matrix, { _, _, _ -> valleyM })
        assertEquals(
            1,
            badgePlanner.plan(
                fleetMesh,
                cam,
                matrix,
                widthPx,
                heightPx,
                dp,
                lowMemory = false,
                frameNumber = 1L,
                hudKeepouts = hud,
            ),
        )
        val badge9 = badgePlanner.placed[0]
        assertEquals("9", badge9.key?.label)
        assertTrue(
            "Tram badge y=${badge9.visualTopPx}..${badge9.visualBottomPx} must intersect the stop " +
                "at y=${hirschBefore.symTop}..${hirschBefore.symBottom}",
            badge9.visualLeftPx < hirschBefore.symRight &&
                badge9.visualRightPx > hirschBefore.symLeft &&
                badge9.visualTopPx < hirschBefore.symBottom &&
                badge9.visualBottomPx > hirschBefore.symTop,
        )

        TerrainOverlaySync.publishPlacedBadges(syncFrame, badgePlanner, cam, widthPx, heightPx, dp, nowMs = 1000L)
        assertTrue(
            "drawn-stop collision must bump conflictVersion immediately",
            TerrainOverlaySync.conflictVersionFlow(syncFrame).value > versionBefore,
        )

        val unfocused = ArrayList<ScreenRect>()
        val focused = ArrayList<ScreenRect>()
        assertTrue(TerrainOverlaySync.projectBadgeKeepouts(syncFrame, cam, proj, dp, unfocused, focused))
        assertEquals(1, unfocused.size)

        val countWithTram9 =
            placer.plan(
                candidates = win.items,
                cam = cam,
                proj = proj,
                frame = syncFrame,
                density = dp,
                elevationWorldZ = flatZ,
                hardObstacles = hud,
                softObstacles = unfocused,
            )
        assertEquals(
            "Hirschengraben must yield instead of covering tram 9 badge while Bern stays visible",
            1,
            countWithTram9,
        )
        assertEquals("Bern", placer.placed[0].item?.record?.name)
        assertTrue(placer.hadBadgeConflict)

        // 3. When a badge only blocks BELOW Hirschengraben's symbol, the label shifts and holds its side steadily in
        // motion.
        val badgeBelowHirsch =
            listOf(
                ScreenRect(hirschSymX - 24f * dp, hirschSymB + 2f * dp, hirschSymX + 24f * dp, hirschSymB + 30f * dp),
            )
        assertEquals(
            2,
            placer.plan(
                win.items,
                cam,
                proj,
                syncFrame,
                dp,
                elevationWorldZ = flatZ,
                hardObstacles = hud,
                softObstacles = badgeBelowHirsch,
            ),
        )
        val shiftedHirsch =
            (0 until placer.count).map { placer.placed[it] }.first { it.item?.record?.id == "st:Parentch:1:sloid:8205" }
        val heldAnchor = shiftedHirsch.anchor
        assertTrue(
            "Hirschengraben should shift away from BELOW when a badge sits below it",
            heldAnchor != StopLabelAnchor.BELOW,
        )

        val heldMap = mapOf("st:Parentch:1:sloid:8205" to heldAnchor)
        assertEquals(
            2,
            placer.plan(
                win.items,
                cam,
                proj,
                syncFrame,
                dp,
                elevationWorldZ = flatZ,
                hardObstacles = hud,
                previousAnchors = heldMap,
            ),
        )
        val steadyHirsch =
            (0 until placer.count).map { placer.placed[it] }.first { it.item?.record?.id == "st:Parentch:1:sloid:8205" }
        assertEquals(
            "anchor hysteresis must hold shifted label side steadily across motion frames",
            heldAnchor,
            steadyHirsch.anchor,
        )

        // 4. Major hub symbol keepouts prevent unfocused vehicle pills from piling under Bern's red rail sign, while
        // focusTripId overrides.
        TerrainOverlaySync.publishPlacedStops(syncFrame, placer, widthPx, heightPx, dp, sawLiveBadges = true)
        val majorKeepouts = TerrainOverlaySync.majorStopKeepoutsFor(syncFrame, widthPx, heightPx)
        assertEquals(1, majorKeepouts.size)

        val busAtBern =
            Vehicle.newBuilder()
                .setTripId("bus-at-bern")
                .setLine(
                    Line.newBuilder().setMode(Mode.MODE_BUS).setCategory("B").setName("12").setOperator("BERNMOBIL"),
                )
                .setFrom(coord(46.94719, 7.4391))
                .setTo(coord(46.95019, 7.4391))
                .setDep(100)
                .setArr(160)
                .setFrac(0.5f)
                .build()
        fleetMesh.build(terrainBodies(listOf(busAtBern)), syncFrame, cam, matrix, { _, _, _ -> valleyM })
        assertEquals(
            "unfocused vehicle badge directly under Bern's major rail symbol yields cleanly",
            0,
            badgePlanner.plan(
                fleetMesh,
                cam,
                matrix,
                widthPx,
                heightPx,
                dp,
                lowMemory = false,
                frameNumber = 5L,
                hudKeepouts = hud,
                majorStopKeepouts = majorKeepouts,
            ),
        )
        assertEquals(
            "focused trip badge overrides major hub symbol keepout",
            1,
            badgePlanner.plan(
                fleetMesh,
                cam,
                matrix,
                widthPx,
                heightPx,
                dp,
                lowMemory = false,
                frameNumber = 6L,
                focusTripId = "bus-at-bern",
                hudKeepouts = hud,
                majorStopKeepouts = majorKeepouts,
            ),
        )
    }
}
