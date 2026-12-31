package app.omniroute.santiago.tracking

import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.width
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.isHeading
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.i18n.AppLocalization
import app.omniroute.santiago.i18n.TranslateRules
import app.omniroute.santiago.i18n.TranslationAssets
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.ui.LocalReducedMotion
import app.omniroute.santiago.ui.SantiagoTheme
import java.io.File
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Quay
import kante.v1.QuayNoun
import kante.v1.RideLeg
import kante.v1.StopCall
import kante.v1.Walk
import kante.v1.WalkKind
import kante.v1.WalkPoint
import kante.v1.WalkStep
import kante.v1.WalkStepKind
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class FollowSheetTest {
    @get:org.junit.Rule val sharedRules = SharedRules.use()

    @get:Rule val ui = createEmptyComposeRule()
    private lateinit var host: ActivityController<ComponentActivity>

    @Before
    fun setUp() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
    }

    @After
    fun tearDown() {
        if (::host.isInitialized) host.pause().stop().destroy()
    }

    private fun awaitLanguage(code: String) {
        val engine = AppLocalization.engine(host.get())
        ui.waitUntil(5_000) {
            val snap = engine.state.value
            snap.language == code && !snap.loading
        }
        ui.waitForIdle()
    }

    private fun mountSheet(
        language: String = "en",
        dark: Boolean = false,
        reducedMotion: Boolean = true,
        fontScale: Float = 1f,
        layoutDirection: LayoutDirection? = null,
        sheetHeight: Dp? = null,
        sheetWidth: Dp? = null,
        content: @Composable (Modifier) -> Unit,
    ) {
        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme(language = language, dark = dark) {
                    val density = LocalDensity.current
                    val dir = layoutDirection ?: LocalLayoutDirection.current
                    CompositionLocalProvider(
                        LocalReducedMotion provides reducedMotion,
                        LocalDensity provides Density(density.density, fontScale = fontScale),
                        LocalLayoutDirection provides dir,
                    ) {
                        val mod =
                            Modifier.then(
                                    if (sheetWidth != null) Modifier.width(sheetWidth) else Modifier.fillMaxWidth(),
                                )
                                .then(if (sheetHeight != null) Modifier.height(sheetHeight) else Modifier.fillMaxSize())
                        Box(mod) {
                            content(Modifier.fillMaxSize())
                        }
                    }
                }
            }
        }
        if (language != "en") awaitLanguage(language) else ui.waitForIdle()
    }

    @Test
    fun layoutPolicyAdaptsAcrossPeekMidFullTallFontsAndTablet() {
        // Low peek detent (~89dp inside 115dp MapSheet)
        val peekNormal = computeFollowLayoutPolicy(412f, 89f, fontScale = 1f, hasUrgentHeaderAction = false)
        assertEquals(FollowDetentMode.PEEK, peekNormal.detent)
        assertFalse(peekNormal.pinFooter)
        assertTrue(peekNormal.showPeekAction)
        assertNull(peekNormal.maxContentWidth)

        // Tall font at low peek yields full width to large guidance text unless an urgent CTA is needed
        val peekTall = computeFollowLayoutPolicy(412f, 89f, fontScale = 1.6f, hasUrgentHeaderAction = false)
        assertEquals(FollowDetentMode.PEEK, peekTall.detent)
        assertFalse(peekTall.showPeekAction)
        val peekTallUrgent = computeFollowLayoutPolicy(412f, 89f, fontScale = 1.6f, hasUrgentHeaderAction = true)
        assertTrue(peekTallUrgent.showPeekAction)

        // Mid detent (~230dp): pins footer at normal scale, scrolls header with body so next step is never trapped,
        // and switches to scroll-all at tall scale without duplicate peek buttons
        val midNormal = computeFollowLayoutPolicy(412f, 230f, fontScale = 1f, hasUrgentHeaderAction = false)
        assertEquals(FollowDetentMode.MID, midNormal.detent)
        assertTrue(midNormal.pinFooter)
        assertTrue(midNormal.scrollHeaderWithBody)
        assertFalse(midNormal.showPeekAction)

        val midTall = computeFollowLayoutPolicy(412f, 230f, fontScale = 1.5f, hasUrgentHeaderAction = true)
        assertEquals(FollowDetentMode.MID, midTall.detent)
        assertFalse(midTall.pinFooter)
        assertFalse(midTall.scrollHeaderWithBody)
        assertFalse(midTall.showPeekAction)

        // Short landscape (e.g. 640x280 or 425x320 side pane): scrolls header with body at normal scale,
        // and drops pinned footer when font is enlarged
        val shortLandscape = computeFollowLayoutPolicy(640f, 280f, fontScale = 1f, hasUrgentHeaderAction = false)
        assertEquals(FollowDetentMode.MID, shortLandscape.detent)
        assertTrue(shortLandscape.pinFooter)
        assertTrue(shortLandscape.scrollHeaderWithBody)
        assertEquals(560.dp, shortLandscape.maxContentWidth)

        val shortLandscapeLargeFont =
            computeFollowLayoutPolicy(640f, 360f, fontScale = 1.4f, hasUrgentHeaderAction = false)
        assertEquals(FollowDetentMode.FULL, shortLandscapeLargeFont.detent)
        assertFalse(shortLandscapeLargeFont.pinFooter)

        // MapSheet side pane (425dp) fills pane edge-to-edge; unconstrained wide tablet (840dp) caps readable column
        // width
        val sidePane = computeFollowLayoutPolicy(425f, 720f, fontScale = 1f, hasUrgentHeaderAction = false)
        assertEquals(FollowDetentMode.FULL, sidePane.detent)
        assertTrue(sidePane.pinFooter)
        assertFalse(sidePane.scrollHeaderWithBody)
        assertNull(sidePane.maxContentWidth)

        val wideTablet = computeFollowLayoutPolicy(840f, 640f, fontScale = 1f, hasUrgentHeaderAction = false)
        assertEquals(FollowDetentMode.FULL, wideTablet.detent)
        assertEquals(560.dp, wideTablet.maxContentWidth)

        // Unbounded parent scroll container stays safe without nested pinned height
        val unbounded =
            computeFollowLayoutPolicy(412f, Float.POSITIVE_INFINITY, fontScale = 1f, hasUrgentHeaderAction = false)
        assertEquals(FollowDetentMode.FULL, unbounded.detent)
        assertFalse(unbounded.pinFooter)
    }

    @Test
    fun placesTheAppNamedItselfAreSaidInTheTravellersLanguage() {
        val root =
            generateSequence(File(System.getProperty("user.dir")!!)) { it.parentFile }
                .first { File(it, "shared/i18n/de.json").isFile }
        val website = JSONObject(File(root, "shared/i18n/de.json").readText())
        val app = TranslationAssets.immediateOfflineDictionary("de")
        val de = { text: String ->
            website.optString(text).ifEmpty { TranslateRules.resolveTranslation(text, app) ?: text }
        }
        for (name in
            listOf("Your location", "Dropped pin", "Map centre", "Start of hike", "End of hike")) assertNotEquals(
            "$name is still English",
            name,
            shownName(name, de),
        )
        assertEquals("a real name is nobody's to translate", "Central", shownName("Central", de))
    }

    @Test
    fun hurryCueMatchesWebRunOrWaitThresholdsAndSwissTranslations() {
        val nowMs = (TestTrips.T + 30) * 1000
        val walkGuidance =
            WalkGuidance(
                text = "Keep straight on Platz",
                distanceM = 90,
                kind = WalkStepKind.WALK_STEP_KIND_WALK,
                then = "Arrive at Alpha",
                leftM = 160,
                stepIndex = 1,
            )
        val base =
            FollowState(
                journey = TestTrips.journey(),
                legIndex = 0,
                position = null,
                bearing = null,
                gps = true,
                walk = walkGuidance,
                nextDepMs = (TestTrips.T + 330) * 1000, // 300s left
                legEndMs = (TestTrips.T + 120) * 1000, // 90s walk -> 210s spare (3 min)
            )

        val okEn = computeHurryCue(base, nowMs, "en") { it }!!
        assertEquals(HurryLevel.OK, okEn.level)
        assertEquals("3 min to spare", okEn.text)

        val deWords = TranslationAssets.immediateOfflineDictionary("de")
        val okDe = computeHurryCue(base, nowMs, "de") { TranslateRules.resolveTranslation(it, deWords) ?: it }!!
        assertEquals("3 min Reserve", okDe.text)

        val tightState = base.copy(legEndMs = (TestTrips.T + 290) * 1000) // 260s walk -> 40s spare (< 1 min)
        val frWords = TranslationAssets.immediateOfflineDictionary("fr")
        val tightFr =
            computeHurryCue(tightState, nowMs, "fr") { TranslateRules.resolveTranslation(it, frWords) ?: it }!!
        assertEquals(HurryLevel.TIGHT, tightFr.level)
        assertEquals("Se dépêcher : moins de 1 min de marge", tightFr.text)

        val lateState = base.copy(legEndMs = (TestTrips.T + 450) * 1000) // 120s short
        val itWords = TranslationAssets.immediateOfflineDictionary("it")
        val lateIt = computeHurryCue(lateState, nowMs, "it") { TranslateRules.resolveTranslation(it, itWords) ?: it }!!
        assertEquals(HurryLevel.LATE, lateIt.level)
        assertEquals("Sbrigati: mancano circa 2 min", lateIt.text)

        // Under 30 m remaining at the platform: hurry cue steps aside
        assertNull(computeHurryCue(base.copy(walk = walkGuidance.copy(leftM = 20)), nowMs, "en") { it })

        // Matches web `live-line.ts`: never show false-positive hurry without GPS or before an upcoming trip starts
        // (reproduces observed 08:22 timetable-only "Starts 08:27", "Départ 08:31", 280 m walk, legEndMs = 08:32)
        val upcomingTimetable =
            base.copy(
                gps = false,
                upcoming = true,
                walk = walkGuidance.copy(leftM = 280),
                nextDepMs = nowMs + 9 * 60_000L,
                legEndMs = nowMs + 10 * 60_000L,
            )
        assertNull(
            computeHurryCue(upcomingTimetable, nowMs, "fr") { TranslateRules.resolveTranslation(it, frWords) ?: it },
        )
        assertNull(computeHurryCue(upcomingTimetable.copy(upcoming = false), nowMs, "fr") { it })
        assertNull(computeHurryCue(upcomingTimetable.copy(gps = true, upcoming = true), nowMs, "fr") { it })

        // Stale past legEndMs with active GPS falls back to distance pace instead of 0s walk
        val staleEta =
            base.copy(
                gps = true,
                upcoming = false,
                walk = walkGuidance.copy(leftM = 280),
                nextDepMs = nowMs + 9 * 60_000L,
                legEndMs = nowMs - 10_000L,
            )
        val staleCue = computeHurryCue(staleEta, nowMs, "fr") { TranslateRules.resolveTranslation(it, frWords) ?: it }!!
        assertEquals(HurryLevel.OK, staleCue.level)
        assertEquals("5 min de marge", staleCue.text)
    }

    @Test
    fun followWordAndStopLabelAvoidEnglishLeakageAndTransitNounCollisions() {
        assertEquals("RA", followWord("AR", "fr") { it })
        assertEquals("AR", followWord("AR", "de") { it })
        assertEquals("AR", followWord("AR", "it") { it })
        assertEquals("AR", followWord("AR", "en") { it })
        assertEquals("Arrêter", followStopLabel("fr") { "Arrêt" })
        assertEquals("Beenden", followStopLabel("de") { "Haltestelle" })
        assertEquals("Termina", followStopLabel("it") { "Fermata" })
        assertEquals("Stop", followStopLabel("en") { "Stop" })
    }

    @Test
    fun followIconsAndDiscreteAnnouncementKeysMaintainIntegrity() {
        val all =
            listOf(
                FollowIcons.Refresh,
                FollowIcons.Lift,
                FollowIcons.EscalatorUp,
                FollowIcons.EscalatorDown,
                FollowIcons.RampUp,
                FollowIcons.RampDown,
                FollowIcons.TurnLeft,
                FollowIcons.TurnRight,
                FollowIcons.BearLeft,
                FollowIcons.BearRight,
                FollowIcons.SharpLeft,
                FollowIcons.SharpRight,
                FollowIcons.UTurn,
                FollowIcons.Cross,
            )
        assertTrue(all.all { it.viewportWidth == 24f && it.viewportHeight == 24f })
        assertFalse(FollowIcons.TurnLeft.autoMirror)
        assertFalse(FollowIcons.TurnRight.autoMirror)
        assertFalse(FollowIcons.UTurn.autoMirror)
        assertEquals(
            FollowIcons.TurnLeft,
            FollowIcons.stepVector(WalkStepKind.WALK_STEP_KIND_WALK, "Turn left onto Gasse"),
        )
        assertEquals(FollowIcons.Lift, FollowIcons.stepVector(WalkStepKind.WALK_STEP_KIND_LIFT, "Take the lift"))

        val w1 = WalkGuidance("Keep straight on Platz", 90, WalkStepKind.WALK_STEP_KIND_WALK, null, 150, stepIndex = 1)
        val w1Closer = w1.copy(distanceM = 40, leftM = 100)
        val w2 = w1.copy(text = "Turn right onto Bahnhofplatz", stepIndex = 2)
        val s1 = FollowState(TestTrips.journey(), 0, null, null, walk = w1)
        assertEquals(discreteAnnouncementKey(s1), discreteAnnouncementKey(s1.copy(walk = w1Closer)))
        assertNotEquals(discreteAnnouncementKey(s1), discreteAnnouncementKey(s1.copy(walk = w2)))
    }

    @Test
    fun peekMidAndFullDetentsKeepNextActionClearWithoutDuplicateControls() {
        val walkGuidance =
            WalkGuidance(
                text = "Keep straight on Platz",
                distanceM = 90,
                kind = WalkStepKind.WALK_STEP_KIND_WALK,
                then = "Arrive at Alpha",
                leftM = 160,
                stepIndex = 1,
            )
        val state =
            FollowState(
                journey = TestTrips.journey(),
                legIndex = 0,
                position = null,
                bearing = null,
                from = "Start",
                to = "Home",
                gps = true,
                accuracyM = 8f,
                walk = walkGuidance,
                nextDepMs = (TestTrips.T + 300) * 1000,
                legEndMs = (TestTrips.T + 150) * 1000,
                arrivalMs = (TestTrips.T + 990) * 1000,
                liveAtMs = (TestTrips.T + 20) * 1000,
            )

        val estimate = buildStatusSummary(state.copy(gps = false), { it }, "fr")
        assertTrue(estimate.text.startsWith("Position estimée · Horaires en temps réel"))
        assertFalse(estimate.text.contains("±"))
        assertFalse(estimate.isGps)
        assertTrue(estimate.isLive)

        var stopped = 0
        var recentered = 0
        var rerouted = 0
        var detailsOpened = 0
        var arOpened = 0
        var height by mutableStateOf(89.dp)

        mountSheet(sheetHeight = null) {
            Box(Modifier.fillMaxWidth().height(height)) {
                FollowSheet(
                    state = state,
                    onStop = { stopped++ },
                    onRecenter = { recentered++ },
                    onReroute = { rerouted++ },
                    onDetails = { detailsOpened++ },
                    onAr = { arOpened++ },
                    modifier = Modifier.fillMaxSize(),
                )
            }
        }

        // 1. Low peek detent (89dp): next turn direction + GPS status + single Recenter button; no off-screen footer
        // leak
        ui.onNodeWithText("90 m · Keep straight on Platz").assertIsDisplayed()
        ui.onNodeWithText("Following by GPS", substring = true).assertIsDisplayed()
        ui.onAllNodesWithContentDescription("Recenter").assertCountEquals(1)
        ui.onAllNodesWithContentDescription("Stop guidance").assertCountEquals(0)
        ui.onNodeWithContentDescription("Recenter").performClick()
        assertEquals(1, recentered)

        // 2. Mid detent (230dp): pinned footer controls appear once each alongside active next-turn context
        ui.runOnIdle { height = 230.dp }
        ui.waitForIdle()
        ui.onNodeWithText("90 m · Keep straight on Platz").assertIsDisplayed()
        ui.onAllNodesWithContentDescription("Recenter").assertCountEquals(1)
        ui.onAllNodesWithContentDescription("Stop guidance").assertCountEquals(1)
        ui.onAllNodesWithContentDescription("Reroute").assertCountEquals(1)

        // 3. Full detent (680dp): expandable step list, timeline legs, and all action callbacks work cleanly
        ui.runOnIdle { height = 680.dp }
        ui.waitForIdle()
        ui.onNodeWithText("Then: Arrive at Alpha").assertIsDisplayed()
        ui.onNodeWithText("Walking directions (3)").performClick()
        ui.waitForIdle()
        ui.onNodeWithText("Head east on Gasse").assertIsDisplayed()

        ui.onNodeWithContentDescription("Stop guidance").performClick()
        ui.onNodeWithContentDescription("AR camera").performClick()
        ui.onNodeWithText("Details").performClick()
        ui.onNodeWithContentDescription("Reroute").performClick()
        assertEquals(1, stopped)
        assertEquals(1, arOpened)
        assertEquals(1, detailsOpened)
        assertEquals(1, rerouted)
    }

    @Test
    fun onBoardGetOffNextThroughTrainRideOfferAndDisruptionReplanWork() {
        val leg1 = TestTrips.ride(live = true)
        val leg2 =
            RideLeg.newBuilder()
                .setLine(Line.newBuilder().setName("IC 8").setCategory("IC").setMode(Mode.MODE_RAIL))
                .setHeadsign("Brig")
                .setTripId("trip-ic8")
                .setServiceDate("2027-01-15")
                .setStayOnBoard(true)
                .setFrom(TestTrips.call(5, "Gamma", TestTrips.stopC, TestTrips.T + 900, TestTrips.T + 960, live = true))
                .setTo(
                    StopCall.newBuilder()
                        .setSeq(8)
                        .setQuay(
                            Quay.newBuilder()
                                .setId("thun:3")
                                .setStationId("st:thun")
                                .setStationName("Thun")
                                .setLabel("3")
                                .setNoun(QuayNoun.QUAY_NOUN_TRACK)
                                .setPos(TestTrips.c(TestTrips.dest)),
                        )
                        .setArr((TestTrips.T + 1500).toInt())
                        .setAimedArr((TestTrips.T + 1380).toInt()) // +2 min late
                        .setLive(true)
                        .build(),
                )
                .build()
        val throughJourney =
            Journey.newBuilder()
                .setId("through-1")
                .setDep((TestTrips.T + 300).toInt())
                .setArr((TestTrips.T + 1380).toInt())
                .addLegs(Leg.newBuilder().setRide(leg1))
                .addLegs(Leg.newBuilder().setRide(leg2))
                .build()

        val offerJourney = TestTrips.journey().toBuilder().setArr((TestTrips.T + 1680).toInt()).build()
        val offer =
            RideOffer(
                key = "t9|2027-01-15",
                tripId = "t9",
                serviceDate = "2027-01-15",
                line = "9",
                headsign = "Wabern",
                nextStop = "Zytglogge",
                journey = offerJourney,
                heldAtMs = TestTrips.T * 1000,
                id = 1,
            )

        var state by
            mutableStateOf(
                FollowState(
                    journey = throughJourney,
                    legIndex = 0,
                    position = null,
                    bearing = null,
                    to = "Thun",
                    gps = true,
                    onBoard = true,
                    nextStop = "Beta",
                    nextStopAtMs = (TestTrips.T + 600) * 1000,
                    stopsToGo = 3,
                    getOffNext = false,
                    arrivalMs = (TestTrips.T + 1500) * 1000,
                    rideOffer = offer,
                ),
            )
        var accepted = 0
        var dismissed = 0
        var replanned = 0

        mountSheet { mod ->
            FollowSheet(
                state = state,
                onStop = {},
                onRecenter = {},
                onReroute = { replanned++ },
                onDetails = {},
                onAr = {},
                modifier = mod,
                onAcceptOffer = { accepted++ },
                onDismissOffer = { dismissed++ },
                accessNotice = { Text("Location notice banner") },
            )
        }

        // Through-train on board: targets actual exit Thun, shows Stay on board, spoken +2 min delay, and RideOffer
        ui.onNodeWithText("Get off at Thun · 3 stops").assertIsDisplayed()
        ui.onNodeWithText("Next stop: Beta", substring = true).assertIsDisplayed()
        ui.onAllNodesWithText("Stay on board").onNodeAtLeastOne()
        ui.onNodeWithText("Location notice banner").assertIsDisplayed()
        ui.onNodeWithText("Looks like you are on 9 to Wabern").assertIsDisplayed()
        ui.onNodeWithText("Update route").performClick()
        ui.onNodeWithText("No").performClick()
        assertEquals(1, accepted)
        assertEquals(1, dismissed)

        // Transition to getOffNext = true: single clear get-off-next headline without duplicate RideCard text
        ui.runOnIdle {
            state = state.copy(rideOffer = null, stopsToGo = 1, getOffNext = true, nextStop = "Thun")
        }
        ui.waitForIdle()
        ui.onAllNodesWithText("Get off at the next stop · Thun").assertCountEquals(1)

        // Transition to off-route disruption: prominent Replan CTA replaces footer Reroute
        ui.runOnIdle {
            state = state.copy(offRoute = true, getOffNext = false, notices = setOf(FollowNotice.OFF_ROUTE))
        }
        ui.waitForIdle()
        ui.onNodeWithText("Off the route").assertIsDisplayed()
        ui.onAllNodesWithContentDescription("Reroute").assertCountEquals(0)
        ui.onNodeWithText("Replan").performClick()
        assertEquals(1, replanned)
    }

    @Test
    @Config(qualifiers = "w840dp-h600dp-mdpi")
    fun swissGermanDarkTallFontRtlAndTabletPreserveHeadingsAndOfflineHonesty() {
        val changedRide =
            TestTrips.ride(live = true)
                .toBuilder()
                .setFrom(
                    StopCall.newBuilder()
                        .setSeq(3)
                        .setQuay(
                            Quay.newBuilder()
                                .setId("bern:5")
                                .setStationId("st:bern")
                                .setStationName("Bern")
                                .setLabel("5")
                                .setSectors("A-B")
                                .setNoun(QuayNoun.QUAY_NOUN_TRACK),
                        )
                        .setPlannedLabel("7")
                        .setAimedDep((TestTrips.T + 300).toInt())
                        .setDep((TestTrips.T + 420).toInt()) // +2 min late
                        .setLive(true),
                )
                .build()
        val journey =
            Journey.newBuilder()
                .setId("swiss-de")
                .setDep((TestTrips.T + 300).toInt())
                .setArr((TestTrips.T + 900).toInt())
                .addLegs(Leg.newBuilder().setRide(changedRide))
                .build()

        val state =
            FollowState(
                journey = journey,
                legIndex = 0,
                position = null,
                bearing = null,
                to = "Gamma",
                onBoard = false,
                nextDepMs = (TestTrips.T + 420) * 1000,
                arrivalMs = (TestTrips.T + 900) * 1000,
                liveAtMs = TestTrips.T * 1000,
                liveStale = true,
                offline = true,
            )

        var sheetHeight by mutableStateOf(600.dp)
        mountSheet(
            language = "de",
            dark = true,
            reducedMotion = true,
            fontScale = 1.6f,
            layoutDirection = LayoutDirection.Rtl,
            sheetWidth = 840.dp,
            sheetHeight = null,
        ) {
            Box(Modifier.width(840.dp).height(sheetHeight)) {
                FollowSheet(
                    state = state,
                    onStop = {},
                    onRecenter = {},
                    onReroute = {},
                    onDetails = {},
                    onAr = {},
                    modifier = Modifier.fillMaxSize(),
                )
            }
        }

        // Tablet height (600dp): TalkBack heading semantics, Swiss German platform change, delay speech, offline
        // honesty, pinned Stop
        assertTrue(ui.onAllNodes(isHeading()).fetchSemanticsNodes().isNotEmpty())
        ui.onNodeWithText("Abfahrtsort geändert (war 7)").assertIsDisplayed()
        ui.onNodeWithText("Sektoren A-B").assertExists()
        ui.onNodeWithText("Keine Verbindung", substring = true).assertIsDisplayed()
        ui.onAllNodesWithContentDescription("2 Minuten Verspätung").onNodeAtLeastOne()
        ui.onAllNodesWithContentDescription("Navigation beenden").assertCountEquals(1)
        ui.onNodeWithContentDescription("Navigation beenden").assertIsDisplayed()

        // Tall-font mid detent (230dp, 1.6x font): switches to unified scroll-all without duplicating controls
        ui.runOnIdle { sheetHeight = 230.dp }
        ui.waitForIdle()
        ui.onNodeWithText("Abfahrtsort geändert (war 7)").assertIsDisplayed()
        ui.onAllNodesWithContentDescription("Navigation beenden").assertCountEquals(1)
        ui.onNodeWithContentDescription("Navigation beenden").performScrollTo().assertIsDisplayed()
    }

    @Test
    @Config(qualifiers = "w411dp-h892dp-mdpi")
    fun frenchMidSheetAt411dpShowsFullInstructionNoFalseHurryAndCleanSpokenLabels() {
        val nowMs = EngineClock.nowMs()
        val startS = (nowMs / 1000L + 5 * 60L).toInt() // Starts in 5 min (upcoming)
        val depS = (nowMs / 1000L + 9 * 60L).toInt() // Leaves in 9 min (+1 min delay)
        val arrS = (nowMs / 1000L + 65 * 60L).toInt()

        val walk =
            Walk.newBuilder()
                .setKind(WalkKind.WALK_KIND_ACCESS)
                .setFrom(WalkPoint.newBuilder().setName("Gare").setPos(TestTrips.c(TestTrips.walkStart)))
                .setTo(WalkPoint.newBuilder().setName("Bern").setPos(TestTrips.c(TestTrips.stopA)))
                .setDep(startS)
                .setArr(startS + 300)
                .setDurationS(300)
                .setDistanceM(280)
                .setGeometry(TestTrips.encode(TestTrips.accessLine))
                .addSteps(
                    WalkStep.newBuilder()
                        .setKind(WalkStepKind.WALK_STEP_KIND_RAMP_UP)
                        .setText("Bear left and take the ramp up to ground level")
                        .setDistM(10)
                        .setFrom(0)
                        .setTo(2),
                )
                .addSteps(
                    WalkStep.newBuilder()
                        .setKind(WalkStepKind.WALK_STEP_KIND_PLATFORM)
                        .setText("Turn sharp right and walk 45 m along the platform")
                        .setDistM(45)
                        .setFrom(2)
                        .setTo(4),
                )
                .build()
        val ic1 =
            RideLeg.newBuilder()
                .setLine(Line.newBuilder().setName("IC 1").setCategory("IC").setMode(Mode.MODE_RAIL))
                .setHeadsign("Zürich HB")
                .setTripId("trip-ic1")
                .setServiceDate("2026-12-17")
                .setFrom(
                    StopCall.newBuilder()
                        .setSeq(1)
                        .setQuay(
                            Quay.newBuilder()
                                .setId("bern:6")
                                .setStationId("st:bern")
                                .setStationName("Bern")
                                .setLabel("6")
                                .setNoun(QuayNoun.QUAY_NOUN_TRACK)
                                .setPos(TestTrips.c(TestTrips.stopA)),
                        )
                        .setDep(depS)
                        .setAimedDep(depS - 60)
                        .setLive(true),
                )
                .setTo(
                    StopCall.newBuilder()
                        .setSeq(2)
                        .setQuay(
                            Quay.newBuilder()
                                .setId("zue:31")
                                .setStationId("st:zue")
                                .setStationName("Zürich HB")
                                .setLabel("31")
                                .setNoun(QuayNoun.QUAY_NOUN_TRACK)
                                .setPos(TestTrips.c(TestTrips.stopC)),
                        )
                        .setArr(arrS)
                        .setAimedArr(arrS)
                        .setLive(true),
                )
                .build()
        val journey =
            Journey.newBuilder()
                .setId("fr-probe09")
                .setDep(startS)
                .setArr(arrS)
                .addLegs(Leg.newBuilder().setWalk(walk))
                .addLegs(Leg.newBuilder().setRide(ic1))
                .build()

        val state =
            FollowState(
                journey = journey,
                legIndex = 0,
                position = null,
                bearing = null,
                from = "Gare",
                to = "Zürich HB",
                gps = false,
                upcoming = true,
                walk =
                    WalkGuidance(
                        text = "Bear left and take the ramp up to ground level",
                        distanceM = 10,
                        kind = WalkStepKind.WALK_STEP_KIND_RAMP_UP,
                        then = "Turn sharp right and walk 45 m along the platform",
                        leftM = 280,
                        stepIndex = 0,
                    ),
                nextDepMs = depS * 1000L,
                legEndMs = (depS + 60) * 1000L, // reproduces timetable legEndMs after departure
                arrivalMs = arrS * 1000L,
                liveAtMs = nowMs,
            )

        var stopped = 0
        var arOpened = 0
        var detailsOpened = 0

        mountSheet(
            language = "fr",
            dark = true,
            sheetWidth = 411.dp,
            sheetHeight = 236.dp,
        ) { mod ->
            FollowSheet(
                state = state,
                onStop = { stopped++ },
                onRecenter = {},
                onReroute = {},
                onDetails = { detailsOpened++ },
                onAr = { arOpened++ },
                modifier = mod,
            )
        }

        // Full French ramp instruction is visible without truncation ('rez-de-chaussée')
        ui.onNodeWithText("rez-de-chaussée", substring = true).assertIsDisplayed()
        // No false-positive hurry alert in timetable-only upcoming state
        ui.onAllNodesWithText("Dépêchez-vous", substring = true).assertCountEquals(0)
        // Next step and onward route remain cleanly reachable in mid detent
        ui.onNodeWithText("Ensuite : Tournez franchement à droite et marchez 45 m le long du quai")
            .performScrollTo()
            .assertIsDisplayed()
        ui.onNodeWithText("Bern → Zürich HB").performScrollTo().assertIsDisplayed()

        // No duplicate spoken labels ('Arrêter le guidage, Arrêt' / 'Caméra RA, AR'), click actions & 44dp touch
        // targets intact
        val stopNode = ui.onNodeWithContentDescription("Arrêter le guidage").assertIsDisplayed()
        val stopSemantics = stopNode.fetchSemanticsNode()
        assertNull(stopSemantics.config.getOrNull(SemanticsProperties.Text))
        assertTrue(SemanticsActions.OnClick in stopSemantics.config)
        assertTrue(stopSemantics.size.height >= 44)
        assertTrue(stopSemantics.size.width >= 44)

        val arNode = ui.onNodeWithContentDescription("Caméra RA").assertIsDisplayed()
        val arSemantics = arNode.fetchSemanticsNode()
        assertNull(arSemantics.config.getOrNull(SemanticsProperties.Text))
        assertTrue(SemanticsActions.OnClick in arSemantics.config)
        assertTrue(arSemantics.size.height >= 44)
        assertTrue(arSemantics.size.width >= 44)

        val recenterSize = ui.onNodeWithContentDescription("Recentrer").assertIsDisplayed().fetchSemanticsNode().size
        assertTrue(recenterSize.height >= 44 && recenterSize.width >= 44)
        val rerouteSize = ui.onNodeWithContentDescription("Recalculer").assertIsDisplayed().fetchSemanticsNode().size
        assertTrue(rerouteSize.height >= 44 && rerouteSize.width >= 44)
        val detailsNode = ui.onNodeWithText("Détails").assertIsDisplayed()
        assertTrue(detailsNode.fetchSemanticsNode().size.height >= 44)

        stopNode.performClick()
        arNode.performClick()
        detailsNode.performClick()
        assertEquals(1, stopped)
        assertEquals(1, arOpened)
        assertEquals(1, detailsOpened)

        // Alert live-region announcer remains mounted
        val liveRegions =
            ui.onAllNodes(SemanticsMatcher.keyIsDefined(SemanticsProperties.LiveRegion)).fetchSemanticsNodes()
        assertTrue(liveRegions.any { it.config.getOrNull(SemanticsProperties.LiveRegion) == LiveRegionMode.Polite })
    }

    @Test
    @Config(qualifiers = "w640dp-h360dp-mdpi")
    fun shortLandscapeAndLargeFontKeepHurryActionOnwardRouteAndCtaReadable() {
        val nowMs = EngineClock.nowMs()
        val walkGuidance =
            WalkGuidance(
                text = "Bear left and take the ramp up to ground level",
                distanceM = 10,
                kind = WalkStepKind.WALK_STEP_KIND_RAMP_UP,
                then = "Turn sharp right and walk 45 m along the platform",
                leftM = 280,
                stepIndex = 0,
            )
        val gpsHurryState =
            FollowState(
                journey = TestTrips.journey(),
                legIndex = 0,
                position = null,
                bearing = null,
                from = "Gare",
                to = "Home",
                gps = true,
                accuracyM = 8f,
                walk = walkGuidance,
                nextDepMs = nowMs + 4 * 60_000L,
                legEndMs = nowMs + 5 * 60_000L, // GPS active: genuine 1 min short
                arrivalMs = nowMs + 15 * 60_000L,
                liveAtMs = nowMs,
            )

        var fontScale by mutableStateOf(1f)
        var width by mutableStateOf(640.dp)
        var height by mutableStateOf(280.dp)

        mountSheet(language = "fr", dark = true, sheetHeight = null) {
            val density = LocalDensity.current
            CompositionLocalProvider(LocalDensity provides Density(density.density, fontScale = fontScale)) {
                Box(Modifier.width(width).height(height)) {
                    FollowSheet(
                        state = gpsHurryState,
                        onStop = {},
                        onRecenter = {},
                        onReroute = {},
                        onDetails = {},
                        onAr = {},
                        modifier = Modifier.fillMaxSize(),
                    )
                }
            }
        }

        // Short landscape (640x280, 1.0x): full French instruction, genuine GPS hurry status, CTA strip, and onward
        // route all readable
        ui.onNodeWithText("rez-de-chaussée", substring = true).assertIsDisplayed()
        ui.onNodeWithText("Dépêchez-vous\u00A0: il manque environ 1 min").assertIsDisplayed()
        ui.onNodeWithContentDescription("Arrêter le guidage").assertIsDisplayed()
        ui.onNodeWithContentDescription("Caméra RA").assertIsDisplayed()
        ui.onNodeWithText("Alpha → Gamma").performScrollTo().assertIsDisplayed()

        // Large font at 411dp (411x320, 1.6x): switches to scroll-all cleanly without clipping or dropping touch
        // targets
        ui.runOnIdle {
            width = 411.dp
            height = 320.dp
            fontScale = 1.6f
        }
        ui.waitForIdle()
        ui.onNodeWithText("rez-de-chaussée", substring = true).performScrollTo().assertIsDisplayed()
        ui.onNodeWithText("Dépêchez-vous\u00A0: il manque environ 1 min").performScrollTo().assertIsDisplayed()
        ui.onNodeWithText("Alpha → Gamma").performScrollTo().assertIsDisplayed()
        val stopLarge = ui.onNodeWithContentDescription("Arrêter le guidage").performScrollTo().assertIsDisplayed()
        assertTrue(stopLarge.fetchSemanticsNode().size.height >= 44)
        assertNull(stopLarge.fetchSemanticsNode().config.getOrNull(SemanticsProperties.Text))
    }
}

private fun androidx.compose.ui.test.SemanticsNodeInteractionCollection.onNodeAtLeastOne() {
    assertTrue("Expected at least one matching node", fetchSemanticsNodes().isNotEmpty())
}
