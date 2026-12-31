package app.omniroute.santiago.tracking

import android.Manifest
import android.app.AlarmManager
import android.app.Application
import android.app.Notification
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.location.Location
import android.os.SystemClock
import android.util.Base64
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.BuildConfig
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.SharedRules
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.PlanOptions
import kante.v1.Stairs
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowAlarmManager

/** Real Android request/receiver/notification wiring under Robolectric, with no location or network. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class FollowAndroidTest {
    @get:org.junit.Rule val trackingRules = SharedRules.use()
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

    private val options =
        PlanOptions.newBuilder()
            .setWheelchair(true)
            .setStairs(Stairs.STAIRS_NEVER)
            .setEscalators(false)
            .setWalkSpeed(0.8f)
            .setMaxTransfers(0)
            .build()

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
            .denyPermissions(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION)
        shadowOf(app).grantPermissions(Manifest.permission.POST_NOTIFICATIONS)
        ShadowAlarmManager.setAutoSchedule(false)
        ShadowAlarmManager.setCanScheduleExactAlarms(true)
        Follow.setAppVisible(false)
        Follow.preferences(true, true, false, app, options)
    }

    @After
    fun stop() {
        Follow.stop(app)
        ShadowAlarmManager.setAutoSchedule(true)
    }

    @Suppress("DEPRECATION") private fun broadcast() = Intent(shadowOf(alarms.soon.single().operation).savedIntent)

    @Test
    fun deniedLocationInstallsAnExplicitExactAlarmThatCanBeCancelledAndRestored() {
        Follow.start(app, journey(), "Alpha", "Gamma")
        val alarm = alarms.soon.single()
        assertEquals(Follow.timetableAlerts().single().atMs, alarm.triggerAtMs)
        assertEquals(AlarmManager.RTC_WAKEUP, alarm.getType())
        assertEquals(0L, alarm.windowLengthMs)
        assertTrue(alarm.isAllowWhileIdle)
        assertEquals(FollowAlarm::class.java.name, broadcast().component?.className)
        // (the second word is for when they are there)
        val now = alarms.getOffNow.single()
        assertTrue(now.triggerAtMs in alarm.triggerAtMs + 60_000..Follow.timetableAlerts().single().untilMs + 1_000)
        assertTrue(now.isAllowWhileIdle)
        val prior = broadcast().action
        Follow.preferences(true, false, false, app)
        assertTrue(alarms.scheduledAlarms.isEmpty())
        Follow.preferences(true, true, false, app)
        assertFalse(broadcast().action == prior)
        assertEquals(now.triggerAtMs, alarms.getOffNow.single().triggerAtMs)
        Follow.stop(app)
        assertTrue(alarms.scheduledAlarms.isEmpty())
    }

    /** Location as a phone on the ride gives it, without the service. */
    private fun rideAlong(times: Int = 5) =
        repeat(times) {
            Follow.onLocation(
                Location("gps").apply {
                    latitude = TestTrips.stopA.lat
                    longitude = TestTrips.stopA.lon
                    accuracy = 5f
                    speed = 12f
                    time = now
                    elapsedRealtimeNanos = SystemClock.elapsedRealtimeNanos()
                },
            )
        }

    @Test
    fun switchedOffTheVehicleTheySitInIsNeverAskedForNorBooked() {
        assertTrue("a build has it on by itself", BuildConfig.OWN_VEHICLE)
        OwnSwitch.isOn = false
        val asked = mutableListOf<String>()
        val local = Rules.forTests!!
        Rules.forTests = {
            asked += it
            local(it)
        }
        try {
            Follow.setAppVisible(true)
            Follow.start(app, journey(-120), "Alpha", "Gamma")
            rideAlong()
            Follow.setAppVisible(false)
            assertTrue(asked.none { it.startsWith("{\"own\"") || it.startsWith("{\"get-off\"") })
            assertEquals(OwnStatus(), Follow.own.status)
            assertNull(Follow.own.plan)
            assertFalse(Follow.state.value!!.getOffNow)
            assertEquals(1, alarms.scheduledAlarms.size)
            assertEquals(Follow.timetableAlerts().single().atMs, alarms.soon.single().triggerAtMs)
        } finally {
            Rules.forTests = local
            OwnSwitch.isOn = BuildConfig.OWN_VEHICLE
        }
    }

    @Test
    fun whoFollowsATripHasTheVehicleLookedForWithoutASwitch() {
        Follow.setAppVisible(true)
        Follow.start(app, journey(-120), "Alpha", "Gamma")
        rideAlong()
        assertNotNull(Follow.own.plan)
        assertEquals(Follow.own.status.wantsGps, Follow.wantsGps.value)
    }

    @Test
    fun withoutExactAccessSchedulesAnIdleAllowedFallback() {
        ShadowAlarmManager.setCanScheduleExactAlarms(false)
        Follow.start(app, journey(), "Alpha", "Gamma")
        val alarm = alarms.soon.single()
        assertTrue(alarm.isAllowWhileIdle)
        assertTrue(alarm.windowLengthMs != 0L)
        assertEquals(Follow.timetableAlerts().single().atMs, alarm.triggerAtMs)
    }

    @Test
    fun receiverRejectsSupersededAndReplayedBroadcastsAndClearsOnStop() {
        Follow.start(app, journey(), "Alpha", "Gamma")
        val key = saved.getString("alarmKey", null)!!
        val alert = TimedAlert(TimetableAlerts.STOP_ID, now - 1_000, "Next", "Exit here")
        FollowAlarm.sync(app, key, true) { listOf(alert) }
        val old = broadcast()
        FollowAlarm.sync(app, key, true) { listOf(alert.copy(body = "Current")) }
        val fresh = broadcast()
        val receiver = FollowAlarm()
        receiver.onReceive(app, old)
        assertTrue(
            notifications.activeNotifications.none {
                it.notification.extras.getCharSequence(Notification.EXTRA_TITLE) == "Next"
            },
        )
        receiver.onReceive(app, fresh)
        val posted =
            notifications.activeNotifications.single {
                it.notification.extras.getCharSequence(Notification.EXTRA_TITLE) == "Next"
            }
        assertEquals("Current", posted.notification.extras.getCharSequence(Notification.EXTRA_TEXT))
        assertTrue(posted.notification.timeoutAfter in 1..TimetableAlerts.STOP_LEAD_MS)
        notifications.cancel(posted.id)
        receiver.onReceive(app, fresh)
        assertNull(shadowOf(notifications).getNotification(posted.id))
        Follow.stop(app)
        assertTrue(notifications.activeNotifications.isEmpty())
    }

    @Test
    fun sessionRestoresItsOwnOptionsAndUpdatesAllSubsequentManualRequests() {
        val j = journey()
        Follow.start(app, j, "Alpha", "Gamma")
        val changed = options.toBuilder().setWalkSpeed(1.2f).setTransferMarginS(180).build()
        Follow.preferences(true, true, false, app, changed)
        assertEquals(changed, Follow.replanRequest()?.options)
        val encoded = saved.getString("options", null)!!
        assertEquals(changed, FollowRouting.decode(encoded))
        Follow.stop(app)
        Follow.preferences(true, true, false, app, options)
        saved
            .edit()
            .putString("journey", Base64.encodeToString(j.toByteArray(), Base64.NO_WRAP))
            .putLong("startedAt", now)
            .putString("options", encoded)
            .putString("known", Tracker.Known(riding = setOf(0)).json().toString())
            .apply()
        Follow.restore(app, startService = false)
        assertEquals("the ride they were on", setOf(0), Follow.state.value!!.riding)
        assertEquals(changed, Follow.replanRequest()?.options)
        assertNotNull(saved.getString("alarmKey", null))
        assertEquals(1, alarms.soon.size)
    }

    @Test
    fun notificationOnlyChangesKeepCustomRouteOptions() {
        val chosen = options.toBuilder().setWalkSpeed(1.3f).build()
        Follow.start(app, journey(), "Alpha", "Gamma", options = chosen)
        Follow.preferences(false, true, false, app, options)
        assertEquals(chosen, Follow.replanRequest()?.options)
        val updated = options.toBuilder().setTransferMarginS(180).build()
        Follow.preferences(false, true, false, app, updated)
        assertEquals(updated, Follow.replanRequest()?.options)
    }

    @Test
    fun preAndroid16OngoingCountdownAndQuietServiceProtectTripDetails() {
        val j = journey()
        Follow.start(app, j, "Alpha", "Gamma")
        val state = Follow.state.value!!
        FollowNotifications.channels(app)
        val active = FollowNotifications.ongoing(app, state, now)
        assertEquals(Notification.CATEGORY_NAVIGATION, active.category)
        assertTrue(active.flags and Notification.FLAG_ONGOING_EVENT != 0)
        assertEquals(state.nextDepMs, active.`when`)
        assertTrue(active.extras.getBoolean(Notification.EXTRA_SHOW_CHRONOMETER))
        assertFalse(active.extras.getBoolean("android.requestPromotedOngoing"))
        Follow.preferences(false, true, false, app)
        val quiet = FollowNotifications.ongoing(app, state, now)
        assertEquals(Notification.VISIBILITY_SECRET, quiet.visibility)
        assertNull(quiet.extras.getCharSequence(Notification.EXTRA_TEXT))
        assertFalse(quiet.extras.getBoolean("android.requestPromotedOngoing"))
        assertEquals(1, quiet.actions.size)
    }

    @Test
    fun timetableCountdownExpiresAndAnOldStopActionCannotEndANewJourney() {
        Follow.start(app, journey(), "Alpha", "Gamma")
        val first = notifications.activeNotifications.single().notification
        assertTrue(first.timeoutAfter in 350_000L..360_000L)
        assertTrue(first.extras.getBoolean(Notification.EXTRA_SHOW_CHRONOMETER))
        val old = Intent(shadowOf(first.actions.single().actionIntent).savedIntent)
        Follow.start(app, journey(), "Alpha", "New trip")
        val second = notifications.activeNotifications.single().notification
        val current = Intent(shadowOf(second.actions.single().actionIntent).savedIntent)
        assertFalse(old.action == current.action)
        FollowAlarm().onReceive(app, old)
        assertEquals("New trip", Follow.state.value?.to)
        FollowAlarm().onReceive(app, current)
        assertNull(Follow.state.value)
        assertTrue(alarms.scheduledAlarms.isEmpty())
        assertTrue(notifications.activeNotifications.isEmpty())
    }

    @Test
    fun serviceTakeoverKeepsTheFallbackBookingAndLosingItKeepsExactlyOneAlarm() {
        // Outside the live polling window. No transport request is sent by the service loop.
        Follow.start(app, journey(laterSeconds = 7200), "Alpha", "Gamma")
        val previous = broadcast().action
        val at = alarms.soon.single().triggerAtMs
        try {
            Follow.serviceStarted()
            // The service's main-thread tick can sleep with the CPU: the wake-up alarm stays booked, unchanged.
            assertEquals(1, alarms.soon.size)
            assertEquals(previous, broadcast().action)
            assertEquals(at, alarms.soon.single().triggerAtMs)
        } finally {
            Follow.serviceStopped(FollowService())
        }
        assertEquals(1, alarms.soon.size)
        assertEquals(previous, broadcast().action)
        Follow.preferences(false, true, false, app)
        assertTrue(
            notifications.activeNotifications.none {
                it.notification.channelId == "follow-live" && it.id != FollowNotifications.ONGOING_ID
            },
        )
    }

    @Test
    fun correctedTransitTimeMovesRealAlarmsAndCountdownBackToPhoneTime() {
        Follow.start(app, journey(), "Alpha", "Gamma")
        val planned = alarms.soon.single().triggerAtMs
        val action = broadcast().action
        val offset = 90_000L
        try {
            EngineClock.note(now + offset, EngineClock.elapsedMs())
            shadowOf(android.os.Looper.getMainLooper()).idle()
            val correction = EngineClock.offsetMs.value
            assertTrue(correction in 89_000L..91_000L)
            assertEquals(planned - correction, alarms.soon.single().triggerAtMs)
            assertFalse(action == broadcast().action)
            val state = Follow.state.value!!
            val n = FollowNotifications.ongoing(app, state)
            assertEquals(state.nextDepMs!! - correction, n.`when`)
            val request = Follow.replanRequest()!!
            assertTrue(kotlin.math.abs(request.time - EngineClock.nowS()) <= 1)
            assertEquals(options, request.options)
        } finally {
            // The default estimator deliberately retains the fastest of the last twenty samples.
            repeat(20) { EngineClock.note(now, EngineClock.elapsedMs()) }
            shadowOf(android.os.Looper.getMainLooper()).idle()
        }
    }
}
