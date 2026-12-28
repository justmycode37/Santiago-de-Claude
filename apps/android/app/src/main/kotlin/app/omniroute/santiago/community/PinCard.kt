package app.omniroute.santiago.community

import androidx.activity.compose.BackHandler
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.KeyboardArrowDown
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.paneTitle
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.places.localizedPlaceKind
import app.omniroute.santiago.places.localizedPlaceNote
import app.omniroute.santiago.places.localizedPlaceUi
import app.omniroute.santiago.ui.currentTranslationSnapshot
import app.omniroute.santiago.ui.isReducedMotion
import app.omniroute.santiago.ui.santiagoColors
import app.omniroute.santiago.ui.tr
import java.util.Locale
import kante.v1.Place
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * What the compact card of a map pin shows, ready to draw (the pure half of [CommunityPinCard], so it can be tested).
 * Made twice for a tap: at once from what is in memory ([pinCardNow]: no file, no wait, nothing for the main thread to
 * stall on), and, only if that was not the whole record, from the files ([pinCardFull], on a background thread).
 */
internal data class PinCardData(
    val pin: Place,
    val isEvent: Boolean,
    val title: String,
    /**
     * The title is the app's English text of an event (shown in the app's language), not a name or an already local
     * text.
     */
    val translateTitle: Boolean,
    val subtitle: String?,
    val style: CommunityPinStyle?,
    val tags: List<String>,
    val lines: List<PlaceLine>,
    val source: String,
    /** An event's picture of the app's own assets, never an address. */
    val photo: String?,
    /** An event with only the town known: Directions names the town area, as the sheet does. */
    val areaCity: String?,
    /** False: this is what the pin itself says and the record is still to come ([pinCardFull]). */
    val complete: Boolean,
)

/** The place card the way the sheet and the compact card both use it: the record of the tile, or what the pin says. */
internal fun placeCardFor(engine: CommunityEngine, pin: Place, load: Boolean): Pair<PlaceCard, Boolean> {
    val ref = parsePlaceId(pin.id)
    val found = ref?.let {
        if (load) engine.places.placeAt(it.lon, it.lat, it.group, pin.name)
        else engine.places.cachedPlaceAt(it.lon, it.lat, it.group, pin.name)
    }
    val card = if (found != null) placeCard(found, engine.places.sourceOf(found.row)) else fallbackCard(pin)
    return card to (load || found != null)
}

/** The card for a tap, from memory only: fast on the main thread, whatever the files are doing. */
internal fun pinCardNow(engine: CommunityEngine, pin: Place): PinCardData = pinCardOf(engine, pin, load = false)

/** The whole card, reading the files if need be: for a background thread. */
internal fun pinCardFull(engine: CommunityEngine, pin: Place): PinCardData = pinCardOf(engine, pin, load = true)

private fun pinCardOf(engine: CommunityEngine, pin: Place, load: Boolean): PinCardData {
    val eventId = eventIdOf(pin.id)
    if (eventId != null) return eventPinCard(engine, pin, eventId, load)
    val (card, complete) = placeCardFor(engine, pin, load)
    return PinCardData(
        pin = pin,
        isEvent = false,
        title = card.title,
        translateTitle = false,
        subtitle = card.subtitle,
        style = communityPinStyle(pin),
        tags = card.tags,
        lines = card.lines,
        source = card.source,
        photo = null,
        areaCity = null,
        complete = complete,
    )
}

private fun eventPinCard(engine: CommunityEngine, pin: Place, id: String, load: Boolean): PinCardData {
    val all = if (load) engine.allEvents() else engine.cachedEvents()
    val event = all?.firstOrNull { it.id == id }
    val style = communityPinStyle(pin)
    if (event == null) {
        // not read yet (or gone): what the pin says about it (already in the app's language), the record follows
        val lines = if (pin.detail.isNotEmpty()) listOf(PlaceLine("", pin.detail)) else emptyList()
        return PinCardData(
            pin = pin,
            isEvent = true,
            title = pin.name,
            translateTitle = false,
            subtitle = pin.category.takeIf { it.isNotEmpty() && it != pin.name },
            style = style,
            tags = emptyList(),
            lines = lines,
            source = hostOf(pin.info.website),
            photo = null,
            areaCity = null,
            complete = load,
        )
    }
    // the events at this door that are on, as the sheet's page counts them
    val here =
        all.orEmpty().filter {
            it.lon == event.lon &&
                it.lat == event.lat &&
                (it.id == event.id || EventRules.matches(it, emptyList(), engine.now()))
        }
    val count = EventRules.atPin(here, event).size
    val city = event.city.takeIf { it.isNotEmpty() && !event.venue.lowercase().contains(it.lowercase()) }
    val where = listOfNotNull(event.venue.takeIf { it.isNotEmpty() }, city).joinToString(", ")
    val lines = buildList {
        add(PlaceLine("", event.whenText, translate = true))
        if (where.isNotEmpty()) add(PlaceLine("", where))
        if (event.areaOnly)
            add(PlaceLine("", "Only the town is known: the pin is in the town, not at the venue.", translate = true))
        add(PlaceLine("", event.cost, translate = true))
        if (count > 1) add(PlaceLine("Events at this map pin", count.toString()))
    }
    return PinCardData(
        pin = pin,
        isEvent = true,
        title = event.title,
        translateTitle = true,
        subtitle = event.kind.label,
        style = style,
        tags = emptyList(),
        lines = lines,
        source = hostOf(event.url),
        photo = event.image,
        areaCity = event.city.takeIf { event.areaOnly },
        complete = true,
    )
}

