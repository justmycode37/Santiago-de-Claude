package app.omniroute.santiago.tracking

import android.Manifest
import android.app.AlarmManager
import android.app.Application
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.util.Base64
import androidx.test.core.app.ApplicationProvider
import kante.v1.Journey
import kante.v1.Leg
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowAlarmManager

/** Reboot, update and exact-alarm grant, each received by a cold process: storage only, nothing started. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class FollowAlarmRecoveryTest {
    private val app: Application
        get() = ApplicationProvider.getApplicationContext()

    private val alarms
        get() = shadowOf(app.getSystemService(AlarmManager::class.java)!!)

    private val notifications
        get() = app.getSystemService(NotificationManager::class.java)!!

    private val saved
        get() = app.getSharedPreferences("santiago.follow", Context.MODE_PRIVATE)

    private val now = System.currentTimeMillis()
    private val key = "trip-key"
    private val alert = TimedAlert(TimetableAlerts.STOP_ID + 1, now + 60_000, "Next: Gamma", "Bus 7 · get off at Gamma")
    private val boot = Intent(Intent.ACTION_BOOT_COMPLETED)

    @Before
    fun setUp() {
        shadowOf(app)
            .denyPermissions(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION)
        shadowOf(app).grantPermissions(Manifest.permission.POST_NOTIFICATIONS)
        ShadowAlarmManager.setAutoSchedule(false)
        ShadowAlarmManager.setCanScheduleExactAlarms(true)
        FollowAlarm.forgetProcess()
        Follow.preferences(true, true, false, app)
        val ride = TestTrips.ride(now / 1000 - TestTrips.T)
        val journey = Journey.newBuilder().setId("saved").addLegs(Leg.newBuilder().setRide(ride)).build()
        saved
            .edit()
            .putString("journey", Base64.encodeToString(journey.toByteArray(), Base64.NO_WRAP))
            .putLong("startedAt", now)
            .putString("alarmKey", key)
            .putBoolean("arrived", false)
            .commit()
    }

    @After
    fun tearDown() {
        Follow.stop(app)
        FollowAlarm.forgetProcess()
        ShadowAlarmManager.setAutoSchedule(true)
    }

    /** What AlarmManager and the process lose on a reboot. */
    @Suppress("DEPRECATION")
    private fun reboot() {
        alarms.scheduledAlarms.toList().forEach {
            app.getSystemService(AlarmManager::class.java)!!.cancel(requireNotNull(it.operation))
        }
        FollowAlarm.forgetProcess()
    }

    @Suppress("DEPRECATION")
    private fun broadcast() = Intent(shadowOf(requireNotNull(alarms.scheduledAlarms.single().operation)).savedIntent)

    private fun assertNothingStarted() {
        assertNull(Follow.state.value)
        assertNull(shadowOf(app).nextStartedService)
        assertNull(FollowService.running)
    }

    @Test
    fun aServiceThatVanishedOnRebootGetsItsAlertBackAsAnExactAlarm() {
        FollowAlarm.sync(app, key, schedule = false) { listOf(alert) } // the service was following the trip
        assertTrue(alarms.scheduledAlarms.isEmpty())
        reboot()
        FollowAlarm().onReceive(app, boot)
        val alarm = alarms.scheduledAlarms.single()
        assertEquals(alert.atMs, alarm.triggerAtMs)
        assertEquals(0L, alarm.windowLengthMs)
        assertNothingStarted()
        assertTrue(notifications.activeNotifications.isEmpty())
        // a second boot broadcast or an update rearms the same alarm, not a second one
        FollowAlarm.forgetProcess()
        FollowAlarm().onReceive(app, Intent(Intent.ACTION_MY_PACKAGE_REPLACED))
        assertEquals(1, alarms.scheduledAlarms.size)
    }

    @Test
    fun aClaimedAlertIsNeverShownAgainAfterAReboot() {
        FollowAlarm.sync(app, key, schedule = true) { listOf(alert.copy(atMs = now - 1_000)) }
        val delivery = broadcast()
        reboot()
        FollowAlarm().onReceive(app, delivery)
        val shown = notifications.activeNotifications.single()
        notifications.cancel(shown.id)
        reboot()
        FollowAlarm().onReceive(app, boot)
        assertTrue(alarms.scheduledAlarms.isEmpty())
        FollowAlarm().onReceive(app, delivery)
        assertTrue(notifications.activeNotifications.isEmpty())
        assertNothingStarted()
    }

    @Test
    fun expiredBookingsAreDroppedAndAValidOneKept() {
        val expired = alert.copy(id = alert.id + 1, atMs = now - 300_000, untilMs = now - 1)
        FollowAlarm.sync(app, key, schedule = true) { listOf(alert, expired) }
        reboot()
        assertEquals(1, FollowAlarm.recover(app))
        assertEquals(alert.atMs, alarms.scheduledAlarms.single().triggerAtMs)
        reboot()
        assertEquals(0, FollowAlarm.recover(app, now = alert.untilMs))
        assertTrue(alarms.scheduledAlarms.isEmpty())
    }

    @Test
    fun recoveryRespectsTheSettingTheSessionAndTheEndOfTheTrip() {
        FollowAlarm.sync(app, key, schedule = false) { listOf(alert) }
        reboot()
        Follow.preferences(true, false, false, app)
        FollowAlarm().onReceive(app, boot)
        assertTrue(alarms.scheduledAlarms.isEmpty())
        Follow.preferences(true, true, false, app)
        saved.edit().putString("alarmKey", "a newer trip").commit()
        FollowAlarm().onReceive(app, boot)
        assertTrue(alarms.scheduledAlarms.isEmpty())
        saved.edit().putString("alarmKey", key).putBoolean("arrived", true).commit()
        FollowAlarm().onReceive(app, boot)
        assertTrue(alarms.scheduledAlarms.isEmpty())
        saved.edit().clear().commit()
        FollowAlarm().onReceive(app, boot)
        assertTrue(alarms.scheduledAlarms.isEmpty())
        assertNothingStarted()
    }

    @Test
    fun anExactAlarmGrantUpgradesAnInexactFallback() {
        ShadowAlarmManager.setCanScheduleExactAlarms(false)
        FollowAlarm.sync(app, key, schedule = true) { listOf(alert) }
        assertFalse(alarms.scheduledAlarms.single().windowLengthMs == 0L)
        val action = broadcast().action
        ShadowAlarmManager.setCanScheduleExactAlarms(true)
        FollowAlarm().onReceive(app, Intent("android.app.action.SCHEDULE_EXACT_ALARM_PERMISSION_STATE_CHANGED"))
        assertEquals(0L, alarms.scheduledAlarms.single().windowLengthMs)
        assertEquals(action, broadcast().action)
        FollowAlarm().onReceive(app, Intent("unrelated"))
        assertEquals(1, alarms.scheduledAlarms.size)
        assertNothingStarted()
    }
}
