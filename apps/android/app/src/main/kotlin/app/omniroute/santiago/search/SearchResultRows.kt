package app.omniroute.santiago.search

import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.scale
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.isStation
import app.omniroute.santiago.places.OpenState
import app.omniroute.santiago.places.localizedPlaceTitle
import app.omniroute.santiago.storage.Recent
import app.omniroute.santiago.storage.SavedPlace
import app.omniroute.santiago.storage.SavedTrip
import app.omniroute.santiago.ui.SantiagoMotion
import app.omniroute.santiago.ui.displayName
import app.omniroute.santiago.ui.formatted
import app.omniroute.santiago.ui.tr
import kante.v1.Place
import kante.v1.PlaceKind

/** The fill of a pressed row; on dark glass it is outlined too ([NightGlassPressEdge]). */
private fun Modifier.pressWash(pressed: Boolean, palette: SearchPalette): Modifier {
    val washed = background(if (pressed) palette.pressed else Color.Transparent)
    return if (pressed && palette.nightGlass) washed.border(1.dp, NightGlassPressEdge) else washed
}

@Composable
private fun RowHairline(color: Color, startIndent: Dp = 62.dp) {
    HorizontalDivider(
        modifier = Modifier.padding(start = startIndent, end = 14.dp),
        color = color,
        thickness = 0.5.dp,
    )
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun ActiveSearchScopeRow(
    areaScoped: Boolean,
    openNow: Boolean,
    palette: SearchPalette,
    reducedMotion: Boolean,
    onClearArea: () -> Unit,
) {
    FlowRow(
        modifier = Modifier.fillMaxWidth().padding(start = 12.dp, end = 8.dp, top = 6.dp, bottom = 2.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        if (areaScoped) {
            Row(
                modifier =
                    Modifier.heightIn(min = 48.dp)
                        .clip(RoundedCornerShape(999.dp))
                        .chipWash(palette, RoundedCornerShape(999.dp))
                        .padding(start = 12.dp, end = 2.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                StrokedGlyph(
                    path = SearchGlyphs.FOLDED_MAP,
                    tint = palette.accentInk,
                    modifier = Modifier.size(15.dp),
                    strokeWidth = 2.1f,
                )
                Text(
                    text = tr("Search this area"),
                    fontSize = 13.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = palette.accentInk,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f, fill = false),
                )
                SearchIconButton(
                    contentDescription = tr("Clear"),
                    reducedMotion = reducedMotion,
                    onClick = onClearArea,
                ) {
                    StrokedGlyph(
                        path = SearchGlyphs.CLOSE,
                        tint = palette.barSecondary,
                        modifier = Modifier.size(14.dp),
                        strokeWidth = 2.2f,
                    )
                }
            }
        }
        if (openNow) {
            Box(
                modifier =
                    Modifier.heightIn(min = 32.dp)
                        .clip(RoundedCornerShape(999.dp))
                        .background(palette.openWash)
                        .padding(horizontal = 10.dp, vertical = 5.dp),
                contentAlignment = Alignment.Center,
            ) {
                Text(
                    text = tr("Open"),
                    fontSize = 12.5.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = palette.openGreen,
                    maxLines = 1,
                )
            }
        }
    }
}

@Composable
internal fun SavedPlaceRow(
    saved: SavedPlace,
    language: String,
    palette: SearchPalette,
    reducedMotion: Boolean,
    showTopHairline: Boolean,
    onClick: () -> Unit,
    onDepartures: () -> Unit,
) {
    val placeTitle = localizedPlaceTitle(saved.place, language)
    val detail = localizedPlaceSubtitle(saved.place, placeTitle, language)
    val sub = buildList {
        if (saved.role == "home") add(tr("Home")) else if (saved.role == "work") add(tr("Work"))
        if (saved.label != placeTitle && placeTitle.isNotBlank()) add(placeTitle)
        if (detail.isNotBlank() && detail != saved.label) add(detail)
    }
        .joinToString(" · ")
    val stacked = saved.place.isStation && LocalDensity.current.fontScale >= 1.5f
    val departures: (@Composable () -> Unit)? =
        if (saved.place.isStation) ({ InlineDeparturesChip(palette, onDepartures) }) else null
    SearchActionRow(
        badge = savedRoleBadge(saved.role, palette),
        title = saved.label,
        subtitle = sub,
        palette = palette,
        reducedMotion = reducedMotion,
        showTopHairline = showTopHairline,
        onClick = onClick,
        trailing = if (stacked) null else departures,
        bottomAction = if (stacked) departures else null,
    )
}

@Composable
internal fun SavedTripRow(
    trip: SavedTrip,
    palette: SearchPalette,
    reducedMotion: Boolean,
    showTopHairline: Boolean,
    onOpen: () -> Unit,
    onRemove: () -> Unit,
) {
    val title = "${trip.trip.from.displayName()} → ${trip.trip.to.displayName()}"
    val sub = "${formatted(trip.dep, "EEE d MMM · HH:mm")} – ${formatted(trip.arr, "HH:mm")}"
    SearchActionRow(
        badge = SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.BOOKMARK),
        title = title,
        subtitle = sub,
        palette = palette,
        reducedMotion = reducedMotion,
        showTopHairline = showTopHairline,
        onClick = onOpen,
        trailing = {
            SearchIconButton(
                contentDescription = tr("Remove from saved journeys"),
                reducedMotion = reducedMotion,
                onClick = onRemove,
            ) {
                StrokedGlyph(
                    path = SearchGlyphs.CLOSE,
                    tint = palette.barSecondary,
                    modifier = Modifier.size(15.dp),
                    strokeWidth = 2.0f,
                )
            }
        },
    )
}

@Composable
internal fun displayTitleFor(place: Place, fallback: String): String =
    if (place.kind == PlaceKind.PLACE_KIND_COORD && place.id.isBlank()) place.displayName() else fallback

@Composable
internal fun HistoryRow(
    rec: Recent,
    language: String,
    palette: SearchPalette,
    reducedMotion: Boolean,
    showTopHairline: Boolean,
    onOpen: () -> Unit,
    onRemove: () -> Unit,
) {
    val to = rec.destination
    val from = rec.origin
    val badge =
        when {
            from != null -> SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.TRIP_ROUTE)
            to != null -> placeBadge(to, palette)
            else -> categoryBadge(rec.label, palette)
        }
    val toTitle = to?.let { displayTitleFor(it, localizedPlaceTitle(it, language)) }.orEmpty()
    val fromTitle = from?.let { displayTitleFor(it, localizedPlaceTitle(it, language)) }.orEmpty()
    val title =
        when {
            from != null -> "$fromTitle → $toTitle"
            to != null -> toTitle
            else -> tr(rec.label)
        }
    val subtitle =
        when {
            from != null -> tr("Trip")
            to != null -> localizedPlaceSubtitle(to, toTitle, language)
            else -> tr("Category")
        }
    SearchActionRow(
        badge = badge,
        title = title,
        subtitle = subtitle,
        palette = palette,
        reducedMotion = reducedMotion,
        showTopHairline = showTopHairline,
        onClick = onOpen,
        trailing = { RemoveHistoryButton(palette, reducedMotion, onRemove) },
    )
}

