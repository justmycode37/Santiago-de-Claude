package app.omniroute.santiago.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.foundation.selection.toggleable
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.isStation
import app.omniroute.santiago.search.distanceLabel
import kante.v1.Mode
import kante.v1.Place
import kante.v1.PlaceKind

/** Coordinate placeholders stay stable in saved journeys and links. Only their display text changes. */
@Composable
internal fun Place.displayName(): String {
    if (kind != PlaceKind.PLACE_KIND_COORD || id.isNotBlank()) return name
    return when (name) {
        "Your location" -> tr("Your location")
        "Dropped pin" -> tr("Dropped pin")
        "Map centre" -> tr("Map centre")
        "Start of hike" -> tr("Start of hike")
        "End of hike" -> tr("End of hike")
        else -> name
    }
}

@Composable
internal fun ActionIcon(icon: ImageVector, label: String, active: Boolean = false, action: () -> Unit) {
    IconButton(onClick = action) {
        Icon(icon, tr(label), tint = if (active) MaterialTheme.colorScheme.primary else LocalContentColor.current)
    }
}

@Composable
internal fun TopBar(
    title: String,
    back: () -> Unit,
    close: Boolean = false,
    actions: @Composable RowScope.() -> Unit = {},
) {
    Row(Modifier.fillMaxWidth().padding(horizontal = 4.dp).heightIn(min = 52.dp),
        verticalAlignment = Alignment.CenterVertically) {
        ActionIcon(if (close) Icons.Rounded.Close else Icons.AutoMirrored.Rounded.ArrowBack,
            if (close) "Close" else "Back", action = back)
        Text(title, Modifier.weight(1f).padding(end = 8.dp), style = MaterialTheme.typography.titleLarge,
            fontWeight = FontWeight.SemiBold, maxLines = 2, overflow = TextOverflow.Ellipsis)
        actions()
    }
}

