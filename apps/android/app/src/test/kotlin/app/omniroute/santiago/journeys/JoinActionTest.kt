package app.omniroute.santiago.journeys

import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.platform.LocalInspectionMode
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.ui.SantiagoTheme
import org.junit.Assert.assertEquals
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
    @get:Rule val ui = createEmptyComposeRule()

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
