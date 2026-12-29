package app.omniroute.santiago.camera

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowForward
import androidx.compose.material.icons.outlined.ArrowUpward
import androidx.compose.material.icons.outlined.DirectionsBus
import androidx.compose.material.icons.outlined.LocationOn
import androidx.compose.material.icons.outlined.MoreHoriz
import androidx.compose.material.icons.outlined.MyLocation
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.tracking.FollowText
import app.omniroute.santiago.tracking.arrMs
import app.omniroute.santiago.tracking.depMs
import app.omniroute.santiago.ui.Sun
import app.omniroute.santiago.ui.tr
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale
import kante.v1.Coord
import kante.v1.Due
import kante.v1.DueState
import kante.v1.Mode
import kante.v1.Place
import kante.v1.Quay
import kante.v1.QuayNoun
import kante.v1.TripRequest
import kotlin.math.roundToInt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

private val clock = DateTimeFormatter.ofPattern("HH:mm").withZone(ZoneId.of("Europe/Zurich"))

private fun time(seconds: Int) = clock.format(Instant.ofEpochSecond(Integer.toUnsignedLong(seconds)))

internal fun cameraDistance(metres: Double): String =
    if (metres >= 1000) String.format(Locale.getDefault(), "%.1f km", metres / 1000)
    else metres.roundToInt().toString() + " m"

@Composable
private fun quayLabel(quay: Quay, name: String = quay.label): String {
    if (name.isBlank()) return ""
    val word =
        when (quay.noun) {
            QuayNoun.QUAY_NOUN_TRACK -> tr("Platform")
            QuayNoun.QUAY_NOUN_PIER -> tr("Pier")
            QuayNoun.QUAY_NOUN_BAY,
            QuayNoun.QUAY_NOUN_EDGE -> tr("Bay")
            else -> tr("Stop")
        }
    return "$word $name"
}

@Composable
private fun runStatus(guide: Guidance, board: DepartureBoard?, seconds: Long): Pair<String, Color> {
    val ride = guide.boarding ?: return tr("Looking for it…") to CameraMuted
    val run = board?.planned
    val schedule = if (ride.from.hasDep()) time(ride.from.dep) else ""
    if (ride.cancelled || run?.cancelled == true) return tr("Cancelled today") to CameraRed
    if (guide.unavailable || run != null && run.hasServesTo() && !run.servesTo)
        return tr("This stop or journey is no longer available.") to CameraRed
    if (guide.missed || run?.state == DueState.DUE_STATE_DEPARTED)
        return (schedule + " " + tr("· has left")) to CameraRed
    if (run == null) {
        return (if (board == null) cameraText("{1} · live times unavailable", schedule)
        else cameraText("{1} · not on the live board", schedule)) to CameraMuted
    }
    if (!run.pickup || !run.hasDep()) return tr("No boarding") to CameraRed
    val actual = time(run.dep)
    val expected = Integer.toUnsignedLong(run.dep) - seconds
    val status =
        when {
            run.state == DueState.DUE_STATE_AT_STOP -> tr("at the stop now")
            expected in 1..3_599 -> ((expected + 59L) / 60).toString() + " " + tr("min")
            else -> ""
        }
    val value = listOf(actual, status).filter { it.isNotBlank() }.joinToString(" · ")
    return value to if (run.hasDelayS() && run.delayS >= 60) Sun else CameraMuted
}

@Composable
private fun sideLine(result: StopReading, run: Due?): String? {
    val mode = result.place.modesList.firstOrNull()
    val word =
        when (mode) {
            Mode.MODE_RAIL,
            Mode.MODE_CABLEWAY -> tr("Platform")
            Mode.MODE_BOAT -> tr("Pier")
            else -> tr("Bay")
        }
    val seen = result.signEdge
    val side = result.side
    val here = side?.here
    val there = side?.opposite
    val departure = run?.takeIf { !it.cancelled && it.pickup && it.hasDep() }?.let { result.edges.departure(it) }
    if (result.evidence == StopEvidence.SIGN && side?.certain == true && departure != null && here != null) {
        if (here == departure) return tr("leaves from this side of the road")
        if (there == departure && departure.label.isNotBlank()) {
            return cameraText("{1} is across the road.", "$word " + departure.label)
        }
    }
    if (seen != null && seen.label.isNotBlank()) return cameraText("You're looking at {1}.", "$word " + seen.label)
    if (side?.certain == true && here != null && here.label.isNotBlank())
        return cameraText("You're at {1}.", "$word " + here.label)
    if (here != null && here.label.isNotBlank()) return tr("Possible match") + " · $word " + here.label
    if (side != null && here == null) return tr("Not clear from GPS")
    return null
}

