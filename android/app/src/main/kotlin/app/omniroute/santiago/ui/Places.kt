package app.omniroute.santiago.ui

import android.net.Uri
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.DirectionsWalk
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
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
import app.omniroute.santiago.map.lookupStop
import app.omniroute.santiago.map.nearestStops
import app.omniroute.santiago.search.*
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
        value = nearestStops(context, place.pos, 4).filter { !it.hasDistM() || it.distM < 2000 }
    }
    Column(modifier.verticalScroll(rememberScrollState()).padding(bottom = 12.dp)) {
        TopBar(place.name, { model.back() }, true) {
            ActionIcon(if (saved != null) Icons.Rounded.Star else Icons.Rounded.StarOutline,
                if (saved == null) "Save place" else "Saved", saved != null) { model.toggleFavorite(place) }
            ActionIcon(Icons.Rounded.Share, "Share") {
                placeShareUrl(place)?.let { model.send(Effect.Share(place.name, it)) }
            }
        }
        val detail = listOf(place.detail, info.cuisine, info.diet, info.stars.takeIf(String::isNotBlank)?.let { "$it ★" }.orEmpty())
            .filter { it.isNotBlank() && it != place.name }.distinct().joinToString(" · ")
        Muted(detail.ifBlank { position }, Modifier.padding(horizontal = 18.dp))
        Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 14.dp, vertical = 10.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Button({ model.choose(place, step?.start == true, step?.role) }) {
                Icon(Icons.Rounded.Directions, null, Modifier.size(19.dp))
                Spacer(Modifier.width(8.dp))
                Text(tr(when {
                    step?.role != null -> "Save"
                    step?.start == true -> "Start here"
                    else -> "Directions"
                }))
            }
            OutlinedButton({ model.choose(place, step?.start != true) }) {
                Text(tr(if (step?.start == true) "Directions" else "Start here"))
            }
            if (info.website.startsWith("https://") || info.website.startsWith("http://")) {
                OutlinedButton({ model.send(Effect.Browse(info.website)) }) { Text(tr("Website")) }
            }
            if (info.phone.isNotBlank()) OutlinedButton({
                model.send(Effect.Browse("tel:" + Uri.encode(info.phone)))
            }) { Text(tr("Call")) }
        }
        if (info.openingHours.isNotBlank()) Entry(tr("Opening hours"), Icons.Rounded.Schedule, info.openingHours)
        if (info.wheelchair.isNotBlank()) Entry(tr("Wheelchair"), Icons.Rounded.Accessible, tr(when (info.wheelchair) {
            "yes" -> "Accessible"
            "limited" -> "Limited access"
            "no" -> "Not accessible"
            else -> "Unknown"
        }))
        if (stops.isNotEmpty()) {
            Section("Nearby stops")
            stops.forEach { p -> PlaceRow(p, { model.show(p) }) }
        }
        if (place.hasInfo()) Muted("© OpenStreetMap", Modifier.padding(horizontal = 16.dp, vertical = 6.dp))
    }
}

@Composable
internal fun NearbySheet(model: Planner, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    var stations by remember { mutableStateOf<List<Place>?>(null) }
    LaunchedEffect(model.center) {
        delay(200)
        stations = nearestStops(context, model.center, 30)
    }
    Column(modifier) {
        TopBar(tr("Nearby departures"), { model.back() }, true) {
            ActionIcon(Icons.Rounded.MyLocation, "Your location") { model.locate(Locate.Nearby) }
            ActionIcon(Icons.Rounded.Search, "Search stops") { model.search(false) }
        }
        when {
            stations == null -> Pending("Finding stops…")
            stations!!.isEmpty() -> Notice("No stops found", "Search places") { model.search(false) }
            else -> LazyColumn {
                items(stations.orEmpty()) { station ->
                    PlaceRow(station, { model.show(station) }, { model.show(station) })
                }
            }
        }
    }
}

internal fun vehicleAround(at: Coord): BBox = BBox.newBuilder()
    .setSouthWest(coord(at.lat - .0095, at.lon - .014))
    .setNorthEast(coord(at.lat + .0095, at.lon + .014)).build()

internal fun nearbyVehicles(data: List<Vehicle>, center: Coord): List<Pair<Vehicle, Int>> = data.mapNotNull {
    val point = if (it.hasPoint()) it.point else if (it.hasFrom() && it.hasTo()) {
        val progress = it.frac.coerceIn(0f, 1f)
        coord(it.from.lat + (it.to.lat - it.from.lat) * progress, it.from.lon + (it.to.lon - it.from.lon) * progress)
    } else return@mapNotNull null
    val distance = metres(center, point)
    if (!distance.isFinite() || distance > 1200) return@mapNotNull null
    it to distance.roundToInt()
}.sortedBy { it.second }.take(50)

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
    val vehicles = data.orEmpty().filter { (v, _) ->
        folded(v.line.name + " " + v.headsign + " " + v.nextStop).contains(folded(filter))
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
        else if (vehicles.isEmpty()) Notice("No vehicles found nearby. Move the map or use your location.")
        else LazyColumn(Modifier.fillMaxWidth()) {
            item { Section("Vehicles near the map centre") }
            items(vehicles) { (vehicle, distance) ->
                Row(Modifier.fillMaxWidth().clickable {
                    val ref = OnboardRef.newBuilder().setTripId(vehicle.tripId).setServiceDate(vehicle.serviceDate)
                        .setNextSeq(vehicle.nextSeq).build()
                    model.fromRide(ref, vehicle.line.name + " · " + vehicle.headsign)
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
