package app.omniroute.santiago.sports

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import app.omniroute.santiago.journeys.LineBadge
import app.omniroute.santiago.journeys.swissTime
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.ui.tr
import kante.v1.AlertKind
import kante.v1.Coord
import kante.v1.Journey
import kante.v1.Mode
import kante.v1.PlaceRef
import kante.v1.PlanRequest
import kante.v1.PlanResponse
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext

/**
 * Kante plans at once for one list (the tops' and the valley's): at most 3 tops, so this only bounds a slow network.
 */
private const val PLANS_AT_ONCE = 2

/** What a list of journeys offers: nothing, a Ski down / Ride down, or a Ski there / Ride there (one row a trip). */
private sealed interface Offer {
    class Down(val d: SportsTrips.Down, val on: List<SportsRows.Conn>, val journeys: List<Journey>) : Offer

    class There(val plans: List<SportsRows.TopPlan>, val journeys: List<List<Journey>>) : Offer
}

/** A list of journeys by identity: PlanResponse's equals compares every field, at every recomposition. */
private class Same(val x: Any) {
    override fun equals(other: Any?) = other is Same && other.x === x

    override fun hashCode() = System.identityHashCode(x)
}

/**
 * The rows above a list of journeys: "Ski down to …" / "Ride down to …" when the trip starts in an area, ends outside
 * it and the journeys begin with the lifts down; else "Ski there from …" / "Ride there from …" when it ends on the
 * slopes (trails) and a top station plus the way on arrives a minute before the direct journeys. Worked out once a list
 * (a new `result`, a sport switched on): the area files the app has, then 1 to 3 plans to Kante, graph work on
 * [Dispatchers.Default]. Not for "arrive by", a ride you are on, nor while neither add-on is on. A failure of any part:
 * no row, nothing shown.
 *
 * Tapped: `onConnection` with the sports sheet's request and the journey the row names (from the valley stop, or to the
 * top's stop): show it as the trip.
 */
@Composable
fun SportsConnections(
    client: KanteClient,
    request: PlanRequest,
    result: PlanResponse,
    ski: Boolean,
    bike: Boolean,
    onConnection: (SportsTripRequest, Journey) -> Unit,
    modifier: Modifier = Modifier,
) {
    val context = LocalContext.current.applicationContext
    val askedMs = if (request.hasTime()) request.time * 1000L else null
    var now by remember { mutableLongStateOf(EngineClock.nowMs()) }
    val sport =
        if (request.arriveBy || request.hasOnboard()) null
        else SportsRows.sportFor(ski, bike, SportsTrips.askedAt(askedMs, now))
    var offer by remember(Same(result), sport) { mutableStateOf<Offer?>(null) }
    val origin = result.from.takeIf { it.hasPos() }?.pos?.ll()
    val dest = result.to.takeIf { it.hasPos() }?.pos?.ll()
    val direct = remember(Same(result)) { SportsConnRead.conns(result) }

    LaunchedEffect(Same(result), sport) {
        offer = null
        if (sport == null || origin == null || dest == null) return@LaunchedEffect
        offer =
            runCatching { work(context, client, request, result, sport == Sport.BIKE, origin, dest, direct, askedMs) }
                .getOrNull()
    }
    // the rows name the first journey you can still get: once a minute (nothing fetched), only while visible
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    LaunchedEffect(lifecycle, offer != null) {
        if (offer == null) return@LaunchedEffect
        lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            while (offer != null) {
                now = EngineClock.nowMs()
                delay(60_000 - EngineClock.nowMs() % 60_000 + 50)
            }
        }
    }

    val bk = sport == Sport.BIKE
    val you = tr("Your location")
    when (val o = offer) {
        is Offer.Down -> {
            val (first, arr) = SportsRows.downFirst(o.d, o.on, askedMs, now) ?: return
            val j = o.journeys.getOrNull(first.index) ?: result.walkOnly
            SportsConnectionRow(
                bk,
                SportsTripText.downTitle(bk, o.d.valley.name),
                SportsTripText.onWay(bk, o.d.moving) + tr(", then"),
                j,
                SportsRows.upMin(arr),
                modifier,
            ) {
                onConnection(
                    SportsTripPlanner.request(System.nanoTime(), bk, o.d, origin!!, result.from.name.ifBlank { you }),
                    j,
                )
            }
        }
        is Offer.There -> {
            val b = SportsRows.bestThere(o.plans, direct, askedMs, now) ?: return
            val i = o.plans.indexOfFirst { it.top === b.top }
            val j = o.journeys[i].getOrNull(b.conn.index) ?: return
            val stop = b.conn.lastStop ?: return
            SportsConnectionRow(
                bk,
                SportsTripText.thereTitle(bk, stop.name),
                null,
                j,
                SportsRows.upMin(b.arriveMs),
                modifier,
                after = tr(", then ") + SportsTripText.onWay(bk, b.moving).replaceFirstChar { it.lowercase() },
            ) {
                onConnection(
                    SportsTripPlanner.request(System.nanoTime(), bk, b.top, stop.at, stop.name, dest!!, result.to.name),
                    j,
                )
            }
        }
        null -> Unit
    }
}

