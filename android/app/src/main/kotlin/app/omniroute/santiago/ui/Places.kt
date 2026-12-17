package app.omniroute.santiago.ui

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.DirectionsBike
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.*
import app.omniroute.santiago.community.CommunityEngine
import app.omniroute.santiago.incoming.placeShareUrl
import app.omniroute.santiago.journeys.LineBadge
import app.omniroute.santiago.journeys.journeyNow
import app.omniroute.santiago.journeys.swissZone
import app.omniroute.santiago.kante.*
import app.omniroute.santiago.map.lookupStop
import app.omniroute.santiago.map.nearestStops
import app.omniroute.santiago.places.*
import app.omniroute.santiago.search.*
import app.omniroute.santiago.sports.LngLat
import app.omniroute.santiago.sports.PlaceAction
import app.omniroute.santiago.sports.SportsPlaceActions
import app.omniroute.santiago.sports.SportsRepository
import app.omniroute.santiago.stations.StationCatalog
import app.omniroute.santiago.storage.*
import java.io.IOException
import java.time.Instant
import java.time.LocalDateTime
import java.util.Locale
import kante.v1.*
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.isActive
import kotlinx.coroutines.withContext
import kotlin.math.roundToInt

/**
 * Isolated minute-quantized opening hours state so the 15-second `journeyNow()` ticker never
 * recomposes the entire place sheet — and skips the clock entirely for blank or `24/7` hours.
 */
@Composable
private fun rememberLiveOpenState(openingHours: String): Pair<OpenState?, LocalDateTime> {
    if (openingHours.isBlank()) return null to remember { swissNow() }
    if (isAlwaysOpen247(openingHours)) {
        val always = remember { OpenState(open = true, always = true) }
        val now = remember { swissNow() }
        return always to now
    }
    val minute = journeyNow() / 60L
    val now = remember(minute) { Instant.ofEpochSecond(minute * 60).atZone(swissZone).toLocalDateTime() }
    val state = remember(openingHours, minute) { openState(openingHours, now) }
    return state to now
}

@Composable
internal fun PlaceSheet(model: Planner, place: Place, modifier: Modifier = Modifier) {
    if (isBundledMapPlace(place)) {
        BundledMapPlaceSheet(model, place, modifier)
    } else {
        GeneralPlaceSheet(model, place, modifier)
    }
}

/**
 * Fast-path sheet for bundled map places (`pl:<group>:<lon>:<lat>` — public toilets, drinking water,
 * pharmacies, etc.), restoring the web's `.pl-body` popup design (`src/app/map-places.ts` `openPlace()`).
 *
 * Renders on Frame 0 from the lock-free `PlaceStore` cache when warm, or immediately from the tapped
 * `Place` pin when cold (enriching off-thread on `Dispatchers.IO`), with zero GPS recomposition churn
 * and without loading `platforms-*.bin` or `events.json`.
 */
