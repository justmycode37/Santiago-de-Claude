package app.omniroute.santiago.community

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.OpenInNew
import androidx.compose.material.icons.rounded.Directions
import androidx.compose.material.icons.rounded.Phone
import androidx.compose.material3.Button
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.ui.tr
import app.omniroute.santiago.ui.currentTranslationSnapshot
import app.omniroute.santiago.places.localizedPlaceKind
import app.omniroute.santiago.places.localizedPlaceNote
import app.omniroute.santiago.places.placeUiTr
import kante.v1.Place

/** The switches of "Events and places", the search, and what the map shows now. */
internal fun LazyListScope.placesContent(
    layers: CommunityLayers,
    onLayer: (String, Boolean) -> Unit,
    query: String,
    onQuery: (String) -> Unit,
    results: List<Place>?,
    searching: Boolean,
    pinCount: Int,
    tooWide: Boolean,
    credits: String,
    onOpen: (Place) -> Unit,
    onAllOff: () -> Unit,
    onDefaults: () -> Unit,
) {
    item("search") {
        SearchField(query, onQuery, tr("Search toilets, water, pharmacies…"), Modifier.padding(horizontal = 16.dp, vertical = 4.dp))
    }
    if (query.isNotBlank()) {
        item("results-head") {
            Text(
                when {
                    searching -> tr("Searching…")
                    results.isNullOrEmpty() -> tr("Nothing found near the map’s centre.")
                    else -> tr("Near the map’s centre")
                },
                style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp),
            )
        }
        items(results.orEmpty(), key = { it.id }) { place -> PlaceResultRow(place) { onOpen(place) } }
    }
    item("status") {
        Text(
            when {
                !layers.places -> tr("No kind of place is switched on.")
                tooWide -> tr("Zoom in to see places on the map.")
                else -> "$pinCount ${tr("places on the map")}"
            },
            style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.padding(start = 16.dp, end = 16.dp, top = 12.dp, bottom = 4.dp),
        )
    }
    item("actions") {
        Row(Modifier.padding(horizontal = 8.dp)) {
            TextButton(onDefaults) { Text(tr("Toilets and water")) }
            TextButton(onAllOff, enabled = layers.places) { Text(tr("All off")) }
        }
    }
    items(placeGroups, key = { it.key }) { group ->
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp),
            horizontalArrangement = Arrangement.spacedBy(14.dp), verticalAlignment = Alignment.CenterVertically,
        ) {
            GroupBadge(group, 36.dp)
            Column(Modifier.weight(1f)) {
                Text(tr(group.label), style = MaterialTheme.typography.bodyLarge)
                group.note?.let { Text(tr(it), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant) }
            }
            Switch(group.key in layers.on, { onLayer(group.key, it) })
        }
    }
    item("credits") {
        HorizontalDivider(Modifier.padding(top = 8.dp))
        Text(
            credits, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.padding(16.dp),
        )
    }
}

