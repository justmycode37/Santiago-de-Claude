package app.omniroute.santiago

import app.omniroute.santiago.api.KanteApi
import app.omniroute.santiago.api.KanteException
import app.omniroute.santiago.api.KanteRequests
import app.omniroute.santiago.api.LatLon
import app.omniroute.santiago.api.SwissFormat
import kante.v1.AlertKind
import kante.v1.AlertSeverity
import kante.v1.ChangeLevel
import kante.v1.Counts
import kante.v1.Departure
import kante.v1.DeparturesRequest
import kante.v1.DeparturesResponse
import kante.v1.Journey
import kante.v1.JourneyAlert
import kante.v1.JourneySaid
import kante.v1.Leg
import kante.v1.Line
import kante.v1.LiveState
import kante.v1.Meta
import kante.v1.MetaRequest
import kante.v1.Mode
import kante.v1.Place
import kante.v1.PlaceKind
import kante.v1.PlanRequest
import kante.v1.PlanResponse
import kante.v1.Quay
import kante.v1.QuayNoun
import kante.v1.RealtimeMeta
import kante.v1.RefreshRequest
import kante.v1.RefreshResponse
import kante.v1.ReverseRequest
import kante.v1.RideLeg
import kante.v1.SaidChange
import kante.v1.SaidRide
import kante.v1.SearchRequest
import kante.v1.SearchResponse
import kante.v1.StopCall
import kante.v1.Trip
import kante.v1.TripRequest
import kante.v1.Vehicle
import kante.v1.VehiclesRequest
import kante.v1.VehiclesResponse
import kante.v1.Walk
import kante.v1.WalkKind
import kante.v1.WalkPoint
import kante.v1.WalkRequest
import kante.v1.WalkStep
import kante.v1.WalkStepKind

internal object TestFixtures {
    const val BASE_EPOCH_SEC = 1767000000L // 2025-12-29 10:20:00 CET

    /** Encodes a unary protobuf response and trailers frame in binary gRPC-Web wire format for tests. */
    fun frameUnaryResponse(
        message: com.google.protobuf.MessageLite?,
        grpcStatus: Int = KanteException.STATUS_OK,
        grpcMessage: String = "",
    ): ByteArray {
        val out = java.io.ByteArrayOutputStream()
        val data = java.io.DataOutputStream(out)
        if (message != null) {
            val payload = message.toByteArray()
            data.writeByte(0x00)
            data.writeInt(payload.size)
            data.write(payload)
        }
        val trailersText = buildString {
            append("grpc-status:").append(grpcStatus).append("\r\n")
            if (grpcMessage.isNotEmpty()) {
                append("grpc-message:").append(grpcMessage).append("\r\n")
            }
        }
        val trailersBytes = trailersText.toByteArray(java.nio.charset.StandardCharsets.UTF_8)
        data.writeByte(0x80)
        data.writeInt(trailersBytes.size)
        data.write(trailersBytes)
        data.flush()
        return out.toByteArray()
    }

    fun place(
        id: String = "8507000",
        name: String = "Bern",
        detail: String = "BE",
        lat: Double = 46.9488,
        lon: Double = 7.4391,
        kind: PlaceKind = PlaceKind.PLACE_KIND_STATION,
    ): Place =
        Place.newBuilder()
            .setId(id)
            .setName(name)
            .setDetail(detail)
            .setKind(kind)
            .setPos(KanteRequests.coord(lat, lon))
            .addModes(Mode.MODE_RAIL)
            .build()

    val bern: Place = place("8507000", "Bern", "BE", 46.9488, 7.4391)
    val zurich: Place = place("8503000", "Zürich HB", "ZH", 47.3779, 8.5402)
    val olten: Place = place("8500218", "Olten", "SO", 47.3519, 7.9077)
    val basel: Place = place("8500010", "Basel SBB", "BS", 47.5474, 7.5896)

    fun quay(
        id: String = "q-7",
        stationId: String = "8507000",
        stationName: String = "Bern",
        label: String = "7",
        sectors: String = "A-D",
        lat: Double = 46.9488,
        lon: Double = 7.4391,
        noun: QuayNoun = QuayNoun.QUAY_NOUN_TRACK,
    ): Quay =
        Quay.newBuilder()
            .setId(id)
            .setStationId(stationId)
            .setStationName(stationName)
            .setLabel(label)
            .setSectors(sectors)
            .setNoun(noun)
            .setPos(KanteRequests.coord(lat, lon))
            .build()

