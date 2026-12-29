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
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.itemsIndexed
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
import androidx.compose.ui.draw.scale
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.Planner
import app.omniroute.santiago.places.OpenState
import app.omniroute.santiago.ui.SantiagoMotion
import app.omniroute.santiago.ui.currentTranslationSnapshot
import app.omniroute.santiago.ui.tr
import java.util.Locale

private val SHORT_DAYS = listOf("Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun")

/** Retain the list while a place covers it and freeze its last results for the exit animation. */
internal data class CategoryPage(val category: Category, val list: LazyListState, val results: SearchResults?)

@Composable
internal fun rememberCategoryPage(model: Planner): CategoryPage? {
    val category = model.category ?: return null
    val list = remember(category, model.searchArea, model.searchAttempt) { LazyListState() }
    return CategoryPage(category, list, model.searchReply)
}

@Composable
internal fun CategoryPlaceSheet(
    category: Category,
    results: SearchResults?,
    rows: List<PreparedPlaceRow>,
    busy: Boolean,
    list: LazyListState,
    palette: SearchPalette,
    reducedMotion: Boolean,
    pickingRole: Boolean,
    announcement: String,
    onSearchArea: () -> Unit,
    onRetry: () -> Unit,
    onClose: () -> Unit,
    onSelectPlace: (PreparedPlaceRow) -> Unit,
    modifier: Modifier = Modifier,
) {
    // Never pass synthetic raw user queries ("“Migros”") to tr(); only static category labels.
    val isSyntheticQuery = category.tags.isEmpty()
    val headingText = if (isSyntheticQuery) category.label else tr(category.label)

    val subtitleText =
        when {
            busy && rows.isEmpty() -> {
                if (!isSyntheticQuery) {
                    tr("Finding the best {1} here…")
                        .replace(
                            "{1}",
                            headingText.lowercase(Locale.forLanguageTag(currentTranslationSnapshot().language)),
                        )
                } else {
                    tr("Searching…")
                }
            }
            results != null -> {
                val count = rows.size
                val countLabel = tr(if (count == 1) "{1} place" else "{1} places").replace("{1}", count.toString())
                val around = results.around
                buildList {
                        if (around != null) add("${tr("Near")} ${around.name}")
                        add(countLabel)
                        if (results.openNow) add(tr("Open"))
                    }
                    .joinToString(" · ")
            }
            else -> ""
        }

    Column(
        modifier = modifier.fillMaxWidth().background(palette.sheetSurface),
    ) {
        if (announcement.isNotEmpty()) {
            Box(
                Modifier.size(0.dp).semantics {
                    liveRegion = LiveRegionMode.Polite
                    contentDescription = announcement
                },
            )
        }

        // .ps-head — keep title full-width beside Close, and place "Search this area" on its own responsive row
        Column(
            modifier = Modifier.fillMaxWidth().padding(start = 16.dp, end = 10.dp, top = 4.dp, bottom = 10.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.Top,
            ) {
                Column(Modifier.weight(1f).padding(top = 6.dp, end = 8.dp)) {
                    Text(
                        text = headingText,
                        modifier = Modifier.semantics { heading() },
                        fontSize = 18.sp,
                        lineHeight = 23.sp,
                        fontWeight = FontWeight.Bold,
                        letterSpacing = (-0.2).sp,
                        color = palette.sheetInk,
                        maxLines = 3,
                        overflow = TextOverflow.Ellipsis,
                    )
                    if (subtitleText.isNotBlank()) {
                        Text(
                            text = subtitleText,
                            fontSize = 13.sp,
                            lineHeight = 17.sp,
                            color = palette.sheetInk3,
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.padding(top = 2.dp),
                        )
                    }
                }

                val closeDesc = tr("Close")
                SearchIconButton(
                    contentDescription = closeDesc,
                    reducedMotion = reducedMotion,
                    onClick = onClose,
                ) {
                    Box(
                        modifier = Modifier.size(36.dp).clip(CircleShape).background(palette.sheetTonal),
                        contentAlignment = Alignment.Center,
                    ) {
                        StrokedGlyph(
                            path = SearchGlyphs.CLOSE,
                            tint = palette.sheetInk2,
                            modifier = Modifier.size(16.dp),
                            strokeWidth = 2.2f,
                        )
                    }
                }
            }

            SearchAreaPill(
                palette = palette,
                reducedMotion = reducedMotion,
                onClick = onSearchArea,
                modifier = Modifier.padding(top = 4.dp, end = 6.dp),
            )
        }

        HorizontalDivider(color = palette.sheetLine, thickness = 0.5.dp)

        // .ps-body
        LazyColumn(
            state = list,
            modifier = Modifier.fillMaxWidth().weight(1f, fill = false),
            contentPadding = PaddingValues(bottom = 20.dp),
        ) {
            if (results?.offline == true) {
                item(key = "sheet-outage") {
                    OutageBanner(
                        message = tr("Search is unavailable. Showing only places of this kind saved on this device."),
                        palette = palette,
                        onRetry = onRetry,
                    )
                }
            }

            if (busy && rows.isEmpty()) {
                items(4, key = { "skel:$it" }) {
                    CategorySkeletonCard(palette = palette, reducedMotion = reducedMotion)
                }
            } else if (!busy && results != null && rows.isEmpty() && !results.offline) {
                item(key = "sheet-empty") {
                    Column(
                        modifier = Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 28.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(10.dp),
                    ) {
                        Box(
                            modifier = Modifier.size(44.dp).clip(CircleShape).background(palette.sheetTonal),
                            contentAlignment = Alignment.Center,
                        ) {
                            StrokedGlyph(
                                path = SearchGlyphs.SEARCH,
                                tint = palette.sheetInk3,
                                modifier = Modifier.size(20.dp),
                                strokeWidth = 2.0f,
                            )
                        }
                        Text(
                            text =
                                tr(
                                    if (results.openNow) "Nothing open found here right now."
                                    else "Nothing found here.",
                                ),
                            fontSize = 14.5.sp,
                            color = palette.sheetInk2,
                            textAlign = TextAlign.Center,
                        )
                        HeaderActionLink(
                            label = tr("Retry"),
                            color = palette.accentInk,
                            onClick = onRetry,
                        )
                    }
                }
            } else {
                itemsIndexed(
                    rows,
                    key = { _, r -> r.key },
                    contentType = { _, _ -> "cat-place" },
                ) { idx, row ->
                    CategoryPlaceRow(
                        row = row,
                        palette = palette,
                        showTopHairline = idx > 0,
                        pickingRole = pickingRole,
                        onClick = { onSelectPlace(row) },
                    )
                }
                if (rows.isNotEmpty()) {
                    item(key = "sheet-osm-credit") {
                        OsmCreditFooter(color = palette.sheetInk3)
                    }
                }
            }
        }
    }
}

