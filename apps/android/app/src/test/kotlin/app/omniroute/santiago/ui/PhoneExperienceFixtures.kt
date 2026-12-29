package app.omniroute.santiago.ui

import android.content.Context
import android.content.res.Configuration
import android.graphics.Bitmap
import android.os.Looper
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.SemanticsNodeInteraction
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.isRoot
import androidx.compose.ui.test.junit4.ComposeTestRule
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.LayoutDirection
import app.omniroute.santiago.Planner
import app.omniroute.santiago.Santiago
import app.omniroute.santiago.i18n.AppLocalization
import app.omniroute.santiago.journeys.chosen
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.EngineSides
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.sharing.SharedTrip
import app.omniroute.santiago.sharing.buildShare
import com.google.protobuf.MessageLite
import java.io.File
import java.io.IOException
import java.time.LocalDate
import java.util.concurrent.CopyOnWriteArrayList
import kante.v1.Departure
import kante.v1.DeparturesResponse
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Place
import kante.v1.PlaceKind
import kante.v1.PlanRequest
import kante.v1.PlanResponse
import kante.v1.PoiInfo
import kante.v1.Quay
import kante.v1.QuayAccess
import kante.v1.RideLeg
import kante.v1.SearchRequest
import kante.v1.SearchResponse
import kante.v1.StopCall
import kante.v1.Trip
import kante.v1.TripRequest
import kante.v1.Walk
import kante.v1.WalkKind
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.Buffer
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.robolectric.Shadows

/**
 * Offline fixtures, mounting helpers, opt-in screenshot capture (`-PsantiagoScreens`), and layout/reachability
 * assertions shared by [PhoneExperienceTest].
 */
internal object PhoneExperienceFixtures {
    val bern: Place = station("Bern", "7000", 46.9487, 7.4392, "Bern · Bahnhof")
    val zurich: Place = station("Zürich HB", "3000", 47.3782, 8.5402, "Zürich · Bahnhof")
    val olten: Place = station("Olten", "2000", 47.3522, 7.9078, "Olten · Bahnhof")
    val wabern: Place = station("Wabern", "7051", 46.9289, 7.4488, "Köniz · Tram")

    // Distinct station ID isolates PhoneExperienceTest from SharedBoardCache entries left by other tests.
    val boardStation: Place =
        Place.newBuilder()
            .setName("Bern")
            .setId("st:Parentch:1:sloid:7000-ux")
            .setDetail("Bern · Bahnhofplatz")
            .setPos(coord(46.9487, 7.4392))
            .setKind(PlaceKind.PLACE_KIND_STATION)
            .addModes(Mode.MODE_RAIL)
            .addModes(Mode.MODE_TRAM)
            .build()

    val cafe: Place =
        Place.newBuilder()
            .setName("Café Aare")
            .setId("poi:ux-cafe-aare")
            .setPos(coord(46.9489, 7.4396))
            .setKind(PlaceKind.PLACE_KIND_POI)
            .setCategory("Café")
            .setDetail("Café · Bahnhofplatz 1")
            .setInfo(PoiInfo.newBuilder().setOpeningHours("Mo-Fr 07:30-18:00"))
            .build()

    private val icLine: Line = line(Mode.MODE_RAIL, "IC", "1", "SBB")
    private val irLine: Line = line(Mode.MODE_RAIL, "IR", "16", "SBB")
    private val sLine: Line = line(Mode.MODE_RAIL, "S", "23", "SBB")
    private val tramLine: Line = line(Mode.MODE_TRAM, "T", "9", "BERNMOBIL")

    private fun station(name: String, id: String, lat: Double, lon: Double, detail: String): Place =
        Place.newBuilder()
            .setName(name)
            .setId("st:Parentch:1:sloid:$id")
            .setDetail(detail)
            .setPos(coord(lat, lon))
            .setKind(PlaceKind.PLACE_KIND_STATION)
            .addModes(Mode.MODE_RAIL)
            .build()

    private fun line(mode: Mode, category: String, name: String, operator: String): Line =
        Line.newBuilder().setMode(mode).setCategory(category).setName(name).setOperator(operator).build()