@Composable
private fun PlaceResultRow(place: Place, onClick: () -> Unit) {
    val style = communityPinStyle(place)
    Row(
        Modifier.fillMaxWidth().clickable(onClick = onClick).padding(horizontal = 16.dp, vertical = 8.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically,
    ) {
        if (style != null) GlyphBadge(style.glyph, style.fill, style.ink, 40.dp)
        else Box(Modifier.size(40.dp))
        Column(Modifier.weight(1f)) {
            Text(place.name, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
            val sub = listOf(place.detail, if (place.hasDistM()) distanceText(place.distM.toDouble()) else "").filter { it.isNotEmpty() }.joinToString(" · ")
            if (sub.isNotEmpty()) Text(sub, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 2, overflow = TextOverflow.Ellipsis)
        }
    }
}

/** What the sheet shows for a place that has no record in the tiles: what the pin itself says. */
internal fun fallbackCard(place: Place): PlaceCard {
    val ref = parsePlaceId(place.id)
    val group = PlaceCatalog.groups.firstOrNull { it.key == ref?.group }
    val lines = ArrayList<PlaceLine>()
    if (place.detail.isNotEmpty()) lines += PlaceLine("About", place.detail)
    if (place.info.openingHours.isNotEmpty()) lines += PlaceLine("Opening hours", place.info.openingHours)
    if (place.info.phone.isNotEmpty()) lines += PlaceLine("Phone", place.info.phone, "tel:" + place.info.phone.replace(Regex("[^\\d+]"), ""))
    if (place.info.website.isNotEmpty()) lines += PlaceLine("Website", place.info.website, place.info.website.takeIf { it.startsWith("http") })
    return PlaceCard(
        title = place.name, subtitle = place.category.takeIf { it.isNotEmpty() && it != place.name }, label = place.category,
        group = ref?.group.orEmpty(), glyph = group?.glyph.orEmpty(), lon = ref?.lon ?: 0.0, lat = ref?.lat ?: 0.0,
        tags = emptyList(), lines = lines, source = "OpenStreetMap",
    )
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun PlaceDetail(card: PlaceCard, onBack: () -> Unit, onDirections: () -> Unit, onOpenUrl: (String) -> Unit) {
    val group = PlaceCatalog.groups.firstOrNull { it.key == card.group }
    val language = currentTranslationSnapshot().language
    Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Surface(onClick = onBack, shape = CircleShape, color = MaterialTheme.colorScheme.surfaceVariant, modifier = Modifier.size(48.dp)) {
                Box(contentAlignment = Alignment.Center) { Icon(Icons.AutoMirrored.Rounded.ArrowBack, tr("Back")) }
            }
            if (group != null) GroupBadge(group, 44.dp)
            Column(Modifier.weight(1f)) {
                Text(if (card.title == card.label) localizedPlaceKind(card.title, language) else card.title,
                    style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)
                card.subtitle?.let { Text(localizedPlaceKind(it, language), style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant) }
            }
        }
        if (card.tags.isNotEmpty()) {
            FlowRow(Modifier.padding(top = 12.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                card.tags.forEach { tag ->
                    val text = if (tag.startsWith("Fee ")) placeUiTr("Fee") + tag.drop(3) else placeUiTr(tag)
                    Surface(shape = MaterialTheme.shapes.medium, color = MaterialTheme.colorScheme.surfaceVariant) {
                        Text(text, Modifier.padding(horizontal = 9.dp, vertical = 4.dp), style = MaterialTheme.typography.labelMedium)
                    }
                }
            }
        }
        Column(Modifier.padding(top = 8.dp)) {
            card.lines.forEach { line ->
                Column(Modifier.fillMaxWidth().padding(vertical = 6.dp)) {
                    Text(tr(line.label), style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    if (line.link != null) {
                        TextButton({ onOpenUrl(line.link) }, contentPadding = androidx.compose.foundation.layout.PaddingValues(0.dp)) {
                            if (line.link.startsWith("tel:")) {
                                Icon(Icons.Rounded.Phone, null, Modifier.size(16.dp))
                                Spacer(Modifier.width(6.dp))
                            } else {
                                Icon(Icons.AutoMirrored.Rounded.OpenInNew, null, Modifier.size(16.dp))
                                Spacer(Modifier.width(6.dp))
                            }
                            Text(line.value)
                        }
                    } else {
                        val value = when {
                            line.translate -> placeUiTr(line.value)
                            line.label == "Opening hours" -> displayMappedHours(line.value, language)
                            else -> localizedPlaceNote(line.label, line.value, language)
                        }
                        Text(value, style = MaterialTheme.typography.bodyLarge)
                    }
                }
            }
        }
        Row(Modifier.fillMaxWidth().padding(top = 12.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Button(onDirections, Modifier.weight(1f)) {
                Icon(Icons.Rounded.Directions, null, Modifier.size(18.dp))
                Spacer(Modifier.width(8.dp))
                Text(tr("Directions"))
            }
        }
        Text(
            "${tr("Source")}: ${card.source}",
            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.padding(top = 12.dp),
        )
    }
}

/** The data credits the sheet prints: OpenStreetMap's licence, and the official sources of the index. */
internal fun creditsText(sources: List<String>): String {
    val official = sources.flatMap { it.split(", ") }.filter { it != "OpenStreetMap" }.distinct()
    return buildString {
        append("© OpenStreetMap contributors (ODbL 1.0)")
        if (official.isNotEmpty()) append(", ").append(official.joinToString(", "))
        append(". Places, opening hours and fees are as these sources have them: they may be out of date.")
    }
}
