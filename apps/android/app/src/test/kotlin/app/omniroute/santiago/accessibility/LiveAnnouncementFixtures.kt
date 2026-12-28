package app.omniroute.santiago.accessibility

import kante.v1.Journey
import kante.v1.Leg
import kante.v1.Line
import kante.v1.Mode
import kante.v1.Quay
import kante.v1.QuayNoun
import kante.v1.RideLeg
import kante.v1.StopCall

/** Journeys with a ride or two, as the live updates the announcer sees them: no network, no Android. */
internal object LiveFixtures {
    /** "Now" of the tests, ms. */
    const val NOW = 1_800_000_000_000L
    private const val NOW_S = (NOW / 1000).toInt()

    val bus: Line = Line.newBuilder().setMode(Mode.MODE_BUS).setCategory("B").setName("10").build()
    val tram: Line = Line.newBuilder().setMode(Mode.MODE_TRAM).setCategory("T").setName("7").build()
    val train: Line = Line.newBuilder().setMode(Mode.MODE_RAIL).setCategory("S").setName("S44").build()
    val boat: Line = Line.newBuilder().setMode(Mode.MODE_BOAT).setCategory("BAT").setName("3").build()

    /** A call as the engine reports it: expected time [depIn] s from now, [lateS] s after the timetable's. */
    fun call(
        seq: Int,
        depIn: Int,
        lateS: Int = 0,
        label: String = "7",
        sectors: String? = null,
        live: Boolean = true,
        noun: QuayNoun = QuayNoun.QUAY_NOUN_UNSPECIFIED,
        station: String = "Bern",
    ): StopCall =
        StopCall.newBuilder()
            .setSeq(seq)
            .setLive(live)
            .setQuay(
                Quay.newBuilder().setStationName(station).setLabel(label).setNoun(noun).apply {
                    if (sectors != null) setSectors(sectors)
                },
            )
            .setDep(NOW_S + depIn + lateS)
            .setAimedDep(NOW_S + depIn)
            .build()

    fun ride(
        trip: String = "t1",
        line: Line = bus,
        from: StopCall = call(1, 600),
        cancelled: Boolean = false,
        stayOnBoard: Boolean = false,
    ): RideLeg =
        RideLeg.newBuilder()
            .setLine(line)
            .setHeadsign("Ostring")
            .setTripId(trip)
            .setServiceDate("20270115")
            .setFrom(from)
            .setTo(
                StopCall.newBuilder()
                    .setSeq(9)
                    .setQuay(Quay.newBuilder().setStationName("Zürich"))
                    .setArr(NOW_S + 3000)
                    .setAimedArr(NOW_S + 3000),
            )
            .setCancelled(cancelled)
            .setStayOnBoard(stayOnBoard)
            .build()

    fun journey(vararg rides: RideLeg, id: String = "j1"): Journey =
        Journey.newBuilder()
            .setId(id)
            .setDep(NOW_S + 600)
            .setArr(NOW_S + 3000)
            .apply {
                rides.forEach { addLegs(Leg.newBuilder().setRide(it)) }
            }
            .build()
}
