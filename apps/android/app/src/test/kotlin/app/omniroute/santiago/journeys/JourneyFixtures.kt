package app.omniroute.santiago.journeys

import kante.v1.*

internal const val T = 1_800_000_000

internal fun testCall(
    stop: String,
    seq: Int,
    dep: Int? = null,
    arr: Int? = null,
    quay: String = "10:0:1",
): StopCall =
    StopCall.newBuilder()
        .setQuay(
            Quay.newBuilder().setStationName(stop).setId("ch:1:sloid:$quay"),
        )
        .setSeq(seq)
        .apply {
            if (dep != null) setDep(T + dep).setAimedDep(T + dep)
            if (arr != null) setArr(T + arr).setAimedArr(T + arr)
        }
        .build()

internal fun testLine(
    mode: Mode = Mode.MODE_TRAM,
    category: String = "T",
    name: String = "4",
    operator: String = "",
): Line = Line.newBuilder().setMode(mode).setName(name).setCategory(category).setOperator(operator).build()

internal fun ride(
    id: String,
    dep: Int,
    arr: Int,
    quay: String = "10:0:1",
    vehicleAt: Int? = null,
    customize: RideLeg.Builder.() -> Unit = {},
): Leg =
    Leg.newBuilder()
        .setRide(
            RideLeg.newBuilder()
                .setTripId(id)
                .setServiceDate("20270115")
                .setLine(testLine())
                .setFrom(testCall("From", 1, dep = dep, arr = vehicleAt, quay = quay))
                .setTo(testCall("To", 4, arr = arr))
                .apply(customize),
        )
        .build()

internal fun walk(
    dep: Int,
    duration: Int,
    kind: WalkKind = WalkKind.WALK_KIND_TRANSFER,
    customize: Walk.Builder.() -> Unit = {},
): Leg =
    Leg.newBuilder()
        .setWalk(
            Walk.newBuilder()
                .setDep(T + dep)
                .setArr(T + dep + duration)
                .setDurationS(duration)
                .setKind(kind)
                .setDistanceM(duration)
                .apply(customize),
        )
        .build()

internal fun trip(id: String, vararg legs: Leg, alert: AlertKind? = null): Journey {
    val start = with(legs.first()) { if (hasWalk()) walk.dep else ride.from.dep }
    val end = with(legs.last()) { if (hasWalk()) walk.arr else ride.to.arr }
    val transfers = (legs.count { it.hasRide() && !it.ride.stayOnBoard } - 1).coerceAtLeast(0)
    return Journey.newBuilder()
        .setId(id)
        .setDep(start)
        .setArr(end)
        .setDurationS(end - start)
        .setWalkS(legs.sumOf { it.walk.durationS })
        .setTransfers(transfers)
        .addAllLegs(legs.asList())
        .apply { if (alert != null) addAlerts(JourneyAlert.newBuilder().setKind(alert)) }
        .build()
        .let { if (alert == AlertKind.ALERT_KIND_MISSED_CONNECTION) it.changesSaid(stand = false) else it }
        .delaySaid()
}

/** The engine says how late its first ride leaves, from two minutes on, and nothing of one that is on time. */
internal fun Journey.delaySaid(): Journey {
    val late = legsList.firstOrNull { it.hasRide() }?.ride?.from?.delay(true) ?: return this
    return toBuilder().setSaid(said.toBuilder().setLeave(dep).apply { if (late !in 0..1) setLateMin(late) }).build()
}

/** The engine says of its changes that they can be made as planned, or that they are missed. */
internal fun Journey.changesSaid(stand: Boolean, spare: Int = 0): Journey {
    val said = said.toBuilder().clearChanges().clearRides().addAllRides(word().ridesList)
    repeat(legsList.count { it.hasRide() && !it.ride.stayOnBoard } - 1) {
        said.addChanges(
            SaidChange.newBuilder().setSpareS(spare).setLevel(ChangeLevel.CHANGE_LEVEL_OK).apply {
                if (!stand) setMissedOverS(0).setLevel(ChangeLevel.CHANGE_LEVEL_MISSED)
            },
        )
    }
    return toBuilder().setSaid(said).build()
}

/** It by the live times of [rides], which stop at the platforms and at the times that these have. */
internal fun Journey.live(vararg rides: Leg): Journey =
    hearing(
        *rides
            .map { it.ride }
            .map { r ->
                Trip.newBuilder()
                    .setTripId(r.tripId)
                    .setServiceDate(r.serviceDate)
                    .setCancelled(r.cancelled)
                    .addCalls(r.from)
                    .addAllCalls(r.intermediateList)
                    .addCalls(r.to)
                    .build()
            }
            .toTypedArray(),
        at = T * 1000L,
    )

/** It by what the engine answers of these [trips], asked for [at] then (ms), and says of it. Null: nothing new. */
internal fun Journey.hearing(
    vararg trips: Trip,
    said: JourneySaid? = null,
    at: Long = 0,
    options: PlanOptions = asPlanned,
): Journey {
    val answer = RefreshResponse.newBuilder().addAllTrips(trips.asList()).setRealtime(true)
    if (said != null) answer.addSaid(said)
    return listOf(this).hear(answer.build().words(), at, options).single()!!.journey
}

/** What the rules ask the engine. */
internal fun asked(question: String): List<HeldJourney> =
    RefreshRequest.parseFrom(java.util.Base64.getDecoder().decode(question)).journeysList

/** What the engine says of a journey whose rides begin with these legs. */
internal fun word(vararg rides: Int = IntArray(9) { it }): JourneySaid.Builder =
    JourneySaid.newBuilder().addAllRides(rides.map { SaidRide.newBuilder().setFirstLeg(it).build() })

internal fun offer(vararg trips: Journey, direct: Journey? = null): PlanResponse =
    PlanResponse.newBuilder()
        .addAllJourneys(trips.asList())
        .apply { if (direct != null) setWalkOnly(direct) }
        .build()
        .chosen()

/** The engine lists all of them and shows [best] first. */
internal fun PlanResponse.chosen(
    best: Journey? = journeysList.firstOrNull() ?: walkOnly.takeIf { hasWalkOnly() },
): PlanResponse {
    val choice = Choice.newBuilder().addAllOffers(journeysList.map { Offer.newBuilder().setId(it.id).build() })
    if (best != null) choice.setBest(best.id)
    return toBuilder().setChoice(choice).build()
}
