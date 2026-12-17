package app.omniroute.santiago.community

import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.OpenInNew
import androidx.compose.material.icons.rounded.CalendarMonth
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.ConfirmationNumber
import androidx.compose.material.icons.rounded.Directions
import androidx.compose.material.icons.rounded.Place
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material3.Button
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.ui.tr
import java.net.URI

/** An event in the list, with how far it is from where the map is centred. */
internal class EventRow(val event: CommunityEvent, val meters: Double)

internal data class ForYouSwitch(val title: String, val note: String?, val get: (EventFilters) -> Boolean, val set: (EventFilters, Boolean) -> EventFilters)

/** The switches of Settings › "Events for you", as chips. */
internal val forYouSwitches = listOf(
    ForYouSwitch("New to Switzerland", "Language courses and help for newcomers", { it.newcomer }, { f, on -> f.copy(newcomer = on) }),
    ForYouSwitch("Blind or low vision", null, { it.lowVision }, { f, on -> f.copy(lowVision = on) }),
    ForYouSwitch("Free food", null, { it.freeFood }, { f, on -> f.copy(freeFood = on) }),
    ForYouSwitch("Women’s groups", null, { it.women }, { f, on -> f.copy(women = on) }),
    ForYouSwitch("Adaptive sport", "Sport for disabled people", { it.adaptiveSport }, { f, on -> f.copy(adaptiveSport = on) }),
)

@Composable
internal fun SearchField(value: String, onChange: (String) -> Unit, placeholder: String, modifier: Modifier = Modifier) {
    OutlinedTextField(
        value = value, onValueChange = onChange, singleLine = true, modifier = modifier.fillMaxWidth(),
        placeholder = { Text(placeholder) },
        leadingIcon = { Icon(Icons.Rounded.Search, null) },
        trailingIcon = { if (value.isNotEmpty()) IconButton({ onChange("") }) { Icon(Icons.Rounded.Close, tr("Clear")) } },
        shape = RoundedCornerShape(16.dp),
    )
}

@Composable
private fun SectionLabel(text: String) {
    Text(text, style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant,
        modifier = Modifier.padding(start = 16.dp, end = 16.dp, top = 12.dp, bottom = 4.dp))
}

/** The events of the sheet: search, filters, pictures, and the list nearest first. */
internal fun LazyListScope.eventsContent(
    rows: List<EventRow>,
    total: Int,
    loaded: Boolean,
    gallery: List<CommunityEvent>,
    query: String,
    onQuery: (String) -> Unit,
    filters: EventFilters,
    onFilters: (EventFilters) -> Unit,
    layerOn: Boolean,
    onLayer: (Boolean) -> Unit,
    visibleCount: Int,
    onMore: () -> Unit,
    onOpen: (CommunityEvent) -> Unit,
) {
    item("search") {
        SearchField(query, onQuery, tr("Search events, towns, courses"), Modifier.padding(horizontal = 16.dp, vertical = 4.dp))
    }
    item("foryou") {
        SectionLabel(tr("Events for you"))
        LazyRow(horizontalArrangement = Arrangement.spacedBy(8.dp), contentPadding = PaddingValues(horizontal = 16.dp)) {
            items(forYouSwitches) { s ->
                FilterChip(selected = s.get(filters), onClick = { onFilters(s.set(filters, !s.get(filters))) }, label = { Text(tr(s.title)) })
            }
        }
    }
    item("kinds") {
        SectionLabel(tr("Kind"))
        LazyRow(horizontalArrangement = Arrangement.spacedBy(8.dp), contentPadding = PaddingValues(horizontal = 16.dp)) {
            item("language-courses") {
                FilterChip(
                    selected = filters.languageCourses, onClick = { onFilters(filters.copy(languageCourses = !filters.languageCourses)) },
                    label = { Text(tr("Language courses")) },
                    leadingIcon = { KindBadge(EventKind.LANGUAGE, 20.dp) },
                )
            }
            items(EventKind.entries.toList()) { kind ->
                val on = kind.key in filters.kinds
                FilterChip(
                    selected = on, enabled = !filters.languageCourses,
                    onClick = { onFilters(filters.copy(kinds = if (on) filters.kinds - kind.key else filters.kinds + kind.key)) },
                    label = { Text(tr(kind.label)) }, leadingIcon = { KindBadge(kind, 20.dp) },
                )
            }
        }
    }
    item("layer") {
        Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text(tr("Show events on the map"), style = MaterialTheme.typography.bodyLarge)
                Text(tr("Stays on after you close this"), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            Switch(layerOn, onLayer)
        }
    }
    if (gallery.size >= 2) {
        item("gallery") {
            SectionLabel(tr("Pictures from events nearby"))
            LazyRow(horizontalArrangement = Arrangement.spacedBy(10.dp), contentPadding = PaddingValues(horizontal = 16.dp)) {
                items(gallery, key = { it.id }) { GalleryCard(it) { onOpen(it) } }
            }
        }
    }
    item("count") {
        val text = when {
            !loaded -> tr("Loading events…")
            total == 0 -> tr("No events match. Change the filters or the search.")
            total == 1 -> tr("1 event, nearest first")
            else -> "$total ${tr("events, nearest first")}"
        }
        SectionLabel(text)
    }
    items(rows.take(visibleCount), key = { it.event.id }) { row -> EventListItem(row) { onOpen(row.event) } }
    if (rows.size > visibleCount) {
        item("more") {
            TextButton(onMore, Modifier.padding(horizontal = 8.dp)) { Text(tr("Show more")) }
        }
    }
    item("note") {
        Text(
            tr("Times and places come from the organisers’ own pages: check with them before you go."),
            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.padding(16.dp),
        )
    }
}