@Composable
private fun RemoveHistoryButton(palette: SearchPalette, reducedMotion: Boolean, onRemove: () -> Unit) {
    SearchIconButton(
        contentDescription = tr("Remove from history"),
        reducedMotion = reducedMotion,
        onClick = onRemove,
    ) {
        StrokedGlyph(
            path = SearchGlyphs.CLOSE,
            tint = palette.barSecondary,
            modifier = Modifier.size(15.dp),
            strokeWidth = 2.0f,
        )
    }
}

@Composable
private fun FillSearchButton(palette: SearchPalette, reducedMotion: Boolean, onFill: () -> Unit) {
    val rtl = LocalLayoutDirection.current == LayoutDirection.Rtl
    SearchIconButton(
        contentDescription = tr("Fill in the search box"),
        reducedMotion = reducedMotion,
        onClick = onFill,
    ) {
        StrokedGlyph(
            path = SearchGlyphs.FILL_ARROW,
            tint = palette.barSecondary,
            modifier = Modifier.size(16.dp).graphicsLayer { if (rtl) scaleX = -1f },
            strokeWidth = 2.0f,
        )
    }
}

@Composable
internal fun TypedHistoryRow(
    rec: Recent,
    language: String,
    palette: SearchPalette,
    reducedMotion: Boolean,
    showTopHairline: Boolean,
    onOpen: () -> Unit,
    onRemove: () -> Unit,
    onFill: (() -> Unit)?,
) {
    val to = rec.destination
    val title = if (to != null) displayTitleFor(to, localizedPlaceTitle(to, language)) else tr(rec.label)
    val subtitle = if (to != null) localizedPlaceSubtitle(to, title, language) else tr("Category")
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val fontScale = LocalDensity.current.fontScale.coerceAtLeast(1f)
    val trailingCount = 1 + if (onFill != null) 1 else 0

    @Composable
    fun TrailingActions() {
        RemoveHistoryButton(palette, reducedMotion, onRemove)
        if (onFill != null) FillSearchButton(palette, reducedMotion, onFill)
    }

    BoxWithConstraints(Modifier.fillMaxWidth()) {
        val inlineTextWidth = maxWidth - 62.dp - (trailingCount * 48).dp - 8.dp
        val stackActions = inlineTextWidth < 130.dp || (inlineTextWidth < 150.dp && fontScale >= 1.7f)

        Column(Modifier.fillMaxWidth()) {
            if (showTopHairline) RowHairline(palette.hair)
            Row(
                modifier = Modifier.fillMaxWidth().padding(end = if (stackActions) 0.dp else 4.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Row(
                    modifier =
                        Modifier.weight(1f)
                            .pressWash(pressed, palette)
                            .clickable(
                                interactionSource = interaction,
                                indication = null,
                                role = Role.Button,
                                onClick = onOpen,
                            )
                            .heightIn(min = 56.dp)
                            .padding(
                                start = 14.dp,
                                end = if (stackActions) 14.dp else 4.dp,
                                top = 8.dp,
                                bottom = if (stackActions) 2.dp else 8.dp,
                            ),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Box(
                        modifier = Modifier.size(36.dp).clip(CircleShape).chipWash(palette, CircleShape),
                        contentAlignment = Alignment.Center,
                    ) {
                        StrokedGlyph(
                            path = SearchGlyphs.CLOCK,
                            tint = palette.barSecondary,
                            modifier = Modifier.size(18.dp),
                            strokeWidth = 2.1f,
                        )
                    }
                    Spacer(Modifier.width(12.dp))
                    Column(Modifier.weight(1f)) {
                        Text(
                            text = title,
                            fontSize = 16.5.sp,
                            lineHeight = 21.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = palette.barText,
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis,
                        )
                        if (subtitle.isNotBlank()) {
                            Text(
                                text = subtitle,
                                fontSize = 13.sp,
                                lineHeight = 17.sp,
                                color = palette.barSecondary,
                                maxLines = 2,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.padding(top = 1.dp),
                            )
                        }
                    }
                }
                if (!stackActions) TrailingActions()
            }
            if (stackActions) {
                Row(
                    modifier = Modifier.fillMaxWidth().padding(start = 62.dp, end = 4.dp, bottom = 2.dp),
                    horizontalArrangement = Arrangement.End,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    TrailingActions()
                }
            }
        }
    }
}

@Composable
internal fun SearchActionRow(
    badge: SearchBadgeSpec,
    title: String,
    subtitle: String,
    palette: SearchPalette,
    reducedMotion: Boolean,
    showTopHairline: Boolean,
    titleColor: Color = palette.barText,
    onClick: () -> Unit,
    trailing: (@Composable () -> Unit)? = null,
    bottomAction: (@Composable () -> Unit)? = null,
) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by
        animateFloatAsState(
            targetValue = if (pressed) 0.99f else 1f,
            animationSpec = SantiagoMotion.springTween(150, reducedMotion),
            label = "actionRowScale",
        )
    Column(Modifier.fillMaxWidth()) {
        if (showTopHairline) RowHairline(palette.hair)
        Row(
            modifier = Modifier.fillMaxWidth().padding(end = if (trailing != null) 4.dp else 0.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Row(
                modifier =
                    Modifier.weight(1f)
                        .scale(scale)
                        .pressWash(pressed, palette)
                        .clickable(
                            interactionSource = interaction,
                            indication = null,
                            role = Role.Button,
                            onClick = onClick,
                        )
                        .heightIn(min = if (bottomAction != null) 48.dp else 56.dp)
                        .padding(
                            start = 14.dp,
                            end = if (trailing != null) 4.dp else 14.dp,
                            top = 8.dp,
                            bottom = if (bottomAction != null) 2.dp else 8.dp,
                        ),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                SearchDiscBadge(spec = badge, discSize = 36.dp, glyphSize = 18.dp)
                Spacer(Modifier.width(12.dp))
                Column(Modifier.weight(1f)) {
                    Text(
                        text = title,
                        fontSize = 16.sp,
                        lineHeight = 21.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = titleColor,
                        maxLines = 3,
                        overflow = TextOverflow.Ellipsis,
                    )
                    if (subtitle.isNotBlank()) {
                        Text(
                            text = subtitle,
                            fontSize = 13.sp,
                            lineHeight = 17.sp,
                            color = palette.barSecondary,
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.padding(top = 1.dp),
                        )
                    }
                }
            }
            if (trailing != null) trailing()
        }
        if (bottomAction != null) {
            Row(
                modifier = Modifier.fillMaxWidth().padding(start = 62.dp, end = 12.dp, bottom = 2.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                bottomAction()
            }
        }
    }
}

@Composable
internal fun SeePlacesOnMapRow(
    count: Int,
    verb: String,
    palette: SearchPalette,
    reducedMotion: Boolean,
    showTopHairline: Boolean,
    onClick: () -> Unit,
) {
    val template = tr(if (verb == "See") "See {1} places on the map" else "Show {1} places on the map")
    SearchActionRow(
        badge = SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.FOLDED_MAP),
        title = template.replace("{1}", count.toString()),
        subtitle = "",
        palette = palette,
        reducedMotion = reducedMotion,
        showTopHairline = showTopHairline,
        titleColor = palette.accentInk,
        onClick = onClick,
    )
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun TypedPlaceResultRow(
    row: PreparedPlaceRow,
    palette: SearchPalette,
    reducedMotion: Boolean,
    showStar: Boolean,
    showTopHairline: Boolean,
    onSelect: () -> Unit,
    onDepartures: () -> Unit,
    onToggleStar: () -> Unit,
    onFill: (() -> Unit)?,
) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val title = displayTitleFor(row.place, row.titleText)
    val fontScale = LocalDensity.current.fontScale.coerceAtLeast(1f)
    val trailingCount = (if (showStar) 1 else 0) + (if (onFill != null) 1 else 0)

    @Composable
    fun TrailingActions() {
        if (showStar) {
            val starDesc =
                when (row.savedRole) {
                    "home" -> tr("Home")
                    "work" -> tr("Work")
                    "fav" -> tr("Remove from saved places")
                    else -> tr("Save this place")
                }
            SearchIconButton(
                contentDescription = starDesc,
                reducedMotion = reducedMotion,
                onClick = onToggleStar,
            ) {
                when (row.savedRole) {
                    "home" -> StrokedGlyph(SearchGlyphs.HOME, palette.accentInk, Modifier.size(17.dp))
                    "work" -> StrokedGlyph(SearchGlyphs.WORK, palette.accentInk, Modifier.size(17.dp))
                    "fav" -> StrokedGlyph(SearchGlyphs.STAR, Color(palette.sun), Modifier.size(18.dp), filled = true)
                    else ->
                        StrokedGlyph(SearchGlyphs.STAR, palette.barSecondary, Modifier.size(17.dp), strokeWidth = 1.85f)
                }
            }
        }
        if (onFill != null) FillSearchButton(palette, reducedMotion, onFill)
    }

    BoxWithConstraints(Modifier.fillMaxWidth()) {
        val inlineTrailingWidth = if (trailingCount > 0) (trailingCount * 48).dp + 4.dp else 0.dp
        val inlineTextWidth = maxWidth - 62.dp - inlineTrailingWidth - 4.dp
        // Stations already have a second row for Departures, so pairing Star/Fill there on compact or
        // large-font widths frees the station title without adding height. POIs/addresses keep icon-only
        // actions inline unless the text column would genuinely be crushed, avoiding orphan rows.
        val moveTrailingToSecondRow =
            trailingCount > 0 &&
                if (row.isStation) {
                    maxWidth < 360.dp || fontScale >= 1.25f
                } else {
                    inlineTextWidth < 130.dp || (inlineTextWidth < 150.dp && fontScale >= 1.7f)
                }
        val secondRowNeeded =
            (if (row.isStation) (92f * fontScale).dp else 0.dp) +
                (if (moveTrailingToSecondRow) (trailingCount * 48).dp else 0.dp) +
                8.dp
        val secondRowStart = if ((maxWidth - 62.dp - 4.dp) >= secondRowNeeded) 62.dp else 14.dp

        Column(Modifier.fillMaxWidth()) {
            if (showTopHairline) RowHairline(palette.hair)
            Row(
                modifier = Modifier.fillMaxWidth().padding(end = if (moveTrailingToSecondRow) 0.dp else 4.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Row(
                    modifier =
                        Modifier.weight(1f)
                            .pressWash(pressed, palette)
                            .clickable(
                                interactionSource = interaction,
                                indication = null,
                                role = Role.Button,
                                onClick = onSelect,
                            )
                            .heightIn(min = if (row.isStation || moveTrailingToSecondRow) 48.dp else 58.dp)
                            .padding(
                                start = 14.dp,
                                end = if (moveTrailingToSecondRow) 14.dp else 4.dp,
                                top = 8.dp,
                                bottom = if (row.isStation || moveTrailingToSecondRow) 2.dp else 8.dp,
                            ),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    SearchDiscBadge(spec = row.badge, discSize = 36.dp, glyphSize = 18.dp)
                    Spacer(Modifier.width(12.dp))

                    Column(Modifier.weight(1f)) {
                        Text(
                            text = title,
                            fontSize = 16.5.sp,
                            lineHeight = 21.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = palette.barText,
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis,
                        )

                        if (row.isStation) {
                            val prefix =
                                remember(row.subtitleText, row.distanceText) {
                                    listOf(row.subtitleText, row.distanceText)
                                        .filter { it.isNotBlank() }
                                        .joinToString(" · ")
                                }
                            if (prefix.isNotBlank()) {
                                Text(
                                    text = prefix,
                                    fontSize = 13.sp,
                                    lineHeight = 17.sp,
                                    color = palette.barSecondary,
                                    maxLines = 2,
                                    overflow = TextOverflow.Ellipsis,
                                    modifier = Modifier.padding(top = 1.dp),
                                )
                            }
                        } else {
                            val sub = placeSubtitle(row.openState, palette, row.subtitleText)
                            if (sub.isNotEmpty()) {
                                Text(
                                    text = sub,
                                    fontSize = 13.sp,
                                    lineHeight = 17.sp,
                                    color = palette.barSecondary,
                                    maxLines = 2,
                                    overflow = TextOverflow.Ellipsis,
                                    modifier = Modifier.padding(top = 1.dp),
                                )
                            }
                        }
                    }
                }

                if (!moveTrailingToSecondRow) {
                    TrailingActions()
                }
            }

            if (row.isStation || moveTrailingToSecondRow) {
                FlowRow(
                    modifier = Modifier.fillMaxWidth().padding(start = secondRowStart, end = 4.dp, bottom = 2.dp),
                    horizontalArrangement =
                        when {
                            row.isStation && moveTrailingToSecondRow -> Arrangement.SpaceBetween
                            !row.isStation && moveTrailingToSecondRow -> Arrangement.End
                            else -> Arrangement.Start
                        },
                    verticalArrangement = Arrangement.spacedBy(0.dp),
                    itemVerticalAlignment = Alignment.CenterVertically,
                ) {
                    if (row.isStation) {
                        InlineDeparturesChip(palette = palette, onClick = onDepartures)
                    }
                    if (moveTrailingToSecondRow) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            TrailingActions()
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun InlineDeparturesChip(
    palette: SearchPalette,
    onClick: () -> Unit,
) {
    val label = tr("Departures")
    Box(
        modifier =
            Modifier.heightIn(min = 48.dp)
                .widthIn(min = 48.dp)
                .clickable(role = Role.Button, onClick = onClick)
                .padding(top = 5.dp, end = 6.dp, bottom = 5.dp),
        contentAlignment = Alignment.CenterStart,
    ) {
        Row(
            modifier =
                Modifier.heightIn(min = 34.dp)
                    .clip(RoundedCornerShape(999.dp))
                    .chipWash(palette, RoundedCornerShape(999.dp))
                    .padding(horizontal = 10.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(5.dp),
        ) {
            StrokedGlyph(
                path = SearchGlyphs.DEPARTURES_BOARD,
                tint = palette.accentInk,
                modifier = Modifier.size(14.dp),
                strokeWidth = 2.1f,
            )
            Text(
                text = label,
                fontSize = 13.sp,
                lineHeight = 16.sp,
                fontWeight = FontWeight.SemiBold,
                color = palette.accentInk,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

@Composable
internal fun placeSubtitle(
    open: OpenState?,
    palette: SearchPalette,
    tail: String,
    detail: String = "",
): AnnotatedString {
    if (open == null) return remember(tail) { AnnotatedString(tail) }
    val openWord =
        tr(
            when {
                open.always -> "Open 24 hours"
                open.open == null -> "Public holiday · hours may differ"
                open.open -> "Open"
                else -> "Closed"
            },
        )
    val openColor =
        when (open.open) {
            null -> palette.sheetInk2
            true -> palette.openGreen
            false -> palette.alert
        }
    return remember(openWord, openColor, detail, tail) {
        buildAnnotatedString {
            withStyle(SpanStyle(color = openColor, fontWeight = FontWeight.SemiBold)) {
                append(openWord)
            }
            if (detail.isNotEmpty()) append(detail)
            if (tail.isNotBlank()) {
                append(" · ")
                append(tail)
            }
        }
    }
}

@Composable
internal fun ShowMoreRow(
    palette: SearchPalette,
    reducedMotion: Boolean,
    hiddenCount: Int = 0,
    onClick: () -> Unit,
) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by
        animateFloatAsState(
            targetValue = if (pressed) 0.99f else 1f,
            animationSpec = SantiagoMotion.springTween(150, reducedMotion),
            label = "showMoreScale",
        )
    Column(Modifier.fillMaxWidth()) {
        RowHairline(palette.hair)
        Row(
            modifier =
                Modifier.fillMaxWidth()
                    .scale(scale)
                    .pressWash(pressed, palette)
                    .clickable(
                        interactionSource = interaction,
                        indication = null,
                        role = Role.Button,
                        onClick = onClick,
                    )
                    .heightIn(min = 48.dp)
                    .padding(start = 62.dp, end = 16.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(
                text = tr("Show more…"),
                modifier = Modifier.weight(1f),
                fontSize = 14.sp,
                fontWeight = FontWeight.SemiBold,
                color = palette.accentInk,
            )
            if (hiddenCount > 0) {
                Box(
                    modifier =
                        Modifier.clip(RoundedCornerShape(999.dp))
                            .chipWash(palette, RoundedCornerShape(999.dp))
                            .padding(horizontal = 8.dp, vertical = 2.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    Text(
                        text = "+$hiddenCount",
                        fontSize = 12.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = palette.barSecondary,
                    )
                }
            }
        }
    }
}

/** Stands in for the answer in all of the [room], in pixels, that the card had before. */
@Composable
internal fun SearchingStatusRow(palette: SearchPalette, reducedMotion: Boolean, room: Int) {
    val density = LocalDensity.current
    val rows = remember { with(density) { ((room.toDp() - 4.dp) / 58.5.dp).toInt().coerceIn(3, 10) } }
    // Only read while drawing, so however many rows shimmer, a frame of it composes nothing.
    val offset =
        if (reducedMotion) null
        else {
            val transition = rememberInfiniteTransition(label = "searchRowSkeleton")
            transition.animateFloat(
                initialValue = -300f,
                targetValue = 900f,
                animationSpec =
                    infiniteRepeatable(
                        animation = tween(durationMillis = 1200, easing = LinearEasing),
                        repeatMode = RepeatMode.Restart,
                    ),
                label = "searchRowSkeletonOffset",
            )
        }
    val fill =
        remember(palette, offset) {
            val colors = listOf(palette.skeleton, palette.skeletonGlint, palette.skeleton)
            Modifier.drawBehind {
                if (offset == null) {
                    drawRect(palette.skeleton)
                } else {
                    val start = offset.value
                    drawRect(Brush.linearGradient(colors, start = Offset(start, 0f), end = Offset(start + 260f, 0f)))
                }
            }
        }
    val searchingLabel = tr("Searching…")
    Column(Modifier.fillMaxWidth().semantics { contentDescription = searchingLabel }) {
        repeat(rows) { idx ->
            if (idx > 0) RowHairline(palette.hair)
            Row(
                modifier = Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 11.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Box(Modifier.size(36.dp).clip(CircleShape).then(fill))
                Spacer(Modifier.width(12.dp))
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Box(
                        Modifier.fillMaxWidth(if (idx % 3 == 1) 0.48f else 0.62f)
                            .height(14.dp)
                            .clip(RoundedCornerShape(6.dp))
                            .then(fill),
                    )
                    Box(
                        Modifier.fillMaxWidth(if (idx % 3 == 2) 0.36f else 0.44f)
                            .height(11.dp)
                            .clip(RoundedCornerShape(5.dp))
                            .then(fill),
                    )
                }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun EmptySearchRow(
    palette: SearchPalette,
    onChooseOnMap: () -> Unit,
    onDepartures: (() -> Unit)? = null,
) {
    Column(
        modifier = Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 22.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Box(
            modifier = Modifier.size(44.dp).clip(CircleShape).chipWash(palette, CircleShape),
            contentAlignment = Alignment.Center,
        ) {
            StrokedGlyph(
                path = SearchGlyphs.SEARCH,
                tint = palette.barSecondary,
                modifier = Modifier.size(20.dp),
                strokeWidth = 2.0f,
            )
        }
        Text(
            text = tr("No results"),
            fontSize = 15.sp,
            fontWeight = FontWeight.SemiBold,
            color = palette.barText,
            textAlign = TextAlign.Center,
        )
        FlowRow(
            horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally),
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            HeaderActionLink(
                label = tr("Choose on map"),
                color = palette.accentInk,
                onClick = onChooseOnMap,
            )
            if (onDepartures != null) {
                HeaderActionLink(
                    label = tr("Departures"),
                    color = palette.accentInk,
                    onClick = onDepartures,
                )
            }
        }
    }
}
