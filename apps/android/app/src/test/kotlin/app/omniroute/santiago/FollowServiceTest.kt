package app.omniroute.santiago

import android.app.Application
import android.app.Notification
import android.app.NotificationManager
import android.content.Intent
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.live.FollowController
import app.omniroute.santiago.live.FollowService
import app.omniroute.santiago.live.FollowSnapshot
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class FollowServiceTest {
    private lateinit var app: Application

    @Before
    fun setup() {
        app = ApplicationProvider.getApplicationContext()
        FollowController.update(null)
    }

    @After
    fun tearDown() {
        FollowController.update(null)
    }

    @Test
    fun startUpdateCreatesChannelPostsForegroundNotificationAndUpdatesController() {
        val journey = TestFixtures.directJourney(delaySec = 180L)
        val snapshot = FollowSnapshot.fromJourney(journey, TestFixtures.BASE_EPOCH_SEC + 600L)

        val intent =
            Intent(app, FollowService::class.java).apply {
                action = FollowService.ACTION_UPDATE
                putExtra(FollowService.EXTRA_JOURNEY_ID, snapshot.journeyId)
                putExtra(FollowService.EXTRA_LEG_TITLE, snapshot.legTitle)
                putExtra(FollowService.EXTRA_NEXT_STOP, snapshot.nextStop)
                putExtra(FollowService.EXTRA_NEXT_TIME, snapshot.nextTimeEpochSec)
                putExtra(FollowService.EXTRA_PLATFORM, snapshot.platform)
                putExtra(FollowService.EXTRA_DELAY_MIN, snapshot.delayMinutes)
                putExtra(FollowService.EXTRA_DESTINATION, snapshot.destination)
                putExtra(FollowService.EXTRA_CANCELLED, snapshot.cancelled)
            }

        val controller = Robolectric.buildService(FollowService::class.java, intent).create()
        val service = controller.get()
        service.onStartCommand(intent, 0, 1)

        assertEquals(snapshot, FollowController.active.value)

        val manager = app.getSystemService(NotificationManager::class.java)
        assertNotNull(manager.getNotificationChannel(FollowService.CHANNEL_ID))

        val notification = service.buildNotification(snapshot)
        assertTrue((notification.flags and Notification.FLAG_ONGOING_EVENT) != 0)
        assertEquals("IC8 → Romanshorn", notification.extras.getString(Notification.EXTRA_TITLE))
        val body = notification.extras.getString(Notification.EXTRA_TEXT).orEmpty()
        assertTrue("Expected next stop in '$body'", body.contains("Next stop: Olten"))
        assertTrue("Expected platform in '$body'", body.contains("Pl. 4"))
        assertEquals(1, notification.actions?.size)
        assertEquals("Stop", notification.actions[0].title.toString())

        val stopIntent =
            Intent(app, FollowService::class.java).apply {
                action = FollowService.ACTION_STOP
            }
        service.onStartCommand(stopIntent, 0, 2)
        assertNull(FollowController.active.value)
        assertTrue(shadowOf(service).isStoppedBySelf)
    }

    @Test
    fun buildsDistinctTitlesAndTextForCancelledAndWalkingSnapshots() {
        val cancelled =
            FollowSnapshot(
                journeyId = "j-cancel",
                legTitle = "IR15 → Genève",
                nextStop = "Fribourg",
                nextTimeEpochSec = TestFixtures.BASE_EPOCH_SEC,
                platform = "Pl. 3",
                delayMinutes = 0,
                destination = "Genève",
                cancelled = true,
            )
        assertEquals("IR15 → Genève · Cancelled", cancelled.notificationTitle())
        assertTrue(cancelled.notificationText().contains("Next stop: Fribourg"))
        assertTrue(cancelled.notificationText().contains("Pl. 3"))

        val delayed =
            FollowSnapshot(
                journeyId = "j-delay",
                legTitle = "IC1 → St. Gallen",
                nextStop = "Zürich HB",
                nextTimeEpochSec = TestFixtures.BASE_EPOCH_SEC + 300L,
                platform = "Pl. 31 A-C",
                delayMinutes = 4,
                destination = "St. Gallen",
                cancelled = false,
            )
        assertTrue(delayed.notificationText().contains("(+4′)"))
        assertTrue(delayed.notificationText().contains("Pl. 31 A-C"))
    }
}