@Composable
private fun SearchAreaPill(
    palette: SearchPalette,
    reducedMotion: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by
        animateFloatAsState(
            targetValue = if (pressed) 0.95f else 1f,
            animationSpec = SantiagoMotion.springTween(170, reducedMotion),
            label = "areaPillScale",
        )
    Box(
        modifier =
            modifier
                .heightIn(min = 48.dp)
                .scale(scale)
                .clickable(
                    interactionSource = interaction,
                    indication = null,
                    role = Role.Button,
                    onClick = onClick,
                ),
        contentAlignment = Alignment.CenterStart,
    ) {
        Row(
            modifier =
                Modifier.heightIn(min = 36.dp)
                    .clip(RoundedCornerShape(18.dp))
                    .background(if (pressed) palette.sheetTonal2 else palette.sheetTonal)
                    .padding(horizontal = 12.dp, vertical = 7.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            StrokedGlyph(
                path = SearchGlyphs.SEARCH,
                tint = palette.accentInk,
                modifier = Modifier.size(14.dp),
                strokeWidth = 2.2f,
            )
            Text(
                text = tr("Search this area"),
                fontSize = 13.sp,
                lineHeight = 17.sp,
                fontWeight = FontWeight.SemiBold,
                color = palette.accentInk,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

@Composable
private fun CategorySkeletonCard(
    palette: SearchPalette,
    reducedMotion: Boolean,
) {
    val brush =
        if (reducedMotion) {
            SolidColor(palette.sheetTonal)
        } else {
            val transition = rememberInfiniteTransition(label = "psSkeleton")
            val offset by
                transition.animateFloat(
                    initialValue = -300f,
                    targetValue = 900f,
                    animationSpec =
                        infiniteRepeatable(
                            animation = tween(durationMillis = 1250, easing = LinearEasing),
                            repeatMode = RepeatMode.Restart,
                        ),
                    label = "psSkeletonOffset",
                )
            Brush.linearGradient(
                colors = listOf(palette.sheetTonal, palette.sheetTonal2, palette.sheetTonal),
                start = Offset(offset, 0f),
                end = Offset(offset + 280f, 0f),
            )
        }

    Row(
        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f).padding(end = 16.dp), verticalArrangement = Arrangement.spacedBy(7.dp)) {
            Box(Modifier.fillMaxWidth(0.58f).height(15.dp).clip(RoundedCornerShape(6.dp)).background(brush))
            Box(Modifier.fillMaxWidth(0.36f).height(12.dp).clip(RoundedCornerShape(5.dp)).background(brush))
            Box(Modifier.fillMaxWidth(0.72f).height(12.dp).clip(RoundedCornerShape(5.dp)).background(brush))
        }
        Box(Modifier.size(44.dp).clip(CircleShape).background(brush))
    }
}

@Composable
internal fun CategoryPlaceRow(
    row: PreparedPlaceRow,
    palette: SearchPalette,
    showTopHairline: Boolean,
    pickingRole: Boolean,
    onClick: () -> Unit,
) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val title = displayTitleFor(row.place, row.titleText)
    val metaLine = buildCategoryMetaLine(row, palette)
    val showKind = row.kindLine.isNotBlank() && !row.kindLine.equals(title, ignoreCase = true)

    Column(Modifier.fillMaxWidth()) {
        if (showTopHairline) {
            HorizontalDivider(
                modifier = Modifier.padding(horizontal = 16.dp),
                color = palette.sheetLine,
                thickness = 0.5.dp,
            )
        }
        Row(
            modifier =
                Modifier.fillMaxWidth()
                    .background(if (pressed) palette.sheetTonal.copy(alpha = 0.65f) else Color.Transparent)
                    .clickable(
                        interactionSource = interaction,
                        indication = null,
                        role = Role.Button,
                        onClick = onClick,
                    )
                    .heightIn(min = 70.dp)
                    .padding(horizontal = 16.dp, vertical = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Column(Modifier.weight(1f).padding(end = 14.dp)) {
                Text(
                    text = title,
                    fontSize = 16.sp,
                    lineHeight = 21.sp,
                    fontWeight = FontWeight.Bold,
                    color = palette.sheetInk,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
                if (showKind) {
                    Text(
                        text = row.kindLine,
                        fontSize = 13.5.sp,
                        lineHeight = 18.sp,
                        color = palette.sheetInk2,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.padding(top = 1.dp),
                    )
                }
                if (metaLine.isNotEmpty()) {
                    Text(
                        text = metaLine,
                        fontSize = 13.5.sp,
                        lineHeight = 18.sp,
                        color = palette.sheetInk3,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.padding(top = 2.dp),
                    )
                }
            }

            Box(contentAlignment = Alignment.BottomEnd) {
                SearchDiscBadge(
                    spec = row.badge,
                    discSize = 44.dp,
                    glyphSize = 22.dp,
                )
                if (!pickingRole && row.savedRole != null) {
                    Box(
                        modifier =
                            Modifier.size(18.dp)
                                .clip(CircleShape)
                                .background(Color(palette.sun))
                                .border(1.5.dp, palette.sheetSurface, CircleShape),
                        contentAlignment = Alignment.Center,
                    ) {
                        StrokedGlyph(
                            path = SearchGlyphs.STAR,
                            tint = Color(palette.onSun),
                            modifier = Modifier.size(10.dp),
                            strokeWidth = 2.2f,
                            filled = true,
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun buildCategoryMetaLine(row: PreparedPlaceRow, palette: SearchPalette): AnnotatedString {
    val open = row.openState
    val tail =
        remember(row.distanceText, row.addressText) {
            listOf(row.distanceText, row.addressText).filter { it.isNotBlank() }.joinToString(" · ")
        }
    val detailText =
        if (open == null || open.always || open.verb == null) ""
        else {
            val verbWord = tr(open.verb)
            val dayPrefix =
                when (open.day) {
                    null -> ""
                    OpenState.TOMORROW -> tr("tomorrow") + " "
                    else -> SHORT_DAYS.getOrNull(open.day)?.let { tr(it) + " " }.orEmpty()
                }
            " · $verbWord $dayPrefix${open.time.orEmpty()}"
        }

    return placeSubtitle(open, palette, tail, detailText)
}