@Composable
private fun GalleryCard(event: CommunityEvent, onClick: () -> Unit) {
    val picture = rememberPicture(event.image, 360)
    Surface(
        onClick = onClick, shape = RoundedCornerShape(16.dp), color = Color(event.kind.fill),
        modifier = Modifier.width(156.dp).height(104.dp),
    ) {
        Box(Modifier.fillMaxSize()) {
            if (picture != null) Image(picture, null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
            else Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { GlyphIcon(event.kind.glyph, Color(event.kind.ink), Modifier.size(40.dp)) }
            Box(
                Modifier.align(Alignment.BottomStart).fillMaxWidth()
                    .background(Color(0x99000000)).padding(horizontal = 8.dp, vertical = 4.dp),
            ) {
                Text(tr(event.title), color = Color.White, maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.labelMedium)
            }
        }
    }
}

@Composable
private fun EventThumb(event: CommunityEvent) {
    val picture = rememberPicture(event.image, 160)
    if (picture != null) {
        Image(picture, null, Modifier.size(56.dp).clip(RoundedCornerShape(14.dp)), contentScale = ContentScale.Crop)
    } else {
        KindBadge(event.kind, 56.dp)
    }
}

@Composable
private fun EventListItem(row: EventRow, onClick: () -> Unit) {
    val e = row.event
    Row(
        Modifier.fillMaxWidth().clickable(onClick = onClick).padding(horizontal = 16.dp, vertical = 10.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically,
    ) {
        EventThumb(e)
        Column(Modifier.weight(1f)) {
            Text(tr(e.title), style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold, maxLines = 2, overflow = TextOverflow.Ellipsis)
            Text((if (e.areaOnly) tr("Town area") + " · " else "") + eventWhen(e.whenText),
                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 2, overflow = TextOverflow.Ellipsis)
            Text(listOf(e.city, distanceText(row.meters)).filter { it.isNotEmpty() }.joinToString(" · "),
                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}

@Composable
private fun InfoRow(icon: @Composable () -> Unit, primary: String, secondary: String? = null) {
    Row(Modifier.fillMaxWidth().padding(vertical = 6.dp), horizontalArrangement = Arrangement.spacedBy(14.dp)) {
        icon()
        Column(Modifier.weight(1f)) {
            Text(primary, style = MaterialTheme.typography.bodyLarge)
            if (!secondary.isNullOrEmpty()) Text(secondary, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

internal fun hostOf(url: String): String = runCatching { URI(url).host?.removePrefix("www.") }.getOrNull() ?: url

/** An event's own page: picture, when, where, cost, who it is for, the other events at the pin, directions and credits. */
@Composable
internal fun EventDetail(
    event: CommunityEvent,
    atPin: List<CommunityEvent>,
    onSelect: (CommunityEvent) -> Unit,
    onBack: () -> Unit,
    onDirections: () -> Unit,
    onOpenUrl: (String) -> Unit,
) {
    val picture = rememberPicture(event.image, 960)
    val accent = Color(event.kind.fill)
    Column(Modifier.fillMaxWidth()) {
        Box(Modifier.fillMaxWidth().height(180.dp).background(accent)) {
            if (picture != null) Image(picture, null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
            else Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { GlyphIcon(event.kind.glyph, Color(event.kind.ink), Modifier.size(72.dp), 1.6f) }
            Surface(
                onClick = onBack, shape = CircleShape, color = MaterialTheme.colorScheme.surface.copy(alpha = 0.92f),
                modifier = Modifier.padding(12.dp).size(40.dp).align(Alignment.TopStart),
            ) {
                Box(contentAlignment = Alignment.Center) { Icon(Icons.AutoMirrored.Rounded.ArrowBack, tr("Back")) }
            }
        }
        Column(Modifier.padding(horizontal = 20.dp, vertical = 16.dp)) {
            Text(tr(event.kind.label), style = MaterialTheme.typography.labelLarge, color = accent.takeIf { it != Color(0xFFFFD34B) } ?: MaterialTheme.colorScheme.onSurfaceVariant, fontWeight = FontWeight.Bold)
            Text(tr(event.title), style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold, modifier = Modifier.padding(top = 2.dp, bottom = 8.dp))
            InfoRow({ Icon(Icons.Rounded.CalendarMonth, null, tint = MaterialTheme.colorScheme.primary) }, eventWhen(event.whenText))
            InfoRow(
                { Icon(Icons.Rounded.Place, null, tint = MaterialTheme.colorScheme.primary) }, event.venue,
                if (event.venue.lowercase().contains(event.city.lowercase())) null else event.city,
            )
            InfoRow({ Icon(Icons.Rounded.ConfirmationNumber, null, tint = MaterialTheme.colorScheme.primary) }, tr(event.cost), tr(event.attendance))
            if (event.areaOnly) {
                Text(tr("Only the town is known: the pin is in the town, not at the venue."), style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(top = 4.dp))
            }
            Text(tr(event.about), style = MaterialTheme.typography.bodyLarge, modifier = Modifier.padding(top = 12.dp))
            Text(tr("Who it’s for"), style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(top = 16.dp, bottom = 2.dp))
            Text(tr(event.audience), style = MaterialTheme.typography.bodyLarge)

            if (atPin.size > 1) {
                Text(tr("Events at this map pin"), style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(top = 16.dp, bottom = 4.dp))
                atPin.forEach { other ->
                    Row(
                        Modifier.fillMaxWidth().clickable { onSelect(other) }.padding(vertical = 8.dp),
                        horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically,
                    ) {
                        KindBadge(other.kind, 28.dp)
                        Column(Modifier.weight(1f)) {
                            Text(tr(other.title), style = MaterialTheme.typography.bodyMedium, fontWeight = if (other.id == event.id) FontWeight.Bold else FontWeight.Normal, maxLines = 2, overflow = TextOverflow.Ellipsis)
                            Text(eventWhen(other.whenText), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                    }
                }
            }

            Row(Modifier.fillMaxWidth().padding(top = 20.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Button(onDirections, Modifier.weight(1f)) {
                    Icon(Icons.Rounded.Directions, null, Modifier.size(18.dp))
                    Spacer(Modifier.width(8.dp))
                    Text(tr("Directions"))
                }
                OutlinedButton({ onOpenUrl(event.url) }, Modifier.weight(1f)) {
                    Icon(Icons.AutoMirrored.Rounded.OpenInNew, null, Modifier.size(18.dp))
                    Spacer(Modifier.width(8.dp))
                    Text(tr("Organiser details"), maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
            Text(
                buildString {
                    append(tr("Source")).append(": ").append(hostOf(event.url))
                    if (event.imageSource != null) append(" · ").append(tr("Picture")).append(": ").append(hostOf(event.imageSource))
                },
                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(top = 12.dp),
            )
        }
    }
}

/**
 * An event's "when" in the reader's language: the bundled dictionary has the organisers' English
 * ("Weekdays from {1}"), numbers kept by [tr]; the year is dropped afterwards as before.
 */
@Composable
internal fun eventWhen(english: String): String = EventRules.shortWhen(tr(english))
