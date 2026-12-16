package app.omniroute.santiago.ui

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.DirectionsBike
import androidx.compose.material.icons.automirrored.rounded.DirectionsWalk
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.*
import app.omniroute.santiago.journeys.LineBadge
import app.omniroute.santiago.incoming.placeShareUrl
import app.omniroute.santiago.kante.*
import app.omniroute.santiago.journeys.journeyNow
import app.omniroute.santiago.journeys.swissZone
import java.time.Instant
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
import java.util.Locale
import kante.v1.*
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.withContext
import kotlin.math.roundToInt

@Composable
internal fun PlaceSheet(model: Planner, place: Place, modifier: Modifier = Modifier) {
    val saved = model.library.places.find { samePlace(it.place, place) }
    val info = place.info
    val position = String.format(Locale.ROOT, "%.6f,%.6f", place.pos.lat, place.pos.lon)
    val step = model.stack.filterIsInstance<Panel.Search>().lastOrNull()
    val context = LocalContext.current
    val stops by produceState<List<Place>>(emptyList(), place) {
        value = stopsNear(place, nearestStops(context, place.pos, 6))
    }
    val split = remember(place) { kindAndAddress(place.name, place.category, place.detail) }
    // from you when your position is current, else from where the search was made
    val here = model.fix?.takeIf { it.current }?.point
    val distance = when {
        place.kind == PlaceKind.PLACE_KIND_COORD -> null
        here != null -> metres(here, place.pos).roundToInt()
        place.hasDistM() -> place.distM
        else -> null
    }
    // ski and bike buttons (src/extensions/ski, mtb): only for the add-ons switched on, a place in their areas, and not while a
    // start or a saved place is being picked
    val ski = model.settings.addons["ski"] == true
    val bike = model.settings.addons["mtb"] == true
    val pin = remember(place.pos) { place.kind == PlaceKind.PLACE_KIND_COORD } // (still a pin when its address is found)
    val tripStart = model.origin?.takeIf { it.hasPos() }?.pos?.let { LngLat(it.lon, it.lat) }
    val you = here?.let { LngLat(it.lon, it.lat) }
    val picking = step != null
    val sports by produceState<List<PlaceAction>>(emptyList(), place.pos, pin, ski, bike, picking, tripStart, you) {
        value = if (picking || !place.hasPos() || !(ski || bike)) emptyList()
        else SportsPlaceActions.forPlace(SportsRepository.of(context), ski, bike, LngLat(place.pos.lon, place.pos.lat), pin, tripStart, you)
    }
    val photo = remember(info) { placePhoto(info.image, info.logo) }
    var photoShown by rememberSaveable(place.id, place.name) { mutableStateOf(false) }
    val minute = if (info.openingHours.isBlank()) 0L else journeyNow() / 60L
    val now = remember(minute) { Instant.ofEpochSecond(minute * 60).atZone(swissZone).toLocalDateTime() }
    val open = remember(info.openingHours, minute) { openState(info.openingHours, now) }
    val website = remember(info.website) { websiteUrl(info.website) }
    val phone = remember(info.phone) { phoneUri(info.phone) }
    Column(modifier.verticalScroll(rememberScrollState()).padding(bottom = 12.dp)) {
        TopBar(place.displayName(), { model.back() }, true) {
            ActionIcon(if (saved != null) Icons.Rounded.Star else Icons.Rounded.StarOutline,
                if (saved == null) "Save place" else "Saved", saved != null) { model.toggleFavorite(place) }
            ActionIcon(Icons.Rounded.Share, "Share") {
                placeShareUrl(place)?.let { model.send(Effect.Share(place.name, it)) }
            }
        }
        val summary = summaryLine(place.name, localizedPlaceKind(split.kind, currentTranslationSnapshot().language), info.cuisine, info.diet, info.stars,
            distance?.let(::placeDistance).orEmpty())
        val line = summary.ifBlank { if (split.address.isBlank() && open == null) position else "" }
        if (line.isNotBlank()) Muted(line, Modifier.padding(horizontal = 18.dp))
        if (open != null) OpenLine(open, Modifier.padding(horizontal = 18.dp, vertical = 2.dp))
        if (photo != null) PlacePhotoView(photo, photoShown, { photoShown = true },
            Modifier.padding(horizontal = 14.dp, vertical = 6.dp))
        Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 14.dp, vertical = 10.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Button({ model.choose(place, step?.start == true, step?.role) }) {
                Icon(Icons.Rounded.Directions, null, Modifier.size(19.dp))
                Spacer(Modifier.width(8.dp))
                Text(tr(when {
                    step?.role != null -> "Save"
                    step?.start == true -> "Start here"
                    else -> "Directions"
                }), maxLines = 1)
            }
            // (choosing a saved role's place: one button, as the role says where it goes)
            if (step?.role == null) OutlinedButton({ model.choose(place, step?.start != true) }) {
                Icon(Icons.Rounded.TripOrigin, null, Modifier.size(17.dp))
                Spacer(Modifier.width(6.dp))
                Text(tr(if (step?.start == true) "Directions" else "Start here"), maxLines = 1)
            }
            for (action in sports) OutlinedButton({
                model.push(Panel.Addon(action.addon, sportsTrip = action.request(LngLat(place.pos.lon, place.pos.lat),
                    place.name.ifBlank { "Dropped pin" })))
            }) {
                if (action.bike) Icon(Icons.AutoMirrored.Rounded.DirectionsBike, null, Modifier.size(17.dp))
                else Icon(Icons.Rounded.DownhillSkiing, null, Modifier.size(17.dp))
                Spacer(Modifier.width(6.dp))
                Text(tr(action.label), maxLines = 1)
            }
            if (phone != null) OutlinedButton({ model.send(Effect.Browse(phone)) }) {
                Icon(Icons.Rounded.Call, null, Modifier.size(17.dp))
                Spacer(Modifier.width(6.dp))
                Text(tr("Call"), maxLines = 1)
            }
            if (website != null) OutlinedButton({ model.send(Effect.Browse(website)) }) {
                Icon(Icons.Rounded.Language, null, Modifier.size(17.dp))
                Spacer(Modifier.width(6.dp))
                Text(tr("Website"), maxLines = 1)
            }
        }
        if (split.address.isNotBlank()) Entry(split.address, Icons.Rounded.Place)
        if (info.openingHours.isNotBlank()) HoursEntry(info.openingHours, open, now)
        if (phone != null) Entry(phoneText(info.phone), Icons.Rounded.Call, onClick = { model.send(Effect.Browse(phone)) })
        if (website != null) Entry(websiteHost(website), Icons.Rounded.Language,
            onClick = { model.send(Effect.Browse(website)) })
        wheelchairLabel(info.wheelchair)?.let { Entry(tr("Wheelchair"), Icons.Rounded.Accessible, tr(it)) }
        if (stops.isNotEmpty()) {
            Section("Nearby stops")
            stops.forEach { p -> PlaceRow(p, { model.show(p) }) }
        }
        if (place.hasInfo() || place.kind == PlaceKind.PLACE_KIND_POI)
            Muted(attributionLine(photo, photoShown), Modifier.padding(horizontal = 16.dp, vertical = 6.dp))
    }
}

