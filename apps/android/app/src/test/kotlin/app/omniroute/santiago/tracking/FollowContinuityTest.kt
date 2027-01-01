package app.omniroute.santiago.tracking

import android.Manifest
import android.app.AlarmManager
import android.app.Application
import android.app.Notification
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.util.Base64
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.SharedRules
import kante.v1.Journey
import kante.v1.Leg
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowAlarmManager

/**
 * Stop alerts while the location service runs (its tick can sleep with the CPU) and after the system restarts it: the
 * alarm stays booked, wakes a live session, and the live alert and the alarm share one claim per exit.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class FollowContinuityTest {
    @get:org.junit.Rule val trackingRules = SharedRules.use()

    @Test
    fun coverageIsCheckedBeforeFeedingTheTrackerOrMovingTheCamera() {
        val sample =
            android.location.Location("gps").apply {
                latitude = 39.237
                longitude = -123.15
                time = now
                accuracy = 5f
            }
        assertNull(sample.validFix(now, 0L))
        sample.latitude = 46.948
        sample.longitude = 7.439
        assertTrue(sample.validFix(now, 0L) != null)
    }

    private val app: Application
        get() = ApplicationProvider.getApplicationContext()

    private val alarms
        get() = shadowOf(app.getSystemService(AlarmManager::class.java)!!)

    private val notifications
        get() = app.getSystemService(NotificationManager::class.java)!!

    private val saved
        get() = app.getSharedPreferences("santiago.follow", Context.MODE_PRIVATE)

    private val now
        get() = System.currentTimeMillis()

    private val getOff
        get() = notifications.activeNotifications.filter { it.id == FollowNotifications.GET_OFF_ID }

    /** One ride; -800 puts you on board with the exit about 100 s away, inside the two-minute alert window. */
    private fun journey(laterSeconds: Long = 0L): Journey {
        val ride = TestTrips.ride(now / 1000 - TestTrips.T + laterSeconds)
        return Journey.newBuilder()
            .setId("test")
            .setDep(ride.from.dep)
            .setArr(ride.to.arr)
            .addLegs(Leg.newBuilder().setRide(ride))
            .build()
    }

    @Before
    fun setUp() {
        shadowOf(app)
            .denyPermissions(
                Manifest.permission.ACCESS_FINE_LOCATION,
                Manifest.permission.ACCESS_COARSE_LOCATION,
                Manifest.permission.ACCESS_BACKGROUND_LOCATION,
            )
        shadowOf(app).grantPermissions(Manifest.permission.POST_NOTIFICATIONS)
        ShadowAlarmManager.setAutoSchedule(false)
        ShadowAlarmManager.setCanScheduleExactAlarms(true)
        FollowAlarm.forgetProcess()
        Follow.setAppVisible(false)
        Follow.preferences(true, true, false, app)
    }

    @After
    fun tearDown() {
        FollowService.running?.onDestroy()
        FollowService.running = null
        Follow.serviceStopped(FollowService())
        Follow.setAppVisible(false)
        Follow.stop(app)
        FollowAlarm.forgetProcess()
        ShadowAlarmManager.setAutoSchedule(true)
    }

    @Suppress("DEPRECATION")
    private fun broadcast(alarm: ShadowAlarmManager.ScheduledAlarm = alarms.soon.single()) =
        Intent(shadowOf(requireNotNull(alarm.operation)).savedIntent)

    private fun saveTrip(arrived: Boolean) {
        val j = journey()
        saved
            .edit()
            .putString("journey", Base64.encodeToString(j.toByteArray(), Base64.NO_WRAP))
            .putLong("startedAt", now)
            .putString("alarmKey", "restart-key")
            .putBoolean("arrived", arrived)
            .putString("kept", """{"arrived":$arrived}""")
            .commit()
    }

    private fun restartedService(): Pair<FollowService, Int> {
        val service = Robolectric.buildService(FollowService::class.java).create().get()
        return service to service.onStartCommand(null, 0, 1)
    }

    @Test
    fun theLiveAlertAndTheAlarmShareOneClaimWhileTheServiceRuns() {
        Follow.start(app, journey(laterSeconds = -800), "Alpha", "Gamma")
        // No service and off screen: only the booking stands for the exit.
        assertTrue(getOff.isEmpty())
        val delivery = broadcast()
        Follow.serviceStarted()
        // The live session alerts once (off screen: as a notification) and cancels the alarm it beat.
        assertEquals(1, getOff.size)
        assertTrue(alarms.soon.isEmpty())
        assertEquals("the word for when they are there still comes", 1, alarms.getOffNow.size)
        notifications.cancel(FollowNotifications.GET_OFF_ID)
        FollowAlarm().onReceive(app, delivery)
        assertTrue(getOff.isEmpty())
        // a cold process, as after process death, refuses it from storage too
        FollowAlarm.forgetProcess()
        FollowAlarm().onReceive(app, delivery)
        assertTrue(getOff.isEmpty())
    }

    @Test
    fun anAlarmWakesALiveSessionWhoseRulesDecide() {
        Follow.start(app, journey(laterSeconds = 7200), "Alpha", "Gamma")
        Follow.serviceStarted()
        val planned = Follow.stopAlert
        assertEquals(planned.atMs, alarms.soon.single().triggerAtMs)
        // A booking that the live state does not back (you are not on board yet), as if the tick had slept through a
        // change: the alarm wakes the session, which re-books the real exit and alerts nothing.
        val key = saved.getString("alarmKey", null)!!
        FollowAlarm.sync(app, key, schedule = true) { listOf(planned.copy(atMs = now - 1_000, untilMs = now + 60_000)) }
        FollowAlarm().onReceive(app, broadcast())
        assertTrue(getOff.isEmpty())
        assertEquals(planned.atMs, alarms.soon.single().triggerAtMs)
    }

    @Test
    fun withoutALiveSessionTheReceiverDeliversOnceAndTheServiceStaysQuiet() {
        Follow.start(app, journey(laterSeconds = -800), "Alpha", "Gamma")
        FollowAlarm().onReceive(app, broadcast())
        assertEquals(1, getOff.size)
        notifications.cancel(FollowNotifications.GET_OFF_ID)
        Follow.serviceStarted()
        Follow.setAppVisible(true)
        assertTrue(getOff.isEmpty())
    }

    @Test
    fun onScreenTheGetOffAlertStaysInTheAppWithNoNotificationOrAlarm() {
        Follow.setAppVisible(true)
        Follow.start(app, journey(laterSeconds = -800), "Alpha", "Gamma")
        assertTrue(getOff.isEmpty())
        assertTrue(alarms.soon.isEmpty()) // claimed by the live alert (a haptic only, on screen)
        FollowAlarm().onReceive(app, broadcast(alarms.getOffNow.single()))
        assertTrue("on screen the app says it itself", getOff.isEmpty())
    }

    @Test
    fun turningTheAlertOffCancelsTheBookingEvenWithTheService() {
        Follow.start(app, journey(laterSeconds = 7200), "Alpha", "Gamma")
        Follow.serviceStarted()
        assertEquals(1, alarms.soon.size)
        Follow.preferences(true, false, false, app)
        assertTrue(alarms.scheduledAlarms.isEmpty())
        Follow.preferences(true, true, false, app)
        assertEquals(1, alarms.soon.size)
        Follow.stop(app)
        assertTrue(alarms.scheduledAlarms.isEmpty())
    }

    /** The alerts that are up, each taken away once it is read: one that comes again is seen again. */
    private fun read() =
        getOff
            .map { it.notification.extras.getString(Notification.EXTRA_TITLE) }
            .also {
                notifications.cancel(FollowNotifications.GET_OFF_ID)
            }

    /**
     * The engine's clock is so far ahead of the phone's: the trip is looked at anew, as at that time. (By less than
     * twenty seconds, or five more than before, it stays as it is.)
     */
    private fun ahead(seconds: Long) {
        repeat(20) { EngineClock.note(now + seconds * 1000, EngineClock.elapsedMs()) }
        assertEquals(seconds * 1000.0, EngineClock.offsetMs.value.toDouble(), 1_000.0)
        shadowOf(android.os.Looper.getMainLooper()).idle()
    }

    @Test
    fun aRideHasTwoAlertsTwoMinutesBeforeAndAsItComesInAndEachComesOnce() {
        try {
            Follow.start(app, journey(laterSeconds = -700), "Alpha", "Gamma")
            Follow.serviceStarted()
            assertEquals(emptyList<String>(), read())
            // (one alarm each, for the same stop)
            val (soon, now) = alarms.soon.single() to alarms.getOffNow.single()
            assertEquals(2, alarms.scheduledAlarms.size)
            assertEquals(112.0, (now.triggerAtMs - soon.triggerAtMs) / 1000.0, 5.0)
            val deliveries = listOf(soon, now).map(::broadcast)
            ahead(100)
            val first = read().single()
            assertFalse(first == "Get off now")
            assertEquals(listOf(0, 1), listOf(alarms.soon.size, alarms.getOffNow.size))
            for (s in listOf(110L, 150L, 185L)) {
                ahead(s)
                assertEquals("nothing in between, at $s", emptyList<String>(), read())
            }
            ahead(195)
            assertEquals(listOf("Get off now"), read())
            assertTrue(Follow.state.value!!.getOffNow)
            assertTrue(alarms.scheduledAlarms.isEmpty())
            // (past the time of the stop too)
            for (s in listOf(201L, 207L, 240L)) ahead(s)
            for (d in deliveries) FollowAlarm().onReceive(app, d)
            assertEquals("late alarms add nothing", emptyList<String>(), read())
        } finally {
            ahead(0)
        }
    }

    @Test
    fun switchedOffAsItIsBeingSaidItGoesAtOnceAndDoesNotComeBack() {
        try {
            Follow.start(app, journey(laterSeconds = -850), "Alpha", "Gamma")
            Follow.serviceStarted()
            assertFalse("fifty seconds from there", Follow.state.value!!.getOffNow)
            ahead(45)
            assertEquals("Get off now", getOff.single().notification.extras.getString(Notification.EXTRA_TITLE))
            assertTrue(Follow.state.value!!.getOffNow)
            Follow.preferences(true, false, false, app)
            assertTrue(getOff.isEmpty())
            assertFalse("nor in the app", Follow.state.value!!.getOffNow)
            assertTrue(alarms.scheduledAlarms.isEmpty())
            Follow.preferences(true, true, false, app)
            assertEquals(emptyList<String>(), read())
            assertFalse(Follow.state.value!!.getOffNow)
            assertTrue(alarms.scheduledAlarms.isEmpty())
        } finally {
            ahead(0)
        }
    }

    @Test
    fun whoWantsNoAlertsGetsNeither() {
        Follow.preferences(true, false, false, app)
        for (later in listOf(-800L, -895L)) {
            Follow.start(app, journey(laterSeconds = later), "Alpha", "Gamma")
            Follow.serviceStarted()
            Follow.setAppVisible(true)
            assertFalse(Follow.state.value!!.getOffNow)
            Follow.setAppVisible(false)
            assertEquals(emptyList<String>(), read())
            assertTrue(alarms.scheduledAlarms.isEmpty())
            Follow.stop(app)
        }
    }

    @Test
    fun aStickyRestartForAFinishedTripStopsWithoutLocation() {
        shadowOf(app)
            .grantPermissions(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_BACKGROUND_LOCATION)
        saveTrip(arrived = true)
        val (service, result) = restartedService()
        assertEquals(Service.START_NOT_STICKY, result)
        assertNull(FollowService.running)
        assertTrue(shadowOf(service).isStoppedBySelf)
        assertTrue(alarms.scheduledAlarms.isEmpty())
    }

    @Test
    fun aStickyRestartThatCannotLocateInTheBackgroundStopsAndLeavesTheStopAlarm() {
        shadowOf(app).grantPermissions(Manifest.permission.ACCESS_FINE_LOCATION)
        saveTrip(arrived = false)
        val (service, result) = restartedService()
        assertEquals(Service.START_NOT_STICKY, result)
        assertNull(FollowService.running)
        assertTrue(shadowOf(service).isStoppedBySelf)
        val action = broadcast().action
        service.onDestroy()
        assertEquals(action, broadcast().action)
    }

    @Test
    fun aStickyRestartWithBackgroundLocationFollowsOnAndKeepsTheAlarm() {
        shadowOf(app)
            .grantPermissions(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_BACKGROUND_LOCATION)
        saveTrip(arrived = false)
        val (service, result) = restartedService()
        assertEquals(Service.START_STICKY, result)
        assertSame(service, FollowService.running)
        assertEquals(1, alarms.soon.size)
    }
}