@Composable
internal fun GuidancePanel(
    guide: Guidance,
    board: DepartureBoard?,
    sign: SignFrame?,
    vehicles: List<VehicleLabel>,
    fix: CameraFix?,
    heading: Float?,
    target: Coord?,
    still: Boolean,
    scanningVehicles: Boolean,
    seconds: Long,
    busy: Boolean,
    lowLight: Boolean,
    identifying: Boolean,
    contrast: Boolean,
    reduceMotion: Boolean,
    onStop: (Place) -> Unit,
    onTrip: (TripRequest) -> Unit,
    onIdentify: (Display) -> Unit,
    onNearby: () -> Unit,
    onReviewSign: ((String) -> Unit)?,
    modifier: Modifier = Modifier,
    reading: String? = null,
    onUseReading: ((String) -> Unit)? = null,
) {
    val tint = if (contrast) Color.Black else CameraPanel
    val result = sign?.result
    val ride = guide.ride
    val strongest =
        vehicles.firstOrNull { it.verdict == Verdict.YOURS }
            ?: vehicles.firstOrNull { it.verdict != Verdict.DISPLAY }
            ?: vehicles.firstOrNull()
    BoxWithConstraints(modifier.widthIn(max = 560.dp).fillMaxWidth()) {
        val verticalLimit = (maxHeight - 64.dp).coerceAtLeast(88.dp)
        Surface(
            color = tint,
            contentColor = Color.White,
            shape = RoundedCornerShape(25.dp),
            modifier = Modifier.fillMaxWidth().heightIn(max = verticalLimit),
        ) {
            Column(
                Modifier.verticalScroll(rememberScrollState()).padding(16.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                if (strongest != null) {
                    val label = strongest.names.singleOrNull()
                    val openable =
                        label != null && board?.listed(label) == true && fix?.accuracy?.let { it <= 80f } == true
                    Row(
                        Modifier.fillMaxWidth()
                            .then(
                                if (openable)
                                    Modifier.clickable(role = Role.Button) {
                                        onIdentify(label)
                                    }
                                else Modifier,
                            )
                            .heightIn(min = if (openable) 46.dp else 0.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(
                            vehicleTitle(strongest),
                            color = strongest.verdict.tint,
                            fontWeight = FontWeight.Bold,
                            style = MaterialTheme.typography.titleMedium,
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f).semantics { liveRegion = LiveRegionMode.Polite },
                        )
                        if (identifying)
                            CircularProgressIndicator(Modifier.size(20.dp), color = Sun, strokeWidth = 2.dp)
                        else if (openable) Icon(Icons.AutoMirrored.Outlined.ArrowForward, tr("Trip"))
                    }
                    HorizontalDivider(color = Color.White.copy(alpha = .21f))
                }
                when (guide.phase) {
                    CameraPhase.SCAN ->
                        if (onReviewSign != null) {
                            // Only fresh live text: a photo or a stale frame never reaches the review button.
                            val content = reading.orEmpty()
                            MainLabel(tr("Station sign"))
                            if (content.isBlank()) {
                                Hint(
                                    tr(if (busy) "Looking for it…" else "Point the camera at a sign and tap the text."),
                                )
                            } else {
                                Hint(content)
                                Button({ onReviewSign(content) }, Modifier.fillMaxWidth()) { Text(tr("Review sign")) }
                            }
                        } else {
                            ScanPrompt(
                                result,
                                sign,
                                still,
                                scanningVehicles,
                                fix,
                                busy,
                                onStop,
                                onNearby,
                                hasDisplay = strongest != null,
                            )
                            if (onUseReading != null && reading != null && strongest == null) {
                                Button({ onUseReading(reading) }, Modifier.fillMaxWidth()) { Text(tr("Use sign")) }
                            }
                        }
                    CameraPhase.BOARD ->
                        if (ride != null) {
                            val quay = ride.from.quay
                            val run = board?.planned
                            val changed = run?.changedFrom(quay) == true
                            val label = quayLabel(quay, if (run == null) quay.label else run.quayLabel)
                            val status = runStatus(guide, board, seconds)
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(12.dp),
                            ) {
                                Direction(fix, target, heading, reduceMotion)
                                Column(Modifier.weight(1f)) {
                                    Text(
                                        status.first,
                                        color = status.second,
                                        style = MaterialTheme.typography.labelLarge,
                                    )
                                    val line = run?.line?.name?.takeIf { it.isNotBlank() } ?: ride.line.name
                                    val destination = run?.headsign?.takeIf { it.isNotBlank() } ?: ride.headsign
                                    MainLabel(line + " → " + destination)
                                    Row(
                                        Modifier.clickable(role = Role.Button) { onStop(quay.place()) }
                                            .padding(vertical = 3.dp),
                                    ) {
                                        Text(
                                            listOf(quay.stationName, label)
                                                .filter { it.isNotBlank() }
                                                .joinToString(" · "),
                                            color = if (changed) Sun else Color.White,
                                            fontWeight = FontWeight.SemiBold,
                                            maxLines = 2,
                                            overflow = TextOverflow.Ellipsis,
                                            style = MaterialTheme.typography.bodyMedium,
                                        )
                                    }
                                }
                                IconButton({ onTrip(ride.request()) }, modifier = Modifier.size(44.dp)) {
                                    Icon(Icons.Outlined.DirectionsBus, tr("Trip"), tint = Sun)
                                }
                            }
                            val available = run?.takeIf {
                                !guide.cannotBoard &&
                                    !it.cancelled &&
                                    it.pickup &&
                                    it.hasDep() &&
                                    (!it.hasServesTo() || it.servesTo) &&
                                    it.state != DueState.DUE_STATE_DEPARTED
                            }
                            if (guide.walkUnavailable) Hint(tr("Walking directions unavailable"), Sun)
                            if (available != null && changed && label.isNotEmpty())
                                Hint(tr("· leaves from {1} today").replace("{1}", label), Sun)
                            if (result?.evidence == StopEvidence.CONFLICT)
                                Hint(tr("Check location") + " · " + result.place.name, Sun)
                            else if (result != null && result.place.id == quay.stationId) {
                                sideLine(result, available)?.let { Hint(it) }
                            } else if (
                                result?.evidence == StopEvidence.SIGN &&
                                    !guide.cannotBoard &&
                                    (run == null || available != null)
                            ) {
                                Hint(
                                    cameraText(
                                        "Your {1} leaves from {2}, not from this stop.",
                                        ride.line.name,
                                        quay.stationName,
                                    ),
                                    Sun,
                                )
                            }
                        } else Hint(tr("Looking for it…"))
                    CameraPhase.RIDE ->
                        if (ride != null) {
                            Row(
                                Modifier.fillMaxWidth().clickable(role = Role.Button) { onTrip(ride.request()) },
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Column(Modifier.weight(1f)) {
                                    if (guide.unavailable) {
                                        Hint(tr("This stop or journey is no longer available."), CameraRed)
                                        MainLabel(
                                            listOf(ride.line.name, ride.headsign)
                                                .filter { it.isNotBlank() }
                                                .joinToString(" · "),
                                        )
                                    } else {
                                        Hint(cameraText("On board · get off at {1}", guide.destination), Sun)
                                        val arrival = guide.exit?.arrMs()?.let(FollowText::clock).orEmpty()
                                        MainLabel(
                                            listOf(
                                                    ride.line.name,
                                                    arrival,
                                                    guide.remaining.toString() +
                                                        " " +
                                                        tr(if (guide.remaining == 1) "stop" else "stops"),
                                                )
                                                .filter { it.isNotBlank() }
                                                .joinToString(" · "),
                                        )
                                        guide.next?.let { next ->
                                            val at = (next.arrMs() ?: next.depMs())?.let(FollowText::clock)
                                            Hint(
                                                if (at == null) tr("Next stop") + " · " + next.quay.stationName
                                                else cameraText("Next stop: {1} · {2}", next.quay.stationName, at),
                                            )
                                        }
                                        if (guide.through)
                                            Hint(tr("Stay on board") + " · " + ride.to.quay.stationName, Sun)
                                    }
                                }
                                Icon(Icons.AutoMirrored.Outlined.ArrowForward, tr("Trip"), tint = Sun)
                            }
                            if (!guide.followingGps) Hint(tr("Estimated from the live timetable (no GPS)"))
                        }
                    CameraPhase.WALK ->
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(12.dp),
                        ) {
                            Direction(fix, target, heading, reduceMotion)
                            Column(Modifier.weight(1f)) {
                                Hint(
                                    if (guide.walkUnavailable) tr("Walking directions unavailable") else tr("Walk"),
                                    Sun,
                                )
                                MainLabel(guide.destination.ifBlank { tr("Your destination") })
                            }
                        }
                    CameraPhase.ARRIVED -> {
                        MainLabel(tr("You're there"))
                        if (guide.destination.isNotBlank()) Hint(guide.destination, CameraGreen)
                    }
                }
                if (guide.scanning && lowLight && !still) Hint(tr("Low light · hold steady"), Sun)
            }
        }
    }
}

