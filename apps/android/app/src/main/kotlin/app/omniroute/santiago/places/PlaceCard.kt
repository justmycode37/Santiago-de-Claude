package app.omniroute.santiago.places

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import androidx.compose.animation.animateContentSize
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.DirectionsBike
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.withTransform
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.PathParser
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.network.SharedHttp
import app.omniroute.santiago.sports.PlaceAction
import app.omniroute.santiago.ui.Muted
import app.omniroute.santiago.ui.Sun
import app.omniroute.santiago.ui.currentTranslationSnapshot
import app.omniroute.santiago.ui.tr
import java.time.LocalDateTime
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import okhttp3.Request

// The visual components of place cards and bundled map-place popups (toilets, fountains, pharmacies, ...),
// aligned with the web app's `.pl-body` (apps/web/src/app/map-places.ts) and `.ps-*` (apps/web/src/app/place-sheet.ts)
// design.
// Photos are loaded only on explicit user action so no third-party request ever leaves the device unasked.

private val photoHttp by lazy {
    SharedHttp.newBuilder().callTimeout(15, TimeUnit.SECONDS).followRedirects(true).build()
}
private const val MAX_PHOTO_BYTES = 6L * 1024 * 1024

// Parsed SVG glyph paths cached across compositions and taps (zero repeated PathParser work on the main thread).
private val glyphPathCache = ConcurrentHashMap<String, Path>()

internal fun cachedGlyphPath(pathData: String): Path? {
    if (pathData.isEmpty()) return null
    return glyphPathCache.computeIfAbsent(pathData) { data ->
        PathParser().parsePathString(data).toPath()
    }
}

private val WEB_OPEN_LIGHT = Color(0xFF188038)
private val WEB_OPEN_DARK = Color(0xFF81C995)
private val WEB_DARK_NAVY = Color(0xFF4A6AA3)

private val SHORT_DAYS = listOf("Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun")

/** Offline-first localization for map-place popup UI words (falls back to `tr` for other opted-in languages). */
@Composable
internal fun placeUiTr(english: String): String {
    val lang = currentTranslationSnapshot().language
    if (lang == "en") return english
    localizedPlaceUi(english, lang)?.let {
        return it
    }
    return tr(english)
}

/** Offline-first localization for place category kinds (`Public toilet`, `Pharmacy`, ...). */
@Composable
internal fun placeKindTr(kind: String): String {
    val lang = currentTranslationSnapshot().language
    if (lang == "en" || kind.isBlank()) return kind
    val local = localizedPlaceKind(kind, lang)
    return if (local != kind) local else tr(kind)
}

/** Stroked 24×24 web SVG glyph (`.pl-dot svg`), backed by [glyphPathCache]. */
@Composable
internal fun WebGlyphIcon(
    pathData: String,
    tint: Color,
    modifier: Modifier = Modifier.size(18.dp),
    strokeWidth: Float = 2.2f,
) {
    val parsed = remember(pathData) { cachedGlyphPath(pathData) } ?: return
    Canvas(modifier) {
        val scale = size.minDimension / 24f
        withTransform({ scale(scale, scale, pivot = Offset.Zero) }) {
            drawPath(parsed, tint, style = Stroke(width = strokeWidth, cap = StrokeCap.Round, join = StrokeJoin.Round))
        }
    }
}

/** Circular coloured badge with stroked SVG glyph matching web `.pl-dot` (30–34dp circle + 18–20dp glyph). */
@Composable
internal fun MapPlaceDot(
    colorName: String,
    fillArgb: Long,
    inkArgb: Long,
    glyphPath: String,
    size: Dp = 34.dp,
    modifier: Modifier = Modifier,
) {
    val dark = MaterialTheme.colorScheme.surface.luminance() < .5f
    // Match index.html dark theme `--navy: #4A6AA3` lift so navy badges keep clear contrast on dark surfaces.
    val fill = if (dark && colorName == "navy") WEB_DARK_NAVY else Color(fillArgb)
    Box(
        modifier = modifier.size(size).clip(CircleShape).background(fill),
        contentAlignment = Alignment.Center,
    ) {
        WebGlyphIcon(glyphPath, Color(inkArgb), Modifier.size(size * 0.58f))
    }
}

