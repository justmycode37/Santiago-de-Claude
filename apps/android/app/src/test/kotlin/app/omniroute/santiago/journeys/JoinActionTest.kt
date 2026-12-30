package app.omniroute.santiago.journeys

import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.Effect
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.search.coordinatePlace
import app.omniroute.santiago.tracking.FollowState
import app.omniroute.santiago.tracking.key
import app.omniroute.santiago.ui.DetailScreen
import app.omniroute.santiago.ui.SantiagoTheme
import app.omniroute.santiago.ui.openGuidanceDetails
import kante.v1.WalkPoint
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w360dp-h640dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class JoinActionTest {
    @get:org.junit.Rule val applicationRules = app.omniroute.santiago.kante.SharedRules.use()
    @get:Rule val ui = createEmptyComposeRule()

    @Test
    fun previewStartsMyRouteAndBackRestoresTheOriginalDetailsWithoutChangingTheQuery() {
        val host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        try {
            val now = EngineClock.nowS() - T
            val friend = trip("friend", ride("IC", now + 900, now + 3600))
            val mine = trip("own", ride("S3", now + 300, now + 700), friend.getLegs(0))
            val original = coordinatePlace(coord(46.95, 7.44), "Bern")
            val from = coordinatePlace(coord(46.96, 7.40), "Home")
            val to = coordinatePlace(coord(47.37, 8.54), "Zürich HB")
            val model = Planner(host.get().application, KanteClient())
            model.origin = original
            model.plannedFrom = original
            model.plannedTo = to
            model.active = friend
            model.stack.add(Panel.Results)
            model.stack.add(Panel.Details)
            val meeting = requireNotNull(JoinCall(friend.getLegs(0).ride.key, 1).meeting(mine))
            model.showJoinPreview(JoinPreview(friend, JoinOption(mine, meeting, checked = true), from, to))
            assertTrue(model.camera?.fit == true)
            host.get().setContent {
                CompositionLocalProvider(LocalInspectionMode provides true) {
                    SantiagoTheme(language = "en", dark = false) { DetailScreen(model, null) }
                }
            }
            ui.onNodeWithText("Start").performClick()
            assertEquals(Effect.Follow(mine, from, to), runBlocking { withTimeout(1000) { model.effects.first() } })
            ui.runOnIdle {
                model.focusLeg(1)
                assertEquals(1, model.highlightedLeg)
                assertTrue(model.back())
                assertNull(model.joinPreview)
                assertNull(model.highlightedLeg)
                assertEquals(Panel.Details, model.panel)
                assertSame(friend, model.active)
                assertSame(original, model.plannedFrom)
                assertSame(original, model.origin)
            }
        } finally {
            host.pause().stop().destroy()
        }
    }

    @Test
    fun guidanceDoesNotReplaceAnEqualTrainFromADifferentPrivateStart() {
        val ride = ride("IC", 900, 3600)
        val from = coordinatePlace(coord(46.96, 7.40), "Home")
        val to = coordinatePlace(coord(47.37, 8.54), "Zürich HB")
        val friend = trip("friend", ride)
        val mine = trip("mine", walk(600, 120) { setFrom(WalkPoint.newBuilder().setPos(from.pos)) }, ride)
        val refreshed = mine.toBuilder().setId("refreshed").build()
        assertTrue(mine.sameGuidedRoute(refreshed))
        assertFalse(mine.sameGuidedRoute(friend))
        val preview = JoinPreview(friend, JoinOption(mine, checked = true), from, to)
        val follow = FollowState(refreshed, 0, null, null, startedAtMs = 123)
        assertSame(mine, preview.shown(follow))
        preview.startedAtMs = 123
        assertSame(refreshed, preview.shown(follow))
        assertSame(mine, preview.shown(follow.copy(startedAtMs = 456)))
    }

    @Test
    fun guidanceDetailsKeepOnlyThePreviewThatStartedThisSession() {
        val model = Planner(ApplicationProvider.getApplicationContext(), KanteClient())
        val friend = trip("friend", ride("IC", 900, 3600))
        val mine = trip("mine", ride("S3", 300, 700), friend.getLegs(0))
        val from = coordinatePlace(coord(46.96, 7.40), "Home")
        val to = coordinatePlace(coord(47.37, 8.54), "Zürich HB")
        val preview = JoinPreview(friend, JoinOption(mine, checked = true), from, to).apply { startedAtMs = 123 }
        model.active = friend
        model.stack.add(Panel.Details)
        model.showJoinPreview(preview)
        model.openGuidance()
        openGuidanceDetails(model, FollowState(mine, 0, null, null, startedAtMs = 123))
        assertEquals(Panel.Details, model.panel)
        assertSame(preview, model.joinPreview)
        assertSame(friend, model.active)

        val followed = trip("followed", ride("RE", 1000, 1600))
        model.openGuidance()
        openGuidanceDetails(model, FollowState(followed, 0, null, null, startedAtMs = 456))
        assertEquals(Panel.Details, model.panel)
        assertNull(model.joinPreview)
        assertSame(followed, model.active)
        assertEquals("From", model.plannedFrom?.name)
        assertEquals("To", model.plannedTo?.name)
    }

    @Test
    fun sharedJourneyOffersJoinEvenWhenTheSenderUsedMySettings() {
        val host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        try {
            val now = EngineClock.nowS() - T
            val journey = trip("friend", ride("IC", now + 900, now + 3600))
            var joins = 0
            host.get().setContent {
                CompositionLocalProvider(LocalInspectionMode provides true) {
                    SantiagoTheme(language = "en", dark = false) {
                        JourneyDetails(journey, onBack = {}, sharedJourney = true, onJoin = { joins++ })
                    }
                }
            }
            ui.onNodeWithText("Join this trip").performScrollTo().performClick()
            assertEquals(1, joins)
        } finally {
            host.pause().stop().destroy()
        }
    }

    @Test
    fun dismissesMoreBeforeOpeningJoin() {
        val host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        try {
            val actions = mutableListOf<String>()
            val journey = trip("friend", ride("IC", 900, 3600))
            host.get().setContent {
                CompositionLocalProvider(LocalInspectionMode provides true) {
                    SantiagoTheme(language = "en", dark = true) {
                        JourneyMoreSheetContent(
                            journey = journey,
                            from = "Bern",
                            to = "Zürich HB",
                            saved = false,
                            reminded = false,
                            following = false,
                            cannotStart = JourneyCannotStartReason.NONE,
                            constraintsSummary = "",
                            onDismiss = { actions.add("dismiss") },
                            onJoin = { actions.add("join") },
                            onOptions = {},
                            onTime = {},
                        )
                    }
                }
            }
            ui.onNodeWithText("Join this trip").performScrollTo().performClick()
            assertEquals(listOf("dismiss", "join"), actions)
        } finally {
            host.pause().stop().destroy()
        }
    }
}