    fun sbbLine(
        name: String = "IC8",
        mode: Mode = Mode.MODE_RAIL,
        operator: String = "Schweizerische Bundesbahnen SBB",
    ): Line =
        Line.newBuilder()
            .setName(name)
            .setCategory(name.takeWhile { it.isLetter() })
            .setMode(mode)
            .setOperator(operator)
            .build()

    fun stopCall(
        seq: Int,
        quay: Quay,
        depSec: Long? = null,
        aimedDepSec: Long? = null,
        arrSec: Long? = null,
        aimedArrSec: Long? = null,
        plannedLabel: String? = null,
        live: Boolean = true,
    ): StopCall {
        val builder = StopCall.newBuilder().setSeq(seq).setQuay(quay).setLive(live)
        depSec?.let { builder.setDep(it.toInt()) }
        aimedDepSec?.let { builder.setAimedDep(it.toInt()) }
        arrSec?.let { builder.setArr(it.toInt()) }
        aimedArrSec?.let { builder.setAimedArr(it.toInt()) }
        plannedLabel?.let { builder.setPlannedLabel(it) }
        return builder.build()
    }

    fun directJourney(
        id: String = "j-ic8",
        depSec: Long = BASE_EPOCH_SEC,
        arrSec: Long = BASE_EPOCH_SEC + 3420L,
        delaySec: Long = 120L,
        cancelled: Boolean = false,
        withWalk: Boolean = true,
        tightConnection: Boolean = false,
    ): Journey {
        val fromQuay = quay("q-bern-7", "8507000", "Bern", "7", "B-D", 46.9488, 7.4391)
        val midQuay = quay("q-olten-4", "8500218", "Olten", "4", "", 47.3519, 7.9077)
        val toQuay = quay("q-zh-31", "8503000", "Zürich HB", "31", "A-C", 47.3779, 8.5402)
        val poly =
            SwissFormat.encodePolyline(
                listOf(LatLon(46.9488, 7.4391), LatLon(47.3519, 7.9077), LatLon(47.3779, 8.5402)),
                precision = 7,
            )

        val ride =
            RideLeg.newBuilder()
                .setLine(sbbLine("IC8"))
                .setHeadsign("Romanshorn")
                .setTripId("trip-ic8-1")
                .setServiceDate("2025-12-29")
                .setFrom(stopCall(1, fromQuay, depSec = depSec + delaySec, aimedDepSec = depSec))
                .addIntermediate(stopCall(2, midQuay, arrSec = depSec + 1800L, depSec = depSec + 1860L))
                .setTo(stopCall(3, toQuay, arrSec = arrSec + delaySec, aimedArrSec = arrSec))
                .setGeometry(poly)
                .setCancelled(cancelled)
                .setLive(LiveState.LIVE_STATE_PREDICTED)
                .build()

        val builder =
            Journey.newBuilder()
                .setId(id)
                .setDep((depSec + delaySec).toInt())
                .setArr((arrSec + delaySec).toInt())
                .setDurationS((arrSec - depSec).toInt())
                .setTransfers(0)
                .addLegs(Leg.newBuilder().setRide(ride).build())

        if (withWalk) {
            val walk =
                Walk.newBuilder()
                    .setKind(WalkKind.WALK_KIND_EGRESS)
                    .setFrom(WalkPoint.newBuilder().setName("Zürich HB").setPos(toQuay.pos).setQuay(toQuay))
                    .setTo(
                        WalkPoint.newBuilder().setName("Bahnhofstrasse").setPos(KanteRequests.coord(47.3755, 8.5388)),
                    )
                    .setDep((arrSec + delaySec).toInt())
                    .setArr((arrSec + delaySec + 240L).toInt())
                    .setDurationS(240)
                    .setDistanceM(280)
                    .setStepFree(true)
                    .addSteps(
                        WalkStep.newBuilder()
                            .setKind(WalkStepKind.WALK_STEP_KIND_WALK)
                            .setText("Walk along Bahnhofplatz")
                            .setDistM(280)
                            .setDurS(240)
                            .build(),
                    )
                    .build()
            builder.setWalkS(240).setWalkM(280).addLegs(Leg.newBuilder().setWalk(walk).build())
        }

        if (tightConnection) {
            builder.addAlerts(
                JourneyAlert.newBuilder()
                    .setSeverity(AlertSeverity.ALERT_SEVERITY_WARNING)
                    .setKind(AlertKind.ALERT_KIND_TIGHT_CHANGE)
                    .setText("Tight connection at Olten")
                    .build(),
            )
            builder.setSaid(
                JourneySaid.newBuilder()
                    .setLeave((depSec + delaySec).toInt())
                    .setArrive((arrSec + delaySec).toInt())
                    .setLateMin((delaySec / 60L).toInt())
                    .addRides(SaidRide.newBuilder().setFirstLeg(0).setLastLeg(0).build())
                    .addChanges(
                        SaidChange.newBuilder().setLevel(ChangeLevel.CHANGE_LEVEL_TIGHT).setSpareS(90).build(),
                    )
                    .build(),
            )
        }
        return builder.build()
    }