@Composable
private fun BundledMapPlaceSheet(model: Planner, place: Place, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    val appContext = remember(context) { context.applicationContext }
    val store = remember(appContext) { CommunityEngine.of(appContext).places }

    // Frame-0 synchronous lookup: zero I/O if tile is cached; instant pin preview if cold.
    var popup by remember(place.id, place.name, place.detail) {
        mutableStateOf(cachedMapPlacePopup(store, place) ?: mapPlacePopupFromPin(place))
    }
    LaunchedEffect(place.id, store) {
        if (!popup.enriched) {
            popup = withContext(Dispatchers.IO) { loadMapPlacePopup(store, place) }
        }
    }

    val saved by remember(place.id, place.pos) {
        derivedStateOf { model.library.places.any { samePlace(it.place, place) } }
    }
    val step by remember {
        derivedStateOf { model.stack.lastOrNull { it is Panel.Search } as? Panel.Search }
    }
    val ski = model.settings.addons["ski"] == true
    val bike = model.settings.addons["mtb"] == true
    val tripStart = model.origin?.takeIf { it.hasPos() }?.pos?.let { LngLat(it.lon, it.lat) }
    val picking = step != null
    // Bundled places are never dropped pins, so `you` is unused in SportsPlaceActions and must NOT trigger GPS re-runs.
    val sports by produceState<List<PlaceAction>>(emptyList(), place.pos, ski, bike, picking, tripStart) {
        value = if (picking || !place.hasPos() || !(ski || bike)) emptyList()
        else SportsPlaceActions.forPlace(
            SportsRepository.of(appContext), ski, bike, LngLat(place.pos.lon, place.pos.lat),
            pin = false, tripStart = tripStart, you = null,
        )
    }
    val shareUrl = remember(place.id, place.name, place.pos) { placeShareUrl(place) }
    val primaryLabel = when {
        step?.role != null -> "Save"
        step?.start == true -> "Start here"
        else -> "Directions"
    }
    val secondaryStartLabel = if (step?.start == true) "Directions" else "Start here"

    MapPlacePopupContent(
        popup = popup,
        saved = saved,
        primaryLabel = primaryLabel,
        showSecondaryStart = step?.role == null,
        secondaryStartLabel = secondaryStartLabel,
        sports = sports,
        onClose = { model.back() },
        onToggleSave = { model.toggleFavorite(place) },
        onShare = shareUrl?.let { url -> { model.send(Effect.Share(place.name, url)) } },
        onPrimaryAction = { model.choose(place, step?.start == true, step?.role) },
        onSecondaryStart = { model.choose(place, step?.start != true) },
        onSportAction = { action ->
            model.push(
                Panel.Addon(
                    action.addon,
                    sportsTrip = action.request(
                        LngLat(place.pos.lon, place.pos.lat),
                        place.name.ifBlank { popup.title },
                    ),
                ),
            )
        },
        onOpenUri = { uri -> model.send(Effect.Browse(uri)) },
        openStateForHours = { raw -> rememberLiveOpenState(raw) },
        modifier = modifier,
    )
}

/**
 * General place card (`src/app/place-sheet.ts` `.ps-*`): search POIs, addresses, dropped pins.
 * Isolates GPS distance and opening-hours clock ticks so neither triggers whole-sheet recompositions.
 */