    private fun quay(
        place: Place,
        label: String,
        access: QuayAccess = QuayAccess.QUAY_ACCESS_AUTONOMOUS,
    ): Quay =
        Quay.newBuilder()
            .setStationName(place.name)
            .setStationId(place.id)
            .setId(place.id.removePrefix("st:Parent") + ":0:" + label)
            .setPos(place.pos)
            .setLabel(label)
            .setAccess(access)
            .build()

    private fun stopCall(
        place: Place,
        platform: String,
        seq: Int,
        dep: Int? = null,
        aimedDep: Int? = dep,
        arr: Int? = null,
        aimedArr: Int? = arr,
        live: Boolean = false,
        access: QuayAccess = QuayAccess.QUAY_ACCESS_AUTONOMOUS,
    ): StopCall =
        StopCall.newBuilder()
            .setQuay(quay(place, platform, access))
            .setSeq(seq)
            .setLive(live)
            .apply {
                if (dep != null) setDep(dep)
                if (aimedDep != null) setAimedDep(aimedDep)
                if (arr != null) setArr(arr)
                if (aimedArr != null) setAimedArr(aimedArr)
            }
            .build()

    private fun walkLeg(dep: Int, durationS: Int, kind: WalkKind): Leg =
        Leg.newBuilder()
            .setWalk(
                Walk.newBuilder()
                    .setDep(dep)
                    .setArr(dep + durationS)
                    .setDurationS(durationS)
                    .setDistanceM(durationS)
                    .setKind(kind),
            )
            .build()

    private fun rideLeg(
        tripId: String,
        line: Line,
        headsign: String,
        from: Place,
        fromPlatform: String,
        to: Place,
        toPlatform: String,
        dep: Int,
        arr: Int,
        delayMin: Int = 0,
    ): Leg =
        Leg.newBuilder()
            .setRide(
                RideLeg.newBuilder()
                    .setTripId(tripId)
                    .setServiceDate(LocalDate.now(swissZone).toString())
                    .setLine(line)
                    .setHeadsign(headsign)
                    .setFrom(
                        stopCall(
                            place = from,
                            platform = fromPlatform,
                            seq = 1,
                            dep = dep,
                            aimedDep = dep - delayMin * 60,
                            live = delayMin != 0,
                        ),
                    )
                    .setTo(stopCall(place = to, platform = toPlatform, seq = 2, arr = arr, aimedArr = arr)),
            )
            .build()

    private fun journey(id: String, vararg legs: Leg): Journey {
        val start = with(legs.first()) { if (hasWalk()) walk.dep else ride.from.dep }
        val end = with(legs.last()) { if (hasWalk()) walk.arr else ride.to.arr }
        val transfers = (legs.count { it.hasRide() && !it.ride.stayOnBoard } - 1).coerceAtLeast(0)
        return Journey.newBuilder()
            .setId(id)
            .setDep(start)
            .setArr(end)
            .setDurationS(end - start)
            .setWalkS(legs.sumOf { if (it.hasWalk()) it.walk.durationS else 0 })
            .setTransfers(transfers)
            .addAllLegs(legs.asList())
            .build()
    }

    fun directJourney(nowSec: Int = EngineClock.nowS().toInt()): Journey {
        val start = nowSec + 14 * 60
        return journey(
            "ux-direct-ic1",
            walkLeg(start, 240, WalkKind.WALK_KIND_ACCESS),
            rideLeg(
                tripId = "ux-ic-1",
                line = icLine,
                headsign = "St. Gallen",
                from = bern,
                fromPlatform = "7",
                to = zurich,
                toPlatform = "12",
                dep = start + 240,
                arr = start + 3_720,
                delayMin = 2,
            ),
        )
    }

    fun transferJourney(nowSec: Int = EngineClock.nowS().toInt()): Journey {
        val start = nowSec + 19 * 60
        val leg1Dep = start + 180
        val leg1Arr = leg1Dep + 1_800
        val leg2Dep = leg1Arr + 480
        val leg2Arr = leg2Dep + 2_100
        return journey(
            "ux-transfer-ir16",
            walkLeg(start, 180, WalkKind.WALK_KIND_ACCESS),
            rideLeg(
                tripId = "ux-ir-16",
                line = irLine,
                headsign = "Olten",
                from = bern,
                fromPlatform = "12",
                to = olten,
                toPlatform = "7",
                dep = leg1Dep,
                arr = leg1Arr,
                delayMin = 1,
            ),
            walkLeg(leg1Arr, 180, WalkKind.WALK_KIND_TRANSFER),
            rideLeg(
                tripId = "ux-s-23",
                line = sLine,
                headsign = "Zürich HB",
                from = olten,
                fromPlatform = "4",
                to = zurich,
                toPlatform = "9",
                dep = leg2Dep,
                arr = leg2Arr,
            ),
        )
    }

