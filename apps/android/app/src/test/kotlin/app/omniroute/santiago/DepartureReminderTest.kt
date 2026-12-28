package app.omniroute.santiago

import android.Manifest
import android.app.AlarmManager
import android.app.Application
import android.app.Notification
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import androidx.test.core.app.ApplicationProvider
import app.omniroute.santiago.journeys.T
import app.omniroute.santiago.journeys.ride
import app.omniroute.santiago.journeys.trip
import app.omniroute.santiago.journeys.walk
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.storage.WebStorage
import app.omniroute.santiago.storage.sharedKeys
import kante.v1.AlertKind
import kante.v1.ShareEnd
import kante.v1.SharedJourney
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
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
    private val a =
        SharedJourney.newBuilder()
            .setFrom(ShareEnd.newBuilder().setTitle("Lausanne").setPos(coord(46.52, 6.63)))
            .setTo(ShareEnd.newBuilder().setTitle("Bern").setPos(coord(46.95, 7.44)))
            .setRides("train|20270115|1|4 bus|20270115|3|5")
            .setAt(T + start)
            .build()
    private val b = a.toBuilder().setRides("other|20270115|1|4").build()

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
        assertTrue(sameDeparture(a, a.toBuilder().setRides("train|20270115|1|5 tram|20270115|2|7").build()))
        assertFalse(sameDeparture(a, b))
        assertFalse(sameDeparture(a, a.toBuilder().setRides("train|20270115|3|4").build()))
        assertFalse(sameDeparture(a, a.toBuilder().setRides("train|20270116|1|4").build()))
        assertFalse(sameDeparture(a, a.toBuilder().setTo(a.to.toBuilder().setTitle("Biel")).build()))
        val onFoot = a.toBuilder().clearRides().build()
        assertTrue(sameDeparture(onFoot, onFoot))
        assertFalse(sameDeparture(onFoot, onFoot.toBuilder().setAt(a.at + 100).build()))
        assertFalse(sameDeparture(onFoot, a))
    }

    @Test
    fun notificationDescribesWalkingTheFirstStopOrTheRide() {
        val firstWalk = departureFor(a, plan())
        assertEquals("Time to leave", firstWalk.heading)
        assertTrue(firstWalk.body().contains("From"))
        val direct = departureFor(a, trip("trip", ride("train", start, start + 300)))
        assertEquals("Your ride leaves soon", direct.heading)
        assertTrue(direct.body().contains("From"))
        val walk = departureFor(a.toBuilder().clearRides().build(), trip("walk", walk(start, 150)))
        assertEquals("Walk to Bern", walk.body())
        assertTrue(walk.due(walk.fireMs))
        assertFalse(walk.due(walk.fireMs - 45_000))
        assertFalse(walk.due(walk.fireMs + 60_001))
    }

    @Test
    fun oneMinuteBeforeFirstWalkChangesWithDelaysAndCanBeCancelled() {
        val first = Effect.Reminder(a, plan())
        assertTrue(app.toggleReminder(first).startsWith("Reminder set for "))
        assertTrue(app.isReminderSet(a))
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

    private fun classicBell(fire: Long) {
        val intent = RemindPlugin.alarmIntent(app, 1)
        val pi =
            requireNotNull(
                PendingIntent.getBroadcast(
                    app,
                    1,
                    intent,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                ),
            )
        app.getSystemService(AlarmManager::class.java)!!.set(AlarmManager.RTC_WAKEUP, fire, pi)
        DepartureBridge.classicEdited(app, 1, replacing = true)
    }

    private fun classicJson(fire: Long) =
        JSONObject()
            .put(
                "leave",
                JSONObject().put("trip", "Bern|train@20270115|From").put("fireAt", fire).put("at", fire + 60_000),
            )
            .put("stops", org.json.JSONArray().put(103).put(105))
            .toString()

    @Test
    fun enteringClassicPreservesStopAlarmsAndACancelInEitherViewTakesTheBellBack() = runBlocking {
        val storage = WebStorage(app)
        val keys: Map<String, String?> = sharedKeys.associateWith { null }
        val root = JSONObject().put("stops", org.json.JSONArray().put(102)).put("laterKey", 9)
        app.toggleReminder(Effect.Reminder(a, plan()))
        val bell = requireNotNull(app.keptDeparture())
        var snapshot = keys + (DepartureBridge.KEY to root.toString())
        assertTrue(
            storage.reconcile(snapshot, true) {
                snapshot = snapshot + it
                true
            },
        )
        val published = JSONObject(snapshot.getValue(DepartureBridge.KEY)!!)
        val leave = published.getJSONObject("leave")
        assertEquals("Bern|train@20270115|From", leave.getString("trip"))
        assertEquals(bell.fireMs, leave.getLong("fireAt"))
        assertEquals(bell.leaveMs, leave.getLong("at"))
        assertEquals(102, published.getJSONArray("stops").getInt(0))
        assertEquals(9, published.getInt("laterKey"))
        assertFalse(published.toString().contains("Lausanne"))
        assertEquals(1, alarms.scheduledAlarms.size)
        DepartureBridge.classicEdited(app, 102, replacing = false)
        assertTrue(app.isReminderSet(a, plan()))
        DepartureBridge.classicEdited(app, 1, replacing = false)
        assertFalse(app.isReminderSet(a, plan()))
        assertTrue(alarms.scheduledAlarms.isEmpty())
    }

    @Test
    fun anOldClassicCancelCannotAffectANewNativeBell() {
        app.toggleReminder(Effect.Reminder(a, plan()))
        DepartureBridge.exported(app)
        app.toggleReminder(Effect.Reminder(b, plan(120)))
        DepartureBridge.classicEdited(app, 1, replacing = false)
        assertTrue(app.isReminderSet(b))
        assertTrue(app.forgetDeparture())
        val root = requireNotNull(DepartureBridge.patch(app, classicJson(0))[DepartureBridge.KEY])
        assertTrue(JSONObject(root).isNull("leave"))
        assertEquals(2, JSONObject(root).getJSONArray("stops").length())
    }

    @Test
    fun aPendingClassicBellIsVisibleAndCanBeCancelledOnReturnWithoutArmingDuplicates() = runBlocking {
        val storage = WebStorage(app)
        val fire = departureFor(a, plan()).fireMs
        val snapshot: Map<String, String?> =
            sharedKeys.associateWith { null as String? } + (DepartureBridge.KEY to classicJson(fire))
        assertTrue(storage.reconcile(snapshot, false) { error("read only") })
        assertFalse(app.isReminderSet(a, plan()))
        app.toggleReminder(Effect.Reminder(b, plan()))
        classicBell(fire)
        assertFalse(app.isReminderSet(b))
        assertTrue(storage.reconcile(snapshot, false) { error("read only") })
        assertTrue(app.isReminderSet(a, plan()))
        assertFalse(app.isReminderSet(b, plan()))
        assertFalse(app.syncDeparture(a, plan()))
        assertEquals(1, alarms.scheduledAlarms.size)
        assertFalse(app.forgetDeparture("Bern", otherDestinations = true))
        assertEquals("Reminder cancelled", app.toggleReminder(Effect.Reminder(a, plan())))
        assertTrue(alarms.scheduledAlarms.isEmpty())
        assertFalse(app.isReminderSet(a, plan()))
    }

    @Test
    fun movingAClassicBellInNativeReplacesRatherThanDuplicatingIt() {
        val fire = departureFor(a, plan()).fireMs
        classicBell(fire)
        DepartureBridge.returned(app, classicJson(fire))
        assertTrue(app.syncDeparture(a, plan(120)))
        assertEquals(fire + 120_000, app.keptDeparture()?.fireMs)
        assertFalse(DepartureBridge.matches(app, a, plan()))
        assertEquals(1, alarms.scheduledAlarms.size)
        assertTrue(DepartureBridge.patch(app, "{broken").isEmpty())
    }

    @Test
    fun aWalkUsesItsDepartureTimeInTheClassicKey() {
        val at = departureFor(a, plan()).leaveMs
        assertEquals("Bern|$at|", DepartureBridge.classicId(a.toBuilder().clearRides().build(), at, ""))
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
        app.toggleReminder(Effect.Reminder(b, plan(120)))
        val latest = app.keptDeparture()!!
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
        assertEquals(b, app.departureForTap(tap))
        assertFalse(app.isReminderSet(b))
        app.getSystemService(NotificationManager::class.java)!!.cancelAll()
        receiver.onReceive(app, latest.intent(app))
        assertTrue(posted.isEmpty())
        app.forgetDeparture()
        assertNull(app.departureForTap(tap))
    }

    @Test
    fun bootOrUpdateReinstatesOnlyTheOneFutureAlert() {
        app.toggleReminder(Effect.Reminder(a, plan()))
        val saved = app.keptDeparture()!!
        val receiver = JourneyAlarm()
        for (action in listOf(Intent.ACTION_BOOT_COMPLETED, Intent.ACTION_MY_PACKAGE_REPLACED)) {
            app.getSystemService(AlarmManager::class.java)!!.cancelAll()
            assertTrue(alarms.scheduledAlarms.isEmpty())
            receiver.onReceive(app, Intent(action))
            assertEquals(saved.fireMs, alarms.scheduledAlarms.single().triggerAtMs)
        }
        assertNull(app.keptDeparture(saved.fireMs + 7_200_001L))
        assertNull(app.keptDeparture())
    }
}