@Composable
private fun ScanPrompt(
    result: StopReading?,
    sign: SignFrame?,
    still: Boolean,
    scanningVehicles: Boolean,
    fix: CameraFix?,
    busy: Boolean,
    onStop: (Place) -> Unit,
    onNearby: () -> Unit,
    hasDisplay: Boolean,
) {
    if (scanningVehicles && hasDisplay && result == null) return
    if (result == null) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
            if (busy) CircularProgressIndicator(Modifier.size(26.dp), color = Sun, strokeWidth = 3.dp)
            else
                Icon(
                    if (scanningVehicles) Icons.Outlined.DirectionsBus else Icons.Outlined.LocationOn,
                    null,
                    Modifier.size(26.dp),
                    tint = Sun,
                )
            Column(Modifier.weight(1f)) {
                MainLabel(
                    tr(
                        when {
                            busy -> "Looking for it…"
                            scanningVehicles -> "Reading the display…"
                            (still || sign?.focused == true) && sign?.text.isNullOrBlank() ->
                                "No text found there. Move closer to the sign."
                            else -> "Scan for stops"
                        },
                    ),
                )
                if (sign?.text?.isNotBlank() == true) Hint("“" + sign.text + "”")
                else if (!busy)
                    Hint(
                        tr(
                            when {
                                scanningVehicles && fix == null -> "Waiting for a precise location…"
                                scanningVehicles -> "Point at the vehicle display."
                                still -> "Tap the stop name to read it."
                                fix == null -> "You can scan a stop sign without GPS. Tap the stop name."
                                else -> "Point the camera at a stop sign and tap the name."
                            },
                        ),
                    )
            }
        }
        return
    }
    val place = result.place
    val color =
        when (result.evidence) {
            StopEvidence.SIGN -> CameraGreen
            StopEvidence.CONFLICT -> Sun
            else -> CameraMuted
        }
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Column(Modifier.weight(1f).clickable(role = Role.Button) { onStop(place) }) {
            val label =
                tr(
                    when (result.evidence) {
                        StopEvidence.SIGN -> "Recognised"
                        StopEvidence.NEARBY -> "Nearby"
                        StopEvidence.UNCERTAIN -> "Possible match"
                        StopEvidence.CONFLICT -> "Check location"
                    },
                ) + if (place.hasDistM()) " · " + cameraDistance(place.distM.toDouble()) else ""
            Hint(label, color)
            MainLabel(place.name)
            when {
                result.evidence == StopEvidence.CONFLICT ->
                    Hint(
                        cameraText(
                            "Sign and location disagree: the sign says “{1}”, {2} km from your GPS position.",
                            place.name,
                            String.format(
                                androidx.compose.ui.platform.LocalConfiguration.current.locales[0],
                                "%.1f",
                                place.distM / 1000f,
                            ),
                        ),
                        Sun,
                    )
                result.evidence == StopEvidence.SIGN -> sideLine(result, null)?.let { Hint(it) }
                result.visuallySimilar -> Hint(tr("Similar to its photos"))
                sign?.text?.isNotBlank() == true -> Hint("“" + sign.text + "”")
                else -> Hint(tr("Point the camera at a stop sign and tap the name."))
            }
        }
        if (result.alternatives.isNotEmpty()) {
            IconButton(onNearby) { Icon(Icons.Outlined.MoreHoriz, tr("Nearby")) }
        }
        IconButton({ onStop(place) }, Modifier.background(Sun, CircleShape)) {
            Icon(Icons.AutoMirrored.Outlined.ArrowForward, tr("Departures"), tint = CameraNight)
        }
    }
    result.credit?.let { ReferenceCredit(it) }
}