    fun planResponse(nowSec: Int = EngineClock.nowS().toInt()): PlanResponse =
        PlanResponse.newBuilder()
            .setFrom(bern)
            .setTo(zurich)
            .addJourneys(directJourney(nowSec))
            .addJourneys(transferJourney(nowSec))
            .build()
            .chosen()

    fun savedJourneyShare(nowSec: Int = EngineClock.nowS().toInt()): Triple<SharedTrip, Int, Int> {
        val j = directJourney(nowSec)
        val share = buildShare(bern, zurich, j)
        return Triple(share, j.dep, j.arr)
    }

    fun boardResponse(nowSec: Int = EngineClock.nowS().toInt()): DeparturesResponse {
        val serviceDate = LocalDate.now(swissZone).toString()
        val qA = quay(boardStation, "A", QuayAccess.QUAY_ACCESS_AUTONOMOUS)
        val qB = quay(boardStation, "B", QuayAccess.QUAY_ACCESS_NOT_ACCESSIBLE)
        val q7 = quay(boardStation, "7", QuayAccess.QUAY_ACCESS_AUTONOMOUS)
        return DeparturesResponse.newBuilder()
            .setStation(boardStation)
            .setRealtime(true)
            .addQuays(qA)
            .addQuays(qB)
            .addQuays(q7)
            .addDepartures(
                Departure.newBuilder()
                    .setTripId("ux-tram-A")
                    .setSeq(1)
                    .setServiceDate(serviceDate)
                    .setHeadsign("Wabern")
                    .setQuayId(qA.id)
                    .setDep(nowSec + 300)
                    .setAimedDep(nowSec + 180)
                    .setLine(tramLine)
                    .setLive(true),
            )
            .addDepartures(
                Departure.newBuilder()
                    .setTripId("ux-tram-B")
                    .setSeq(1)
                    .setServiceDate(serviceDate)
                    .setHeadsign("Wankdorf Bahnhof")
                    .setQuayId(qB.id)
                    .setDep(nowSec + 480)
                    .setAimedDep(nowSec + 480)
                    .setLine(tramLine)
                    .setLive(true),
            )
            .addDepartures(
                Departure.newBuilder()
                    .setTripId("ux-rail-7")
                    .setSeq(1)
                    .setServiceDate(serviceDate)
                    .setHeadsign("St. Gallen")
                    .setQuayId(q7.id)
                    .setDep(nowSec + 660)
                    .setAimedDep(nowSec + 600)
                    .setLine(icLine)
                    .setLive(true),
            )
            .build()
    }

    fun tramTrip(nowSec: Int = EngineClock.nowS().toInt()): Trip =
        Trip.newBuilder()
            .setTripId("ux-tram-A")
            .setServiceDate(LocalDate.now(swissZone).toString())
            .setLine(tramLine)
            .setHeadsign("Wabern")
            .addCalls(
                stopCall(
                    place = boardStation,
                    platform = "A",
                    seq = 1,
                    dep = nowSec + 300,
                    aimedDep = nowSec + 180,
                    live = true,
                    access = QuayAccess.QUAY_ACCESS_AUTONOMOUS,
                ),
            )
            .addCalls(
                stopCall(
                    place = wabern,
                    platform = "D",
                    seq = 2,
                    arr = nowSec + 900,
                    aimedArr = nowSec + 900,
                    access = QuayAccess.QUAY_ACCESS_AUTONOMOUS,
                ),
            )
            .build()