/** Fetches an image without cookies or referrer (OkHttp sends neither) and decodes it at most ~1024 px wide. */
private suspend fun fetchPhoto(url: String): Bitmap? =
    withContext(Dispatchers.IO) {
        runCatching {
            photoHttp.newCall(Request.Builder().url(url).header("Accept", "image/*").build()).execute().use { response
                ->
                val body = response.body ?: return@use null
                if (!response.isSuccessful || body.contentLength() > MAX_PHOTO_BYTES) return@use null
                val source = body.source()
                if (source.request(MAX_PHOTO_BYTES + 1)) return@use null // (too large: left out)
                val bytes = source.buffer.readByteArray()
                val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
                var sample = 1
                while (bounds.outWidth / (sample * 2) >= 1024) sample *= 2
                BitmapFactory.decodeByteArray(
                    bytes,
                    0,
                    bytes.size,
                    BitmapFactory.Options().apply { inSampleSize = sample },
                )
            }
        }
            .getOrNull()
    }

/** The photo or logo (`.ps-photo`): a privacy button first (nothing goes to a third party before), then the image. */
@Composable
internal fun PlacePhotoView(photo: PlacePhoto, shown: Boolean, onShow: () -> Unit, modifier: Modifier = Modifier) {
    var bitmap by remember(photo.url) { mutableStateOf<Bitmap?>(null) }
    var failed by remember(photo.url) { mutableStateOf(false) }
    if (shown)
        LaunchedEffect(photo.url) {
            val loaded = fetchPhoto(photo.url)
            bitmap = loaded
            failed = loaded == null
        }
    val image = bitmap
    when {
        !shown ->
            AssistChip(
                onClick = onShow,
                label = { Text(tr(if (photo.logo) "Show logo" else "Show photo")) },
                modifier = modifier,
                leadingIcon = { Icon(Icons.Rounded.Image, null, Modifier.size(18.dp)) },
            )
        image != null ->
            Image(
                bitmap = image.asImageBitmap(),
                contentDescription = null,
                modifier =
                    modifier
                        .fillMaxWidth()
                        .heightIn(max = 176.dp)
                        .clip(RoundedCornerShape(14.dp))
                        .then(if (photo.logo) Modifier.background(Color.White).padding(18.dp) else Modifier),
                contentScale = if (photo.logo) ContentScale.Fit else ContentScale.Crop,
            )
        failed -> Unit // (as the web: a photo that does not load is left out)
        else ->
            Box(
                modifier
                    .fillMaxWidth()
                    .height(120.dp)
                    .clip(RoundedCornerShape(14.dp))
                    .background(MaterialTheme.colorScheme.surfaceVariant),
                contentAlignment = Alignment.Center,
            ) {
                CircularProgressIndicator(Modifier.size(22.dp), strokeWidth = 2.dp)
            }
    }
}

/**
 * The open state line (`.ps-open` / `.ps-closed`): green `#188038` (light) / `#81C995` (dark) for open, alarm/error for
 * closed. Translates only the 1–3 words needed instead of allocating a full word map.
 */
@Composable
internal fun OpenLine(state: OpenState, modifier: Modifier = Modifier) {
    val dark = MaterialTheme.colorScheme.surface.luminance() < .5f
    val color =
        when (state.open) {
            null -> MaterialTheme.colorScheme.onSurfaceVariant
            false -> MaterialTheme.colorScheme.error
            true -> if (dark) WEB_OPEN_DARK else WEB_OPEN_LIGHT
        }
    val head =
        tr(
            when {
                state.always -> "Open 24 hours"
                state.open == null -> "Public holiday · hours may differ"
                state.open -> "Open"
                else -> "Closed"
            },
        )
    val rest =
        if (state.always || state.verb == null) ""
        else {
            val verbWord = tr(state.verb)
            val dayPrefix =
                when (state.day) {
                    null -> ""
                    OpenState.TOMORROW -> tr("tomorrow") + " "
                    else -> SHORT_DAYS.getOrNull(state.day)?.let { tr(it) + " " }.orEmpty()
                }
            " · $verbWord $dayPrefix${state.time.orEmpty()}"
        }
    Row(modifier, verticalAlignment = Alignment.CenterVertically) {
        Text(head, color = color, fontWeight = FontWeight.SemiBold, style = MaterialTheme.typography.bodyMedium)
        if (rest.isNotEmpty()) Muted(rest)
    }
}

