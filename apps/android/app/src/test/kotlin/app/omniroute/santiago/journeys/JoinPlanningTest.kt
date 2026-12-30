package app.omniroute.santiago.journeys

import app.omniroute.santiago.kante.KanteException
import app.omniroute.santiago.kante.LocalEngine
import app.omniroute.santiago.kante.NOT_READY
import app.omniroute.santiago.kante.PATHS_NOT_READY
import app.omniroute.santiago.kante.SharedRules
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.tracking.FollowState
import app.omniroute.santiago.tracking.LiveTrip
import app.omniroute.santiago.tracking.applyTrips
import app.omniroute.santiago.tracking.tripKey
import app.omniroute.santiago.transfers.encodePath
import com.google.protobuf.MessageLite
import java.io.IOException
import java.util.concurrent.CopyOnWriteArrayList
import kante.v1.*
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test

class JoinPlanningTest {
    @get:Rule val rules = SharedRules.use()

    private val start =
        Place.newBuilder().setName("Private home").setId("saved:home").setPos(coord(46.95, 7.44)).build()
    private val to = Place.newBuilder().setName("Private end").setPos(coord(47.37, 8.54)).build()
    private val options = PlanOptions.newBuilder().setTransferMarginS(120).setMaxWalkMin(8f).setWheelchair(true).build()
    private val board = testCall("Bern", 1, dep = 900)
    private val end = testCall("Zürich HB", 4, arr = 3900)
    private val friend =
        trip("friend", ride("IC", 900, 3900) { setFrom(board).setTo(end) })
            .toBuilder()
            .setSaid(JourneySaid.newBuilder().setLeave(T + 900).addRides(SaidRide.newBuilder()))
            .addAlerts(JourneyAlert.newBuilder().setLeg(0).setText("Train alert"))
            .build()
            .held()

    private fun train(vararg calls: StopCall): Trip =
        Trip.newBuilder().setTripId("IC").setServiceDate("20270115").addAllCalls(calls.asList()).addCalls(end).build()

    private fun StopCall.atStart() = toBuilder().setQuay(quay.toBuilder().setPos(start.pos)).build()

    private suspend fun join(
        journey: Journey = friend,
        respond: (String, ByteArray) -> MessageLite?,
    ): List<JoinOption> {
        val planner =
            JoinPlanner(
                ask = { method, data, alone ->
                    assertTrue("Only the local engine may answer", alone)
                    val response = respond(method, data)
                    if (response == null) LocalEngine.Answer.None
                    else LocalEngine.Answer.Done(response.toByteArray(), true)
                },
                now = { T.toDouble() },
            )
        return planner.routes(journey, start, to, options, false)
    }

    @Test
    fun whatIsStillLoadingKeepsItsOwnName() = runBlocking {
        suspend fun said(vararg answers: Pair<String, LocalEngine.Answer>): Int {
            val planner =
                JoinPlanner(
                    ask = { method, _, _ -> answers.toMap()[method] ?: LocalEngine.Answer.None },
                    now = { T.toDouble() },
                )
            return try {
                planner.routes(friend, start, to, options, false)
                0
            } catch (e: KanteException) {
                e.code
            }
        }
        assertEquals(PATHS_NOT_READY, said("CachedPlan" to LocalEngine.Answer.PathsLater))
        assertEquals(
            NOT_READY,
            said("GetTrip" to LocalEngine.Answer.Later, "CachedPlan" to LocalEngine.Answer.PathsLater),
        )
    }

    @Test
    fun missingCacheDoesNotFallBackToSendingPrivateEndpoints() {
        val methods = CopyOnWriteArrayList<String>()
        assertThrows(IOException::class.java) {
            runBlocking {
                join { method, _ ->
                    methods.add(method)
                    null
                }
            }
        }
        assertEquals(listOf("CachedPlan", "GetTrip"), methods.sorted())
    }