@Composable
private fun ReferenceCredit(credit: PhotoCredit) {
    val context = LocalContext.current
    val uri = LocalUriHandler.current
    val source = credit.source
    val local = credit.localThumbnail
    // Only open a remote reference on an explicit tap. Packaged, licensed thumbnails work offline.
    val thumbnail by
        produceState<Bitmap?>(null, local) {
            value = null
            if (local != null)
                value =
                    withContext(Dispatchers.IO) {
                        runCatching { context.assets.open(local).use { BitmapFactory.decodeStream(it) } }.getOrNull()
                    }
        }
    val bitmap = thumbnail
    val open =
        if (source != null)
            Modifier.clickable(role = Role.Button) {
                runCatching { uri.openUri(source) }
            }
        else Modifier
    Row(
        Modifier.fillMaxWidth().then(open).heightIn(min = 46.dp),
        horizontalArrangement = Arrangement.spacedBy(10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (bitmap != null) {
            Image(
                bitmap.asImageBitmap(),
                tr("Reference photo"),
                Modifier.size(56.dp, 42.dp).clip(RoundedCornerShape(7.dp)),
                contentScale = ContentScale.Crop,
            )
        }
        Text(
            listOf(tr("Reference photo"), credit.author, credit.licence).filter { it.isNotBlank() }.joinToString(" · "),
            Modifier.weight(1f),
            color = CameraMuted,
            style = MaterialTheme.typography.labelSmall,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
        )
        if (source != null)
            Icon(
                Icons.AutoMirrored.Outlined.ArrowForward,
                tr("Open"),
                tint = CameraMuted,
                modifier = Modifier.size(16.dp),
            )
    }
}

@Composable
private fun MainLabel(text: String) {
    Text(
        text,
        style = MaterialTheme.typography.titleLarge,
        fontWeight = FontWeight.Bold,
        color = Color.White,
        maxLines = 2,
        overflow = TextOverflow.Ellipsis,
    )
}

@Composable
private fun Hint(text: String, tint: Color = CameraMuted) {
    Text(
        text,
        style = MaterialTheme.typography.bodyMedium,
        color = tint,
        maxLines = 3,
        overflow = TextOverflow.Ellipsis,
    )
}

@Composable
private fun Direction(fix: CameraFix?, target: Coord?, heading: Float?, reduceMotion: Boolean) {
    val arrow = fix?.arrow(target, heading)
    val distance = if (fix != null && target != null) fix.position.offset(target).metres else null
    if (distance == null) return
    Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Box(
            Modifier.size(50.dp).background(if (arrow == null) Color.White.copy(alpha = .16f) else Sun, CircleShape),
            contentAlignment = Alignment.Center,
        ) {
            if (arrow == null) {
                Icon(Icons.Outlined.MyLocation, tr("Approximate position"), tint = CameraMuted)
            } else {
                val angle = if (reduceMotion) (arrow / 45f).roundToInt() * 45f else arrow
                val description =
                    tr(
                        when {
                            arrow < -135 || arrow > 135 -> "Behind you"
                            arrow < -25 -> "To your left"
                            arrow > 25 -> "To your right"
                            else -> "Straight ahead"
                        },
                    )
                Icon(Icons.Outlined.ArrowUpward, description, Modifier.size(34.dp).rotate(angle), tint = CameraNight)
            }
        }
        Text(
            cameraDistance(distance),
            color = Color.White,
            style = MaterialTheme.typography.labelLarge,
            fontWeight = FontWeight.Bold,
        )
    }
}