    fun departuresResponse(station: Place = bern): DeparturesResponse {
        val q7 = quay("q-7", station.id, station.name, "7", "A-C")
        val q12 = quay("q-12", station.id, station.name, "12", "")
        val dep1 =
            Departure.newBuilder()
                .setLine(sbbLine("IC8"))
                .setHeadsign("Zürich HB")
                .setTripId("trip-ic8-1")
                .setServiceDate("2025-12-29")
                .setSeq(1)
                .setDep((BASE_EPOCH_SEC + 300L).toInt())
                .setAimedDep((BASE_EPOCH_SEC + 180L).toInt())
                .setLive(true)
                .setQuayId("q-7")
                .setPlannedLabel("6")
                .build()
        val dep2 =
            Departure.newBuilder()
                .setLine(sbbLine("S3"))
                .setHeadsign("Biel/Bienne")
                .setTripId("trip-s3-2")
                .setServiceDate("2025-12-29")
                .setSeq(1)
                .setDep((BASE_EPOCH_SEC + 600L).toInt())
                .setAimedDep((BASE_EPOCH_SEC + 600L).toInt())
                .setLive(false)
                .setQuayId("q-12")
                .build()
        return DeparturesResponse.newBuilder()
            .setStation(station)
            .addQuays(q7)
            .addQuays(q12)
            .addDepartures(dep1)
            .addDepartures(dep2)
            .setRealtime(true)
            .build()
    }

    fun sampleTrip(
        tripId: String = "trip-ic8-1",
        serviceDate: String = "2025-12-29",
        delaySec: Long = 180L,
    ): Trip {
        val q1 = quay("q-bern-7", "8507000", "Bern", "7", "B-D", 46.9488, 7.4391)
        val q2 = quay("q-olten-4", "8500218", "Olten", "4", "", 47.3519, 7.9077)
        val q3 = quay("q-zh-31", "8503000", "Zürich HB", "31", "A-C", 47.3779, 8.5402)
        return Trip.newBuilder()
            .setTripId(tripId)
            .setServiceDate(serviceDate)
            .setLine(sbbLine("IC8"))
            .setHeadsign("Romanshorn")
            .addCalls(stopCall(1, q1, depSec = BASE_EPOCH_SEC + delaySec, aimedDepSec = BASE_EPOCH_SEC))
            .addCalls(
                stopCall(2, q2, arrSec = BASE_EPOCH_SEC + 1800L + delaySec, depSec = BASE_EPOCH_SEC + 1860L + delaySec),
            )
            .addCalls(stopCall(3, q3, arrSec = BASE_EPOCH_SEC + 3420L + delaySec, aimedArrSec = BASE_EPOCH_SEC + 3420L))
            .setLive(LiveState.LIVE_STATE_PREDICTED)
            .build()
    }

    fun sampleMeta(): Meta =
        Meta.newBuilder()
            .setFeedVersion("2026-12-29")
            .setValidFrom("2026-12-14")
            .setValidTo("2027-12-12")
            .setCounts(Counts.newBuilder().setStations(29410).setTrips(380120).build())
            .setRealtime(RealtimeMeta.newBuilder().setEnabled(true).setTrips(4210).build())
            .build()