@Composable
private fun GeneralPlaceSheet(model: Planner, place: Place, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    val appContext = remember(context) { context.applicationContext }
    val info = place.info
    val saved by remember(place.id, place.pos) {
        derivedStateOf { model.library.places.any { samePlace(it.place, place) } }
    }
    val step by remember {
        derivedStateOf { model.stack.lastOrNull { it is Panel.Search } as? Panel.Search }
    }
    val position = remember(place.pos) {
        String.format(Locale.ROOT, "%.6f,%.6f", place.pos.lat, place.pos.lon)
    }
    val split = remember(place.name, place.category, place.detail) {
        kindAndAddress(place.name, place.category, place.detail)
    }
    val stops by produceState<List<Place>>(emptyList(), place.id, place.pos) {
        value = stopsNear(place, nearestStops(appContext, place.pos, 6))
    }
    // Quantize distance to its formatted string so GPS jitter (<10 m) never recomposes the card.
    val formattedDistance by remember(place.kind, place.pos, place.hasDistM(), place.distM) {
        derivedStateOf {
            val here = model.fix?.takeIf { it.current }?.point
            val metresValue = when {
                place.kind == PlaceKind.PLACE_KIND_COORD -> null
                here != null -> metres(here, place.pos).roundToInt()
                place.hasDistM() -> place.distM
                else -> null
            }
            metresValue?.let(::placeDistance).orEmpty()
        }
    }

    val ski = model.settings.addons["ski"] == true
    val bike = model.settings.addons["mtb"] == true
    val pin = remember(place.pos) { place.kind == PlaceKind.PLACE_KIND_COORD }
    val tripStart = model.origin?.takeIf { it.hasPos() }?.pos?.let { LngLat(it.lon, it.lat) }
    // Only dropped pins consult live user position in SportsPlaceActions; non-pins never re-query on GPS ticks.
    val pinYou = if (pin) model.fix?.takeIf { it.current }?.point?.let { LngLat(it.lon, it.lat) } else null
    val picking = step != null
    val sports by produceState<List<PlaceAction>>(emptyList(), place.pos, pin, ski, bike, picking, tripStart, pinYou) {
        value = if (picking || !place.hasPos() || !(ski || bike)) emptyList()
        else SportsPlaceActions.forPlace(
            SportsRepository.of(appContext), ski, bike, LngLat(place.pos.lon, place.pos.lat), pin, tripStart, pinYou,
        )
    }
    val photo = remember(info.image, info.logo) { placePhoto(info.image, info.logo) }
    var photoShown by rememberSaveable(place.id, place.name) { mutableStateOf(false) }
    val website = remember(info.website) { websiteUrl(info.website) }
    val phone = remember(info.phone) { phoneUri(info.phone) }
    val shareUrl = remember(place.id, place.name, place.pos) { placeShareUrl(place) }
    val hasOpeningHours = info.openingHours.isNotBlank()
    val (open, now) = rememberLiveOpenState(info.openingHours)
    val closeDesc = tr("Close")
    val saveDesc = tr(if (saved) "Saved" else "Save place")

    Column(modifier.verticalScroll(rememberScrollState()).padding(bottom = 14.dp)) {
        // .ps-card-head: 22sp bold title + compact tonal close button
        Row(
            modifier = Modifier.fillMaxWidth().padding(start = 16.dp, end = 8.dp, top = 4.dp, bottom = 2.dp),
            verticalAlignment = Alignment.Top,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Column(Modifier.weight(1f).padding(top = 4.dp), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                val title = place.displayName()
                Text(
                    text = title,
                    style = MaterialTheme.typography.titleLarge.copy(
                        fontSize = 22.sp,
                        lineHeight = 28.sp,
                        fontWeight = FontWeight.Bold,
                    ),
                    maxLines = 3,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.semantics { heading() },
                )
                val summary = summaryLine(
                    title,
                    localizedPlaceKind(split.kind, currentTranslationSnapshot().language),
                    info.cuisine,
                    info.diet,
                    info.stars,
                    formattedDistance,
                )
                val line = summary.ifBlank { if (split.address.isBlank() && open == null) position else "" }
                if (line.isNotBlank()) Muted(line)
                if (open != null) OpenLine(open)
            }
            Box(
                modifier = Modifier.size(44.dp).clickable(role = Role.Button) { model.back() }
                    .semantics { contentDescription = closeDesc },
                contentAlignment = Alignment.Center,
            ) {
                Box(
                    modifier = Modifier.size(36.dp).clip(CircleShape).background(MaterialTheme.colorScheme.surfaceVariant),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(Icons.Rounded.Close, contentDescription = null, modifier = Modifier.size(18.dp))
                }
            }
        }

        // .ps-photos (privacy-preserving: opt-in button before any third-party fetch)
        if (photo != null) {
            PlacePhotoView(
                photo = photo,
                shown = photoShown,
                onShow = { photoShown = true },
                modifier = Modifier.padding(horizontal = 16.dp, vertical = 6.dp),
            )
        }

        // .ps-actions horizontal pill strip
        val pillShape = RoundedCornerShape(18.dp)
        val tonalColors = ButtonDefaults.filledTonalButtonColors(
            containerColor = MaterialTheme.colorScheme.surfaceVariant,
            contentColor = MaterialTheme.colorScheme.primary,
        )
        Row(
            modifier = Modifier.fillMaxWidth().horizontalScroll(rememberScrollState())
                .padding(horizontal = 16.dp, vertical = 10.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Button(
                onClick = { model.choose(place, step?.start == true, step?.role) },
                shape = pillShape,
                modifier = Modifier.heightIn(min = 40.dp),
            ) {
                Icon(Icons.Rounded.Directions, contentDescription = null, modifier = Modifier.size(18.dp))
                Spacer(Modifier.width(6.dp))
                Text(
                    tr(when {
                        step?.role != null -> "Save"
                        step?.start == true -> "Start here"
                        else -> "Directions"
                    }),
                    maxLines = 1,
                )
            }
            if (step?.role == null) {
                FilledTonalButton(
                    onClick = { model.choose(place, step?.start != true) },
                    shape = pillShape,
                    colors = tonalColors,
                    modifier = Modifier.heightIn(min = 40.dp),
                ) {
                    Icon(Icons.Rounded.TripOrigin, contentDescription = null, modifier = Modifier.size(17.dp))
                    Spacer(Modifier.width(6.dp))
                    Text(tr(if (step?.start == true) "Directions" else "Start here"), maxLines = 1)
                }
            }
            FilledTonalButton(
                onClick = { model.toggleFavorite(place) },
                shape = pillShape,
                colors = tonalColors,
                modifier = Modifier.heightIn(min = 40.dp),
            ) {
                Icon(
                    imageVector = if (saved) Icons.Rounded.Star else Icons.Rounded.StarOutline,
                    contentDescription = saveDesc,
                    modifier = Modifier.size(18.dp),
                    tint = if (saved) Sun else MaterialTheme.colorScheme.primary,
                )
                Spacer(Modifier.width(6.dp))
                Text(tr(if (saved) "Saved" else "Save"), maxLines = 1)
            }
            if (shareUrl != null) {
                FilledTonalButton(
                    onClick = { model.send(Effect.Share(place.name, shareUrl)) },
                    shape = pillShape,
                    colors = tonalColors,
                    modifier = Modifier.heightIn(min = 40.dp),
                ) {
                    Icon(Icons.Rounded.Share, contentDescription = null, modifier = Modifier.size(17.dp))
                    Spacer(Modifier.width(6.dp))
                    Text(tr("Share"), maxLines = 1)
                }
            }
            for (action in sports) {
                FilledTonalButton(
                    onClick = {
                        model.push(
                            Panel.Addon(
                                action.addon,
                                sportsTrip = action.request(
                                    LngLat(place.pos.lon, place.pos.lat),
                                    place.name.ifBlank { "Dropped pin" },
                                ),
                            ),
                        )
                    },
                    shape = pillShape,
                    colors = tonalColors,
                    modifier = Modifier.heightIn(min = 40.dp),
                ) {
                    Icon(
                        imageVector = if (action.bike) Icons.AutoMirrored.Rounded.DirectionsBike else Icons.Rounded.DownhillSkiing,
                        contentDescription = null,
                        modifier = Modifier.size(17.dp),
                    )
                    Spacer(Modifier.width(6.dp))
                    Text(tr(action.label), maxLines = 1)
                }
            }
            if (phone != null) {
                FilledTonalButton(
                    onClick = { model.send(Effect.Browse(phone)) },
                    shape = pillShape,
                    colors = tonalColors,
                    modifier = Modifier.heightIn(min = 40.dp),
                ) {
                    Icon(Icons.Rounded.Call, contentDescription = null, modifier = Modifier.size(17.dp))
                    Spacer(Modifier.width(6.dp))
                    Text(tr("Call"), maxLines = 1)
                }
            }
            if (website != null) {
                FilledTonalButton(
                    onClick = { model.send(Effect.Browse(website)) },
                    shape = pillShape,
                    colors = tonalColors,
                    modifier = Modifier.heightIn(min = 40.dp),
                ) {
                    Icon(Icons.Rounded.Language, contentDescription = null, modifier = Modifier.size(17.dp))
                    Spacer(Modifier.width(6.dp))
                    Text(tr("Website"), maxLines = 1)
                }
            }
        }

        // .ps-info hairline-separated rows
        if (split.address.isNotBlank()) PlaceInfoRow(Icons.Rounded.Place, split.address)
        if (hasOpeningHours) HoursEntry(info.openingHours, open, now)
        if (phone != null) {
            PlaceInfoRow(
                icon = Icons.Rounded.Call,
                text = phoneText(info.phone),
                isLink = true,
                onClick = { model.send(Effect.Browse(phone)) },
            )
        }
        if (website != null) {
            PlaceInfoRow(
                icon = Icons.Rounded.Language,
                text = websiteHost(website),
                isLink = true,
                onClick = { model.send(Effect.Browse(website)) },
            )
        }
        wheelchairLabel(info.wheelchair)?.let { label ->
            PlaceInfoRow(Icons.Rounded.Accessible, tr("Wheelchair"), secondary = tr(label))
        }
        if (stops.isNotEmpty()) {
            HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant, thickness = 0.5.dp)
            Section("Nearby stops")
            stops.forEach { p -> PlaceRow(p, { model.show(p) }) }
        }
        if (place.hasInfo() || place.kind == PlaceKind.PLACE_KIND_POI) {
            Text(
                text = attributionLine(photo, photoShown),
                style = MaterialTheme.typography.bodySmall.copy(fontSize = 11.sp),
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                textAlign = TextAlign.Center,
                modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp),
            )
        }
    }
}