/** The place "Directions" is for: the pin, an event with only its town known named by the town area. */
internal fun directionsTarget(card: PinCardData, areaWord: String): Place =
    if (card.areaCity != null) card.pin.toBuilder().setName("${card.pin.name} (${card.areaCity} $areaWord)").build()
    else card.pin

/** What a sheet opened on a pin shows in its first frame: the page of the pin, never the list first. */
internal data class SheetStart(val eventId: String?, val place: Place?)

internal fun sheetStartOf(pin: Place?): SheetStart {
    if (pin == null) return SheetStart(null, null)
    eventIdOf(pin.id)?.let {
        return SheetStart(it, null)
    }
    if (parsePlaceId(pin.id) != null) return SheetStart(null, pin)
    return SheetStart(null, null)
}

// the web's pop-in of an event card: scale .5 → 1 and fade in .4 s, with a little overshoot (index.html ev-in,
// --bounce)
private val PopIn = CubicBezierEasing(0.34f, 1.45f, 0.64f, 1f)
internal const val PIN_CARD_SCROLL_CUE_TAG = "pinCardScrollCue"

/**
 * The compact card of a pin the person tapped on the map, shown over the map as it is: the same card, size, wording and
 * actions as the web map's popup of a place (toilet, water, pharmacy…: apps/web/src/app/map-places.ts openPlace) and
 * its card of an event, drawn at once and without touching the pins or the list.
 *
 * Nothing waits: the first frame is made from what is in memory (the tile the pin came from is nearly always loaded), a
 * record that has to be read is read on a background thread and takes the card's place when it is there. Nothing leaves
 * the device; a phone number or a web page opens only when the person taps it.
 *
 * Put it in a box over the map, at the bottom (above the dock or the sheet; it centres itself and takes at most 320 dp,
 * more for large text, and 16 dp of margin). It does not close by itself.
 *
 * @param pin a community pin ([isCommunityPin]: "pl:…" a place, "ev:…" an event)
 * @param onDirections "Directions" (event with only its town known: named by the area); close the card there if you
 *   want
 * @param onClose the × button and the Back gesture; the parent can close it on a map tap too
 * @param onDetails events only: the "Details" button, for the full page (the sheet opened on the pin); null: no such
 *   button
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun CommunityPinCard(
    pin: Place,
    onDirections: (Place) -> Unit,
    onClose: () -> Unit,
    modifier: Modifier = Modifier,
    onDetails: ((Place) -> Unit)? = null,
) {
    val context = LocalContext.current
    val engine = remember(context) { CommunityEngine.of(context) }
    val uriHandler = LocalUriHandler.current
    val openUrl = { url: String ->
        runCatching { uriHandler.openUri(url) }
        Unit
    }

    val first = remember(pin.id, engine) { pinCardNow(engine, pin) }
    val card by
        produceState(first, pin.id, engine) {
            if (!first.complete) value = withContext(Dispatchers.IO) { pinCardFull(engine, pin) }
        }

    // places have no animation on the web (a popup); an event's card pops in
    val animate = first.isEvent && !isReducedMotion
    val appear = remember(pin.id, animate) { Animatable(if (animate) 0f else 1f) }
    LaunchedEffect(appear) { if (animate) appear.animateTo(1f, tween(400, easing = PopIn)) }

    BackHandler(onBack = onClose)

    val fontScale = LocalDensity.current.fontScale.coerceIn(1f, 1.6f)
    val maxHeight = minOf((LocalConfiguration.current.screenHeightDp * 0.52f).dp, 420.dp)
    val language = currentTranslationSnapshot().language
    val title =
        when {
            card.translateTitle -> tr(card.title)
            !card.isEvent && card.title == pin.category -> localizedPlaceKind(card.title, language)
            else -> card.title
        }
    CommunityPinCardContent(
        card = card,
        title = title,
        appearProgress = { appear.value },
        fontScale = fontScale,
        maxHeight = maxHeight,
        onDirections = onDirections,
        onClose = onClose,
        onOpenUrl = openUrl,
        modifier = modifier,
        onDetails = onDetails,
    )
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun CommunityPinCardContent(
    card: PinCardData,
    title: String,
    appearProgress: () -> Float = { 1f },
    fontScale: Float = LocalDensity.current.fontScale.coerceIn(1f, 1.6f),
    maxHeight: androidx.compose.ui.unit.Dp = minOf((LocalConfiguration.current.screenHeightDp * 0.52f).dp, 420.dp),
    onDirections: (Place) -> Unit,
    onClose: () -> Unit,
    onOpenUrl: (String) -> Unit,
    modifier: Modifier = Modifier,
    onDetails: ((Place) -> Unit)? = null,
) {
    val colors = santiagoColors
    val language = currentTranslationSnapshot().language
    val areaWord = tr("area")
    val scrollState = rememberScrollState()
    LaunchedEffect(card.pin.id) { if (scrollState.value != 0) scrollState.scrollTo(0) }
    // The credit has ten dp of space after it. As soon as the last line is visible,
    // don't obscure it with a hint to scroll through empty space.
    val trailingSpace = with(LocalDensity.current) { 10.dp.roundToPx() }
    val hasMoreAbove by remember(scrollState) { derivedStateOf { scrollState.canScrollBackward } }
    val hasMoreBelow by
        remember(scrollState, trailingSpace) {
            derivedStateOf {
                scrollState.maxValue != Int.MAX_VALUE && scrollState.maxValue - scrollState.value > trailingSpace
            }
        }

    Box(modifier.fillMaxWidth().padding(horizontal = 16.dp), contentAlignment = Alignment.BottomCenter) {
        Surface(
            modifier =
                Modifier.widthIn(max = 302.dp * fontScale)
                    .fillMaxWidth()
                    .graphicsLayer {
                        val p = appearProgress()
                        val s = 0.5f + 0.5f * p
                        scaleX = s
                        scaleY = s
                        alpha = p.coerceIn(0f, 1f)
                        transformOrigin = TransformOrigin(0.5f, 1f)
                    }
                    .semantics { paneTitle = title },
            shape = RoundedCornerShape(16.dp),
            color = colors.barBg,
            contentColor = colors.barText,
            shadowElevation = 8.dp,
        ) {
            Column(Modifier.heightIn(max = maxHeight)) {
                Box(Modifier.weight(1f, fill = false)) {
                    Column(Modifier.verticalScroll(scrollState)) {
                        if (card.isEvent && card.photo != null) EventPhoto(card)
                        Column(Modifier.padding(start = 14.dp, end = 6.dp, top = 6.dp, bottom = 10.dp)) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(10.dp),
                            ) {
                                card.style?.let {
                                    GlyphBadge(it.glyph, pinColor(it.fill, colors.isDark), it.ink, 30.dp)
                                }
                                Column(Modifier.weight(1f)) {
                                    Text(
                                        title,
                                        fontSize = 15.sp,
                                        fontWeight = FontWeight.SemiBold,
                                        modifier = Modifier.semantics { heading() },
                                    )
                                    card.subtitle?.let {
                                        Text(
                                            if (card.isEvent) tr(it) else localizedPlaceKind(it, language),
                                            fontSize = 13.sp,
                                            color = colors.barSecondary,
                                        )
                                    }
                                }
                                IconButton(onClose) { Icon(Icons.Rounded.Close, tr("Close")) }
                            }
                            Column(Modifier.padding(end = 8.dp)) {
                                if (card.tags.isNotEmpty()) {
                                    FlowRow(
                                        Modifier.padding(top = 4.dp),
                                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                                        verticalArrangement = Arrangement.spacedBy(6.dp),
                                    ) {
                                        card.tags.forEach { tag ->
                                            val text =
                                                if (tag.startsWith("Fee ")) tr("Fee") + tag.drop(3)
                                                else localizedPlaceUi(tag, language) ?: tr(tag)
                                            Text(
                                                text,
                                                fontSize = 12.sp,
                                                lineHeight = 18.sp,
                                                fontWeight = FontWeight.SemiBold,
                                                modifier =
                                                    Modifier.background(colors.rowBg, RoundedCornerShape(10.dp))
                                                        .padding(horizontal = 9.dp, vertical = 3.dp),
                                            )
                                        }
                                    }
                                }
                                if (card.lines.isNotEmpty()) {
                                    Column(Modifier.padding(top = 8.dp)) {
                                        card.lines.forEach { CardRow(it, openUrl = onOpenUrl) }
                                    }
                                }
                                if (card.source.isNotBlank()) {
                                    Text(
                                        "${tr("Source")}: ${card.source}",
                                        fontSize = 11.sp,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                        modifier = Modifier.padding(top = 8.dp),
                                    )
                                }
                            }
                        }
                    }
                    if (hasMoreAbove) {
                        Box(
                            Modifier.align(Alignment.TopCenter)
                                .fillMaxWidth()
                                .height(14.dp)
                                .background(
                                    Brush.verticalGradient(
                                        listOf(colors.barBg, colors.barBg.copy(alpha = 0f)),
                                    ),
                                ),
                        )
                    }
                    if (hasMoreBelow) {
                        // Non-clickable fade + chevron cue so touches pass straight through to scroll and links.
                        Box(
                            Modifier.align(Alignment.BottomCenter)
                                .fillMaxWidth()
                                .height(28.dp)
                                .background(
                                    Brush.verticalGradient(
                                        0f to colors.barBg.copy(alpha = 0f),
                                        0.55f to colors.barBg.copy(alpha = 0.78f),
                                        1f to colors.barBg,
                                    ),
                                )
                                .testTag(PIN_CARD_SCROLL_CUE_TAG),
                            contentAlignment = Alignment.BottomCenter,
                        ) {
                            Icon(
                                imageVector = Icons.Rounded.KeyboardArrowDown,
                                contentDescription = null,
                                modifier = Modifier.padding(bottom = 2.dp).size(16.dp),
                                tint = colors.barSecondary,
                            )
                        }
                    }
                }
                // Long hours and accessibility notes can fill the whole viewport.
                // Keep the action reachable without scrolling down through the record.
                Row(
                    Modifier.fillMaxWidth().padding(start = 14.dp, end = 14.dp, top = 6.dp, bottom = 12.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Box(
                        Modifier.weight(1f)
                            .heightIn(min = 48.dp)
                            .clip(RoundedCornerShape(12.dp))
                            .background(colors.navy)
                            .clickable(role = Role.Button) {
                                onDirections(directionsTarget(card, areaWord))
                            }
                            .padding(horizontal = 8.dp, vertical = 6.dp),
                        contentAlignment = Alignment.Center,
                    ) {
                        Text(
                            tr("Directions"),
                            fontSize = 15.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = Color.White,
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                    if (card.isEvent && onDetails != null) {
                        OutlinedButton(
                            { onDetails(card.pin) },
                            Modifier.weight(1f).heightIn(min = 48.dp),
                            shape = RoundedCornerShape(12.dp),
                        ) {
                            Text(
                                tr("Details"),
                                fontSize = 15.sp,
                                fontWeight = FontWeight.SemiBold,
                                maxLines = 2,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                    }
                }
            }
        }
    }
}

/**
 * The picture band of an event's card (the web's card has its photo above the caption): the kind's colour while it
 * loads.
 */
