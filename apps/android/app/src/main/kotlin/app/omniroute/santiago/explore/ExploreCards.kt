package app.omniroute.santiago.explore

import android.graphics.BitmapFactory
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.BiasAlignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.community.distanceText
import app.omniroute.santiago.ui.formatSwissTime
import app.omniroute.santiago.ui.tr
import java.time.LocalDate
import java.time.LocalTime
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

@Composable
internal fun Idea.kicker(today: LocalDate): String {
    val day =
        when (date) {
            today -> "Today"
            today.plusDays(1) -> "Tomorrow"
            else -> if (date.dayOfWeek.value == 6) "Saturday" else "Sunday"
        }
    return tr(destination.label) + " · " + tr(day)
}

@Composable
internal fun Idea.visitHours(): String {
    if (checkHours) return tr("check the opening hours")
    val end = closes ?: return ""
    fun clock(at: Int) = formatSwissTime(LocalTime.MIN.plusMinutes(at.toLong()))
    return if (arrive) "${clock(minute)}–${clock(end)}" else tr("Closes") + " " + clock(end)
}

@Composable
internal fun Poster(idea: Idea, today: LocalDate, photos: Photos, modifier: Modifier, position: String? = null) {
    val row = idea.destination
    val photo = photos.pick(row, idea.date)
    val assets = LocalContext.current.assets
    val bitmap by
        key(photo) {
            produceState<ImageBitmap?>(null) {
                if (photo != null)
                    value =
                        withContext(Dispatchers.IO) {
                            runCatching {
                                assets.open(photo.file).use { BitmapFactory.decodeStream(it)?.asImageBitmap() }
                            }
                                .getOrNull()
                        }
            }
        }
    val base =
        when (row.topic) {
            Topic.Trips -> Color(0xff754437)
            Topic.Events -> Color(0xff733f67)
            Topic.Ski -> Color(0xff23496c)
            Topic.Bike -> Color(0xff4a5623)
            Topic.Hikes -> Color(0xff185753)
        }
    Box(modifier.clip(RoundedCornerShape(24.dp)).background(base)) {
        val image = bitmap
        if (image != null && photo != null) {
            Image(
                image,
                null,
                Modifier.matchParentSize(),
                contentScale = ContentScale.Crop,
                alignment = BiasAlignment(2 * photo.x - 1, 2 * photo.y - 1),
            )
        } else {
            Icon(
                row.topic.icon(),
                null,
                Modifier.align(Alignment.TopEnd).padding(16.dp).size(120.dp),
                tint = Color.White.copy(alpha = .16f),
            )
        }
        Column(Modifier.fillMaxWidth()) {
            Spacer(Modifier.height(104.dp))
            Column(
                Modifier.fillMaxWidth()
                    .background(
                        Brush.verticalGradient(
                            listOf(Color.Transparent, Color.Black.copy(.67f)),
                            endY = with(androidx.compose.ui.platform.LocalDensity.current) { 48.dp.toPx() },
                        ),
                    )
                    .padding(start = 20.dp, end = 20.dp, top = 52.dp, bottom = 22.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                CompositionLocalProvider(LocalContentColor provides Color.White) {
                    Text(idea.kicker(today), style = MaterialTheme.typography.labelLarge)
                    Text(row.name, style = MaterialTheme.typography.headlineLarge, fontWeight = FontWeight.Bold)
                    if (row.detail.isNotBlank()) Text(row.detail)
                    val hours = idea.visitHours()
                    if (hours.isNotEmpty()) Text(hours)
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(
                            if (row.hasDoor) distanceText(row.km * 1000) else tr("No stops found"),
                            Modifier.weight(1f),
                            style = MaterialTheme.typography.titleMedium,
                        )
                        if (position != null) Text(position)
                    }
                    if (photo?.example == true && image != null)
                        Text(tr("Example photo"), style = MaterialTheme.typography.labelSmall)
                }
            }
        }
    }
}

@Composable
internal fun IdeaDetail(idea: Idea, today: LocalDate, photos: Photos, directions: () -> Unit, show: () -> Unit) {
    val row = idea.destination
    val action =
        when (row.topic) {
            Topic.Trips -> "Show on the map"
            Topic.Hikes -> "The hike on the map"
            Topic.Ski -> "Lifts and runs on the map"
            Topic.Bike -> "Trails on the map"
            Topic.Events -> "All about the event"
        }
    Column(
        Modifier.verticalScroll(rememberScrollState()).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Poster(idea, today, photos, Modifier.fillMaxWidth())
        if (idea.minute > 0 && (idea.date > today || idea.arrive)) {
            Text(
                tr(if (idea.arrive) "Arrive by" else "Leave at") +
                    " " +
                    formatSwissTime(LocalTime.MIN.plusMinutes(idea.minute.toLong())),
            )
        }
        if (row.hasDoor) {
            Button(onClick = directions, modifier = Modifier.fillMaxWidth()) { Text(tr("Directions")) }
            OutlinedButton(onClick = show, modifier = Modifier.fillMaxWidth()) { Text(tr(action)) }
        }
        if (row.hours.isNotBlank()) {
            Text(tr("Opening hours"), style = MaterialTheme.typography.titleMedium)
            Text(row.hours)
        }
        if (row.website.startsWith("https://")) Link(row.website, row.website)
        photos.pick(row, idea.date)?.let { Credit(it) }
    }
}

@Composable
private fun Link(text: String, url: String) {
    val handler = LocalUriHandler.current
    TextButton(onClick = { runCatching { handler.openUri(url) } }) { Text(text) }
}

@Composable
private fun Credit(photo: Photo) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.weight(1f)) { Link(photo.author, photo.page) }
        Link(photo.licence, photo.licenceUrl)
    }
}

@Composable
internal fun Credits(photos: Photos) {
    LazyColumn(contentPadding = PaddingValues(16.dp)) {
        item { Text(tr("All photos are from Wikimedia Commons, cropped and darkened under the words.")) }
        items(photos.credits, key = { it.name }) { Credit(it) }
    }
}

@Composable
internal fun Sources(open: () -> Unit) {
    Column {
        TextButton(onClick = open) { Text(tr("Photo credits")) }
        Link("© OpenStreetMap contributors", "https://www.openstreetmap.org/copyright")
        Link("SchweizMobil · FEDRO · swisstopo", "https://schweizmobil.ch/")
        Link(
            "© Bundesamt für Kultur BAK, Bern · ISOS - Bundesinventar der schützenswerten Ortsbilder der Schweiz von nationaler Bedeutung ab 2021 - Ortsbildaufnahmen",
            "https://www.geocat.ch/datahub/dataset/954451d0-f68a-4785-92e1-60aff077dd91",
        )
    }
}