@Composable
internal fun NearbySheet(model: Planner, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    val appContext = remember(context) { context.applicationContext }
    var stations by remember { mutableStateOf<List<Place>?>(null) }
    LaunchedEffect(appContext) {
        snapshotFlow { model.center }.collectLatest { center ->
            delay(200)
            stations = nearestStops(appContext, center, 30).filter { it.withinBoardRange() }
        }
    }
    Column(modifier) {
        TopBar(tr("Nearby departures"), { model.back() }, true) {
            ActionIcon(Icons.Rounded.MyLocation, "Your location") { model.locate(Locate.Nearby) }
            ActionIcon(Icons.Rounded.Search, "Search stops") { model.search(false) }
        }
        val stops = stations
        when {
            stops == null || (stops.isEmpty() && model.findingBoard) -> Pending("Finding stops…")
            stops.isEmpty() -> Notice("No stops found", "Search stops") { model.search(false) }
            else -> LazyColumn {
                if (model.findingBoard) item {
                    Muted(tr("Waiting for your location"), Modifier.padding(horizontal = 18.dp))
                }
                items(stops) { station ->
                    PlaceRow(station, { model.show(station) }, { model.show(station) })
                }
            }
        }
    }
}

internal fun vehicleAround(at: Coord): BBox = BBox.newBuilder()
    .setSouthWest(coord(at.lat - .0095, at.lon - .014))
    .setNorthEast(coord(at.lat + .0095, at.lon + .014)).build()