@Composable
internal fun Section(name: String, actions: @Composable RowScope.() -> Unit = {}) {
    Row(Modifier.fillMaxWidth().padding(start = 20.dp, end = 12.dp, top = 16.dp, bottom = 6.dp)
        .heightIn(min = 24.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(tr(name), Modifier.weight(1f), style = MaterialTheme.typography.labelLarge,
            color = MaterialTheme.colorScheme.primary, fontWeight = FontWeight.Bold)
        actions()
    }
}

@Composable
internal fun Muted(text: String, modifier: Modifier = Modifier, lines: Int = Int.MAX_VALUE) {
    Text(text, modifier, style = MaterialTheme.typography.bodyMedium,
        color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = lines, overflow = TextOverflow.Ellipsis)
}

@Composable
internal fun Group(content: @Composable ColumnScope.() -> Unit) {
    Surface(Modifier.fillMaxWidth().padding(horizontal = 12.dp), shape = RoundedCornerShape(19.dp),
        color = MaterialTheme.colorScheme.surface) { Column(content = content) }
}

@Composable
internal fun Glyph(icon: ImageVector, color: Color = MaterialTheme.colorScheme.primary) {
    Box(Modifier.size(38.dp).background(color.copy(alpha = .095f), CircleShape),
        contentAlignment = Alignment.Center) { Icon(icon, null, Modifier.size(21.dp), tint = color) }
}

@Composable
internal fun Entry(
    title: String, icon: ImageVector? = null, detail: String = "", onClick: (() -> Unit)? = null,
    end: (@Composable RowScope.() -> Unit)? = null,
) {
    Row(Modifier.fillMaxWidth().then(if (onClick != null) Modifier.clickable(role = Role.Button, onClick = onClick)
        else Modifier).heightIn(min = 54.dp).padding(horizontal = 14.dp, vertical = 5.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        if (icon != null) Glyph(icon)
        Column(Modifier.weight(1f).padding(vertical = 3.dp)) {
            Text(title, style = MaterialTheme.typography.bodyLarge, fontWeight = FontWeight.Medium,
                maxLines = 2, overflow = TextOverflow.Ellipsis)
            if (detail.isNotBlank()) Muted(detail, lines = 3)
        }
        if (end != null) end()
        else if (onClick != null) Icon(Icons.AutoMirrored.Rounded.KeyboardArrowRight,
            null, tint = MaterialTheme.colorScheme.outline, modifier = Modifier.size(20.dp))
    }
}

@Composable
internal fun Toggle(title: String, enabled: Boolean, detail: String = "", icon: ImageVector? = null,
                    onChange: (Boolean) -> Unit) {
    Box(Modifier.toggleable(value = enabled, role = Role.Switch, onValueChange = onChange)) {
        Entry(tr(title), icon, tr(detail)) {
            Switch(enabled, onCheckedChange = null)
        }
    }
}

@Composable
internal fun Notice(message: String, link: String? = null, onClick: () -> Unit = {}) {
    Column(Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 12.dp),
        horizontalAlignment = Alignment.CenterHorizontally) {
        Muted(tr(message))
        if (link != null) TextButton(onClick = onClick) { Text(tr(link)) }
    }
}

@Composable
internal fun Pending(message: String) {
    Row(Modifier.fillMaxWidth().padding(20.dp), verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(14.dp)) {
        CircularProgressIndicator(Modifier.size(22.dp), strokeWidth = 2.dp)
        Muted(tr(message))
    }
}

internal fun placeIcon(place: Place): ImageVector = when {
    place.isStation -> when (place.modesList.firstOrNull()) {
        Mode.MODE_BUS -> Icons.Rounded.DirectionsBus
        Mode.MODE_TRAM -> Icons.Rounded.Tram
        Mode.MODE_BOAT -> Icons.Rounded.DirectionsBoat
        else -> Icons.Rounded.Train
    }
    else -> categoryIcon(place.icon)
}

internal fun categoryIcon(category: String): ImageVector = with(Icons.Rounded) {
    when (category.lowercase().removeSuffix("s")) {
        "restaurant", "food", "fast_food" -> Restaurant
        "cafe", "café", "coffee" -> LocalCafe
        "bakery", "bakerie" -> BakeryDining
        "bar", "pub" -> LocalBar
        "supermarket", "shop", "grocerie" -> ShoppingCart
        "hospital", "clinic", "health", "doctor" -> LocalHospital
        "pharmacie", "pharmacy" -> LocalPharmacy
        "drinking water", "water" -> WaterDrop
        "toilet", "wc" -> Wc
        "atm", "cash" -> LocalAtm
        "bank" -> AccountBalance
        "hotel", "hostel" -> Hotel
        "park", "nature" -> Park
        "museum" -> Museum
        "library", "librarie" -> LocalLibrary
        "university", "school" -> School
        "playground" -> ChildFriendly
        "post office", "post" -> LocalPostOffice
        "parking", "car park" -> LocalParking
        "address", "home" -> Home
        "cinema" -> LocalMovies
        "fuel", "petrol station" -> LocalGasStation
        "swimming pool" -> Pool
        "station" -> Train
        "airport" -> Flight
        "sport", "gym" -> FitnessCenter
        else -> Place
    }
}

@Composable
internal fun PlaceRow(place: Place, choose: () -> Unit, inspect: (() -> Unit)? = null,
                      alias: String? = null, icon: ImageVector = placeIcon(place)) {
    val description = buildList {
        if (alias != null && alias != place.name) add(place.name)
        if (place.detail.isNotBlank() && place.detail != place.name) add(place.detail)
        if (place.hasDistM()) add(distanceLabel(place.distM))
    }.joinToString(" · ")
    Entry(alias ?: place.displayName(), icon, description, choose) {
        if (inspect != null) ActionIcon(if (place.isStation) Icons.Rounded.DepartureBoard else Icons.Rounded.Info,
            if (place.isStation) "Departures" else "Details", true, inspect)
    }
}

internal fun addonIcon(id: String): ImageVector = with(Icons.Rounded) {
    when (id) {
        "ar" -> ViewInAr
        "station-3d" -> Apartment
        "events" -> Event
        "places" -> Explore
        "hiking" -> Hiking
        "ski" -> DownhillSkiing
        "mtb" -> DirectionsBike
        "fares" -> ConfirmationNumber
        else -> Extension
    }
}