    @Test
    fun boardingEarlierMovesIndicesAndKeepsTheMeetingAtTheirStop() = runBlocking {
        val before = testCall("Earlier", 0, dep = 600).atStart()
        val path = listOf(start.pos, coord(46.96, 7.42), coord(47.01, 7.43), to.pos)
        val result = join { method, data ->
            when (method) {
                "GetTrip" ->
                    train(before, board)
                        .toBuilder()
                        .setPath(encodePath(path))
                        .addAllPathAt(listOf(0, 2, 3))
                        .addStraightHops(1)
                        .build()
                "CachedPlan" -> {
                    val query = PlanRequest.parseFrom(data)
                    assertEquals(start.pos, query.from.pos)
                    assertFalse(query.from.hasId() || query.from.hasName() || query.to.hasName())
                    assertEquals(to.pos, query.to.pos)
                    assertEquals(friend.arr, query.time)
                    assertTrue(query.arriveBy)
                    offer()
                }
                "CachedWalk" -> {
                    val query = WalkRequest.parseFrom(data)
                    assertEquals(start.pos, query.from.pos)
                    assertEquals(options, query.options)
                    assertEquals(before.quay.id, query.to.quay)
                    walk(0, 180).walk
                }
                "CachedRefresh" -> {
                    val held = RefreshRequest.parseFrom(data).journeysList.single()
                    assertEquals(2, held.legsCount)
                    assertEquals(0, held.getLegs(1).ride.fromSeq)
                    assertEquals(1, held.said.getRides(0).firstLeg)
                    null
                }
                else -> error("Unexpected method $method")
            }
        }
            .single()
        assertFalse(result.checked)
        assertEquals(T + 300, result.journey.dep)
        assertEquals(1, result.journey.alertsList.single().leg)
        assertEquals(before, result.journey.getLegs(1).ride.from)
        assertEquals(board, result.journey.getLegs(1).ride.intermediateList.single())
        val ride = result.journey.getLegs(1).ride
        assertEquals(encodePath(path), ride.path)
        assertEquals(listOf(0, 2, 3), ride.pathAtList)
        assertEquals(listOf(1), ride.straightHopsList)
        val key = tripKey("IC", "20270115")
        val call = JoinCall(key, 1)
        assertEquals(JoinMeeting("Bern", T + 900, T + 3900, 3000, 0, call), result.meeting)

        val preview = JoinPreview(friend, result, start, to).apply { startedAtMs = 42 }
        fun following(meet: StopCall): FollowState {
            val delayed = train(before, meet).toBuilder().setCalls(2, end.toBuilder().setArr(T + 4020)).build()
            val live = applyTrips(result.journey, mapOf(key to LiveTrip(delayed, 100)))
            return FollowState(live, 0, null, null, liveAtMs = 100, startedAtMs = 42)
        }
        val live = following(board.toBuilder().setDep(T + 1200).build())
        val label = requireNotNull(preview.label(live))
        assertTrue(label.checked)
        assertEquals(JoinMeeting("Bern", T + 1200, T + 4020, 2820, 0, call), label.meeting)
        assertFalse(requireNotNull(preview.label(live.copy(liveStale = true))).checked)
        assertNull(preview.label(following(board.toBuilder().setSkipped(true).build())))
        assertNull(call.meeting(trip("other", ride("IC", 900, 3900) { setServiceDate("20270116") })))
        assertEquals(result, preview.label(live.copy(startedAtMs = 43)))
    }

    @Test
    fun timetableOnlyRefreshCannotReviveCancelledRideAndFallbackLeavesNow() = runBlocking {
        val cancelled =
            friend
                .toBuilder()
                .setSaid(
                    friend.said.toBuilder().setRides(0, SaidRide.newBuilder().setCancelled(true)),
                )
                .build()
        val later = trip("later", ride("S3", 1200, 4500))
        val results =
            join(cancelled) { method, data ->
                when (method) {
                    "GetTrip" -> train(board.atStart())
                    "CachedWalk" -> walk(0, 60).walk
                    "CachedRefresh" -> RefreshResponse.newBuilder().setRealtime(false).addSaid(friend.said).build()
                    "CachedPlan" -> {
                        val q = PlanRequest.parseFrom(data)
                        if (q.arriveBy) offer()
                        else {
                            assertFalse(q.hasTime())
                            assertEquals(start.pos, q.from.pos)
                            offer(later)
                        }
                    }
                    else -> error("Unexpected method $method")
                }
            }
        assertNull(results.single().meeting)
        assertEquals(later, results.single().journey)
    }

    @Test
    fun aWalkOverTheLimitAndNoFeederLeaveTheSoloTrip() = runBlocking {
        val solo = trip("solo", ride("S3", 1200, 3800))
        val options = join { method, data ->
            when (method) {
                "GetTrip" -> train(board.atStart())
                "CachedWalk" -> walk(0, 481).walk
                "CachedPlan" -> if (PlanRequest.parseFrom(data).to.pos == to.pos) offer(solo) else offer()
                else -> error("Unexpected method $method")
            }
        }
        assertEquals(solo, options.single().journey)
        assertNull(options.single().meeting)
    }

    @Test
    fun secondFeederDeadlineReservesBothTheWalkAndTheTransferMargin() = runBlocking {
        val stop =
            board
                .toBuilder()
                .setQuay(
                    board.quay.toBuilder().setStationId("st:bern").setPos(coord(47.01, 7.44)),
                )
                .build()
        val deadlines = mutableListOf<Int>()
        val result = join { method, data ->
            when (method) {
                "GetTrip" -> train(stop)
                "CachedWalk" -> walk(0, 90).walk
                "CachedPlan" -> {
                    val q = PlanRequest.parseFrom(data)
                    if (q.to.id != "st:bern") offer()
                    else {
                        deadlines.add(q.time - T)
                        val arrival = q.time - T
                        offer(
                            trip(
                                "bus",
                                ride("bus", 200, arrival) {
                                    setTo(testCall("Bern", 4, arr = arrival, quay = "bus"))
                                },
                            ),
                        )
                    }
                }
                "CachedRefresh" -> null
                else -> error("Unexpected method $method")
            }
        }
            .single()
        assertEquals(listOf(780, 690), deadlines)
        assertEquals(T + 690, result.journey.getLegs(1).walk.dep)
        assertEquals(T + 780, result.journey.getLegs(1).walk.arr)
        assertEquals(1, result.journey.transfers)
    }
}
