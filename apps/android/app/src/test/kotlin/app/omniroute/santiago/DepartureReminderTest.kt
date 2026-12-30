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
import app.omniroute.santiago.kante.EngineFile
import app.omniroute.santiago.kante.EngineSession
import app.omniroute.santiago.kante.EngineTask
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.kante.LocalEngine
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.sharing.SharedTrip
import app.omniroute.santiago.sharing.viaOf
import java.nio.file.Files
import kante.v1.AlertKind
import kante.v1.JourneySaid
import kante.v1.Place
import kante.v1.RefreshResponse
import kante.v1.Trip
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowAlarmManager

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class DepartureReminderTest {
    @get:Rule val rules = SharedRules.use()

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

    @Test
    fun onlyAJourneyBetweenPickedStopsIsRefreshedWithTheServer() {
        // Stops of the public timetable at both ends say nothing about how they were picked.
        val stops = a.copy(from = a.from.toBuilder().setId("st:1").build(), to = a.to.toBuilder().setId("st:2").build())
        app.toggleReminder(Effect.Reminder(stops, plan()))
        assertFalse(requireNotNull(app.keptDeparture()).publicTrip)
        app.forgetDeparture()

        app.toggleReminder(Effect.Reminder(stops, plan(), publicTrip = true))
        assertTrue(requireNotNull(app.keptDeparture()).publicTrip)
        assertTrue(app.syncDeparture(stops, plan(80)))
        assertTrue(requireNotNull(app.keptDeparture()).publicTrip)
    }

    @Test
    fun nextDepartureCheckDelaySchedulesFifteenAndFiveMinuteChecks() {
        val now = 1_000_000_000L
        assertEquals(25 * 60_000L, nextDepartureCheckDelayMs(now + 40 * 60_000L, now))
        assertEquals(5 * 60_000L, nextDepartureCheckDelayMs(now + 10 * 60_000L, now))
        assertNull(nextDepartureCheckDelayMs(now + 4 * 60_000L, now))
    }

    @Test
    fun backgroundRefreshReschedulesDelayedDepartureAndNotifiesOnCancellation() = runBlocking {
        val folder = Files.createTempDirectory("bell-refresh").toFile()
        try {
            val baseJourney = plan()
            val firstRide = baseJourney.getLegs(1).ride
            app.toggleReminder(Effect.Reminder(a, baseJourney))
            val before = requireNotNull(app.keptDeparture())
            assertTrue(before.heldBytes.isNotEmpty())
            assertFalse(before.publicTrip)

            val delayS = 180
            val delayedTrip =
                Trip.newBuilder()
                    .setTripId(firstRide.tripId)
                    .setServiceDate(firstRide.serviceDate)
                    .addCalls(firstRide.from.toBuilder().setDep(firstRide.from.dep + delayS).setLive(true))
                    .addCalls(firstRide.to.toBuilder().setArr(firstRide.to.arr + delayS).setLive(true))
                    .build()
            val delayedResponse =
                RefreshResponse.newBuilder()
                    .setRealtime(true)
                    .addTrips(delayedTrip)
                    .addSaid(JourneySaid.newBuilder().setLeave(T + start + delayS))
                    .build()

            val session =
                object : EngineSession {
                    private val tasks = ArrayDeque<EngineTask>()
                    var reply: RefreshResponse = delayedResponse
                    var meanwhile: () -> Unit = {}

                    override fun front(on: Boolean, now: Long) {
                        tasks += EngineTask.Is(LocalEngine.State.Open)
                    }

                    override fun ask(id: Long, method: String, request: ByteArray, alone: Boolean, now: Long) {
                        meanwhile()
                        val answer =
                            if (method == "CachedRefresh" && alone) {
                                LocalEngine.Answer.Done(reply.toByteArray(), isLive = true)
                            } else {
                                LocalEngine.Answer.None
                            }
                        tasks += EngineTask.Said(id, answer)
                    }

                    override fun next(now: Long) = tasks.removeFirstOrNull() ?: EngineTask.Wait(-1)

                    override fun again(online: Boolean, now: Long) {}

                    override fun memoryIsShort(now: Long) {}

                    override fun prepare(request: ByteArray, wakes: Boolean, now: Long) {}

                    override fun cancel(id: Long, now: Long) {}

                    override fun room(memory: Boolean, storage: Boolean) {}

                    override fun got(id: Long, file: EngineFile, came: Long, now: Long) {}

                    override fun free() {}
                }
            val local = LocalEngine(LocalEngine.Parts(folder, { _, _, _ -> session }, { _, _, _ -> error("fetch") }))
            local.isInFront(true)
            val deadline = System.currentTimeMillis() + 2_000L
            while (!local.isReady && System.currentTimeMillis() < deadline) Thread.sleep(10)
            val client = KanteClient(local = local)

            val outcome = app.refreshKeptDeparture(client, notifyIfCancelled = true)
            assertEquals(DepartureRefreshOutcome.RESCHEDULED, outcome)
            val after = requireNotNull(app.keptDeparture())
            assertEquals(before.fireMs + delayS * 1_000L, after.fireMs)
            assertEquals(after.fireMs, alarms.scheduledAlarms.single().triggerAtMs)

            // Now cancel the boarding ride in live data: bell is removed and user is notified.
            session.reply =
                RefreshResponse.newBuilder()
                    .setRealtime(true)
                    .addTrips(delayedTrip.toBuilder().setCancelled(true))
                    .build()
            val cancelledOutcome = app.refreshKeptDeparture(client, notifyIfCancelled = true)
            assertEquals(DepartureRefreshOutcome.CANCELLED, cancelledOutcome)
            assertNull(app.keptDeparture())
            assertTrue(alarms.scheduledAlarms.isEmpty())
            assertEquals(1, posted.size)

            // Another reminder is set while the first is being asked about: what comes is not for that one.
            app.toggleReminder(Effect.Reminder(a, baseJourney))
            session.meanwhile = { app.toggleReminder(Effect.Reminder(b, baseJourney)) }
            assertEquals(
                DepartureRefreshOutcome.UNCHANGED,
                app.refreshKeptDeparture(client, notifyIfCancelled = true),
            )
            assertEquals(b.rides, requireNotNull(app.keptDeparture()).trip.rides)
            assertEquals(1, alarms.scheduledAlarms.size)
            assertEquals("no word of a cancellation", 0, posted.size)
        } finally {
            folder.deleteRecursively()
        }
    }
}