    fun offlineClient(
        planRequests: CopyOnWriteArrayList<PlanRequest> = CopyOnWriteArrayList(),
        sides: EngineSides? = null,
        nowSecProvider: () -> Int = { EngineClock.nowS().toInt() },
    ): KanteClient =
        KanteClient(
            sides = sides,
            http =
                OkHttpClient.Builder()
                    .addInterceptor { chain ->
                        val req = chain.request()
                        val nowSec = nowSecProvider()
                        val body: MessageLite =
                            when (val rpc = req.url.pathSegments.last()) {
                                "Search" -> {
                                    val b = Buffer()
                                    req.body!!.writeTo(b)
                                    b.skip(5)
                                    val query = SearchRequest.parseFrom(b.readByteArray()).q.trim().lowercase()
                                    SearchResponse.newBuilder()
                                        .apply {
                                            when {
                                                query.startsWith("ber") -> {
                                                    addResults(bern)
                                                    addResults(cafe)
                                                }
                                                query.startsWith("z") -> addResults(zurich)
                                                else -> {
                                                    addResults(bern)
                                                    addResults(zurich)
                                                }
                                            }
                                        }
                                        .build()
                                }
                                "Plan" -> {
                                    val b = Buffer()
                                    req.body!!.writeTo(b)
                                    b.skip(5)
                                    planRequests += PlanRequest.parseFrom(b.readByteArray())
                                    planResponse(nowSec)
                                }
                                "Departures" -> boardResponse(nowSec)
                                "GetTrip" -> {
                                    val b = Buffer()
                                    req.body!!.writeTo(b)
                                    b.skip(5)
                                    if (TripRequest.parseFrom(b.readByteArray()).id == "ux-tram-A") tramTrip(nowSec)
                                    else throw IOException("Offline fixture has no trip for request")
                                }
                                else -> throw IOException("Offline UX test has no fixture for $rpc")
                            }
                        val frame = Buffer()
                        fun emit(flag: Int, data: ByteArray) {
                            frame.writeByte(flag).writeInt(data.size).write(data)
                        }
                        emit(0, body.toByteArray())
                        emit(128, "grpc-status: 0\r\n".toByteArray())
                        Response.Builder()
                            .request(req)
                            .protocol(Protocol.HTTP_2)
                            .code(200)
                            .message("OK")
                            .header("Content-Type", "application/grpc-web+proto")
                            .body(frame.readByteArray().toResponseBody())
                            .build()
                    }
                    .build(),
        )
}

/**
 * Mounts the real [Santiago] app in inspection mode (omitting only native MapLibre GL), applying [fontScale]
 * consistently to both [LocalDensity] and [LocalConfiguration] and keeping motion reduced for deterministic Robolectric
 * assertions and crisp opt-in screenshots.
 */
internal fun mountPhoneExperience(
    activity: ComponentActivity,
    ui: ComposeTestRule,
    model: Planner,
    fontScale: Float = 1f,
    layoutDirectionOverride: LayoutDirection? = null,
    onEnvironment: ((LayoutDirection, Boolean) -> Unit)? = null,
) {
    activity.setContent {
        val dark = model.settings.theme == "dark"
        CompositionLocalProvider(LocalInspectionMode provides true) {
            SantiagoTheme(model.settings.language, dark) {
                val baseDensity = LocalDensity.current
                val baseConfig = LocalConfiguration.current
                val scaledConfig =
                    Configuration(baseConfig).apply {
                        this.fontScale = fontScale
                    }
                val direction = layoutDirectionOverride ?: LocalLayoutDirection.current
                CompositionLocalProvider(
                    LocalDensity provides Density(density = baseDensity.density, fontScale = fontScale),
                    LocalConfiguration provides scaledConfig,
                    LocalLayoutDirection provides direction,
                    LocalReducedMotion provides true,
                ) {
                    onEnvironment?.invoke(LocalLayoutDirection.current, LocalLiquidGlassEnabled.current)
                    Santiago(model, dark)
                }
            }
        }
    }
    ui.waitForIdle()
}

/**
 * Captures a PNG into `build/reports/screens/` only when `-PsantiagoScreens` is passed so the normal unit test suite
 * stays fast.
 */
internal fun saveExperienceScreenshot(ui: ComposeTestRule, name: String) {
    val dest = System.getProperty("santiago.uiDir")?.let(::File) ?: return
    dest.mkdirs()
    val bitmap = ui.onRoot().captureToImage().asAndroidBitmap()
    File(dest, "$name.png").outputStream().use { out ->
        bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
    }
}