private suspend fun work(
    context: android.content.Context,
    client: KanteClient,
    request: PlanRequest,
    result: PlanResponse,
    bike: Boolean,
    origin: LngLat,
    dest: LngLat,
    direct: List<SportsRows.Conn>,
    askedMs: Long?,
): Offer? =
    withContext(Dispatchers.Default) {
        val gate = Semaphore(PLANS_AT_ONCE)
        suspend fun plan(from: PlaceRef, to: PlaceRef, timeS: Int?): PlanResponse? = gate.withPermit {
            runCatching {
                client.plan(
                    PlanRequest.newBuilder()
                        .setFrom(from)
                        .setTo(to)
                        .setOptions(request.options)
                        .apply { timeS?.let { setTime(it) } }
                        .build(),
                )
            }
                .getOrNull()
        }
        // Ski down first: from an area to outside it, the journeys starting with the lifts down
        val down =
            SportsTripPlanner.down(context, bike, origin, dest, result.journeysList.map { SportsConnRead.parts(it) })
        if (down != null) {
            val t = SportsTrips.downAt(askedMs, EngineClock.nowMs(), down.s)
            val on = plan(ref(down.valley.at, down.valley.name), request.to, (t / 1000).toInt())
            // (none planned from the valley: Ski there is not asked, as the web's when Ski down has no journeys)
            if (
                on != null && SportsRows.downFirst(down, SportsConnRead.conns(on), askedMs, EngineClock.nowMs()) != null
            )
                return@withContext Offer.Down(down, SportsConnRead.conns(on), on.journeysList)
        }
        // Ski there: not to a station (the journeys go there), nor when the direct journeys end a short walk away
        if (result.to.id.startsWith("st:")) return@withContext null
        val tops =
            SportsTripPlanner.there(
                context,
                bike,
                origin,
                dest,
                SportsRows.lastWalkS(direct, askedMs, EngineClock.nowMs()),
            )
        if (tops.isEmpty()) return@withContext null
        val from = request.from
        val got = coroutineScope {
            tops
                .map { top ->
                    async {
                        val r =
                            plan(from, ref(top.at, null), if (request.hasTime()) request.time else null)
                                ?: return@async null
                        val on = SportsConnRead.conns(r)
                        // the way on timed again from each stop they get off at (two platforms: two ways)
                        val times =
                            SportsRows.stopsNear(top, on)
                                .mapNotNull { s ->
                                    SportsTripPlanner.onFrom(context, bike, top, s.at, dest)?.let { m ->
                                        s.key to (SportsRows.thereS(m, bike) to m)
                                    }
                                }
                                .toMap()
                        if (times.isEmpty()) null else SportsRows.TopPlan(top, on, times) to r.journeysList
                    }
                }
                .awaitAll()
                .filterNotNull()
        }
        if (got.isEmpty()) null else Offer.There(got.map { it.first }, got.map { it.second })
    }

private fun ref(at: LngLat, name: String?): PlaceRef =
    PlaceRef.newBuilder()
        .setPos(app.omniroute.santiago.kante.coord(at.lat, at.lon))
        .apply { name?.let { setName(it) } }
        .build()

private fun Coord.ll() = LngLat(lon, lat)

/** Kante's journeys as the rows read them. */
internal object SportsConnRead {
    private val CABLE = setOf(Mode.MODE_FUNICULAR, Mode.MODE_CABLEWAY, Mode.MODE_LIFT)

