package app.omniroute.santiago.stations

import android.os.Handler
import android.os.Looper
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.getUnclippedBoundsInRoot
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.ui.SantiagoTheme
import kotlin.coroutines.CoroutineContext
import kotlin.math.hypot
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w360dp-h640dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class StationLabelPlacementTest {
    @get:org.junit.Rule val stationRules = app.omniroute.santiago.kante.SharedRules.use()

    @get:Rule val ui = createEmptyComposeRule()
    private lateinit var host: ActivityController<ComponentActivity>

    private val mainLooperDispatcher =
        object : CoroutineDispatcher() {
            private val handler = Handler(Looper.getMainLooper())

            override fun dispatch(context: CoroutineContext, block: Runnable) {
                if (Looper.myLooper() == Looper.getMainLooper()) block.run() else handler.post(block)
            }
        }

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
    }

    @After
    fun tearDown() {
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    @Test
    fun reusingLabelProjectionDoesNotReturnStaleCoordinatesBehindTheCamera() {
        val m =
            FloatArray(16).apply {
                this[0] = 1f
                this[5] = 1f
                this[10] = 1f
                this[15] = 1f
            }
        val scratch = FloatArray(3)
        for (x in listOf(-0.6f, 0.5f)) {
            val p = StationCamera.project(m, x, 0.3f, 0.2f, 1080f, 1920f, scratch)
            assertTrue(p === scratch)
            val expected = StationCamera.project(m, x, 0.3f, 0.2f, 1080f, 1920f)
            assertTrue(scratch.contentEquals(expected))
            assertEquals(540f * (1 + x), scratch[0], 0.01f)
        }
        m[15] = -1f
        assertNull(StationCamera.project(m, 0f, 0f, 0f, 1080f, 1920f, scratch))
    }

    private fun bernPlatform2ApproachModel(): Pair<Station3D.Model, StationSolid> {
        val levels =
            listOf(
                Station3D.Level(-1.0, -5.0, "Lower level"),
                Station3D.Level(0.0, 0.0, "Street level"),
                Station3D.Level(2.0, 8.2, "Level 2"),
            )
        val stop1 = Station3D.Stop("8507000", "1", "train", "Bern", 0.0, XY(-73.37, -36.70), 2)
        val stop2 = Station3D.Stop("8507000", "2", "train", "Bern", 0.0, XY(-118.55, -48.64), 2)
        val stop3 = Station3D.Stop("8507000", "3", "train", "Bern", 0.0, XY(-12.5, 26.8), 3)
        val pts =
            listOf(
                XYL(2.2, -10.4, -1.0),
                XYL(-9.8, -1.2, -1.0),
                XYL(-16.47, 4.24, 0.0),
                XYL(-12.5, 26.8, 0.0),
            )
        val model =
            StationRouterTest.F.copy(
                key = "bern",
                name = "Bern",
                levels = levels,
                stops = listOf(stop1, stop2, stop3),
                graph = Station3D.Graph(pts, emptyList()),
                heights = levels.heights(),
            )
        val solid =
            StationSolid(
                key = "bern",
                name = "Bern",
                levels = levels,
                slabs =
                    listOf(
                        StationSolid.Slab(
                            -1.0,
                            -5.0,
                            listOf(listOf(XY(-45.0, -30.0), XY(65.0, -30.0), XY(65.0, 45.0), XY(-45.0, 45.0))),
                        ),
                        StationSolid.Slab(
                            0.0,
                            0.0,
                            listOf(listOf(XY(-130.0, -55.0), XY(65.0, -55.0), XY(65.0, 55.0), XY(-130.0, 55.0))),
                        ),
                    ),
                walls = emptyList(),
                rooms = emptyList(),
                pins = emptyList(),
                connectors = emptyList(),
                tracks = emptyList(),
                labels = emptyList(),
                shell = emptyList(),
                attribution = emptyList(),
            )
        return model to solid
    }

    private fun bernPlatform2Route(model: Station3D.Model): StationRouter.Route {
        val pts =
            listOf(
                XYL(2.2, -10.4, -1.0),
                XYL(-9.8, -1.2, -1.0),
                XYL(-16.47, 4.24, 0.0),
            )
        val d1 = hypot(pts[1].x - pts[0].x, pts[1].y - pts[0].y)
        val d2 = d1 + hypot(pts[2].x - pts[1].x, pts[2].y - pts[1].y)
        val steps =
            listOf(
                StationRouter.Step(
                    StationRouter.StepKind.WALK,
                    0,
                    1,
                    -1.0,
                    -1.0,
                    null,
                    20,
                    16,
                    "Walk 20 m through the main underpass",
                ),
                StationRouter.Step(
                    StationRouter.StepKind.STAIRS,
                    1,
                    2,
                    -1.0,
                    0.0,
                    "up",
                    7,
                    12,
                    "Take the stairs up to platform 2",
                ),
                StationRouter.Step(StationRouter.StepKind.ARRIVE, 2, 2, 0.0, 0.0, null, 0, 0, "Platform 2"),
            )
        val stop2 = model.stops.first { it.ref == "2" }
        return StationRouter.Route(
            points = pts,
            nodes = listOf(0, 1, 2),
            length = 27,
            seconds = 28,
            steps = steps,
            dists = listOf(0.0, d1, d2),
            edges = listOf(-1, -1),
            fromDist = 0.0,
            toDist = 0.0,
            toStop = stop2,
        )
    }

    @Test
    fun bernPlatform2ApproachPlacesTargetPlatformAndStartWhileKeepingBrezelkoenigOffDestination() {
        val (model, solid) = bernPlatform2ApproachModel()
        val route = bernPlatform2Route(model)
        val (startLat, startLng) = model.toLatLng(XY(2.2, -10.4))
        val from = StationPoint.Coordinate(startLat, startLng, level = -1.0, label = "Bahnhofplatz 10d")
        val to = StationPoint.Platform("2", "8507000")

        // Real Bern coordinates: static '1 / 2' centroid sits 54 m northeast at (25.0, 38.6), while 'Brezelkönig'
        // on level -1 at (-15.1, 13.2) projects obliquely across onto the level-0 red destination disc at (-16.47,
        // 4.24).
        val sceneLabels =
            listOf(
                SceneLabel("1 / 2", "platform", 25.0, 2.2, -38.6, 0.0),
                SceneLabel("3 / 4", "platform", -12.5, 2.2, -26.8, 0.0),
                SceneLabel("Brezelkönig", "room", -15.1, -5.0 + 2.9 / 2.2, -13.2, -1.0),
                SceneLabel("Main underpass", "place", -24.3, -1.8, -39.5, -1.0),
            )
        val floorLabels =
            stationScene(model.open(solid), StationPalette.LIGHT, buildings = false).labels.filter {
                it.kind == "level"
            }

        val ordered =
            prepareDisplayLabels(
                sceneLabels = sceneLabels + floorLabels,
                trainLabels = emptyList(),
                model = model,
                route = route,
                from = from,
                to = to,
                focusLevel = null,
                allFloors = false,
                frameWhole = false,
                step = null,
                playing = false,
                pov = false,
                language = "en",
            )

        // 1. Target rail platform wins top priority, is anchored to actual arrival (-16.47, 4.24), and creates no
        // duplicate '1 / 2' pill
        val selectedPlats = ordered.filter { it.visualKind == "platform-selected" }
        assertEquals(1, selectedPlats.size)
        val targetPlat = selectedPlats.single()
        assertEquals("Platform 2", targetPlat.displayText)
        assertEquals("1 / 2", targetPlat.rawText)
        assertEquals(ordered.first(), targetPlat)
        assertEquals(-16.47, targetPlat.x, 1e-6)
        assertEquals(-4.24, targetPlat.z, 1e-6)
        assertEquals(ENDPOINT_ROLE_END, targetPlat.endpointRole)

        // 2. Actual start Coordinate ('Bahnhofplatz 10d') is prioritized right behind target rail platform
        val startLabel = ordered.firstOrNull { it.endpointRole == ENDPOINT_ROLE_START }
        assertNotNull(startLabel)
        assertEquals("Bahnhofplatz 10d", startLabel!!.displayText)
        assertEquals("endpoint-start", startLabel.visualKind)
        assertTrue(targetPlat.priority > startLabel.priority)
        assertTrue(startLabel.priority > ordered.first { it.rawText == "3 / 4" }.priority)

        // Localized target rail platform wording across DE / FR / IT
        val expectedByLang = mapOf("de" to "Gleis 2", "fr" to "Voie 2", "it" to "Binario 2")
        for ((lang, expected) in expectedByLang) {
            val loc =
                prepareDisplayLabels(
                    sceneLabels,
                    emptyList(),
                    emptyList(),
                    model,
                    route,
                    from,
                    to,
                    focusLevel = null,
                    allFloors = false,
                    frameWhole = false,
                    step = null,
                    playing = false,
                    pov = false,
                    language = lang,
                )
            assertEquals(expected, loc.first().displayText)
        }

        // 3. Projecting under actual narrow21 portrait framing (1080×1920) places Platform 2 & Bahnhofplatz 10d and
        // blocks Brezelkönig
        val scene =
            StationScene(
                MeshData.EMPTY,
                MeshData.EMPTY,
                FloatArray(0),
                emptyList(),
                sceneLabels,
                doubleArrayOf(-130.0, -5.0, -55.0, 65.0, 12.0, 55.0),
            )
        val state =
            StationViewState(
                    stationId = "bern",
                    scope = CoroutineScope(mainLooperDispatcher),
                    initialFrom = from,
                    initialTo = to,
                    initialPrefs = StationRouter.Prefs(day = StationRouterTest.DAY),
                )
                .also {
                    it.loaded = StationCatalog.Loaded(model, solid)
                    it.scene = scene
                    it.route = route
                }
        val w = 1080f
        val h = 1920f
        val topStart = Rect(28f, 92f, 775f, 250f)
        val topEnd = Rect(920f, 92f, 1052f, 224f)
        val rightRail = Rect(900f, 256f, 1052f, 855f)
        val bottomSheet = Rect(0f, 995f, 1080f, 1920f)
        val insets =
            computeCameraViewportInsets(
                w,
                h,
                topStart,
                topEnd,
                rightRail,
                bottomSheet,
                isHorizontal = false,
                statusBarTopPx = 72f,
                navBarBottomPx = 48f,
            )
        val cam = framingFor(state, scene, model, IntSize(w.toInt(), h.toInt()), insets)
        val viewProj = cam.viewProjection(w, h)
        val obstacles =
            listOf(topStart, topEnd, rightRail, bottomSheet).map {
                expandObstacleRect(it, Offset.Zero, clearancePx = 18f)
            }
        val markerZones =
            buildEndpointMarkerZones(route, model, cam, state.stretch, w, h, bodyPadPx = 18f, haloPadPx = 72f)

        val taken = ArrayList<Rect>()
        val placed = LinkedHashMap<String, Rect>()
        for (l in ordered) {
            val approxW = (l.displayText.length * 22f).coerceAtLeast(110f) + 36f
            val approxH = 62f
            val rect =
                chooseLabelRect(
                    label = l,
                    viewProj = viewProj,
                    stretch = state.stretch,
                    labelWidthPx = approxW,
                    labelHeightPx = approxH,
                    viewportWidthPx = w,
                    viewportHeightPx = h,
                    edgePadPx = 18f,
                    gapPadPx = 9f,
                    markerGapPx = 18f,
                    obstacles = obstacles,
                    taken = taken,
                    markerZones = markerZones,
                ) ?: continue
            taken.add(Rect(rect.left - 9f, rect.top - 9f, rect.right + 9f, rect.bottom + 9f))
            placed[l.displayText] = rect
        }

        assertTrue(
            "Target rail platform 'Platform 2' must be placed in view, got ${placed.keys}",
            "Platform 2" in placed,
        )
        assertTrue(
            "Start location 'Bahnhofplatz 10d' must be placed in view, got ${placed.keys}",
            "Bahnhofplatz 10d" in placed,
        )
        assertFalse(
            "Shop 'Brezelkönig' must stay off the red destination marker, got ${placed.keys}",
            "Brezelkönig" in placed,
        )
    }

    @Test
    fun crownObstacleFallbackAndSameIslandWalkKeepBothEndpointsWithoutClusters() {
        val (model, solid) = bernPlatform2ApproachModel()
        val route = bernPlatform2Route(model)
        val from = StationPoint.Platform("1", "8507000", sector = "D")
        val to = StationPoint.Platform("2", "8507000", sector = "B")
        // Duplicate static '1 / 2' signs on the same island platform must not spawn extra gold pills
        val sceneLabels =
            listOf(
                SceneLabel("1 / 2", "platform", 25.0, 2.2, -38.6, 0.0),
                SceneLabel("1 / 2", "platform", -80.0, 2.2, 20.0, 0.0),
            )
        val labels =
            prepareDisplayLabels(
                sceneLabels = sceneLabels,
                trainLabels = emptyList(),
                model = model,
                route = route,
                from = from,
                to = to,
                focusLevel = null,
                allFloors = false,
                frameWhole = false,
                step = null,
                playing = false,
                pov = false,
                language = "de",
            )
        val selected = labels.filter { it.visualKind == "platform-selected" }
        assertEquals(2, selected.size)
        assertEquals("Gleis 2 · B", selected[0].displayText)
        assertEquals("Gleis 1 · D", selected[1].displayText)

        // When top header obstacle covers the primary crown of the red destination pin, chooseLabelRect falls back
        // cleanly
        val scene =
            StationScene(
                MeshData.EMPTY,
                MeshData.EMPTY,
                FloatArray(0),
                emptyList(),
                sceneLabels,
                doubleArrayOf(-130.0, -5.0, -55.0, 65.0, 12.0, 55.0),
            )
        val state =
            StationViewState("bern", CoroutineScope(mainLooperDispatcher), from, to, StationRouter.Prefs()).also {
                it.loaded = StationCatalog.Loaded(model, solid)
                it.scene = scene
                it.route = route
            }
        val w = 1080f
        val h = 1920f
        val cam = framingFor(state, scene, model, IntSize(w.toInt(), h.toInt()))
        val vp = cam.viewProjection(w, h)
        val target = selected[0]
        val crown =
            requireNotNull(
                StationCamera.project(
                    vp,
                    target.x.toFloat(),
                    (target.y * state.stretch).toFloat(),
                    target.z.toFloat(),
                    w,
                    h,
                ),
            )
        val blockingHeader = Rect(0f, 0f, w, crown[1] + 4f)
        val zones = buildEndpointMarkerZones(route, model, cam, state.stretch, w, h, bodyPadPx = 12f, haloPadPx = 48f)
        val fallbackRect =
            chooseLabelRect(
                label = target,
                viewProj = vp,
                stretch = state.stretch,
                labelWidthPx = 210f,
                labelHeightPx = 56f,
                viewportWidthPx = w,
                viewportHeightPx = h,
                edgePadPx = 12f,
                gapPadPx = 6f,
                markerGapPx = 14f,
                obstacles = listOf(blockingHeader),
                taken = emptyList(),
                markerZones = zones,
            )
        assertNotNull("Expected endpoint fallback placement below blocking top header", fallbackRect)
        assertFalse(fallbackRect!!.overlaps(blockingHeader))
    }

    @Test
    fun povSchematicWallsDisclosureIsCompactLocalizedAccessibleAndClearOfControls() {
        val (_, solid) = bernPlatform2ApproachModel()
        val state =
            StationViewState(
                stationId = "bern",
                scope = CoroutineScope(mainLooperDispatcher),
                initialFrom = StationPoint.Platform("3", "0000001"),
                initialTo = StationPoint.Platform("2", "8507000"),
                initialPrefs = StationRouter.Prefs(day = StationRouterTest.DAY),
                firstPersonOffered = true,
            )
        state.key = "bern"
        state.loaded = StationCatalog.Loaded(StationRouterTest.F, solid)
        state.scene =
            StationScene(
                MeshData.EMPTY,
                MeshData.EMPTY,
                FloatArray(0),
                emptyList(),
                emptyList(),
                doubleArrayOf(-70.0, -8.5, -30.0, 60.0, 24.0, 30.0),
            )
        state.drawn = true
        state.computeRoute()
        ui.waitUntil(5_000) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            !state.routing
        }
        state.setFirstPerson(true)
        assertTrue(state.pov)

        val cases =
            listOf(
                Triple("en", "Schematic walls", "First person: heights from the model; walls and rooms are schematic."),
                Triple(
                    "de",
                    "Schematische Wände",
                    "Ego-Perspektive: Höhen aus dem Modell; Wände und Räume sind schematisch.",
                ),
                Triple(
                    "fr",
                    "Murs schématiques",
                    "Première personne : hauteurs issues du modèle ; murs et pièces schématiques.",
                ),
                Triple(
                    "it",
                    "Pareti schematiche",
                    "Prima persona: altezze dal modello; pareti e locali sono schematici.",
                ),
            )

        for ((lang, shortText, fullText) in cases) {
            var closeClicks = 0
            host.get().setContent {
                SantiagoTheme(lang, dark = false) {
                    CompositionLocalProvider(LocalDensity provides Density(density = 1f, fontScale = 1.45f)) {
                        Box(Modifier.size(width = 320.dp, height = 640.dp)) {
                            StationScreenLayout(
                                state = state,
                                palette = StationPalette.LIGHT,
                                backdrop = Color(0xFFF3F1EC),
                                reduceMotion = true,
                                uic = "8507000",
                                onBack = { closeClicks++ },
                                onDepartures = {},
                                renderGlSurface = false,
                            )
                        }
                    }
                }
            }
            ui.waitForIdle()

            // Collapsed by default: compact indication of schematic walls, full long notice stays hidden until tapped
            val badge = ui.onNodeWithText(shortText).assertIsDisplayed()
            ui.onNodeWithText(fullText).assertDoesNotExist()

            val sem = badge.fetchSemanticsNode()
            assertEquals(Role.Button, sem.config.getOrNull(SemanticsProperties.Role))
            assertTrue(SemanticsActions.Expand in sem.config)
            assertNull(sem.config.getOrNull(SemanticsActions.Collapse))

            // Compact footprint on narrow 320dp screen @ 1.45x fontScale: never spans screen or blocks controls
            val badgeBounds = badge.getUnclippedBoundsInRoot()
            val badgeW = badgeBounds.right - badgeBounds.left
            val badgeH = badgeBounds.bottom - badgeBounds.top
            assertTrue("Compact POV badge too wide: $badgeW", badgeW <= 248.dp)
            assertTrue("Compact POV badge too tall: $badgeH", badgeH <= 72.dp)

            val closeWord = translateStationUiString("Close the 3D view", lang)
            val closeNode = ui.onNodeWithContentDescription(closeWord).assertIsDisplayed()
            val closeBounds = closeNode.getUnclippedBoundsInRoot()
            assertTrue(
                "POV badge overlapped Close button ($badgeBounds vs $closeBounds)",
                badgeBounds.top >= closeBounds.bottom,
            )

            // Right-hand POV stride control stays unobstructed to the right of the badge and responds to taps
            val strideM = StationFirstPerson.STRIDE.toInt()
            val strideUpDesc =
                when (lang) {
                    "de" -> "$strideM m weitergehen"
                    "fr" -> "Continuer sur $strideM m"
                    "it" -> "Prosegui per $strideM m"
                    else -> "Walk on $strideM m"
                }
            val strideNode = ui.onNodeWithContentDescription(strideUpDesc).assertIsDisplayed()
            val strideBounds = strideNode.getUnclippedBoundsInRoot()
            assertTrue(
                "POV badge overlapped right stride button ($badgeBounds vs $strideBounds)",
                badgeBounds.right <= strideBounds.left,
            )
            val alongBefore = state.povAlong
            strideNode.performClick()
            ui.waitForIdle()
            assertTrue(state.povAlong > alongBefore)
            state.povJump(0)
            ui.waitForIdle()

            // One tap (or accessibility Expand) reveals the full explanation; still clear of right stride buttons &
            // Close
            badge.performClick()
            ui.waitForIdle()
            val expanded = ui.onNodeWithText(fullText).assertIsDisplayed()
            val expSem = expanded.fetchSemanticsNode()
            assertTrue(SemanticsActions.Collapse in expSem.config)
            val expBounds = expanded.getUnclippedBoundsInRoot()
            val expH = expBounds.bottom - expBounds.top
            assertTrue("Expanded POV note ($expH) should be taller than compact badge ($badgeH)", expH > badgeH)
            assertTrue(
                "Expanded POV note overlapped right stride button ($expBounds vs $strideBounds)",
                expBounds.right <= strideBounds.left,
            )

            // Accessibility Collapse returns to compact disclosure; Close control remains clickable
            expanded.performSemanticsAction(SemanticsActions.Collapse)
            ui.waitForIdle()
            ui.onNodeWithText(shortText).assertIsDisplayed()
            ui.onNodeWithText(fullText).assertDoesNotExist()
            closeNode.performClick()
            assertEquals(1, closeClicks)
        }
    }
}
