package app.omniroute.santiago.ui

import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import app.omniroute.santiago.TimetableWindow
import app.omniroute.santiago.i18n.AppLocalization
import app.omniroute.santiago.kante.SharedRules
import java.time.Instant
import java.time.LocalDate
import java.time.LocalTime
import org.junit.After
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], qualifiers = "w412dp-h892dp-mdpi")
class TimeRangeDayTest {
    @get:org.junit.Rule val sharedRules = SharedRules.use()

    @get:Rule val ui = createEmptyComposeRule()

    private var host: ActivityController<ComponentActivity>? = null

    @After
    fun tearDown() {
        host?.get()?.let { AppLocalization.setLanguage(it, "en") }
        host?.pause()?.stop()?.destroy()
        host = null
    }

    private fun launch(content: @androidx.compose.runtime.Composable () -> Unit): ComponentActivity {
        val controller = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        host = controller
        val activity = controller.get()
        activity.getSharedPreferences("santiago.shared", 0).edit().clear().commit()
        activity.setContent(content = content)
        ui.waitForIdle()
        return activity
    }

    @Test
    fun overnightRangeOnAFutureDayNamesThatDayInsteadOfTomorrow() {
        launch {
            SantiagoTheme("en", dark = false) {
                TripTimeEditor(
                    initialDraft = TripTimeDraft(LocalDate.of(2027, 1, 6), LocalTime.of(23, 30)),
                    nowMs = Instant.parse("2027-01-01T12:00:00Z").toEpochMilli(),
                    coverage = TimetableWindow.unknown,
                    hasDestination = false,
                    onClose = {},
                    onLeaveNow = {},
                    onSubmit = { _, _ -> },
                    onRange = { _, _, _ -> },
                )
            }
        }
        ui.onNodeWithText("Time range").performScrollTo().performClick()
        ui.onNodeWithText("Thu 7 Jan · Until").performScrollTo().assertIsDisplayed()
        ui.onNodeWithText("Until tomorrow").assertDoesNotExist()
    }
}
