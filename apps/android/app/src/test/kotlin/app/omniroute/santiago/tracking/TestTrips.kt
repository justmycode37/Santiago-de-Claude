package app.omniroute.santiago.tracking

import app.omniroute.santiago.journeys.hearing
import kante.v1.Coord
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Line
import kante.v1.Mode
import kante.v1.PlanOptions
import kante.v1.Quay
import kante.v1.QuayNoun
import kante.v1.RideLeg
import kante.v1.StopCall
import kante.v1.Trip
import kante.v1.Walk
import kante.v1.WalkKind
import kante.v1.WalkPoint
import kante.v1.WalkStep
import kante.v1.WalkStepKind
import kotlin.math.roundToLong

/**
 * A made-up journey in Bern: walk 200 m east to a bus stop, the bus 3 km east (one stop on the way), walk 110 m north.
 */
internal object TestTrips {
    const val T = 1_800_000_000L // unix s
    const val LAT = 46.95
    val walkStart = LL(LAT, 7.4400)
    val stopA = LL(LAT, 7.4426)
    val stopB = LL(LAT, 7.4626)
    val stopC = LL(LAT, 7.4826)
    val dest = LL(46.951, 7.4826)

    fun encode(points: List<LL>, precision: Int = 7): String {
        val f = Math.pow(10.0, precision.toDouble())
        val sb = StringBuilder()
        var pLat = 0L
        var pLon = 0L
        fun put(v0: Long) {
            var v = if (v0 < 0) (v0 shl 1).inv() else v0 shl 1
            while (v >= 0x20) {
                sb.append(((0x20 or (v and 0x1f).toInt()) + 63).toChar())
                v = v shr 5
            }
            sb.append((v + 63).toInt().toChar())
        }
        for (p in points) {
            val la = (p.lat * f).roundToLong()
            val lo = (p.lon * f).roundToLong()
            put(la - pLat)
            put(lo - pLon)
            pLat = la
            pLon = lo
        }
        return sb.toString()
    }

    fun c(p: LL): Coord = p.coord()

    fun quay(name: String, p: LL, label: String = "") =
        Quay.newBuilder()
            .setId(name)
            .setStationId("st:$name")
            .setStationName(name)
            .setLabel(label)
            .setNoun(QuayNoun.QUAY_NOUN_EDGE)
            .setPos(c(p))
            .build()

    fun call(seq: Int, name: String, p: LL, arr: Long?, dep: Long?, live: Boolean = false): StopCall {
        val b = StopCall.newBuilder().setSeq(seq).setQuay(quay(name, p, "B"))
        arr?.let { b.setArr(it.toInt()).setAimedArr(it.toInt()) }
        dep?.let { b.setDep(it.toInt()).setAimedDep(it.toInt()) }
        return b.setLive(live).build()
    }

    fun line(a: LL, b: LL, n: Int): List<LL> = (0..n).map { k -> Geo.lerp(a, b, k.toDouble() / n) }

    val accessLine = line(walkStart, stopA, 4)
    val ridePath = line(stopA, stopC, 20)
    val egressLine = line(stopC, dest, 2)

    fun access(): Walk =
        Walk.newBuilder()
            .setKind(WalkKind.WALK_KIND_ACCESS)
            .setFrom(WalkPoint.newBuilder().setName("Start").setPos(c(walkStart)))
            .setTo(WalkPoint.newBuilder().setName("Alpha").setPos(c(stopA)).setQuay(quay("Alpha", stopA, "B")))
            .setDep(T.toInt())
            .setArr((T + 180).toInt())
            .setDurationS(180)
            .setDistanceM(198)
            .setGeometry(encode(accessLine))
            .addSteps(
                WalkStep.newBuilder()
                    .setKind(WalkStepKind.WALK_STEP_KIND_DEPART)
                    .setText("Head east on Gasse")
                    .setFrom(0)
                    .setTo(2),
            )
            .addSteps(
                WalkStep.newBuilder()
                    .setKind(WalkStepKind.WALK_STEP_KIND_WALK)
                    .setText("Keep straight on Platz")
                    .setFrom(2)
                    .setTo(4),
            )
            .addSteps(
                WalkStep.newBuilder()
                    .setKind(WalkStepKind.WALK_STEP_KIND_ARRIVE)
                    .setText("Arrive at Alpha")
                    .setFrom(4)
                    .setTo(4),
            )
            .build()

    fun ride(depOffset: Long = 0, live: Boolean = false): RideLeg =
        RideLeg.newBuilder()
            .setLine(Line.newBuilder().setName("10").setCategory("B").setMode(Mode.MODE_BUS))
            .setHeadsign("Ostring")
            .setTripId("trip-10")
            .setServiceDate("2027-01-15")
            .setFrom(call(3, "Alpha", stopA, null, T + 300 + depOffset, live))
            .addIntermediate(call(4, "Beta", stopB, T + 600 + depOffset, T + 620 + depOffset, live))
            .setTo(call(5, "Gamma", stopC, T + 900 + depOffset, null, live))
            .setPath(encode(ridePath))
            .addAllPathAt(listOf(0, 10, 20))
            .build()

    fun egress(): Walk =
        Walk.newBuilder()
            .setKind(WalkKind.WALK_KIND_EGRESS)
            .setFrom(WalkPoint.newBuilder().setName("Gamma").setPos(c(stopC)))
            .setTo(WalkPoint.newBuilder().setName("Home").setPos(c(dest)))
            .setDep((T + 900).toInt())
            .setArr((T + 990).toInt())
            .setDurationS(90)
            .setDistanceM(111)
            .setGeometry(encode(egressLine))
            .build()

    fun journey(ride: RideLeg = ride()): Journey =
        Journey.newBuilder()
            .setId("j1")
            .setDep(T.toInt())
            .setArr((T + 990).toInt())
            .addLegs(Leg.newBuilder().setWalk(access()))
            .addLegs(Leg.newBuilder().setRide(ride))
            .addLegs(Leg.newBuilder().setWalk(egress()))
            .build()

    fun model(j: Journey = journey()): TripModel = TripModel.of(j)!!

    /** A point d metres north of p. */
    fun north(p: LL, d: Double) = LL(p.lat + d / 111_195.0, p.lon)

    fun fix(p: LL, tS: Long, acc: Double = 8.0, speed: Float? = null, bearing: Float? = null) =
        Fix(p, acc, tS * 1000, bearing, speed)
}

/** A trip as the shared rules have it, from one moment to the next. */
internal class Followed(
    private val model: TripModel,
    private val host: Following.Host = Following.Host(),
    kept: String? = null,
) {
    private val following = Following(kept)

    fun show(now: Long, fix: Fix? = null, host: Following.Host = this.host) =
        following.tell(model.told, now, host, fix)!!.show!!

    fun state(now: Long, x: Extras = Extras(), fix: Fix? = null): FollowState =
        show(now, fix).let { describe(following.model!!, it, following.fix, now, x) }
}

internal fun TripModel.state(now: Long, x: Extras = Extras(), fix: Fix? = null) = Followed(this).state(now, x, fix)

/** It by what was heard of that trip. */
internal fun Journey.hearing(trip: Trip, at: Long = 0, options: PlanOptions = PlanOptions.getDefaultInstance()) =
    hearing(mapOf(tripKey(trip.tripId, trip.serviceDate) to LiveTrip(trip, at)), null, options)

internal val FootStep.missed
    get() = stage.spare?.level == "missed"