@Composable
private fun EventPhoto(card: PinCardData) {
    val picture = rememberPicture(card.photo, 640)
    Box(Modifier.fillMaxWidth().height(104.dp).background(Color(card.style?.fill ?: 0xFF344D77L))) {
        if (picture != null) Image(picture, null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
        else card.style?.let { GlyphIcon(it.glyph, Color(it.ink), Modifier.align(Alignment.Center).size(40.dp), 1.6f) }
    }
}

/**
 * A row of the card as the web's .pl-rows li: a hairline over it, a small capital caption, the text; a link is the
 * whole row.
 */
@Composable
private fun CardRow(line: PlaceLine, openUrl: (String) -> Unit) {
    val link = line.link
    val language = currentTranslationSnapshot().language
    val value =
        when {
            line.translate -> EventRules.shortWhen(tr(line.value))
            line.label == "Opening hours" -> remember(language, line.value) { displayMappedHours(line.value, language) }
            else -> remember(language, line.label, line.value) { localizedPlaceNote(line.label, line.value, language) }
        }
    val hairline = santiagoColors.hair
    val action = if (link != null) tr(if (link.startsWith("tel:")) "Phone" else "Website") else null
    val tap =
        if (link != null) {
            Modifier.heightIn(min = 48.dp).clickable(role = Role.Button, onClickLabel = action) { openUrl(link) }
        } else {
            Modifier.semantics(mergeDescendants = true) {}
        }
    Column(
        Modifier.fillMaxWidth()
            .drawBehind { drawLine(hairline, Offset(0f, 0f), Offset(size.width, 0f), 1.dp.toPx()) }
            .then(tap)
            .padding(vertical = 6.dp),
        verticalArrangement = Arrangement.Center,
    ) {
        if (line.label.isNotEmpty()) {
            Text(
                tr(line.label).uppercase(Locale.ROOT),
                fontSize = 11.sp,
                letterSpacing = 0.3.sp,
                color = santiagoColors.barSecondary,
                lineHeight = 15.sp,
            )
        }
        Text(
            value,
            fontSize = 13.sp,
            lineHeight = 18.sp,
            color = if (link != null) santiagoColors.accentInk else santiagoColors.barText,
        )
    }
}
