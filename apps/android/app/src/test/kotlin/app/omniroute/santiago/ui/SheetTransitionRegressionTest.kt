package app.omniroute.santiago.ui

import android.content.Context
import android.os.Looper
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Text
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.Santiago
import app.omniroute.santiago.i18n.AppLocalization
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.tracking.Follow
import com.google.protobuf.MessageLite
import java.io.IOException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import kante.v1.PlanResponse
import kante.v1.SearchResponse
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeoutOrNull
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

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class SheetTransitionRegressionTest {
    @get:Rule val ui = createEmptyComposeRule()

    private lateinit var host: ActivityController<ComponentActivity>
    private var mountedModel: Planner? = null

    @Before
    fun setup() {
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        val activity = host.get()
        activity.getSharedPreferences("santiago.shared", Context.MODE_PRIVATE).edit().clear().commit()
        activity.getSharedPreferences("santiago.i18n", Context.MODE_PRIVATE).edit().clear().commit()
        AppLocalization.setLanguage(activity, "en")
    }

    @After
    fun tearDown() {
        ui.mainClock.autoAdvance = true
        mountedModel?.home()
        mountedModel = null
        if (::host.isInitialized) {
            Follow.stop(host.get().application)
            AppLocalization.setLanguage(host.get(), "en")
            host.pause().stop().destroy()
        }
    }

    private fun grpcOk(req: okhttp3.Request, body: MessageLite): Response {
        val frame = Buffer()
        fun emit(flag: Int, data: ByteArray) {
            frame.writeByte(flag).writeInt(data.size).write(data)
        }
        emit(0, body.toByteArray())
        emit(128, "grpc-status: 0\r\n".toByteArray())
        return Response.Builder()
            .request(req)
            .protocol(Protocol.HTTP_2)
            .code(200)
            .message("OK")
            .header("Content-Type", "application/grpc-web+proto")
            .body(frame.readByteArray().toResponseBody())
            .build()
    }

    private fun clientWithPlanHandler(onPlan: (Int) -> PlanResponse): KanteClient {
        val planCalls = AtomicInteger(0)
        return KanteClient(
            http =
                OkHttpClient.Builder()
                    .addInterceptor { chain ->
                        val req = chain.request()
                        val body: MessageLite =
                            when (val rpc = req.url.pathSegments.last()) {
                                "Plan" -> onPlan(planCalls.incrementAndGet())
                                "Departures" -> PhoneExperienceFixtures.boardResponse()
                                "Search" ->
                                    SearchResponse.newBuilder()
                                        .addResults(PhoneExperienceFixtures.bern)
                                        .addResults(PhoneExperienceFixtures.zurich)
                                        .build()
                                else -> throw IOException("Unhandled test RPC $rpc")
                            }
                        grpcOk(req, body)
                    }
                    .build(),
        )
    }

    private fun mountSantiago(client: KanteClient = PhoneExperienceFixtures.offlineClient()): Planner {
        val activity = host.get()
        val model =
            Planner(activity.application, client).apply {
                ready = true
                settings.completeIntro()
            }
        mountedModel = model
        activity.setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme("en", false) {
                    CompositionLocalProvider(LocalReducedMotion provides false) {
                        Santiago(model, false)
                    }
                }
            }
        }
        ui.waitForIdle()
        return model
    }

    private fun awaitPlanSettled(model: Planner) {
        ui.waitUntil(12_000) {
            Shadows.shadowOf(Looper.getMainLooper()).idle()
            !model.loading && (model.plan != null || model.planError != null)
        }
        ui.waitForIdle()
    }

    private fun flushPausedFrame() {
        Snapshot.sendApplyNotifications()
        ui.mainClock.advanceTimeByFrame()
        Snapshot.sendApplyNotifications()
    }

    private fun drainMainLooper() {
        repeat(10) {
            Thread.sleep(20L)
            Shadows.shadowOf(Looper.getMainLooper()).idle()
        }
    }

    @Test
    fun closingGoodResultsPreservesLastPlanDuringExitWithoutFakeErrorOrAccessibility() {
        val model = mountSantiago()
        model.origin = PhoneExperienceFixtures.bern
        model.choose(PhoneExperienceFixtures.zurich)
        awaitPlanSettled(model)

        assertNotNull(model.plan)
        assertNull(model.planError)
        ui.onNodeWithContentDescription("Close journey").assertIsDisplayed()
        ui.onAllNodesWithText("No connections found", useUnmergedTree = true).assertCountEquals(0)
        ui.onAllNodesWithText("Try again", useUnmergedTree = true).assertCountEquals(0)
        assertTrue(
            ui.onAllNodes(hasAnyAncestor(hasTestTag(SHEET_SURFACE_TAG)) and hasText("IC 1"), useUnmergedTree = true)
                .fetchSemanticsNodes()
                .isNotEmpty(),
        )

        ui.mainClock.autoAdvance = false
        try {
            model.closeResults()
            // Planner data clears stay immediate.
            assertNull(model.panel)
            assertNull(model.plan)
            assertNull(model.active)
            assertNull(model.destination)

            flushPausedFrame()
            ui.mainClock.advanceTimeBy(64L)
            flushPausedFrame()

            // Exiting sheet stays mounted mid-animation with last good results and zero fake errors.
            val exitingSheet = ui.onNodeWithTag(SHEET_SURFACE_TAG, useUnmergedTree = true).fetchSemanticsNode()
            assertTrue(SemanticsProperties.HideFromAccessibility in exitingSheet.config)
            assertTrue(
                "Last good plan should remain rendered while sliding out",
                ui.onAllNodes(hasAnyAncestor(hasTestTag(SHEET_SURFACE_TAG)) and hasText("IC 1"), useUnmergedTree = true)
                    .fetchSemanticsNodes()
                    .isNotEmpty(),
            )
            ui.onAllNodesWithText("No connections found", useUnmergedTree = true).assertCountEquals(0)
            ui.onAllNodesWithText("Try again", useUnmergedTree = true).assertCountEquals(0)
            ui.onAllNodesWithText("Finding connections…", useUnmergedTree = true).assertCountEquals(0)
            // Accessibility is suppressed immediately on the exiting sheet surface.
            ui.onAllNodesWithContentDescription("Close journey", useUnmergedTree = false).assertCountEquals(0)
            ui.onAllNodesWithContentDescription("Collapse", useUnmergedTree = false).assertCountEquals(0)
            ui.onAllNodesWithContentDescription("Expand", useUnmergedTree = false).assertCountEquals(0)

            ui.mainClock.advanceTimeBy(240L)
            repeat(2) { flushPausedFrame() }
            ui.onNodeWithTag(SHEET_SURFACE_TAG, useUnmergedTree = true).assertDoesNotExist()
        } finally {
            ui.mainClock.autoAdvance = true
        }
    }

    @Test
    fun closingDetailsPreservesJourneyContentAndDismissesModalsDuringExit() {
        val model = mountSantiago()
        model.origin = PhoneExperienceFixtures.bern
        model.choose(PhoneExperienceFixtures.zurich)
        awaitPlanSettled(model)

        model.details(requireNotNull(model.active))
        ui.waitForIdle()
        ui.onNode(hasContentDescription("More") and hasAnyAncestor(hasTestTag(SHEET_SURFACE_TAG))).performClick()
        ui.waitForIdle()
        ui.onNodeWithText("Date and time").assertExists()

        ui.mainClock.autoAdvance = false
        try {
            model.closeResults()
            assertNull(model.panel)
            assertNull(model.active)

            flushPausedFrame()
            ui.mainClock.advanceTimeBy(64L)
            flushPausedFrame()

            val exitingSheet = ui.onNodeWithTag(SHEET_SURFACE_TAG, useUnmergedTree = true).fetchSemanticsNode()
            assertTrue(SemanticsProperties.HideFromAccessibility in exitingSheet.config)
            assertTrue(
                "Detail sheet must keep its journey content instead of blanking out during exit",
                ui.onAllNodes(hasAnyAncestor(hasTestTag(SHEET_SURFACE_TAG)) and hasText("IC 1"), useUnmergedTree = true)
                    .fetchSemanticsNodes()
                    .isNotEmpty(),
            )
            ui.onAllNodesWithText("Date and time", useUnmergedTree = true).assertCountEquals(0)
            ui.onAllNodesWithContentDescription("Close journey", useUnmergedTree = false).assertCountEquals(0)

            ui.mainClock.advanceTimeBy(240L)
            repeat(2) { flushPausedFrame() }
            ui.onNodeWithTag(SHEET_SURFACE_TAG, useUnmergedTree = true).assertDoesNotExist()
        } finally {
            ui.mainClock.autoAdvance = true
        }
    }

    @Test
    fun genuineEmptyErrorRemainsVisibleAndClosingWhileLoadingAvoidsFakeErrorOrAnnouncement() {
        // 1. Genuine empty plan still renders full error & retry controls when open.
        val emptyModel =
            mountSantiago(
                clientWithPlanHandler {
                    PlanResponse.newBuilder()
                        .setFrom(PhoneExperienceFixtures.bern)
                        .setTo(PhoneExperienceFixtures.zurich)
                        .build()
                },
            )
        emptyModel.origin = PhoneExperienceFixtures.bern
        emptyModel.choose(PhoneExperienceFixtures.zurich)
        awaitPlanSettled(emptyModel)
        assertEquals("No connections found", emptyModel.planError)
        ui.onNodeWithText("No connections found").assertIsDisplayed()
        ui.onNodeWithText("Try again").assertIsDisplayed()

        // 2. Closing a loading Results sheet never flashes fake error or skeleton announcement.
        val started = CountDownLatch(1)
        val release = CountDownLatch(1)
        val loadingModel =
            mountSantiago(
                clientWithPlanHandler {
                    started.countDown()
                    try {
                        release.await(5, TimeUnit.SECONDS)
                    } catch (_: InterruptedException) {
                        // Canceled during close.
                    }
                    throw IOException("Canceled")
                },
            )
        try {
            ui.mainClock.autoAdvance = false
            loadingModel.origin = PhoneExperienceFixtures.bern
            loadingModel.choose(PhoneExperienceFixtures.zurich)
            assertTrue(started.await(5, TimeUnit.SECONDS))
            ui.mainClock.advanceTimeBy(300L)
            repeat(2) { flushPausedFrame() }
            ui.onNodeWithText("Finding connections…").assertExists()

            loadingModel.closeResults()
            flushPausedFrame()
            ui.mainClock.advanceTimeBy(64L)
            flushPausedFrame()

            val exitingSheet = ui.onNodeWithTag(SHEET_SURFACE_TAG, useUnmergedTree = true).fetchSemanticsNode()
            assertTrue(SemanticsProperties.HideFromAccessibility in exitingSheet.config)
            ui.onAllNodesWithText("No connections found", useUnmergedTree = true).assertCountEquals(0)
            ui.onAllNodesWithText("Try again", useUnmergedTree = true).assertCountEquals(0)
            ui.onAllNodesWithText("Finding connections…", useUnmergedTree = true).assertCountEquals(0)

            ui.mainClock.advanceTimeBy(240L)
            repeat(2) { flushPausedFrame() }
            ui.onNodeWithTag(SHEET_SURFACE_TAG, useUnmergedTree = true).assertDoesNotExist()
        } finally {
            ui.mainClock.autoAdvance = true
            release.countDown()
        }
    }

    @Test
    fun rapidReopenDuringExitClearsPreviousPresentationAndShowsFreshLoadingThenRealError() {
        val secondStarted = CountDownLatch(1)
        val releaseSecond = CountDownLatch(1)
        val model =
            mountSantiago(
                clientWithPlanHandler { call ->
                    when (call) {
                        1 -> PhoneExperienceFixtures.planResponse()
                        2 -> {
                            secondStarted.countDown()
                            try {
                                releaseSecond.await(5, TimeUnit.SECONDS)
                            } catch (_: InterruptedException) {
                                // Canceled during second close.
                            }
                            throw IOException("Canceled")
                        }
                        else ->
                            PlanResponse.newBuilder()
                                .setFrom(PhoneExperienceFixtures.bern)
                                .setTo(PhoneExperienceFixtures.olten)
                                .build()
                    }
                },
            )
        try {
            // Load good Bern -> Zürich HB plan.
            model.origin = PhoneExperienceFixtures.bern
            model.choose(PhoneExperienceFixtures.zurich)
            awaitPlanSettled(model)
            assertTrue(
                ui.onAllNodes(hasAnyAncestor(hasTestTag(SHEET_SURFACE_TAG)) and hasText("IC 1"), useUnmergedTree = true)
                    .fetchSemanticsNodes()
                    .isNotEmpty(),
            )

            ui.mainClock.autoAdvance = false
            // Close -> mid-exit still holds IC 1.
            model.closeResults()
            flushPausedFrame()
            ui.mainClock.advanceTimeBy(64L)
            flushPausedFrame()
            assertTrue(
                ui.onAllNodes(hasAnyAncestor(hasTestTag(SHEET_SURFACE_TAG)) and hasText("IC 1"), useUnmergedTree = true)
                    .fetchSemanticsNodes()
                    .isNotEmpty(),
            )

            // Rapidly reopen Results mid-exit for a new loading route -> must show live loading, never stale IC 1.
            model.origin = PhoneExperienceFixtures.bern
            model.choose(PhoneExperienceFixtures.olten)
            assertTrue(secondStarted.await(5, TimeUnit.SECONDS))
            flushPausedFrame()
            ui.mainClock.advanceTimeBy(16L)
            flushPausedFrame()

            val reopenedSheet = ui.onNodeWithTag(SHEET_SURFACE_TAG, useUnmergedTree = true).fetchSemanticsNode()
            assertFalse(SemanticsProperties.HideFromAccessibility in reopenedSheet.config)
            ui.onNodeWithText("Finding connections…").assertExists()
            ui.onAllNodes(hasAnyAncestor(hasTestTag(SHEET_SURFACE_TAG)) and hasText("IC 1"), useUnmergedTree = true)
                .assertCountEquals(0)

            // Closing the loading reopen mid-flight must not resurrect stale IC 1 or flash fake error.
            model.closeResults()
            flushPausedFrame()
            ui.mainClock.advanceTimeBy(64L)
            flushPausedFrame()
            ui.onAllNodes(hasAnyAncestor(hasTestTag(SHEET_SURFACE_TAG)) and hasText("IC 1"), useUnmergedTree = true)
                .assertCountEquals(0)
            ui.onAllNodesWithText("No connections found", useUnmergedTree = true).assertCountEquals(0)
            ui.onAllNodesWithText("Finding connections…", useUnmergedTree = true).assertCountEquals(0)

            ui.mainClock.advanceTimeBy(240L)
            repeat(2) { flushPausedFrame() }
            ui.onNodeWithTag(SHEET_SURFACE_TAG, useUnmergedTree = true).assertDoesNotExist()
            ui.mainClock.autoAdvance = true

            // Reopening after full close with a genuine empty result surfaces the real error untouched.
            model.origin = PhoneExperienceFixtures.bern
            model.choose(PhoneExperienceFixtures.olten)
            awaitPlanSettled(model)
            ui.onNodeWithText("No connections found").assertIsDisplayed()
            ui.onNodeWithText("Try again").assertIsDisplayed()
        } finally {
            ui.mainClock.autoAdvance = true
            releaseSecond.countDown()
        }
    }

    @Test
    fun outgoingSearchHandsOffCleanlyToIncomingSheetsWhilePreservingMapFadeOut() {
        val releasePlan = CountDownLatch(1)
        val model =
            mountSantiago(
                clientWithPlanHandler {
                    try {
                        releasePlan.await(5, TimeUnit.SECONDS)
                    } catch (_: InterruptedException) {
                        // Canceled when switching away.
                    }
                    throw IOException("Canceled")
                },
            )
        try {
            // 1. Search -> incoming Results loading sheet: outgoing Search disappears immediately
            // (ExitTransition.None).
            model.origin = PhoneExperienceFixtures.bern
            model.search(start = false)
            ui.waitForIdle()
            ui.onAllNodes(hasSetTextAction(), useUnmergedTree = true).assertCountEquals(1)

            ui.mainClock.autoAdvance = false
            model.choose(PhoneExperienceFixtures.zurich)
            flushPausedFrame()
            ui.mainClock.advanceTimeBy(16L)
            flushPausedFrame()
            ui.onAllNodes(hasSetTextAction(), useUnmergedTree = true).assertCountEquals(0)
            ui.onNodeWithText("Finding connections…").assertExists()
            model.closeResults()
            ui.mainClock.advanceTimeBy(260L)
            repeat(2) { flushPausedFrame() }
            ui.mainClock.autoAdvance = true
            ui.waitForIdle()

            // 2. Search -> incoming Place Info sheet: outgoing Search disappears immediately.
            model.search(start = false)
            ui.waitForIdle()
            ui.onAllNodes(hasSetTextAction(), useUnmergedTree = true).assertCountEquals(1)

            ui.mainClock.autoAdvance = false
            model.show(PhoneExperienceFixtures.cafe)
            flushPausedFrame()
            ui.mainClock.advanceTimeBy(16L)
            flushPausedFrame()
            ui.onAllNodes(hasSetTextAction(), useUnmergedTree = true).assertCountEquals(0)
            assertTrue(
                ui.onAllNodes(
                        hasAnyAncestor(hasTestTag(SHEET_SURFACE_TAG)) and hasText("Café Aare"),
                        useUnmergedTree = true,
                    )
                    .fetchSemanticsNodes()
                    .isNotEmpty(),
            )
            model.home()
            ui.mainClock.advanceTimeBy(260L)
            repeat(2) { flushPausedFrame() }
            ui.mainClock.autoAdvance = true
            ui.waitForIdle()

            // 3. Search -> incoming Board sheet: outgoing Search disappears immediately.
            model.search(start = false)
            ui.waitForIdle()
            ui.onAllNodes(hasSetTextAction(), useUnmergedTree = true).assertCountEquals(1)

            ui.mainClock.autoAdvance = false
            model.show(PhoneExperienceFixtures.boardStation)
            flushPausedFrame()
            ui.mainClock.advanceTimeBy(16L)
            flushPausedFrame()
            ui.onAllNodes(hasSetTextAction(), useUnmergedTree = true).assertCountEquals(0)
            ui.onNodeWithTag(SHEET_SURFACE_TAG, useUnmergedTree = true).assertExists()
            model.home()
            ui.mainClock.advanceTimeBy(260L)
            repeat(2) { flushPausedFrame() }
            ui.mainClock.autoAdvance = true
            ui.waitForIdle()

            // 4. Dismissing Search back to the plain map takes its field at once; the plate travels back to the
            // planner.
            model.search(start = false)
            ui.waitForIdle()
            ui.onAllNodes(hasSetTextAction(), useUnmergedTree = true).assertCountEquals(1)
            fun plateWidth() =
                ui.onNodeWithTag(SEARCH_SHELL_TAG, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot.width
            val openWidth = plateWidth()

            ui.mainClock.autoAdvance = false
            model.back()
            flushPausedFrame()
            ui.onAllNodes(hasSetTextAction(), useUnmergedTree = true).assertCountEquals(0)
            ui.mainClock.advanceTimeBy(48L)
            flushPausedFrame()
            val leavingWidth = plateWidth()
            ui.mainClock.advanceTimeBy(800L)
            repeat(2) { flushPausedFrame() }
            val plannerWidth = plateWidth()
            assertTrue(
                "The plate must be on its way back ($openWidth -> $leavingWidth -> $plannerWidth)",
                leavingWidth < openWidth - 1f && leavingWidth > plannerWidth + 1f,
            )
            ui.onAllNodes(hasSetTextAction(), useUnmergedTree = true).assertCountEquals(0)
        } finally {
            ui.mainClock.autoAdvance = true
            releasePlan.countDown()
        }
    }

    @Test
    fun exitingMapSheetBlocksTouchImmediatelyAndReducedMotionDismissesWithoutExitFrame() {
        val stops = SheetPositions(available = 720f, peek = 116f, middle = 0.5f, inset = 12f)
        var open by mutableStateOf(true)
        var reduced by mutableStateOf(false)
        var clicks = 0
        var adjustments = 0

        host.get().setContent {
            CompositionLocalProvider(LocalInspectionMode provides true) {
                SantiagoTheme("en", false) {
                    CompositionLocalProvider(LocalReducedMotion provides reduced) {
                        Box(Modifier.size(412.dp, 800.dp)) {
                            MapSheet(
                                target =
                                    if (open) {
                                        SheetTarget(
                                            panel = Panel.Results,
                                            fraction = 0.5f,
                                            stops = stops,
                                            side = 0.dp,
                                            bottom = 80.dp,
                                        )
                                    } else {
                                        null
                                    },
                                onAdjust = { adjustments++ },
                            ) { _, modifier ->
                                Box(
                                    modifier.testTag("exit-tap-target").clickable { clicks++ },
                                    contentAlignment = Alignment.Center,
                                ) {
                                    Text("Tap me")
                                }
                            }
                        }
                    }
                }
            }
        }
        ui.waitForIdle()

        ui.onNodeWithTag("exit-tap-target").performClick()
        ui.waitForIdle()
        assertEquals(1, clicks)

        ui.mainClock.autoAdvance = false
        try {
            open = false
            flushPausedFrame()
            ui.mainClock.advanceTimeBy(32L)
            flushPausedFrame()

            val exitingSheet = ui.onNodeWithTag(SHEET_SURFACE_TAG, useUnmergedTree = true).fetchSemanticsNode()
            assertTrue(SemanticsProperties.HideFromAccessibility in exitingSheet.config)
            ui.onAllNodesWithText("Tap me", useUnmergedTree = false).assertCountEquals(0)

            val exitingCenter =
                ui.onNodeWithTag("exit-tap-target", useUnmergedTree = true).fetchSemanticsNode().boundsInRoot.center
            ui.onRoot().performTouchInput {
                down(exitingCenter)
                advanceEventTime(16L)
                up()
            }
            flushPausedFrame()
            assertEquals("Exiting sheet must block touch input immediately", 1, clicks)
            assertEquals("Exiting sheet must not commit detent adjustments", 0, adjustments)

            ui.mainClock.advanceTimeBy(240L)
            repeat(2) { flushPausedFrame() }
            ui.onNodeWithTag(SHEET_SURFACE_TAG, useUnmergedTree = true).assertDoesNotExist()

            // Reopen with reduced motion enabled: dismissal removes the sheet on the very first frame.
            reduced = true
            open = true
            flushPausedFrame()
            ui.onNodeWithTag(SHEET_SURFACE_TAG, useUnmergedTree = true).assertExists()

            open = false
            flushPausedFrame()
            ui.onNodeWithTag(SHEET_SURFACE_TAG, useUnmergedTree = true).assertDoesNotExist()
        } finally {
            ui.mainClock.autoAdvance = true
        }
    }

    @Test
    fun canceledRouteAndPageRequestsNeverSurfaceStaleIoException() {
        // 1. Canceled route() request must not set planError or keep loading=true.
        val routeStarted = CountDownLatch(1)
        val releaseRoute = CountDownLatch(1)
        val routeFinished = CountDownLatch(1)
        val routeModel =
            Planner(
                    host.get().application,
                    clientWithPlanHandler {
                        routeStarted.countDown()
                        try {
                            try {
                                releaseRoute.await(5, TimeUnit.SECONDS)
                            } catch (_: InterruptedException) {
                                // Interrupted by OkHttp cancel.
                            }
                            throw IOException("Canceled")
                        } finally {
                            routeFinished.countDown()
                        }
                    },
                )
                .apply {
                    ready = true
                    settings.completeIntro()
                }
        try {
            routeModel.origin = PhoneExperienceFixtures.bern
            routeModel.choose(PhoneExperienceFixtures.zurich)
            assertTrue(routeStarted.await(5, TimeUnit.SECONDS))

            routeModel.closeResults()
            releaseRoute.countDown()
            assertTrue(routeFinished.await(5, TimeUnit.SECONDS))
            drainMainLooper()

            assertNull("Canceled route() must not surface a stale planError", routeModel.planError)
            assertFalse(routeModel.loading)
            assertNull(routeModel.plan)
        } finally {
            releaseRoute.countDown()
            routeModel.home()
        }

        // 2. Canceled page() request must not emit a stale error message or resurrect cleared plan.
        val pageStarted = CountDownLatch(1)
        val releasePage = CountDownLatch(1)
        val pageFinished = CountDownLatch(1)
        val pageModel =
            Planner(
                    host.get().application,
                    clientWithPlanHandler { call ->
                        if (call == 1) {
                            PhoneExperienceFixtures.planResponse().toBuilder().setLater("cursor-later").build()
                        } else {
                            pageStarted.countDown()
                            try {
                                try {
                                    releasePage.await(5, TimeUnit.SECONDS)
                                } catch (_: InterruptedException) {
                                    // Interrupted by OkHttp cancel.
                                }
                                throw IOException("Canceled")
                            } finally {
                                pageFinished.countDown()
                            }
                        }
                    },
                )
                .apply {
                    ready = true
                    settings.completeIntro()
                }
        try {
            pageModel.origin = PhoneExperienceFixtures.bern
            pageModel.choose(PhoneExperienceFixtures.zurich)
            val deadline = System.currentTimeMillis() + 8_000L
            while ((pageModel.plan == null || pageModel.loading) && System.currentTimeMillis() < deadline) {
                Thread.sleep(20L)
                Shadows.shadowOf(Looper.getMainLooper()).idle()
            }
            assertEquals("cursor-later", pageModel.plan?.later)

            pageModel.page("cursor-later")
            assertTrue(pageStarted.await(5, TimeUnit.SECONDS))

            pageModel.closeResults()
            releasePage.countDown()
            assertTrue(pageFinished.await(5, TimeUnit.SECONDS))
            drainMainLooper()

            assertNull(pageModel.plan)
            assertNull(pageModel.planError)
            assertFalse(pageModel.loading)
            val staleEffect = runBlocking { withTimeoutOrNull(100L) { pageModel.effects.first() } }
            assertNull("Canceled page() must not emit a stale IOException toast", staleEffect)
        } finally {
            releasePage.countDown()
            pageModel.home()
        }
    }
}