@Composable
internal fun NearbySheet(model: Planner, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    var stations by remember { mutableStateOf<List<Place>?>(null) }
    LaunchedEffect(model.center) {
        delay(200)
        stations = nearestStops(context, model.center, 30).filter { it.withinBoardRange() }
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
    val center = model.center
    LaunchedEffect(center, attempt) {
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
    var query by remember { mutableStateOf("") }
    val stations by produceState<List<Pair<String, Place>>?>(null) {
        value = withContext(Dispatchers.Default) {
            val catalog = StationCatalog.index(context)
            catalog.byUic.entries.filter { it.value in catalog.keys }.mapNotNull { (uic, key) ->
                lookupStop(context, uic)?.let { key to it }
            }.distinctBy { it.first }
        }
    }
    val filtered = remember(stations, query, model.center) {
        val point = model.center
        val term = folded(query)
        stations?.filter { (key, stop) -> folded(stop.name + " " + key).contains(term) }
            ?.sortedWith(compareBy({ !folded(it.second.name).startsWith(term) }, { metres(it.second.pos, point) }))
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
                    distanceLabel(metres(stop.pos, model.center).roundToInt()),
                    { model.push(Panel.Station(id)) }) {
                    ActionIcon(Icons.Rounded.DepartureBoard, "Departures") { model.show(stop) }
                }
            }
        }
    }
}
