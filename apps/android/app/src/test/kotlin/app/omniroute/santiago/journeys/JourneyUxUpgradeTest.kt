package app.omniroute.santiago.journeys

import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.kante.asRef
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.ui.LocalReducedMotion
import app.omniroute.santiago.ui.SantiagoTheme
import app.omniroute.santiago.ui.replanJourneyPreservingConstraints
import com.google.protobuf.MessageLite
import java.util.concurrent.CopyOnWriteArrayList
import kante.v1.AlertKind
import kante.v1.AlertSeverity
import kante.v1.Journey
import kante.v1.JourneyAlert
import kante.v1.Leg
import kante.v1.Mode
import kante.v1.Place
import kante.v1.PlaceKind
import kante.v1.PlanRequest
import kante.v1.PlanResponse
import kante.v1.Quay
import kante.v1.RideLeg
import kante.v1.Stairs
import kante.v1.StopCall
import kante.v1.Walk
import kante.v1.WalkKind
import kante.v1.WalkStep
import kante.v1.WalkStepKind
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.Buffer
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
import santiago.android.v1.SessionSnapshot

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w360dp-h800dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class JourneyUxUpgradeTest {
    @get:Rule val ui = createEmptyComposeRule()
    private lateinit var host: ActivityController<ComponentActivity>

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
    }

    @After
    fun tearDown() {
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    private fun stopCall(
        station: String,
        seq: Int,
        platform: String = "",
        plannedPlatform: String = "",
        dep: Int? = null,
        aimedDep: Int? = dep,
        arr: Int? = null,
        aimedArr: Int? = arr,
        live: Boolean = false,
        skipped: Boolean = false,
    ): StopCall =
        StopCall.newBuilder()
            .setQuay(
                Quay.newBuilder()
                    .setStationName(station)
                    .setStationId("st:${station.lowercase()}")
                    .setId("ch:1:sloid:${station.lowercase()}:$seq")
                    .setLabel(platform),
            )
            .setSeq(seq)
            .setLive(live)
            .setSkipped(skipped)
            .apply {
                if (plannedPlatform.isNotEmpty()) setPlannedLabel(plannedPlatform)
                if (dep != null) setDep(dep)
                if (aimedDep != null) setAimedDep(aimedDep)
                if (arr != null) setArr(arr)
                if (aimedArr != null) setAimedArr(aimedArr)
            }
            .build()

    private fun railRide(
        id: String,
        category: String,
        name: String,
        from: String,
        to: String,
        dep: Int,
        arr: Int,
        fromPlatform: String = "7",
        toPlatform: String = "12",
        plannedFromPlatform: String = "",
        delayMin: Int = 0,
        cancelled: Boolean = false,
        intermediate: List<StopCall> = emptyList(),
    ): Leg =
        Leg.newBuilder()
            .setRide(
                RideLeg.newBuilder()
                    .setTripId(id)
                    .setServiceDate("20261221")
                    .setLine(testLine(Mode.MODE_RAIL, category, name, "SBB"))
                    .setHeadsign(to)
                    .setCancelled(cancelled)
                    .setFrom(
                        stopCall(
                            station = from,
                            seq = 1,
                            platform = fromPlatform,
                            plannedPlatform = plannedFromPlatform,
                            dep = dep,
                            aimedDep = dep - delayMin * 60,
                            live = delayMin != 0,
                        ),
                    )
                    .addAllIntermediate(intermediate)
                    .setTo(stopCall(station = to, seq = 10, platform = toPlatform, arr = arr, aimedArr = arr)),
            )
            .build()

    private fun walkLeg(dep: Int, durationS: Int, kind: WalkKind = WalkKind.WALK_KIND_TRANSFER): Leg =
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

    private fun assertFullTextNotTruncated(text: String) {
        val node = ui.onNodeWithText(text, useUnmergedTree = true).assertIsDisplayed().fetchSemanticsNode()
        val layouts = mutableListOf<TextLayoutResult>()
        val ok = node.config.getOrNull(SemanticsActions.GetTextLayoutResult)?.action?.invoke(layouts) == true
        assertTrue("Expected TextLayoutResult for <$text>", ok && layouts.isNotEmpty())
        val layout = layouts.first()
        assertFalse("Text <$text> must not overflow vertically", layout.didOverflowHeight)
        assertEquals(
            "Every character of severe disruption text must be visible",
            text.length,
            layout.getLineEnd(layout.lineCount - 1, visibleEnd = true),
        )
        for (line in 0 until layout.lineCount) {
            assertFalse("Line $line of <$text> must not be ellipsized", layout.isLineEllipsized(line))
        }
    }

    @Test
    fun cannotStartReasonAndViableAlternativeRespectUserConstraints() {
        val now = T.toLong()
        val cancelled = trip("cancelled", ride("c1", 600, 1800) { setCancelled(true) })
        val computedMissed =
            trip(
                    "missed-walk",
                    ride("m1", 600, 1200),
                    walk(1200, 300),
                    ride("m2", 1320, 2100), // 120 s gap < 300 s walk -> spare = -180 s
                )
                .changesSaid(stand = false)
        val ended = trip("ended", ride("e1", -1200, -300))
        val pastDeparture = trip("departed", ride("d1", -120, 1200))
        val longWalkOption = trip("long-walk", ride("lw1", 720, 1900), alert = AlertKind.ALERT_KIND_LONG_WALK)
        val goodNext = trip("good-next", ride("g1", 900, 2100))
        val goodEarlier = trip("good-earlier", ride("g0", 300, 1500))
        val shortWalk = trip("walk-short", walk(0, 720, WalkKind.WALK_KIND_DIRECT))
        val longDirectWalk = trip("walk-long", walk(0, 1800, WalkKind.WALK_KIND_DIRECT))

        assertEquals(
            JourneyCannotStartReason.CANCELLED,
            journeyCannotStartReason(cancelled, transfers(cancelled.parts()), now),
        )
        assertEquals(
            JourneyCannotStartReason.MISSED,
            journeyCannotStartReason(computedMissed, transfers(computedMissed.parts()), now),
        )
        assertEquals(
            JourneyCannotStartReason.ENDED,
            journeyCannotStartReason(ended, transfers(ended.parts()), now),
        )
        assertEquals(
            JourneyCannotStartReason.NONE,
            journeyCannotStartReason(goodNext, transfers(goodNext.parts()), now),
        )

        // Skips cancelled, missed, ended, already-departed, and prefers compliant ride over long-walk ride
        val plan = offer(ended, pastDeparture, cancelled, computedMissed, longWalkOption, goodNext)
        assertEquals(
            goodNext,
            findViableAlternative(plan, cancelled, now, arriveBy = false, maxWalkMin = 20f),
        )

        // Arrive-by picks the latest viable ride arriving by the disrupted trip's arrival
        val arrivePlan = offer(goodEarlier, cancelled, goodNext)
        assertEquals(
            goodEarlier,
            findViableAlternative(arrivePlan, cancelled, now, arriveBy = true, maxWalkMin = 20f),
        )

        // Direct walk fallback strictly enforces maxWalkMin
        assertNull(
            findViableAlternative(offer(cancelled, direct = longDirectWalk), cancelled, now, maxWalkMin = 15f),
        )
        assertEquals(
            shortWalk,
            findViableAlternative(offer(cancelled, direct = shortWalk), cancelled, now, maxWalkMin = 15f),
        )
    }

    @Test
    @Config(qualifiers = "w360dp-h800dp-mdpi")
    fun severeDisruptionNoticeNeverTruncatesAndFutureLiveDelayShowsAt360dp() {
        val now = EngineClock.nowS().toInt()
        val severeText = "Rail replacement buses operate between Olten and Aarau until 18:30; allow 15 minutes extra."
        val disruptedRide =
            railRide(
                id = "ic-disrupt",
                category = "IC",
                name = "1",
                from = "Bern",
                to = "Zürich HB",
                dep = now + 900,
                arr = now + 4500,
                fromPlatform = "43/44",
                plannedFromPlatform = "12",
                delayMin = 4,
            )
        val disrupted =
            trip("severe-1", disruptedRide)
                .toBuilder()
                .addAlerts(
                    JourneyAlert.newBuilder()
                        .setKind(AlertKind.ALERT_KIND_OTHER)
                        .setSeverity(AlertSeverity.ALERT_SEVERITY_SEVERE)
                        .setText(severeText),
                )
                .build()

        // Departs > 90 minutes from now (so countdown message is empty), yet already carries a live +8 min delay
        val laterDelayedRide =
            railRide(
                id = "ic-later",
                category = "IC",
                name = "8",
                from = "Bern",
                to = "Zürich HB",
                dep = now + 5400,
                arr = now + 9000,
                fromPlatform = "6",
                delayMin = 8,
            )
        val laterDelayed = trip("later-delay", laterDelayedRide)
        val plan = offer(disrupted, laterDelayed)

        // 1. Light, LTR, normal 1.0x at 360dp
        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme(language = "en", dark = false) {
                    JourneyResults(
                        plan = plan,
                        onSelect = {},
                        selected = disrupted,
                        modifier = Modifier.fillMaxSize(),
                    )
                }
            }
        }
        ui.waitForIdle()
        assertFullTextNotTruncated(severeText)
        ui.onNodeWithContentDescription("Platform 43/44, changed from 12", useUnmergedTree = true).assertIsDisplayed()
        ui.onNodeWithContentDescription("8 minutes late", useUnmergedTree = true).assertIsDisplayed()

        // 2. Dark, RTL, 1.3x font scale at 360dp
        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme(language = "en", dark = true) {
                    val base = LocalDensity.current
                    CompositionLocalProvider(
                        LocalDensity provides Density(density = base.density, fontScale = 1.3f),
                        LocalLayoutDirection provides LayoutDirection.Rtl,
                    ) {
                        JourneyResults(
                            plan = plan,
                            onSelect = {},
                            selected = disrupted,
                            modifier = Modifier.fillMaxSize(),
                        )
                    }
                }
            }
        }
        ui.waitForIdle()
        assertFullTextNotTruncated(severeText)
        ui.onNodeWithContentDescription("8 minutes late", useUnmergedTree = true).assertIsDisplayed()

        // 3. Trip details also retains the >60 min live delay in its header at 360dp 1.3x
        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme(language = "en", dark = true) {
                    val base = LocalDensity.current
                    CompositionLocalProvider(
                        LocalDensity provides Density(density = base.density, fontScale = 1.3f),
                    ) {
                        Box(Modifier.size(width = 360.dp, height = 800.dp)) {
                            JourneyDetails(
                                journey = laterDelayed,
                                onBack = {},
                                modifier = Modifier.fillMaxSize(),
                            )
                        }
                    }
                }
            }
        }
        ui.waitForIdle()
        val detailDelays = ui.onAllNodesWithContentDescription("8 minutes late", useUnmergedTree = true)
        detailDelays.assertCountEquals(2)
        detailDelays[0].assertIsDisplayed()
        detailDelays[1].assertIsDisplayed()
    }

    @Test
    @Config(qualifiers = "w360dp-h640dp-mdpi")
    fun cancelledMissedAndEndedDetailsOfferWorkingAlternativeAndReplan() {
        val now = EngineClock.nowS().toInt()
        val cancelledJourney =
            trip(
                "j-cancelled",
                railRide("c1", "IC", "1", "Bern", "Zürich HB", now + 600, now + 4200, cancelled = true),
            )
        val alternativeJourney =
            trip(
                "j-alt",
                railRide("a1", "IC", "8", "Bern", "Zürich HB", now + 1200, now + 4800, fromPlatform = "5"),
            )
        val missedJourney =
            trip(
                    "j-missed",
                    railRide(
                        "m1",
                        "IR",
                        "16",
                        "Bern",
                        "Olten",
                        now + 600,
                        now + 2400,
                        fromPlatform = "4",
                        toPlatform = "7",
                    ),
                    walkLeg(now + 2400, 300),
                    railRide("m2", "IC", "5", "Olten", "Zürich HB", now + 2520, now + 4200, fromPlatform = "2"),
                )
                .changesSaid(stand = false)
        val endedJourney =
            trip(
                "j-ended",
                railRide("e1", "IC", "1", "Bern", "Zürich HB", now - 4200, now - 600),
            )

        var pickedAlt: Journey? = null
        var replanned = 0

        // 1. Cancelled journey with viable alternative + Replan
        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme(language = "en", dark = false) {
                    Box(Modifier.size(width = 360.dp, height = 640.dp)) {
                        JourneyDetails(
                            journey = cancelledJourney,
                            onBack = {},
                            actions =
                                JourneyActions(
                                    onFollow = {},
                                    onShare = {},
                                    onSave = {},
                                    onMore = {},
                                    alternative = alternativeJourney,
                                    onSelectAlternative = { pickedAlt = it },
                                    onReplan = { replanned++ },
                                ),
                            from = "Bern",
                            to = "Zürich HB",
                            modifier = Modifier.fillMaxSize(),
                        )
                    }
                }
            }
        }
        ui.waitForIdle()
        ui.onAllNodesWithText("Cancelled").onFirst().assertIsDisplayed()
        ui.onNodeWithText("Next available connection").assertIsDisplayed()
        ui.onNodeWithText("Start").assertDoesNotExist()
        ui.onAllNodesWithText("Replan").onFirst().assertIsDisplayed().performClick()
        assertEquals(1, replanned)
        ui.onNodeWithText(swissTime(alternativeJourney.dep) + " – " + swissTime(alternativeJourney.arr))
            .assertIsDisplayed()
            .performClick()
        assertEquals("j-alt", pickedAlt?.id)

        // 2. Missed-connection journey (detected from transfer geometry) shows honest Missed status + Replan
        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme(language = "en", dark = true) {
                    Box(Modifier.size(width = 360.dp, height = 640.dp)) {
                        JourneyDetails(
                            journey = missedJourney,
                            onBack = {},
                            actions =
                                JourneyActions(
                                    onFollow = {},
                                    onReplan = { replanned++ },
                                ),
                            modifier = Modifier.fillMaxSize(),
                        )
                    }
                }
            }
        }
        ui.waitForIdle()
        assertFullTextNotTruncated("Not enough time to change at Olten · IC 5 leaves " + swissTime(now + 2520))
        ui.onNodeWithText("Start").assertDoesNotExist()
        ui.onAllNodesWithText("Replan").onFirst().performClick()
        assertEquals(2, replanned)

        // 3. Ended journey offers Replan without dead Start button
        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme(language = "en", dark = false) {
                    Box(Modifier.size(width = 360.dp, height = 640.dp)) {
                        JourneyDetails(
                            journey = endedJourney,
                            onBack = {},
                            actions =
                                JourneyActions(
                                    onFollow = {},
                                    onReplan = { replanned++ },
                                ),
                            modifier = Modifier.fillMaxSize(),
                        )
                    }
                }
            }
        }
        ui.waitForIdle()
        ui.onAllNodesWithText("This journey has ended").onFirst().assertIsDisplayed()
        ui.onAllNodesWithText("Replan").onFirst().performClick()
        assertEquals(3, replanned)

        // 4. Backwards compatibility: without onReplan, Start stays disabled
        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme(language = "en", dark = false) {
                    Box(Modifier.size(width = 360.dp, height = 640.dp)) {
                        JourneyDetails(
                            journey = cancelledJourney,
                            onBack = {},
                            actions = JourneyActions(onFollow = {}),
                            modifier = Modifier.fillMaxSize(),
                        )
                    }
                }
            }
        }
        ui.waitForIdle()
        ui.onNodeWithText("Start").assertIsDisplayed().assertIsNotEnabled()
    }

    @Test
    fun replanPreservesAccessibilityAndRoutingConstraintsThroughPlanner() {
        val requests = CopyOnWriteArrayList<PlanRequest>()
        val bern =
            Place.newBuilder()
                .setName("Bern")
                .setId("st:Parentch:1:sloid:7000")
                .setPos(coord(46.9487, 7.4392))
                .setKind(PlaceKind.PLACE_KIND_STATION)
                .build()
        val zurich =
            Place.newBuilder()
                .setName("Zürich HB")
                .setId("st:Parentch:1:sloid:3000")
                .setPos(coord(47.3782, 8.5402))
                .setKind(PlaceKind.PLACE_KIND_STATION)
                .build()
        val now = EngineClock.nowS().toInt()
        val freshReply =
            PlanResponse.newBuilder()
                .setFrom(bern)
                .setTo(zurich)
                .addJourneys(trip("fresh-1", railRide("f1", "IC", "1", "Bern", "Zürich HB", now + 900, now + 4500)))
                .build()
                .chosen()

        val client =
            KanteClient(
                http =
                    OkHttpClient.Builder()
                        .addInterceptor { chain ->
                            val req = chain.request()
                            val body: MessageLite =
                                when (req.url.pathSegments.last()) {
                                    "Plan" -> {
                                        val b = Buffer()
                                        req.body!!.writeTo(b)
                                        b.skip(5)
                                        requests += PlanRequest.parseFrom(b.readByteArray())
                                        freshReply
                                    }
                                    else -> throw java.io.IOException("Unexpected RPC")
                                }
                            val frame = Buffer()
                            frame.writeByte(0).writeInt(body.toByteArray().size).write(body.toByteArray())
                            frame
                                .writeByte(128)
                                .writeInt("grpc-status: 0\r\n".length)
                                .write("grpc-status: 0\r\n".toByteArray())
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

        val model = Planner(host.get().application, client)
        model.ready = true
        model.settings.update(
            model.settings.prefs.copy(
                wheelchair = true,
                stepFree = true,
                noEscalators = true,
                extraChangeMin = 5,
                maxWalkMin = 10,
                lessOutside = true,
            ),
        )
        model.origin = bern
        model.destination = zurich
        model.time = now - 3600
        model.arriveBy = false

        val endedJourney = trip("ended", railRide("e1", "IC", "1", "Bern", "Zürich HB", now - 3600, now - 600))
        replanJourneyPreservingConstraints(model, endedJourney, bern, zurich, nowSec = now)
        ui.waitUntil(12_000) {
            Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
            requests.size >= 1 && !model.loading
        }
        assertNull("Ended journey replan resets past time to now", model.time)
        assertFalse(model.arriveBy)
        assertTrue(requests.all { it.options.wheelchair })
        assertTrue(requests.all { it.options.stairs == Stairs.STAIRS_NEVER })
        assertTrue(requests.all { !it.options.escalators })
        assertTrue(
            "Primary plan request must preserve transferMarginS=300 and maxWalkMin=10f",
            requests.any { it.options.transferMarginS == 300 && it.options.maxWalkMin == 10f },
        )
        assertTrue(model.settings.prefs.lessOutside)

        // A cancelled future departure keeps the passenger's depart-at query and all options. It must not jump
        // to the cancelled service's departure + 60 s: that skipped valid earlier alternatives (the old,
        // unsafe expectation here was `time >= futureDep + 60`).
        val futureDep = now + 7200
        val askedAt = futureDep - 1800
        val futureCancelled =
            trip(
                "future-cancelled",
                railRide("fc1", "IC", "1", "Bern", "Zürich HB", futureDep, futureDep + 3600, cancelled = true),
            )
        model.time = askedAt
        model.arriveBy = false
        model.plan = offer(futureCancelled)
        model.active = futureCancelled
        model.stack.clear()
        model.stack.add(Panel.Results)
        model.stack.add(Panel.Details)
        val beforeCount = requests.size
        replanJourneyPreservingConstraints(model, futureCancelled, bern, zurich, nowSec = now)
        ui.waitUntil(12_000) {
            Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
            requests.size > beforeCount && !model.loading
        }
        assertNotNull(model.time)
        assertEquals("Recovery keeps the original depart-at query", askedAt, model.time)
        assertEquals(askedAt, requests.last().time)
        val followUp = requests.drop(beforeCount)
        assertTrue(followUp.all { it.options.wheelchair })
        assertTrue(followUp.all { it.options.stairs == Stairs.STAIRS_NEVER })
        assertTrue(followUp.all { !it.options.escalators })
        assertTrue(followUp.any { it.options.transferMarginS == 300 && it.options.maxWalkMin == 10f })
        assertTrue(model.settings.prefs.lessOutside)
    }

    @Test
    @Config(qualifiers = "w360dp-h800dp-mdpi")
    fun moreSheetDisplaysRouteConstraintsActionsAndOptionsAt360dpLargeTextDarkRtl() {
        val now = EngineClock.nowS().toInt()
        val journey =
            trip(
                "more-trip",
                railRide("ic1", "IC", "1", "Bern", "Zürich HB", now + 900, now + 4500),
            )
        var dismissed = 0
        var savedClicks = 0
        var optionsClicks = 0
        var classicClicks = 0

        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme(language = "en", dark = true) {
                    val base = LocalDensity.current
                    CompositionLocalProvider(
                        LocalDensity provides Density(density = base.density, fontScale = 1.3f),
                        LocalLayoutDirection provides LayoutDirection.Rtl,
                    ) {
                        JourneyMoreSheetContent(
                            journey = journey,
                            from = "Bern",
                            to = "Zürich HB",
                            saved = false,
                            reminded = false,
                            following = false,
                            cannotStart = JourneyCannotStartReason.NONE,
                            constraintsSummary = "Wheelchair accessible · +5 min · Less outside",
                            onDismiss = { dismissed++ },
                            onReplan = {},
                            onReminder = {},
                            onSave = { savedClicks++ },
                            onShare = {},
                            onTickets = {},
                            onFares = {},
                            onOptions = { optionsClicks++ },
                            onTime = {},
                            onClassic = { classicClicks++ },
                        )
                    }
                }
            }
        }
        ui.waitForIdle()

        ui.onNodeWithText("Bern → Zürich HB").assertIsDisplayed()
        ui.onNodeWithText("Wheelchair accessible · +5 min · Less outside").performScrollTo().assertIsDisplayed()
        ui.onNodeWithText("Remind me when to leave").performScrollTo().assertIsDisplayed()
        ui.onNodeWithText("Share journey").performScrollTo().assertIsDisplayed()
        ui.onNodeWithText("Get ticket").performScrollTo().assertIsDisplayed()
        ui.onNodeWithText("Fare optimizer").performScrollTo().assertIsDisplayed()
        ui.onNodeWithText("Date and time").performScrollTo().assertIsDisplayed()

        ui.onNodeWithText("Save journey").performScrollTo().performClick()
        assertEquals(1, savedClicks)
        assertEquals(1, dismissed)

        ui.onNodeWithText("Travel options").performScrollTo().performClick()
        assertEquals(1, optionsClicks)

        ui.onNodeWithText("Classic map").performScrollTo().performClick()
        assertEquals(1, classicClicks)
    }

    @Test
    @Config(qualifiers = "w360dp-h800dp-mdpi")
    fun rideBlockLiveTagAndCrossPlatformTransferStayReadableAt360dpLargeTextReducedMotion() {
        val now = EngineClock.nowS().toInt()
        val midStop = stopCall("Aarau", seq = 5, arr = now + 2100, dep = now + 2160)
        val firstLeg =
            railRide(
                id = "ic-airport",
                category = "IC",
                name = "8",
                from = "Zürich Flughafen",
                to = "Olten",
                dep = now + 900,
                arr = now + 3000,
                fromPlatform = "43/44",
                toPlatform = "4",
                plannedFromPlatform = "12",
                delayMin = 4,
                intermediate = listOf(midStop),
            )
        val secondLeg =
            railRide(
                id = "ir-bern",
                category = "IR",
                name = "16",
                from = "Olten",
                to = "Bern",
                dep = now + 3420,
                arr = now + 5100,
                fromPlatform = "9",
                toPlatform = "6",
            )
        val journey = trip("readability-1", firstLeg, walkLeg(now + 3000, 180), secondLeg)

        host.get().setContent {
            CompositionLocalProvider(
                LocalInspectionMode provides true,
                LocalReducedMotion provides true,
            ) {
                SantiagoTheme(language = "en", dark = true) {
                    val base = LocalDensity.current
                    CompositionLocalProvider(
                        LocalDensity provides Density(density = base.density, fontScale = 1.3f),
                    ) {
                        Box(Modifier.size(width = 360.dp, height = 800.dp)) {
                            JourneyDetails(
                                journey = journey,
                                onBack = {},
                                actions =
                                    JourneyActions(
                                        onFollow = {},
                                        onTrain = {},
                                        onFollowVehicle = {},
                                        onStation = {},
                                    ),
                                modifier = Modifier.fillMaxSize(),
                            )
                        }
                    }
                }
            }
        }
        ui.waitForIdle()

        assertFullTextNotTruncated("Zürich Flughafen")
        val stationBounds =
            ui.onNodeWithText("Zürich Flughafen", useUnmergedTree = true)
                .assertIsDisplayed()
                .fetchSemanticsNode()
                .boundsInRoot
        assertTrue(
            "Station name ($stationBounds) must stay inside 360dp viewport",
            stationBounds.left >= -1f && stationBounds.right <= 361f,
        )
        val changedPlatNodes =
            ui.onAllNodesWithContentDescription("Platform 43/44, changed from 12", useUnmergedTree = true)
        changedPlatNodes.assertCountEquals(2)
        val boardPlatBounds = changedPlatNodes[1].assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        assertTrue(
            "Changed platform badge ($boardPlatBounds) must stay inside 360dp viewport",
            boardPlatBounds.left >= -1f && boardPlatBounds.right <= 361f,
        )
        val overlapsX =
            stationBounds.left < boardPlatBounds.right - 0.5f && boardPlatBounds.left < stationBounds.right - 0.5f
        val overlapsY =
            stationBounds.top < boardPlatBounds.bottom - 0.5f && boardPlatBounds.top < stationBounds.bottom - 0.5f
        assertFalse(
            "Station name ($stationBounds) and wrapped platform badge ($boardPlatBounds) must not overlap",
            overlapsX && overlapsY,
        )

        ui.onNodeWithText("Live times").assertIsDisplayed()
        ui.onAllNodesWithText("Follow").onFirst().assertIsDisplayed()
        ui.onAllNodesWithContentDescription("Platform 4", useUnmergedTree = true).assertCountEquals(2)
        ui.onAllNodesWithContentDescription("Platform 9", useUnmergedTree = true).assertCountEquals(2)

        // Expand intermediate stops to verify Aarau appears cleanly
        ui.onAllNodesWithText("2 stops", substring = true).onFirst().performScrollTo().performClick()
        ui.waitForIdle()
        ui.onNodeWithText("Aarau").performScrollTo().assertIsDisplayed()
    }

    @Test
    fun replanSafetyGuardsHealthyTripsDetachedStackLoadingAndSenderTiming() {
        val requests = CopyOnWriteArrayList<PlanRequest>()
        val bern =
            Place.newBuilder()
                .setName("Bern")
                .setId("st:Parentch:1:sloid:7000")
                .setPos(coord(46.9487, 7.4392))
                .setKind(PlaceKind.PLACE_KIND_STATION)
                .build()
        val zurich =
            Place.newBuilder()
                .setName("Zürich HB")
                .setId("st:Parentch:1:sloid:3000")
                .setPos(coord(47.3782, 8.5402))
                .setKind(PlaceKind.PLACE_KIND_STATION)
                .build()
        val now = EngineClock.nowS().toInt()
        val futureDep = now + 7200
        val healthy = trip("healthy-1", railRide("h1", "IC", "1", "Bern", "Zürich HB", futureDep, futureDep + 3600))
        val cancelled =
            trip(
                "cancel-arr",
                railRide("c1", "IC", "8", "Bern", "Zürich HB", futureDep, futureDep + 3600, cancelled = true),
            )
        val reply =
            PlanResponse.newBuilder()
                .setFrom(bern)
                .setTo(zurich)
                .setEarlier("earlier-cursor")
                .addJourneys(healthy)
                .addJourneys(cancelled)
                .build()
                .chosen()

        val client =
            KanteClient(
                http =
                    OkHttpClient.Builder()
                        .addInterceptor { chain ->
                            val req = chain.request()
                            val body: MessageLite =
                                when (req.url.pathSegments.last()) {
                                    "Plan" -> {
                                        val b = Buffer()
                                        req.body!!.writeTo(b)
                                        b.skip(5)
                                        requests += PlanRequest.parseFrom(b.readByteArray())
                                        reply
                                    }
                                    else -> throw java.io.IOException("Unexpected RPC")
                                }
                            val frame = Buffer()
                            frame.writeByte(0).writeInt(body.toByteArray().size).write(body.toByteArray())
                            frame
                                .writeByte(128)
                                .writeInt("grpc-status: 0\r\n".length)
                                .write("grpc-status: 0\r\n".toByteArray())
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

        val model = Planner(host.get().application, client)
        model.ready = true
        model.origin = bern
        model.destination = zurich
        model.settings.update(model.settings.prefs.copy(stepFree = true))

        // 1. Healthy future departure-time journey ("Update route") keeps exact chosen departure time
        model.time = futureDep
        model.arriveBy = false
        model.plan = reply
        model.active = healthy
        model.stack.clear()
        model.stack.add(Panel.Results)
        model.stack.add(Panel.Details)
        replanJourneyPreservingConstraints(model, healthy, bern, zurich, nowSec = now)
        ui.waitUntil(12_000) {
            Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
            requests.size >= 1 && !model.loading
        }
        assertEquals("Healthy departure-time update must not shift time +60s", futureDep, model.time)
        assertFalse(model.arriveBy)

        // 2. Healthy arrive-by journey refreshes at the same arrive-by time instead of paging earlier
        val arriveTarget = futureDep + 3600
        model.time = arriveTarget
        model.arriveBy = true
        model.plan = reply
        model.active = healthy
        model.stack.clear()
        model.stack.add(Panel.Results)
        model.stack.add(Panel.Details)
        val countBeforeHealthyArrive = requests.size
        replanJourneyPreservingConstraints(model, healthy, bern, zurich, nowSec = now)
        ui.waitUntil(12_000) {
            Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
            requests.size > countBeforeHealthyArrive && !model.loading
        }
        assertEquals("", requests.last().page)
        assertTrue(requests.last().arriveBy)
        assertEquals(arriveTarget, requests.last().time)

        // 3. Disrupted arrive-by with Details over an intermediate panel must not pop back into that panel
        model.time = arriveTarget
        model.arriveBy = true
        model.plan = reply
        model.active = cancelled
        model.stack.clear()
        model.stack.add(Panel.Results)
        model.stack.add(Panel.Board(bern))
        model.stack.add(Panel.Details)
        val countBeforeDetached = requests.size
        replanJourneyPreservingConstraints(model, cancelled, bern, zurich, nowSec = now)
        ui.waitUntil(12_000) {
            Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
            requests.size > countBeforeDetached && !model.loading
        }
        assertEquals("", requests.last().page)
        assertTrue(requests.last().arriveBy)
        assertEquals(Stairs.STAIRS_NEVER, requests.last().options.stairs)

        // 4. Disrupted arrive-by while loading must not pop Details into a no-op
        model.time = arriveTarget
        model.arriveBy = true
        model.plan = reply
        model.active = cancelled
        model.stack.clear()
        model.stack.add(Panel.Results)
        model.stack.add(Panel.Details)
        model.loading = true
        val countBeforeLoading = requests.size
        replanJourneyPreservingConstraints(model, cancelled, bern, zurich, nowSec = now)
        ui.waitUntil(12_000) {
            Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
            requests.size > countBeforeLoading && !model.loading
        }
        assertEquals("", requests.last().page)
        assertTrue(requests.last().arriveBy)

        // 5. Disrupted arrive-by from a shared link (senderTiming=true) replans with user options, not sender's page
        // cursor
        val senderReq = PlanRequest.newBuilder().setTo(zurich.asRef()).setTime(arriveTarget).setArriveBy(true).build()
        val snapshot =
            SessionSnapshot.newBuilder()
                .setPlan(reply)
                .setSelection(1)
                .setOrigin(bern)
                .setDestination(zurich)
                .setTime(arriveTarget)
                .setArriveBy(true)
                .setRequest(senderReq)
                .setSenderTiming(true)
                .build()
        model.stack.clear()
        model.restoreTask(snapshot, listOf(Panel.Results, Panel.Details))
        val countBeforeSender = requests.size
        replanJourneyPreservingConstraints(model, cancelled, bern, zurich, nowSec = now)
        ui.waitUntil(12_000) {
            Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
            requests.size > countBeforeSender && !model.loading
        }
        assertEquals("", requests.last().page)
        assertTrue(requests.last().arriveBy)
        assertEquals(Stairs.STAIRS_NEVER, requests.last().options.stairs)

        // 6. Disrupted arrive-by directly over Results pops to Results and pages earlier cursor
        model.time = arriveTarget
        model.arriveBy = true
        model.plan = reply
        model.active = cancelled
        model.stack.clear()
        model.stack.add(Panel.Results)
        model.stack.add(Panel.Details)
        val countBeforeEarlier = requests.size
        replanJourneyPreservingConstraints(model, cancelled, bern, zurich, nowSec = now)
        ui.waitUntil(12_000) {
            Shadows.shadowOf(android.os.Looper.getMainLooper()).idle()
            requests.size > countBeforeEarlier && !model.loading
        }
        assertEquals(Panel.Results, model.panel)
        assertEquals("earlier-cursor", requests.last().page)
        assertTrue(requests.last().arriveBy)
    }

    @Test
    @Config(qualifiers = "w411dp-h914dp-mdpi")
    fun midSheet411dpDetailsShowsBoardingStepAndResultsInlinesEarlierControl() {
        val now = EngineClock.nowS().toInt()
        val walkStart = now + 22 * 60 + 30
        val access =
            Leg.newBuilder()
                .setWalk(
                    Walk.newBuilder()
                        .setDep(walkStart)
                        .setArr(walkStart + 240)
                        .setDurationS(240)
                        .setDistanceM(297)
                        .setKind(WalkKind.WALK_KIND_ACCESS)
                        .apply {
                            for (step in 1..9) {
                                addSteps(
                                    WalkStep.newBuilder()
                                        .setText("Walk step $step")
                                        .setDistM(33)
                                        .setKind(WalkStepKind.WALK_STEP_KIND_WALK),
                                )
                            }
                        },
                )
                .build()
        val ic1 =
            railRide(
                id = "ic1-mid",
                category = "IC",
                name = "1",
                from = "Bern",
                to = "Zürich HB",
                dep = walkStart + 240,
                arr = walkStart + 3900,
                fromPlatform = "8",
                delayMin = 1,
            )
        val journey = trip("mid-411", access, ic1)

        // 1. JourneyDetails at 411x393dp mid-sheet keeps header, actions & fare pinned while exposing the IC 1 boarding
        // step
        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme(language = "en", dark = true) {
                    Box(Modifier.size(width = 411.dp, height = 393.dp)) {
                        JourneyDetails(
                            journey = journey,
                            onBack = {},
                            actions =
                                JourneyActions(
                                    onFollow = {},
                                    onAr = {},
                                    onTickets = {},
                                    onShare = {},
                                    onSave = {},
                                    onMore = {},
                                    onReminder = {},
                                    onStation = {},
                                    onTrain = {},
                                    onLeg = {},
                                    onStep = { _, _ -> },
                                ),
                            from = "Bern",
                            to = "Zürich HB",
                            onClose = {},
                            fare = {
                                Row(
                                    modifier = Modifier.fillMaxWidth().heightIn(min = 24.dp),
                                    horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.End),
                                    verticalAlignment = Alignment.CenterVertically,
                                ) {
                                    Text("CHF 28", fontWeight = FontWeight.Bold)
                                    Text("Half Fare · 2nd class")
                                }
                            },
                            modifier = Modifier.fillMaxSize(),
                        )
                    }
                }
            }
        }
        ui.waitForIdle()

        val startBounds = ui.onNodeWithText("Start").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        val fareBounds =
            ui.onNodeWithText("CHF 28", useUnmergedTree = true).assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        assertTrue(
            "Pinned fare ($fareBounds) must sit below Start ($startBounds)",
            fareBounds.top >= startBounds.bottom - 1f,
        )

        val walkTitle =
            ui.onNodeWithText("Walk to Platform 8", useUnmergedTree = true)
                .assertIsDisplayed()
                .fetchSemanticsNode()
                .boundsInRoot
        assertTrue(
            "Walk title ($walkTitle) must be unclipped above footer ($startBounds)",
            walkTitle.bottom <= startBounds.top,
        )

        val boardingStops = ui.onAllNodesWithText("Bern", useUnmergedTree = true)
        boardingStops.assertCountEquals(2)
        val boardBern = boardingStops[1].assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        assertTrue(
            "Actual boarding stop Bern ($boardBern) must be visible above pinned Start ($startBounds)",
            boardBern.bottom <= startBounds.top,
        )
        val boardPlats = ui.onAllNodesWithContentDescription("Platform 8", useUnmergedTree = true)
        boardPlats.assertCountEquals(2)
        val boardPlat = boardPlats[1].assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        assertTrue(
            "Boarding platform badge ($boardPlat) must be visible above pinned Start ($startBounds)",
            boardPlat.bottom <= startBounds.top,
        )

        // 2. JourneyResults at 411x400dp inlines Earlier beside Journeys/Close with >= 48dp touch height and no
        // duplicate
        val plan = offer(journey).toBuilder().setEarlier("e1").build()
        var pagedCursor: String? = null
        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme(language = "en", dark = true) {
                    Box(Modifier.size(width = 411.dp, height = 400.dp)) {
                        JourneyResults(
                            plan = plan,
                            onSelect = {},
                            selected = journey,
                            onPage = { pagedCursor = it },
                            onClose = {},
                            modifier = Modifier.fillMaxSize(),
                        )
                    }
                }
            }
        }
        ui.waitForIdle()

        val headingBounds = ui.onNodeWithText("Journeys").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        val earlierNodes = ui.onAllNodesWithText("Earlier")
        earlierNodes.assertCountEquals(1)
        val earlierBounds = earlierNodes[0].assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        assertTrue(
            "Inline Earlier ($earlierBounds) must share header row with Journeys ($headingBounds)",
            earlierBounds.top < headingBounds.bottom && headingBounds.top < earlierBounds.bottom,
        )
        assertTrue("Inline Earlier must keep >= 48dp touch height ($earlierBounds)", earlierBounds.height >= 47.5f)
        earlierNodes[0].performClick()
        assertEquals("e1", pagedCursor)

        // 3. Large text (1.3x) moves Earlier back into the list cleanly without header crowding
        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme(language = "en", dark = true) {
                    val base = LocalDensity.current
                    CompositionLocalProvider(
                        LocalDensity provides Density(density = base.density, fontScale = 1.3f),
                    ) {
                        Box(Modifier.size(width = 411.dp, height = 400.dp)) {
                            JourneyResults(
                                plan = plan,
                                onSelect = {},
                                selected = journey,
                                onPage = {},
                                onClose = {},
                                modifier = Modifier.fillMaxSize(),
                            )
                        }
                    }
                }
            }
        }
        ui.waitForIdle()

        val lgHeading = ui.onNodeWithText("Journeys").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        val lgEarlier = ui.onNodeWithText("Earlier").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        assertTrue(
            "At 1.3x Earlier ($lgEarlier) should sit below the header ($lgHeading)",
            lgEarlier.top >= lgHeading.bottom - 1f,
        )

        // 4. RTL at 411dp keeps inline Earlier on the same row as Journeys without overlap
        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme(language = "en", dark = true) {
                    CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Rtl) {
                        Box(Modifier.size(width = 411.dp, height = 400.dp)) {
                            JourneyResults(
                                plan = plan,
                                onSelect = {},
                                selected = journey,
                                onPage = {},
                                onClose = {},
                                modifier = Modifier.fillMaxSize(),
                            )
                        }
                    }
                }
            }
        }
        ui.waitForIdle()

        val rtlHeading = ui.onNodeWithText("Journeys").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        val rtlEarlier = ui.onNodeWithText("Earlier").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        assertTrue(
            "In RTL, Journeys ($rtlHeading) should start on the right side",
            rtlHeading.right > 205f,
        )
        assertTrue(
            "In RTL, Earlier ($rtlEarlier) must share the header row with Journeys ($rtlHeading)",
            rtlEarlier.top < rtlHeading.bottom && rtlHeading.top < rtlEarlier.bottom,
        )
        assertTrue(
            "In RTL, Earlier ($rtlEarlier) must not overlap Journeys ($rtlHeading)",
            rtlEarlier.right <= rtlHeading.left + 0.5f,
        )
    }

    @OptIn(ExperimentalLayoutApi::class)
    @Test
    @Config(qualifiers = "w411dp-h914dp-mdpi")
    fun inline3DWalkSummaryAdaptsAcrossPhoneLargeTextAndRtlWith48dpTarget() {
        var chipClicks = 0
        val arrCall = stopCall("Olten", seq = 10, platform = "4")
        val depShiftCall = stopCall("Olten", seq = 1, platform = "43/44", plannedPlatform = "12")

        fun render(
            widthDp: Int,
            fontScale: Float,
            rtl: Boolean,
            meta: String,
            title: String = "Walk to Platform 8",
            hasPlatformPair: Boolean = false,
        ) {
            host.get().setContent {
                CompositionLocalProvider(LocalInspectionMode provides true) {
                    SantiagoTheme(language = "en", dark = true) {
                        val base = LocalDensity.current
                        CompositionLocalProvider(
                            LocalDensity provides Density(density = base.density, fontScale = fontScale),
                            LocalLayoutDirection provides if (rtl) LayoutDirection.Rtl else LayoutDirection.Ltr,
                        ) {
                            Box(Modifier.width(widthDp.dp)) {
                                WalkSummaryWith3D(
                                    hasPlatformPair = hasPlatformPair,
                                    hasMeta = true,
                                    titleContent = {
                                        Column {
                                            Text(
                                                title,
                                                fontSize = 16.sp,
                                                lineHeight = 20.sp,
                                                fontWeight = FontWeight.Bold,
                                            )
                                            if (hasPlatformPair) {
                                                FlowRow(
                                                    modifier = Modifier.padding(top = 4.dp),
                                                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                                                    verticalArrangement = Arrangement.spacedBy(4.dp),
                                                    itemVerticalAlignment = Alignment.CenterVertically,
                                                ) {
                                                    PlatformBadge(arrCall, long = false, fontSize = 13.sp)
                                                    Icon(
                                                        KIcons.Go,
                                                        contentDescription = null,
                                                        modifier = Modifier.size(13.dp),
                                                    )
                                                    PlatformBadge(
                                                        depShiftCall,
                                                        long = false,
                                                        bold = true,
                                                        fontSize = 13.sp,
                                                    )
                                                }
                                            }
                                        }
                                    },
                                    metaContent = {
                                        Text(meta, fontSize = 14.sp, lineHeight = 18.sp)
                                    },
                                    chipContent = {
                                        KjView3DButton(
                                            label = "3D view",
                                            onClick = { chipClicks++ },
                                            compact = true,
                                        )
                                    },
                                )
                            }
                        }
                    }
                }
            }
            ui.waitForIdle()
        }

        // 1. 411dp walk content width at 1.0x (411 - 32 - 60 - 16 - 13 = 290dp): Tier 1 places 3D view beside title +
        // 297 m
        render(widthDp = 290, fontScale = 1f, rtl = false, meta = "297 m")
        val title1 =
            ui.onNodeWithText("Walk to Platform 8", useUnmergedTree = true)
                .assertIsDisplayed()
                .fetchSemanticsNode()
                .boundsInRoot
        val meta1 =
            ui.onNodeWithText("297 m", useUnmergedTree = true).assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        val chip1 = ui.onNodeWithText("3D view").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        assertTrue(
            "Tier 1 chip ($chip1) must share row with title ($title1)",
            chip1.top < title1.bottom && title1.top < chip1.bottom,
        )
        assertTrue("Tier 1 chip ($chip1) must not overlap title ($title1)", chip1.left >= title1.right - 0.5f)
        assertTrue("Tier 1 chip ($chip1) must not overlap meta ($meta1)", chip1.left >= meta1.right - 0.5f)
        assertTrue("Compact 3D chip must keep >= 48dp touch height ($chip1)", chip1.height >= 47.5f)
        ui.onNodeWithText("3D view").performClick()
        assertEquals(1, chipClicks)

        // 2. 411dp walk content width at 1.3x (timelineTimeWidth scales to 78dp -> 411 - 32 - 78 - 16 - 13 = 272dp):
        //    Tier 2 puts title full-width and 297 m inline with 3D view while preserving >= 48dp target
        render(widthDp = 272, fontScale = 1.3f, rtl = false, meta = "297 m")
        val title2 =
            ui.onNodeWithText("Walk to Platform 8", useUnmergedTree = true)
                .assertIsDisplayed()
                .fetchSemanticsNode()
                .boundsInRoot
        val meta2 =
            ui.onNodeWithText("297 m", useUnmergedTree = true).assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        val chip2 = ui.onNodeWithText("3D view").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        assertTrue(
            "Tier 2 meta ($meta2) must share row with 3D chip ($chip2)",
            chip2.top < meta2.bottom && meta2.top < chip2.bottom,
        )
        assertTrue("Tier 2 chip ($chip2) must not overlap meta ($meta2)", chip2.left >= meta2.right - 0.5f)
        assertTrue("Tier 2 row sits below full-width title ($title2 vs $chip2)", chip2.top >= title2.bottom - 1f)
        assertTrue("Tier 2 3D chip must keep >= 48dp touch height ($chip2)", chip2.height >= 47.5f)
        assertTrue("Tier 2 3D chip ($chip2) must stay within 272dp", chip2.right <= 272.5f)

        // 3. Long meta + RTL at 1.3x on 360dp phone (RTL timelineTimeWidth = 83.2dp -> 216dp walk content width):
        //    Tier 3 wraps chip cleanly below meta without overlap
        val longMeta = "297 m · 12 steps up · Lift"
        render(widthDp = 216, fontScale = 1.3f, rtl = true, meta = longMeta)
        val meta3 =
            ui.onNodeWithText(longMeta, useUnmergedTree = true).assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        val chip3 = ui.onNodeWithText("3D view").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        assertTrue("Tier 3 chip ($chip3) must wrap cleanly below long meta ($meta3)", chip3.top >= meta3.bottom - 0.5f)
        assertTrue("In RTL Tier 3, chip ($chip3) aligns toward the right edge", chip3.right > 180f)
        assertTrue("Tier 3 3D chip must keep >= 48dp touch height ($chip3)", chip3.height >= 47.5f)
        assertTrue("Tier 3 3D chip ($chip3) must stay within 216dp", chip3.left >= -0.5f && chip3.right <= 216.5f)

        // 4. Platform-shift transfer with timer meta keeps full-width platform pair and readable 3D chip across 411dp
        // and 360dp 1.3x
        val transferMeta = "180 m · 4 min to spare"
        render(
            widthDp = 290,
            fontScale = 1f,
            rtl = false,
            title = "Change to Platform 43/44",
            meta = transferMeta,
            hasPlatformPair = true,
        )
        val shiftPlat4a =
            ui.onNodeWithContentDescription("Platform 43/44, changed from 12", useUnmergedTree = true)
                .assertIsDisplayed()
                .fetchSemanticsNode()
                .boundsInRoot
        val meta4a =
            ui.onNodeWithText(transferMeta, useUnmergedTree = true)
                .assertIsDisplayed()
                .fetchSemanticsNode()
                .boundsInRoot
        val chip4a = ui.onNodeWithText("3D view").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        assertTrue(
            "Platform-shift Tier 2 chip ($chip4a) must sit below platform pair ($shiftPlat4a)",
            chip4a.top >= shiftPlat4a.bottom - 0.5f,
        )
        assertTrue(
            "Platform-shift Tier 2 meta ($meta4a) shares row with 3D chip ($chip4a)",
            chip4a.top < meta4a.bottom && meta4a.top < chip4a.bottom,
        )
        assertTrue(
            "Platform-shift Tier 2 chip ($chip4a) must not overlap timer meta ($meta4a)",
            chip4a.left >= meta4a.right - 0.5f,
        )
        assertTrue("Platform-shift Tier 2 3D chip must keep >= 48dp touch height ($chip4a)", chip4a.height >= 47.5f)

        render(
            widthDp = 221,
            fontScale = 1.3f,
            rtl = false,
            title = "Change to Platform 43/44",
            meta = transferMeta,
            hasPlatformPair = true,
        )
        val shiftPlat4b =
            ui.onNodeWithContentDescription("Platform 43/44, changed from 12", useUnmergedTree = true)
                .assertIsDisplayed()
                .fetchSemanticsNode()
                .boundsInRoot
        val meta4b =
            ui.onNodeWithText(transferMeta, useUnmergedTree = true)
                .assertIsDisplayed()
                .fetchSemanticsNode()
                .boundsInRoot
        val chip4b = ui.onNodeWithText("3D view").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
        assertTrue("Platform-shift badge ($shiftPlat4b) must stay inside 221dp", shiftPlat4b.right <= 221.5f)
        assertTrue(
            "Platform-shift timer ($meta4b) must sit below shifted platform badge ($shiftPlat4b)",
            meta4b.top >= shiftPlat4b.bottom - 0.5f,
        )
        assertTrue(
            "Platform-shift Tier 3 chip ($chip4b) must wrap cleanly below timer meta ($meta4b)",
            chip4b.top >= meta4b.bottom - 0.5f,
        )
        assertTrue("Platform-shift Tier 3 3D chip must keep >= 48dp touch height ($chip4b)", chip4b.height >= 47.5f)
        assertTrue("Platform-shift Tier 3 3D chip ($chip4b) must stay inside 221dp", chip4b.right <= 221.5f)
    }
}