internal fun nearbyVehicles(data: List<Vehicle>, center: Coord): List<Pair<Vehicle, Int>> =
    ridableVehicles(data, { (lat, lon) -> metres(center, coord(lat, lon)) })

@Composable
internal fun OnboardSheet(model: Planner, modifier: Modifier = Modifier) {
    var data by remember { mutableStateOf<List<Pair<Vehicle, Int>>?>(null) }
    var failed by remember { mutableStateOf(false) }
    var attempt by remember { mutableIntStateOf(0) }
    var filter by remember { mutableStateOf("") }
    LaunchedEffect(attempt) {
        snapshotFlow { model.center }.collectLatest { center ->
            delay(220)
            while (isActive) {
                try {
                    val response = model.client.vehicles(VehiclesRequest.newBuilder().setBbox(vehicleAround(center)).build())
                    data = nearbyVehicles(response.vehiclesList, center)
                    failed = false
                } catch (_: IOException) { failed = true }
                delay(12_000)
            }
        }
    }
    val term = folded(filter.trim())
    val vehicles = data.orEmpty().filter { (v, _) ->
        vehicleMatches(folded(v.line.name + " " + v.headsign + " " + v.nextStop), term)
    }
    Column(modifier) {
        TopBar(tr("Already on board?"), { model.back() }, true) {
            ActionIcon(Icons.Rounded.MyLocation, "Your location") { model.locate(Locate.Onboard) }
        }
        OutlinedTextField(filter, { filter = it.take(100) }, singleLine = true,
            label = { Text(tr("Line, direction or next stop")) },
            modifier = Modifier.fillMaxWidth().padding(horizontal = 14.dp))
        if (failed) Notice("Could not load live vehicles.", "Retry") { attempt++ }
        if (data == null && !failed) Pending("Finding vehicles…")
        else if (data == null) Unit
        else if (vehicles.isEmpty() && term.isNotEmpty() && data!!.isNotEmpty()) Notice("No results found")
        else if (vehicles.isEmpty()) Notice("No vehicles found nearby. Move the map or use your location.")
        else LazyColumn(Modifier.fillMaxWidth()) {
            item { Section("Vehicles near the map centre") }
            items(vehicles) { (vehicle, distance) ->
                Row(Modifier.fillMaxWidth().clickable {
                    val ref = OnboardRef.newBuilder().setTripId(vehicle.tripId).setServiceDate(vehicle.serviceDate)
                        .setNextSeq(vehicle.nextSeq).build()
                    model.fromRide(ref, rideLabel(vehicle.line.name, vehicle.headsign))
                }.padding(start = 14.dp, end = 4.dp, top = 7.dp, bottom = 7.dp),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    LineBadge(vehicle.line, vehicle.headsign)
                    Column(Modifier.weight(1f)) {
                        Text(vehicle.headsign, maxLines = 1, overflow = TextOverflow.Ellipsis,
                            fontWeight = FontWeight.SemiBold)
                        Muted(listOf(vehicle.nextStop, distanceLabel(distance)).filter(String::isNotBlank).joinToString(" · "),
                            lines = 1)
                    }
                    ActionIcon(Icons.Rounded.Info, "Details") { model.ride(vehicle.tripId, vehicle.serviceDate) }
                }
            }
        }
    }
}