/** Web `.ps-info > li` row: hairline divider, 20dp accent icon, optional full-row click target (>= 48dp). */
@Composable
internal fun PlaceInfoRow(
    icon: ImageVector,
    text: String,
    secondary: String? = null,
    isLink: Boolean = false,
    onClick: (() -> Unit)? = null,
) {
    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant, thickness = 0.5.dp)
    Row(
        modifier =
            Modifier.fillMaxWidth()
                .then(if (onClick != null) Modifier.clickable(role = Role.Button, onClick = onClick) else Modifier)
                .heightIn(min = 48.dp)
                .padding(horizontal = 16.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        Icon(icon, contentDescription = null, modifier = Modifier.size(20.dp), tint = MaterialTheme.colorScheme.primary)
        Column(Modifier.weight(1f)) {
            Text(
                text = text,
                style = MaterialTheme.typography.bodyMedium.copy(fontSize = 14.5.sp, lineHeight = 20.sp),
                color = if (isLink) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurface,
                fontWeight = if (isLink) FontWeight.Medium else FontWeight.Normal,
            )
            if (!secondary.isNullOrBlank()) {
                Muted(secondary, lines = 2)
            }
        }
    }
}

/** The hours (`.ps-hours`): open state (when understood) and the collapsible week with today bold; else raw text. */
@Composable
internal fun HoursEntry(openingHours: String, state: OpenState?, now: LocalDateTime = swissNow()) {
    val lines = remember(openingHours) { weekLines(openingHours) }
    var expanded by rememberSaveable(openingHours) { mutableStateOf(false) }
    val today = remember(lines, now.toLocalDate()) { todayLine(lines, now) }
    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant, thickness = 0.5.dp)
    Row(
        modifier =
            Modifier.fillMaxWidth()
                .animateContentSize()
                .then(
                    if (lines.isNotEmpty()) Modifier.clickable(role = Role.Button) { expanded = !expanded }
                    else Modifier,
                )
                .semantics { if (lines.isNotEmpty()) stateDescription = if (expanded) "expanded" else "collapsed" }
                .heightIn(min = 52.dp)
                .padding(horizontal = 16.dp, vertical = 12.dp),
        horizontalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        Icon(
            Icons.Rounded.Schedule,
            contentDescription = null,
            modifier = Modifier.padding(top = 2.dp).size(20.dp),
            tint = MaterialTheme.colorScheme.primary,
        )
        Column(Modifier.weight(1f)) {
            Text(
                tr("Opening hours"),
                style = MaterialTheme.typography.bodyMedium.copy(fontSize = 14.5.sp, fontWeight = FontWeight.Medium),
                modifier = Modifier.semantics { heading() },
            )
            when {
                state != null -> OpenLine(state, Modifier.padding(top = 2.dp))
                lines.isEmpty() -> Muted(openingHours, Modifier.padding(top = 2.dp), lines = 4)
            }
            if (expanded) {
                Column(Modifier.padding(top = 6.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    lines.forEachIndexed { i, line ->
                        val isToday = i == today
                        val weight = if (isToday) FontWeight.SemiBold else FontWeight.Normal
                        val textColor =
                            if (isToday) MaterialTheme.colorScheme.onSurface
                            else MaterialTheme.colorScheme.onSurfaceVariant
                        Row(Modifier.fillMaxWidth()) {
                            Text(
                                tr(line.label),
                                Modifier.weight(1f),
                                style = MaterialTheme.typography.bodyMedium,
                                fontWeight = weight,
                                color = textColor,
                            )
                            Text(
                                if (line.hours == "Closed" || line.hours == "Open 24 hours") tr(line.hours)
                                else line.hours,
                                style = MaterialTheme.typography.bodyMedium,
                                fontWeight = weight,
                                color = textColor,
                            )
                        }
                    }
                }
            }
        }
        if (lines.isNotEmpty()) {
            Icon(
                if (expanded) Icons.Rounded.ExpandLess else Icons.Rounded.ExpandMore,
                contentDescription = tr(if (expanded) "Hide the week" else "Show the week"),
                modifier = Modifier.size(20.dp),
                tint = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}

/**
 * Web-faithful bundled map-place / public toilet popup (`apps/web/src/app/map-places.ts` `openPlace()` + `index.html`
 * `.pl-body`):
 * - `.pf-head`: circular group-colored icon badge (`.pl-dot` with stroked SVG glyph) + title/subtitle + compact actions
 * - `.pl-tags`: rounded neutral tag pills (`Free`, `Fee CHF 1.00`, `Wheelchair accessible`, `Wheelchair toilet`,
 *   `Eurokey`, `Baby changing`, ...)
 * - `.pl-rows`: hairline-separated rows with small uppercase label + value (clickable full-row `tel:` / `https:` links)
 * - `.pl-go`: full-width rounded primary `Directions` button + optional `Start here` & ski/bike `place.actions`
 * - `.pl-src`: source credit line
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun MapPlacePopupContent(
    popup: MapPlacePopupModel,
    saved: Boolean,
    primaryLabel: String,
    showSecondaryStart: Boolean,
    secondaryStartLabel: String,
    sports: List<PlaceAction>,
    onClose: () -> Unit,
    onToggleSave: () -> Unit,
    onShare: (() -> Unit)?,
    onPrimaryAction: () -> Unit,
    onSecondaryStart: () -> Unit,
    onSportAction: (PlaceAction) -> Unit,
    onOpenUri: (String) -> Unit,
    openStateForHours: @Composable (String) -> Pair<OpenState?, LocalDateTime>,
    modifier: Modifier = Modifier,
) {
    val displayTitle = if (popup.titleIsKind) placeKindTr(popup.title) else popup.title
    val displaySubtitle =
        popup.subtitle
            ?.let { placeKindTr(it) }
            ?.takeIf { it.isNotBlank() && !it.equals(displayTitle, ignoreCase = true) }
    val closeDesc = tr("Close")

    Column(
        modifier =
            modifier
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 16.dp)
                .padding(top = 4.dp, bottom = 14.dp),
    ) {
        // .pf-head: .pl-dot + .pf-name + close (save/share live in the action strip so titles keep full width)
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            MapPlaceDot(
                colorName = popup.colorName,
                fillArgb = popup.fillArgb,
                inkArgb = popup.inkArgb,
                glyphPath = popup.glyphPath,
                size = 34.dp,
            )
            Column(Modifier.weight(1f)) {
                Text(
                    text = displayTitle,
                    style =
                        MaterialTheme.typography.titleMedium.copy(
                            fontSize = 17.sp,
                            lineHeight = 22.sp,
                            fontWeight = FontWeight.SemiBold,
                        ),
                    color = MaterialTheme.colorScheme.onSurface,
                    modifier = Modifier.semantics { heading() },
                )
                if (displaySubtitle != null) {
                    Text(
                        text = displaySubtitle,
                        style = MaterialTheme.typography.bodySmall.copy(fontSize = 13.sp, lineHeight = 17.sp),
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
            Box(
                modifier =
                    Modifier.size(44.dp).clickable(role = Role.Button, onClick = onClose).semantics {
                        contentDescription = closeDesc
                    },
                contentAlignment = Alignment.Center,
            ) {
                Box(
                    modifier =
                        Modifier.size(34.dp).clip(CircleShape).background(MaterialTheme.colorScheme.surfaceVariant),
                    contentAlignment = Alignment.Center,
                ) {
                    Icon(
                        imageVector = Icons.Rounded.Close,
                        contentDescription = null,
                        modifier = Modifier.size(18.dp),
                        tint = MaterialTheme.colorScheme.onSurface,
                    )
                }
            }
        }

        // .pl-tags
        if (popup.tags.isNotEmpty()) {
            val lang = currentTranslationSnapshot().language
            FlowRow(
                modifier = Modifier.fillMaxWidth().padding(top = 10.dp),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                popup.tags.forEach { tag ->
                    val label =
                        if (lang == "en") {
                            tag.format { it }
                        } else {
                            val base = localizedPlaceUi(tag.key, lang) ?: tr(tag.key)
                            if (tag.suffix.isEmpty()) base else "$base ${tag.suffix}"
                        }
                    Surface(
                        shape = RoundedCornerShape(10.dp),
                        color = MaterialTheme.colorScheme.surfaceVariant,
                    ) {
                        Text(
                            text = label,
                            style =
                                MaterialTheme.typography.labelMedium.copy(
                                    fontSize = 12.sp,
                                    lineHeight = 16.sp,
                                    fontWeight = FontWeight.SemiBold,
                                ),
                            color = MaterialTheme.colorScheme.onSurface,
                            modifier = Modifier.padding(horizontal = 9.dp, vertical = 4.dp),
                        )
                    }
                }
            }
        }

        // .pl-rows
        if (popup.rows.isNotEmpty()) {
            Column(Modifier.fillMaxWidth().padding(top = 10.dp)) {
                popup.rows.forEach { row ->
                    MapPlaceDetailRow(row, onOpenUri, openStateForHours)
                }
            }
        }

        // .pl-go (full-width primary Directions button, 44dp+ height, 12dp radius)
        Button(
            onClick = onPrimaryAction,
            modifier = Modifier.fillMaxWidth().padding(top = 12.dp).heightIn(min = 44.dp),
            shape = RoundedCornerShape(12.dp),
            colors =
                ButtonDefaults.buttonColors(
                    containerColor = MaterialTheme.colorScheme.primary,
                    contentColor = MaterialTheme.colorScheme.onPrimary,
                ),
        ) {
            Icon(Icons.Rounded.Directions, contentDescription = null, modifier = Modifier.size(18.dp))
            Spacer(Modifier.width(8.dp))
            Text(
                tr(primaryLabel),
                style = MaterialTheme.typography.labelLarge.copy(fontSize = 15.sp, fontWeight = FontWeight.SemiBold),
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
        }

        // .ps-actions strip (Start here, Save/Saved, Share, optional ski/bike actions) with 44dp+ touch targets
        val stripColors =
            ButtonDefaults.filledTonalButtonColors(
                containerColor = MaterialTheme.colorScheme.surfaceVariant,
                contentColor = MaterialTheme.colorScheme.primary,
            )
        val pillShape = RoundedCornerShape(18.dp)
        val pillPadding = PaddingValues(horizontal = 14.dp, vertical = 8.dp)
        Row(
            modifier = Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(top = 8.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            if (showSecondaryStart) {
                FilledTonalButton(
                    onClick = onSecondaryStart,
                    shape = pillShape,
                    contentPadding = pillPadding,
                    modifier = Modifier.heightIn(min = 44.dp),
                    colors = stripColors,
                ) {
                    Icon(
                        imageVector =
                            if (secondaryStartLabel == "Directions") Icons.Rounded.Directions
                            else Icons.Rounded.TripOrigin,
                        contentDescription = null,
                        modifier = Modifier.size(17.dp),
                    )
                    Spacer(Modifier.width(6.dp))
                    Text(tr(secondaryStartLabel), maxLines = 1)
                }
            }
            FilledTonalButton(
                onClick = onToggleSave,
                shape = pillShape,
                contentPadding = pillPadding,
                modifier = Modifier.heightIn(min = 44.dp),
                colors = stripColors,
            ) {
                Icon(
                    imageVector = if (saved) Icons.Rounded.Star else Icons.Rounded.StarOutline,
                    contentDescription = null,
                    modifier = Modifier.size(18.dp),
                    tint = if (saved) Sun else MaterialTheme.colorScheme.primary,
                )
                Spacer(Modifier.width(6.dp))
                Text(tr(if (saved) "Saved" else "Save"), maxLines = 1)
            }
            if (onShare != null) {
                FilledTonalButton(
                    onClick = onShare,
                    shape = pillShape,
                    contentPadding = pillPadding,
                    modifier = Modifier.heightIn(min = 44.dp),
                    colors = stripColors,
                ) {
                    Icon(Icons.Rounded.Share, contentDescription = null, modifier = Modifier.size(17.dp))
                    Spacer(Modifier.width(6.dp))
                    Text(tr("Share"), maxLines = 1)
                }
            }
            for (action in sports) {
                FilledTonalButton(
                    onClick = { onSportAction(action) },
                    shape = pillShape,
                    contentPadding = pillPadding,
                    modifier = Modifier.heightIn(min = 44.dp),
                    colors = stripColors,
                ) {
                    Icon(
                        imageVector =
                            if (action.bike) Icons.AutoMirrored.Rounded.DirectionsBike
                            else Icons.Rounded.DownhillSkiing,
                        contentDescription = null,
                        modifier = Modifier.size(17.dp),
                    )
                    Spacer(Modifier.width(6.dp))
                    Text(tr(action.label), maxLines = 1)
                }
            }
        }

        // .pl-src
        Text(
            text = "${placeUiTr("Source")}: ${popup.source}",
            style = MaterialTheme.typography.bodySmall.copy(fontSize = 11.sp, lineHeight = 15.sp),
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.padding(top = 10.dp),
        )
    }
}

@Composable
private fun MapPlaceDetailRow(
    row: MapPlaceRowItem,
    onOpenUri: (String) -> Unit,
    openStateForHours: @Composable (String) -> Pair<OpenState?, LocalDateTime>,
) {
    val locale = Locale.forLanguageTag(currentTranslationSnapshot().language)
    val labelText = placeUiTr(row.label).uppercase(locale)
    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant, thickness = 0.5.dp)
    if (row.openingHoursRaw != null) {
        val (openState, now) = openStateForHours(row.openingHoursRaw)
        val lines = remember(row.openingHoursRaw) { weekLines(row.openingHoursRaw) }
        var expanded by rememberSaveable(row.openingHoursRaw) { mutableStateOf(false) }
        val expansion = if (expanded) tr("Expanded") else tr("Collapsed")
        val today = remember(lines, now.toLocalDate()) { todayLine(lines, now) }
        Column(
            modifier =
                Modifier.fillMaxWidth()
                    .animateContentSize()
                    .then(
                        if (lines.isNotEmpty()) {
                            Modifier.heightIn(min = 48.dp).clickable(role = Role.Button) { expanded = !expanded }
                        } else {
                            Modifier
                        },
                    )
                    .semantics { if (lines.isNotEmpty()) stateDescription = expansion }
                    .padding(vertical = 8.dp),
        ) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text(
                        text = labelText,
                        style =
                            MaterialTheme.typography.labelSmall.copy(
                                fontSize = 11.sp,
                                letterSpacing = 0.4.sp,
                            ),
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    if (openState != null) {
                        OpenLine(openState, Modifier.padding(top = 2.dp))
                    } else {
                        Text(
                            text = row.value,
                            style = MaterialTheme.typography.bodyMedium.copy(fontSize = 13.5.sp, lineHeight = 19.sp),
                            color = MaterialTheme.colorScheme.onSurface,
                            modifier = Modifier.padding(top = 2.dp),
                        )
                    }
                }
                if (lines.isNotEmpty()) {
                    Icon(
                        imageVector = if (expanded) Icons.Rounded.ExpandLess else Icons.Rounded.ExpandMore,
                        contentDescription = tr(if (expanded) "Hide the week" else "Show the week"),
                        modifier = Modifier.size(18.dp),
                        tint = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
            if (expanded) {
                Column(Modifier.padding(top = 6.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    lines.forEachIndexed { i, line ->
                        val isToday = i == today
                        val weight = if (isToday) FontWeight.SemiBold else FontWeight.Normal
                        val textColor =
                            if (isToday) MaterialTheme.colorScheme.onSurface
                            else MaterialTheme.colorScheme.onSurfaceVariant
                        Row(Modifier.fillMaxWidth()) {
                            Text(
                                tr(line.label),
                                Modifier.weight(1f),
                                style = MaterialTheme.typography.bodySmall,
                                fontWeight = weight,
                                color = textColor,
                            )
                            Text(
                                if (line.hours == "Closed" || line.hours == "Open 24 hours") tr(line.hours)
                                else line.hours,
                                style = MaterialTheme.typography.bodySmall,
                                fontWeight = weight,
                                color = textColor,
                            )
                        }
                    }
                }
            }
        }
        return
    }

    val valueText =
        when {
            row.pricePrefix != null -> "${row.pricePrefix} ${placeUiTr(row.value)}"
            row.translateValue -> placeUiTr(row.value)
            else -> localizedPlaceNote(row.label, row.value, currentTranslationSnapshot().language)
        }
    val link = row.link
    Column(
        modifier =
            Modifier.fillMaxWidth()
                .then(
                    if (link != null) Modifier.heightIn(min = 48.dp).clickable(role = Role.Button) { onOpenUri(link) }
                    else Modifier.semantics(mergeDescendants = true) {},
                )
                .padding(vertical = 8.dp),
        verticalArrangement = Arrangement.Center,
    ) {
        Text(
            text = labelText,
            style =
                MaterialTheme.typography.labelSmall.copy(
                    fontSize = 11.sp,
                    letterSpacing = 0.4.sp,
                ),
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        Text(
            text = valueText,
            style =
                MaterialTheme.typography.bodyMedium.copy(
                    fontSize = 13.5.sp,
                    lineHeight = 19.sp,
                    fontWeight = if (link != null) FontWeight.Medium else FontWeight.Normal,
                ),
            color = if (link != null) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurface,
            modifier = Modifier.padding(top = 2.dp),
        )
    }
}
