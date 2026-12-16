package app.omniroute.santiago.places

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import androidx.compose.animation.animateContentSize
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.ExpandLess
import androidx.compose.material.icons.rounded.ExpandMore
import androidx.compose.material.icons.rounded.Image
import androidx.compose.material.icons.rounded.Schedule
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.ui.Glyph
import app.omniroute.santiago.ui.Muted
import app.omniroute.santiago.ui.tr
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import okhttp3.Request
import java.util.concurrent.TimeUnit

// The parts of the place sheet that are more than a row: the photo (loaded only when asked for: it comes from a
// third party, OpenStreetMap's or Wikimedia's servers), and the open state with the week's hours.

private val photoHttp by lazy {
    OkHttpClient.Builder().callTimeout(15, TimeUnit.SECONDS).followRedirects(true).build()
}
private const val MAX_PHOTO_BYTES = 6L * 1024 * 1024

/** Fetches an image without cookies or referrer (OkHttp sends neither) and decodes it at most ~1024 px wide. */
private suspend fun fetchPhoto(url: String): Bitmap? = withContext(Dispatchers.IO) {
    runCatching {
        photoHttp.newCall(Request.Builder().url(url).header("Accept", "image/*").build()).execute().use { response ->
            val body = response.body ?: return@use null
            if (!response.isSuccessful || body.contentLength() > MAX_PHOTO_BYTES) return@use null
            val source = body.source()
            if (source.request(MAX_PHOTO_BYTES + 1)) return@use null // (too large: left out)
            val bytes = source.buffer.readByteArray()
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
            var sample = 1
            while (bounds.outWidth / (sample * 2) >= 1024) sample *= 2
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size, BitmapFactory.Options().apply { inSampleSize = sample })
        }
    }.getOrNull()
}

/** The photo or logo: a button that loads it (nothing goes to a third party before), then the image. */
@Composable
internal fun PlacePhotoView(photo: PlacePhoto, shown: Boolean, onShow: () -> Unit, modifier: Modifier = Modifier) {
    var bitmap by remember(photo.url) { mutableStateOf<Bitmap?>(null) }
    var failed by remember(photo.url) { mutableStateOf(false) }
    if (shown) LaunchedEffect(photo.url) {
        val loaded = fetchPhoto(photo.url)
        bitmap = loaded
        failed = loaded == null
    }
    val image = bitmap
    when {
        !shown -> AssistChip(onShow, { Text(tr(if (photo.logo) "Show logo" else "Show photo")) }, modifier,
            leadingIcon = { Icon(Icons.Rounded.Image, null, Modifier.size(18.dp)) })
        image != null -> Image(image.asImageBitmap(), null,
            modifier.fillMaxWidth().heightIn(max = 200.dp).clip(RoundedCornerShape(16.dp))
                .then(if (photo.logo) Modifier.background(MaterialTheme.colorScheme.surfaceVariant).padding(18.dp) else Modifier),
            contentScale = if (photo.logo) ContentScale.Fit else ContentScale.Crop)
        failed -> Unit // (as the web: a photo that does not load is left out)
        else -> Box(modifier.fillMaxWidth().height(120.dp).clip(RoundedCornerShape(16.dp))
            .background(MaterialTheme.colorScheme.surfaceVariant), contentAlignment = Alignment.Center) {
            CircularProgressIndicator(Modifier.size(22.dp), strokeWidth = 2.dp)
        }
    }
}

/** The open state as a line: green for open, red for closed, the rest as it is. */
@Composable
internal fun OpenLine(state: OpenState, modifier: Modifier = Modifier) {
    val dark = MaterialTheme.colorScheme.surface.luminance() < .5f
    val color = if (!state.open) MaterialTheme.colorScheme.error else if (dark) Color(0xFF7BD88F) else Color(0xFF1E7B34)
    val words = OpenState.WORDS.associateWith { tr(it) }
    val text = state.format { words[it] ?: it }
    val head = text.substringBefore(" · ")
    val rest = text.substringAfter(" · ", "")
    Row(modifier) {
        Text(head, color = color, fontWeight = FontWeight.SemiBold, style = MaterialTheme.typography.bodyMedium)
        if (rest.isNotEmpty()) Muted(" · $rest")
    }
}

/** The hours: the open state (when understood) and the week, folded away until asked for; else as mapped. */
@Composable
internal fun HoursEntry(openingHours: String, state: OpenState?, now: java.time.LocalDateTime = swissNow()) {
    val lines = remember(openingHours) { weekLines(openingHours) }
    var expanded by rememberSaveable(openingHours) { mutableStateOf(false) }
    val today = remember(lines, now.toLocalDate()) { todayLine(lines, now) }
    Row(Modifier.fillMaxWidth().animateContentSize()
        .then(if (lines.isNotEmpty()) Modifier.clickable(role = Role.Button) { expanded = !expanded } else Modifier)
        .semantics { if (lines.isNotEmpty()) stateDescription = if (expanded) "expanded" else "collapsed" }
        .heightIn(min = 54.dp).padding(horizontal = 14.dp, vertical = 5.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        Glyph(Icons.Rounded.Schedule)
        Column(Modifier.weight(1f).padding(vertical = 3.dp)) {
            Text(tr("Opening hours"), style = MaterialTheme.typography.bodyLarge, fontWeight = FontWeight.Medium,
                modifier = Modifier.semantics { heading() })
            when {
                state != null -> OpenLine(state)
                lines.isEmpty() -> Muted(openingHours, lines = 4)
            }
            if (expanded) lines.forEachIndexed { i, line ->
                Row(Modifier.fillMaxWidth().padding(top = 3.dp)) {
                    val weight = if (i == today) FontWeight.Bold else FontWeight.Normal
                    Text(tr(line.label), Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium, fontWeight = weight)
                    Text(if (line.hours == "Closed" || line.hours == "Open 24 hours") tr(line.hours) else line.hours,
                        style = MaterialTheme.typography.bodyMedium, fontWeight = weight)
                }
            }
        }
        if (lines.isNotEmpty()) Icon(if (expanded) Icons.Rounded.ExpandLess else Icons.Rounded.ExpandMore,
            tr(if (expanded) "Hide the week" else "Show the week"), Modifier.padding(top = 14.dp).size(20.dp),
            tint = MaterialTheme.colorScheme.outline)
    }
}