    fun parts(j: Journey): List<SportsTrips.Part> =
        j.legsList.map { l ->
            if (l.hasWalk()) SportsTrips.Part(walk = true, seconds = l.walk.durationS.toDouble())
            else {
                val q = l.ride.to.quay
                SportsTrips.Part(
                    walk = false,
                    cable = l.ride.line.mode in CABLE,
                    toName = q.stationName.ifBlank { q.label },
                    toAt = if (q.hasPos()) q.pos.ll() else null,
                    seconds = (l.ride.to.arr.toLong() - l.ride.from.dep.toLong()).toDouble(),
                )
            }
        }

    fun conn(j: Journey, index: Int, walkOnly: Boolean): SportsRows.Conn {
        val last = j.legsList.lastOrNull { it.hasRide() }?.ride?.to
        val stop =
            last
                ?.quay
                ?.takeIf { it.hasPos() }
                ?.let { q ->
                    val at = q.pos.ll()
                    SportsRows.Stop(q.stationName.ifBlank { q.label }, at, "${q.pos.latE7},${q.pos.lonE7}")
                }
        val sound =
            j.legsList.none { it.hasRide() && it.ride.cancelled } &&
                j.alertsList.none {
                    it.kind == AlertKind.ALERT_KIND_MISSED_CONNECTION || it.kind == AlertKind.ALERT_KIND_CANCELLED
                }
        val end = if (last != null && last.hasArr()) last.arr * 1000L else j.arr * 1000L
        return SportsRows.Conn(index, j.dep * 1000L, j.arr * 1000L, end, sound, parts(j), stop, walkOnly)
    }

    fun conns(r: PlanResponse): List<SportsRows.Conn> =
        r.journeysList.mapIndexed { i, j -> conn(j, i, false) } +
            if (r.hasWalkOnly() && r.walkOnly.legsCount > 0) listOf(conn(r.walkOnly, -1, true)) else emptyList()
}

/**
 * The row above the journeys (matching web `.kj .obcard.ski-down` / `.mtb-down`): real skier/bike glyph, lines,
 * arrival.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun SportsConnectionRow(
    bike: Boolean,
    title: String,
    before: String?,
    journey: Journey,
    arriveMs: Long,
    modifier: Modifier,
    after: String? = null,
    onClick: () -> Unit,
) {
    val palette = rememberSportsPalette()
    val bigText = LocalDensity.current.fontScale >= 1.35f
    Surface(
        modifier = modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 4.dp),
        shape = RoundedCornerShape(16.dp),
        color = palette.cardBg,
    ) {
        Row(
            modifier =
                Modifier.fillMaxWidth()
                    .defaultMinSize(minHeight = 56.dp)
                    .clickable(role = Role.Button, onClick = onClick)
                    .padding(horizontal = 16.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Box(
                modifier = Modifier.size(36.dp).background(palette.tonal, CircleShape),
                contentAlignment = Alignment.Center,
            ) {
                SportsGlyphIcon(
                    path = if (bike) SportsGlyphs.BikeMark else SportsGlyphs.SkiMark,
                    tint = palette.barText,
                    modifier = Modifier.size(20.dp),
                    stroke = 2f,
                )
            }
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(
                    text = title,
                    fontSize = 16.sp,
                    lineHeight = 20.sp,
                    fontWeight = FontWeight.Bold,
                    color = palette.barText,
                    maxLines = if (bigText) 2 else 1,
                    overflow = TextOverflow.Ellipsis,
                )
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                    verticalArrangement = Arrangement.spacedBy(3.dp),
                    itemVerticalAlignment = Alignment.CenterVertically,
                ) {
                    val subStyle =
                        LocalTextStyle.current.copy(
                            fontSize = 13.5.sp,
                            lineHeight = 18.sp,
                            color = palette.barSecondary,
                            fontFeatureSettings = "tnum",
                        )
                    before?.let { Text(it, style = subStyle) }
                    val rides = journey.legsList.filter { it.hasRide() }
                    if (rides.isEmpty()) Text(tr("on foot"), style = subStyle)
                    rides.forEach { LineBadge(it.ride.line, it.ride.headsign) }
                    after?.let { Text(it, style = subStyle) }
                    Text("· " + tr("arrive") + " " + swissTime((arriveMs / 1000).toInt()), style = subStyle)
                }
            }
            SportsGlyphIcon(
                path = SportsGlyphs.Right,
                tint = palette.barSecondary,
                modifier = Modifier.size(16.dp),
                stroke = 2.1f,
                mirrorInRtl = true,
            )
        }
    }
}
