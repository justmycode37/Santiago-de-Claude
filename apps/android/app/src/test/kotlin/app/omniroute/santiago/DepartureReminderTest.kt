package app.omniroute.santiago

import android.Manifest
import android.app.AlarmManager
import android.app.Application
import android.app.Notification
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.journeys.T
import app.omniroute.santiago.journeys.ride
import app.omniroute.santiago.journeys.trip
import app.omniroute.santiago.journeys.walk
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.sharing.SharedTrip
import app.omniroute.santiago.sharing.viaOf
import kante.v1.AlertKind
import kante.v1.Place
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowAlarmManager

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class DepartureReminderTest {
    private val app: Application
        get() = ApplicationProvider.getApplicationContext()

    private val alarms
        get() = shadowOf(app.getSystemService(AlarmManager::class.java)!!)

    private val posted
        get() = app.getSystemService(NotificationManager::class.java)!!.activeNotifications

    private val start = (System.currentTimeMillis() / 1000).toInt() + 600 - T
    private val board = T + start + 240
    private val a =
        SharedTrip(
            Place.newBuilder().setName("Lausanne").setPos(coord(46.52, 6.63)).build(),
            Place.newBuilder().setName("Bern").setPos(coord(46.95, 7.44)).build(),
            T + start,
            "st:1|$board|st:2|IC1 st:2|${board + 400}|st:3|12",
        )
    private val b = a.copy(rides = "st:1|$board|st:2|S3")

    private fun plan(offset: Int = 0) =
        trip(
            "trip",
            walk(start + offset, 180),
            ride("train", start + 240 + offset, start + 480 + offset),
            ride("bus", start + 650 + offset, start + 730 + offset),
        )

    @Before
    fun prepare() {
        shadowOf(app).grantPermissions(Manifest.permission.POST_NOTIFICATIONS)
        ShadowAlarmManager.setAutoSchedule(false)
        ShadowAlarmManager.setCanScheduleExactAlarms(true)
    }

    @After
    fun done() {
        app.forgetDeparture()
        ShadowAlarmManager.setAutoSchedule(true)
    }

    @Test
    fun identityFollowsTheBoardingCallAndDestinationAcrossLaterTransferChanges() {
        assertTrue(sameDeparture(a, a.copy(rides = "st:1|$board|st:9|IC1 st:9|${board + 500}|st:3|T6")))
        assertFalse(sameDeparture(a, b))
        assertFalse(sameDeparture(a, a.copy(rides = "st:4|$board|st:2|IC1")))
        assertFalse(sameDeparture(a, a.copy(rides = "st:1|${board + 86_400}|st:2|IC1")))
        assertFalse(sameDeparture(a, a.copy(to = a.to.toBuilder().setName("Biel").build())))
        val onFoot = a.copy(rides = "")
        assertTrue(sameDeparture(onFoot, onFoot))
        assertFalse(sameDeparture(onFoot, onFoot.copy(at = a.at + 100)))
        assertFalse(sameDeparture(onFoot, a))
    }

    @Test
    fun openingTheSameTrainFromAnotherStartCannotMoveTheTimeToLeave() {
        val first = Effect.Reminder(a, plan())
        app.toggleReminder(first)
        val original = requireNotNull(app.keptDeparture())
        val station = a.copy(from = a.from.toBuilder().setId("st:1").build())
        val otherWalk = a.copy(from = a.from.toBuilder().setPos(coord(46.51, 6.62)).build())
        val direct = trip("direct", ride("train", start + 240, start + 480))
        for ((trip, journey) in listOf(station to direct, station to plan(90), otherWalk to plan(90), a to direct)) {
            assertFalse(first.matches(trip, journey))
            assertFalse(app.isReminderSet(trip, journey))
            assertFalse(app.syncDeparture(trip, journey))
        }
        assertEquals(original, app.keptDeparture())
        assertEquals(original.fireMs, alarms.scheduledAlarms.single().triggerAtMs)
        assertTrue(first.matches(a, plan(90)))
        assertTrue(app.isReminderSet(a, plan(90)))
    }

    @Test
    fun explicitlyChoosingTheBoardingInsteadOfTheWalkReplacesTheBell() {
        app.toggleReminder(Effect.Reminder(a, plan()))
        val direct = trip("direct", ride("train", start + 240, start + 480))
        assertTrue(app.toggleReminder(Effect.Reminder(a, direct)).startsWith("Reminder set for "))
        assertTrue(app.isReminderSet(a, direct))
        assertFalse(app.isReminderSet(a, plan()))
        assertFalse(app.syncDeparture(a, plan()))
        assertEquals((board - 60) * 1000L, alarms.scheduledAlarms.single().triggerAtMs)
    }

    @Test
    fun notificationDescribesWalkingTheFirstStopOrTheRide() {
        val firstWalk = departureFor(a, plan())
        assertEquals("Time to leave", firstWalk.heading)
        assertTrue(firstWalk.body().contains("From"))
        val direct = departureFor(a, trip("trip", ride("train", start, start + 300)))
        assertEquals("Your ride leaves soon", direct.heading)
        assertTrue(direct.body().contains("From"))
        val walk = departureFor(a.copy(rides = ""), trip("walk", walk(start, 150)))
        assertEquals("Walk to Bern", walk.body())
        assertTrue(walk.due(walk.fireMs))
        assertFalse(walk.due(walk.fireMs - 45_000))
        assertFalse(walk.due(walk.fireMs + 60_001))
    }

    @Test
    fun oneMinuteBeforeFirstWalkChangesWithDelaysAndCanBeCancelled() {
        val first = Effect.Reminder(a, plan())
        assertTrue(app.toggleReminder(first).startsWith("Reminder set for "))
        assertTrue(app.isReminderSet(a, first.journey))
        val old = app.keptDeparture()!!
        val alarm = alarms.scheduledAlarms.single()
        assertEquals((T + start - 60) * 1000L, alarm.triggerAtMs)
        assertEquals(0L, alarm.windowLengthMs)
        assertTrue(alarm.isAllowWhileIdle)
        assertFalse(app.syncDeparture(b, plan(80)))
        assertTrue(app.syncDeparture(a, plan(80)))
        assertEquals(old.fireMs + 80_000, alarms.scheduledAlarms.single().triggerAtMs)
        assertNotEquals(old.token, app.keptDeparture()!!.token)
        assertFalse(app.syncDeparture(a, plan(80)))
        assertEquals("Reminder cancelled", app.toggleReminder(first))
        assertNull(app.keptDeparture())
        assertTrue(alarms.scheduledAlarms.isEmpty())
    }

    @Test
    fun differentDestinationCancelsButAnotherConnectionForSamePlaceDoesNot() {
        app.toggleReminder(Effect.Reminder(a, plan()))
        assertFalse(app.forgetDeparture("Bern", otherDestinations = true))
        assertFalse(app.forgetDeparture("Lausanne"))
        assertTrue(app.forgetDeparture("Basel", otherDestinations = true))
        assertTrue(alarms.scheduledAlarms.isEmpty())
        app.toggleReminder(Effect.Reminder(a, plan()))
        assertTrue(
            app.syncDeparture(
                a,
                trip(
                    "cancelled",
                    ride("train", start, start + 200),
                    alert = AlertKind.ALERT_KIND_CANCELLED,
                ),
            ),
        )
        assertNull(app.keptDeparture())
    }

    @Test
    fun aMissedTransferOrCancelledLaterRideKeepsTheBellAndUpdatesItsTime() {
        app.toggleReminder(Effect.Reminder(a, plan()))
        val original = requireNotNull(app.keptDeparture())
        val missed =
            plan(120)
                .toBuilder()
                .addAlerts(
                    kante.v1.JourneyAlert.newBuilder().setKind(AlertKind.ALERT_KIND_MISSED_CONNECTION).setLeg(2),
                )
                .build()
        assertTrue(app.syncDeparture(a, missed) { fail("still boarding") })
        val later = requireNotNull(app.keptDeparture())
        assertEquals(original.fireMs + 120_000L, later.fireMs)
        val noBus =
            missed
                .toBuilder()
                .setLegs(2, ride("bus", start + 770, start + 850) { setCancelled(true) })
                .addAlerts(kante.v1.JourneyAlert.newBuilder().setKind(AlertKind.ALERT_KIND_CANCELLED).setLeg(2))
                .build()
        assertFalse(app.syncDeparture(a, noBus) { fail("wrong ride") })
        assertFalse(
            noBus
                .toBuilder()
                .addAlerts(
                    kante.v1.JourneyAlert.newBuilder().setKind(AlertKind.ALERT_KIND_CANCELLED),
                )
                .build()
                .boardingCancelled(),
        )
        assertEquals(later.token, app.keptDeparture()?.token)
        assertEquals(1, alarms.scheduledAlarms.size)
    }

    @Test
    fun lossOfTheBoardingCallCancelsOnceAndExplainsWhy() {
        app.toggleReminder(Effect.Reminder(a, plan()))
        val skipped =
            plan()
                .toBuilder()
                .setLegs(
                    1,
                    ride("train", start + 240, start + 480) {
                        setFrom(from.toBuilder().setSkipped(true))
                    },
                )
                .build()
        var notices = 0
        assertTrue(app.syncDeparture(a, skipped) { notices++ })
        assertFalse(app.syncDeparture(a, skipped) { notices++ })
        assertEquals(1, notices)
        assertNull(app.keptDeparture())
        assertTrue(alarms.scheduledAlarms.isEmpty())
        assertTrue(
            plan()
                .toBuilder()
                .addAlerts(
                    kante.v1.JourneyAlert.newBuilder().setKind(AlertKind.ALERT_KIND_CANCELLED).setLeg(1),
                )
                .build()
                .boardingCancelled(),
        )
        assertTrue(
            plan()
                .toBuilder()
                .setLegs(
                    1,
                    ride("train", start + 240, start + 480) {
                        setCancelled(true)
                    },
                )
                .build()
                .boardingCancelled(),
        )
    }

    @Test
    fun denyingAReplacementKeepsTheOriginalBellAndItCanStillBeCancelled() {
        val original = Effect.Reminder(a, plan())
        app.toggleReminder(original)
        val saved = requireNotNull(app.keptDeparture())
        shadowOf(app).denyPermissions(Manifest.permission.POST_NOTIFICATIONS)
        assertEquals("Allow notifications to receive a reminder", app.toggleReminder(Effect.Reminder(b, plan(120))))
        assertEquals(saved, app.keptDeparture())
        assertEquals(saved.fireMs, alarms.scheduledAlarms.single().triggerAtMs)
        assertTrue(app.isReminderSet(a, original.journey))
        assertFalse(app.isReminderSet(b, plan(120)))
        assertEquals("Reminder cancelled", app.toggleReminder(original))
        assertTrue(alarms.scheduledAlarms.isEmpty())
        assertNull(app.keptDeparture())
    }

    @Test
    fun unavailableNotificationsDoNotLeaveAnAlarmAndInexactSchedulingIsDisclosed() {
        shadowOf(app).denyPermissions(Manifest.permission.POST_NOTIFICATIONS)
        assertEquals("Allow notifications to receive a reminder", app.toggleReminder(Effect.Reminder(a, plan())))
        assertTrue(alarms.scheduledAlarms.isEmpty())
        shadowOf(app).grantPermissions(Manifest.permission.POST_NOTIFICATIONS)
        ShadowAlarmManager.setCanScheduleExactAlarms(false)
        assertTrue(app.toggleReminder(Effect.Reminder(a, plan())).startsWith("Reminder set for around "))
        assertNotEquals(0L, alarms.scheduledAlarms.single().windowLengthMs)
    }

    @Test
    fun oldBroadcastOrTapCannotLaunchTheReplacementTrip() {
        app.toggleReminder(Effect.Reminder(a, plan()))
        val original = app.keptDeparture()!!
        val first = viaOf(Place.newBuilder().setName("Park").setPos(coord(46.6, 6.8)).build(), 60)
        val stop = Place.newBuilder().setName("Station").setId("st:2").setPos(coord(46.7, 7.1)).build()
        val second = viaOf(stop, 180)
        val replacement = a.copy(vias = listOf(first, second))
        app.toggleReminder(Effect.Reminder(replacement, plan(120)))
        val latest = app.keptDeparture()!!
        assertEquals(replacement, latest.trip)
        assertTrue(app.isReminderSet(replacement, plan(120)))
        assertFalse(app.isReminderSet(a, plan()))
        assertFalse(app.isReminderSet(replacement.copy(vias = listOf(second, first)), plan(120)))
        assertFalse(app.syncDeparture(replacement.copy(vias = listOf(first, viaOf(stop, 300))), plan(240)))
        assertEquals(1, alarms.scheduledAlarms.size)
        val receiver = JourneyAlarm()
        val prefs = app.getSharedPreferences("native.reminder", Context.MODE_PRIVATE)
        prefs.edit().putLong("fire", System.currentTimeMillis() - 500L).apply()
        receiver.onReceive(app, original.intent(app))
        assertTrue(posted.isEmpty())
        assertNull(app.departureForTap(latest.intent(app, open = true)))
        receiver.onReceive(app, latest.intent(app))
        val notification = posted.single().notification
        assertEquals(Notification.VISIBILITY_PRIVATE, notification.visibility)
        val tap = shadowOf(notification.contentIntent).savedIntent
        assertEquals(MainActivity::class.java.name, tap.component?.className)
        assertNull(app.departureForTap(original.intent(app, open = true)))
        assertEquals("santiago-reminder:${latest.token}", tap.dataString)
        assertTrue(tap.extras?.isEmpty != false)
        assertEquals(replacement, app.departureForTap(tap))
        assertFalse(app.isReminderSet(replacement, plan(120)))
        assertTrue(JourneyAlarm.handles(tap))
        assertFalse(JourneyAlarm.handles(latest.intent(app)))
        app.getSystemService(NotificationManager::class.java)!!.cancelAll()
        receiver.onReceive(app, latest.intent(app))
        assertTrue(posted.isEmpty())
        app.forgetDeparture()
        assertNull(app.departureForTap(tap))
    }

    @Test
    fun bootUpdateOrExactAlarmPermissionReinstatesOnlyTheOneFutureAlert() {
        app.toggleReminder(Effect.Reminder(a, plan()))
        val saved = app.keptDeparture()!!
        val receiver = JourneyAlarm()
        val actions =
            listOf(
                Intent.ACTION_BOOT_COMPLETED,
                Intent.ACTION_MY_PACKAGE_REPLACED,
                AlarmManager.ACTION_SCHEDULE_EXACT_ALARM_PERMISSION_STATE_CHANGED,
            )
        for (action in actions) {
            app.getSystemService(AlarmManager::class.java)!!.cancelAll()
            assertTrue(alarms.scheduledAlarms.isEmpty())
            receiver.onReceive(app, Intent(action))
            assertEquals(saved.fireMs, alarms.scheduledAlarms.single().triggerAtMs)
        }
        assertNull(app.keptDeparture(saved.fireMs + 7_200_001L))
        assertNull(app.keptDeparture())
    }
}