@Composable
internal fun ModelList(model: Planner, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    val appContext = remember(context) { context.applicationContext }
    val anchor = remember { model.center }
    var query by remember { mutableStateOf("") }
    val stations by produceState<List<Pair<String, Place>>?>(null) {
        value = withContext(Dispatchers.Default) {
            val catalog = StationCatalog.index(appContext)
            catalog.byUic.entries.filter { it.value in catalog.keys }.mapNotNull { (uic, key) ->
                lookupStop(appContext, uic)?.let { key to it }
            }.distinctBy { it.first }
        }
    }
    val filtered = remember(stations, query, anchor) {
        val term = folded(query)
        stations?.filter { (key, stop) -> folded(stop.name + " " + key).contains(term) }
            ?.sortedWith(compareBy({ !folded(it.second.name).startsWith(term) }, { metres(it.second.pos, anchor) }))
    }
    Column(modifier) {
        TopBar(tr("3D stations"), { model.back() }, true)
        OutlinedTextField(query, { query = it.take(150) }, Modifier.padding(horizontal = 14.dp).fillMaxWidth(),
            leadingIcon = { Icon(Icons.Rounded.Search, null) }, placeholder = { Text(tr("Search stops")) }, singleLine = true)
        if (filtered == null) Pending("Finding stops…")
        else if (filtered.isEmpty()) Notice("No results found")
        else LazyColumn {
            items(filtered) { (id, stop) ->
                Entry(stop.name, Icons.Rounded.Apartment,
                    distanceLabel(metres(stop.pos, anchor).roundToInt()),
                    { model.push(Panel.Station(id)) }) {
                    ActionIcon(Icons.Rounded.DepartureBoard, "Departures") { model.show(stop) }
                }
            }
        }
    }
}