    fun sampleVehicle(): Vehicle =
        Vehicle.newBuilder()
            .setTripId("trip-ic8-1")
            .setServiceDate("2025-12-29")
            .setLine(sbbLine("IC8"))
            .setHeadsign("Zürich HB")
            .setPoint(KanteRequests.coord(47.15, 7.75))
            .setLive(LiveState.LIVE_STATE_OBSERVED)
            .build()
}

internal class FakeKanteApi : KanteApi {
    override val engineUrl: String = "https://kante.example.test"

    var metaHandler: suspend (MetaRequest) -> Meta = { TestFixtures.sampleMeta() }
    var searchHandler: suspend (SearchRequest) -> SearchResponse = { req ->
        val matches =
            listOf(TestFixtures.bern, TestFixtures.zurich, TestFixtures.olten, TestFixtures.basel).filter {
                req.q.isBlank() || it.name.contains(req.q, ignoreCase = true)
            }
        SearchResponse.newBuilder().addAllResults(matches).build()
    }
    var reverseHandler: suspend (ReverseRequest) -> Place = { TestFixtures.bern }
    var planHandler: suspend (PlanRequest) -> PlanResponse = {
        PlanResponse.newBuilder()
            .setFrom(TestFixtures.bern)
            .setTo(TestFixtures.zurich)
            .addJourneys(TestFixtures.directJourney("j-1"))
            .setEarlier("page-earlier")
            .setLater("page-later")
            .setRealtime(true)
            .build()
    }
    var planWalkHandler: suspend (WalkRequest) -> Walk = {
        Walk.newBuilder().setDurationS(300).setDistanceM(350).build()
    }
    var departuresHandler: suspend (DeparturesRequest) -> DeparturesResponse = {
        TestFixtures.departuresResponse()
    }
    var getTripHandler: suspend (TripRequest) -> Trip = { TestFixtures.sampleTrip() }
    var refreshHandler: suspend (RefreshRequest) -> RefreshResponse = {
        RefreshResponse.newBuilder()
            .addTrips(TestFixtures.sampleTrip(delaySec = 300L))
            .addSaid(
                JourneySaid.newBuilder()
                    .setLeave((TestFixtures.BASE_EPOCH_SEC + 300L).toInt())
                    .setArrive((TestFixtures.BASE_EPOCH_SEC + 3720L).toInt())
                    .setLateMin(5)
                    .build(),
            )
            .setRealtime(true)
            .build()
    }
    var vehiclesHandler: suspend (VehiclesRequest) -> VehiclesResponse = {
        VehiclesResponse.newBuilder()
            .setT(TestFixtures.BASE_EPOCH_SEC.toInt())
            .addVehicles(TestFixtures.sampleVehicle())
            .build()
    }

    val searchRequests = mutableListOf<SearchRequest>()
    val planRequests = mutableListOf<PlanRequest>()
    val departuresRequests = mutableListOf<DeparturesRequest>()
    val refreshRequests = mutableListOf<RefreshRequest>()
    val vehicleRequests = mutableListOf<VehiclesRequest>()

    override suspend fun getMeta(request: MetaRequest): Meta = metaHandler(request)

    override suspend fun search(request: SearchRequest): SearchResponse {
        searchRequests.add(request)
        return searchHandler(request)
    }

    override suspend fun reverse(request: ReverseRequest): Place = reverseHandler(request)

    override suspend fun plan(request: PlanRequest): PlanResponse {
        planRequests.add(request)
        return planHandler(request)
    }

    override suspend fun planWalk(request: WalkRequest): Walk = planWalkHandler(request)

    override suspend fun departures(request: DeparturesRequest): DeparturesResponse {
        departuresRequests.add(request)
        return departuresHandler(request)
    }

    override suspend fun getTrip(request: TripRequest): Trip = getTripHandler(request)

    override suspend fun refresh(request: RefreshRequest): RefreshResponse {
        refreshRequests.add(request)
        return refreshHandler(request)
    }

    override suspend fun vehicles(request: VehiclesRequest): VehiclesResponse {
        vehicleRequests.add(request)
        return vehiclesHandler(request)
    }

    fun failAllWith(exception: KanteException) {
        metaHandler = { throw exception }
        searchHandler = { throw exception }
        reverseHandler = { throw exception }
        planHandler = { throw exception }
        departuresHandler = { throw exception }
        getTripHandler = { throw exception }
        refreshHandler = { throw exception }
        vehiclesHandler = { throw exception }
    }
}