internal fun awaitExperienceDictionary(ui: ComposeTestRule, context: Context, language: String) {
    val engine = AppLocalization.engine(context)
    ui.waitUntil(12_000) {
        Shadows.shadowOf(Looper.getMainLooper()).idle()
        val snap = engine.state.value
        snap.language == language && !snap.loading
    }
    ui.waitForIdle()
}

internal fun rootViewport(ui: ComposeTestRule): Rect =
    ui.onAllNodes(isRoot(), useUnmergedTree = true).onFirst().fetchSemanticsNode().boundsInRoot

internal fun journeyCardMatcher(lineLabel: String): SemanticsMatcher =
    hasClickAction() and
        SemanticsMatcher.keyIsDefined(SemanticsProperties.Selected) and
        hasContentDescription(lineLabel, substring = true)

internal fun boardDepartureRowMatcher(
    headsign: String,
    followLabel: String = "Follow vehicle",
): SemanticsMatcher =
    hasClickAction() and
        hasContentDescription(headsign, substring = true) and
        hasContentDescription(followLabel, substring = true).not()

internal fun boardFollowButtonMatcher(
    headsign: String,
    followLabel: String = "Follow vehicle",
): SemanticsMatcher =
    hasClickAction() and
        hasContentDescription("$followLabel:", substring = true) and
        hasContentDescription(headsign, substring = true)

internal fun SemanticsNodeInteraction.assertReachableWithinRoot(
    ui: ComposeTestRule,
    label: String,
    tolerancePx: Float = 2f,
): Rect {
    assertIsDisplayed()
    val bounds = fetchSemanticsNode().boundsInRoot
    val root = rootViewport(ui)
    assertTrue("$label must have positive size ($bounds)", bounds.width > 0f && bounds.height > 0f)
    assertTrue(
        "$label ($bounds) must stay inside viewport ($root)",
        bounds.left >= root.left - tolerancePx &&
            bounds.right <= root.right + tolerancePx &&
            bounds.top >= root.top - tolerancePx &&
            bounds.bottom <= root.bottom + tolerancePx,
    )
    return bounds
}

internal fun SemanticsNodeInteraction.assertReachableHorizontally(
    ui: ComposeTestRule,
    label: String,
    tolerancePx: Float = 2f,
): Rect {
    assertIsDisplayed()
    val bounds = fetchSemanticsNode().boundsInRoot
    val root = rootViewport(ui)
    assertTrue("$label must have positive size ($bounds)", bounds.width > 0f && bounds.height > 0f)
    assertTrue(
        "$label ($bounds) must stay within horizontal viewport ($root)",
        bounds.left >= root.left - tolerancePx && bounds.right <= root.right + tolerancePx,
    )
    return bounds
}

internal fun assertRectsDoNotOverlap(
    firstLabel: String,
    first: Rect,
    secondLabel: String,
    second: Rect,
    tolerancePx: Float = 0.5f,
) {
    val overlapX = first.left < second.right - tolerancePx && second.left < first.right - tolerancePx
    val overlapY = first.top < second.bottom - tolerancePx && second.top < first.bottom - tolerancePx
    assertFalse("$firstLabel ($first) must not overlap $secondLabel ($second)", overlapX && overlapY)
}

internal fun assertClearsAbove(
    upperLabel: String,
    upper: Rect,
    lowerLabel: String,
    lower: Rect,
    minGapPx: Float = 0f,
) {
    assertTrue(
        "$upperLabel bottom (${upper.bottom}) must clear $lowerLabel top (${lower.top}) by >= $minGapPx px",
        upper.bottom <= lower.top - minGapPx + 1f,
    )
}

@Composable
internal fun BackdropCanvas(dark: Boolean, content: @Composable () -> Unit) {
    // Provides a high-contrast map-like backdrop under chrome during opt-in glass comparisons.
    Box(
        modifier =
            Modifier.fillMaxSize()
                .background(
                    Brush.verticalGradient(
                        if (dark) {
                            listOf(
                                Color(0xFF142130),
                                Color(0xFF1D3549),
                                Color(0xFF222A33),
                            )
                        } else {
                            listOf(
                                Color(0xFFD6E6F2),
                                Color(0xFFE7EFE0),
                                Color(0xFFEDE8DC),
                            )
                        },
                    ),
                ),
    ) {
        content()
    }
}
