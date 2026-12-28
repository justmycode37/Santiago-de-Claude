package app.omniroute.santiago.community

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.ui.SantiagoMotion
import app.omniroute.santiago.ui.currentTranslationSnapshot
import app.omniroute.santiago.ui.isReducedMotion
import app.omniroute.santiago.ui.rememberPressScale
import app.omniroute.santiago.ui.santiagoColors
import app.omniroute.santiago.ui.tr
import java.net.URI
import java.util.Locale

/** An event in the list, with how far it is from where the map is centred. */
internal class EventRow(val event: CommunityEvent, val meters: Double)

internal data class ForYouSwitch(
    val title: String,
    val note: String?,
    val get: (EventFilters) -> Boolean,
    val set: (EventFilters, Boolean) -> EventFilters,
)

/** The switches of Settings › "Events for you", as chips. */
internal val forYouSwitches =
    listOf(
        ForYouSwitch(
            "New to Switzerland",
            "Language courses and help for newcomers",
            { it.newcomer },
            { f, on -> f.copy(newcomer = on) },
        ),
        ForYouSwitch("Blind or low vision", null, { it.lowVision }, { f, on -> f.copy(lowVision = on) }),
        ForYouSwitch("Free food", null, { it.freeFood }, { f, on -> f.copy(freeFood = on) }),
        ForYouSwitch("Women’s groups", null, { it.women }, { f, on -> f.copy(women = on) }),
        ForYouSwitch(
            "Adaptive sport",
            "Sport for disabled people",
            { it.adaptiveSport },
            { f, on -> f.copy(adaptiveSport = on) },
        ),
    )

private data class SwitchBadge(val glyph: String, val fill: Long, val ink: Long)

private fun forYouBadge(title: String): SwitchBadge =
    when (title) {
        "New to Switzerland" -> SwitchBadge(EventKind.LANGUAGE.glyph, 0xFF344D77L, 0xFFFFFFFFL)
        "Blind or low vision" -> SwitchBadge(CommunityGlyphs.LowVision, 0xFFC55A82L, 0xFFFFFFFFL)
        "Free food" -> SwitchBadge(EventKind.FOOD.glyph, 0xFFFF7241L, 0xFFFFFFFFL)
        "Women’s groups" -> SwitchBadge(CommunityGlyphs.Women, 0xFFC55A82L, 0xFFFFFFFFL)
        "Adaptive sport" -> SwitchBadge(EventKind.SPORT.glyph, 0xFFFFD34BL, 0xFF344D77L)
        else -> SwitchBadge(CommunityGlyphs.Calendar, 0xFF344D77L, 0xFFFFFFFFL)
    }

@Composable
internal fun SearchField(
    value: String,
    onChange: (String) -> Unit,
    placeholder: String,
    modifier: Modifier = Modifier,
) {
    val colors = santiagoColors
    OutlinedTextField(
        value = value,
        onValueChange = onChange,
        singleLine = true,
        modifier = modifier.fillMaxWidth().testTag("community-search-field"),
        placeholder = {
            Text(
                text = placeholder,
                color = colors.barSecondary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        },
        leadingIcon = {
            GlyphIcon(
                path = CommunityGlyphs.Search,
                tint = colors.barSecondary,
                modifier = Modifier.size(18.dp),
                stroke = 2.4f,
            )
        },
        trailingIcon = {
            if (value.isNotEmpty()) {
                val clearLabel = tr("Clear")
                IconButton(
                    onClick = { onChange("") },
                    modifier = Modifier.semantics { contentDescription = clearLabel },
                ) {
                    Box(
                        modifier = Modifier.size(20.dp).clip(CircleShape).background(colors.clearBg),
                        contentAlignment = Alignment.Center,
                    ) {
                        GlyphIcon(
                            path = CommunityGlyphs.Close,
                            tint = colors.barBg,
                            modifier = Modifier.size(10.dp),
                            stroke = 3f,
                        )
                    }
                }
            }
        },
        shape = RoundedCornerShape(12.dp),
        colors =
            OutlinedTextFieldDefaults.colors(
                focusedContainerColor = colors.rowBg,
                unfocusedContainerColor = colors.rowBg,
                focusedBorderColor = colors.userBlue,
                unfocusedBorderColor = Color.Transparent,
                focusedTextColor = colors.barText,
                unfocusedTextColor = colors.barText,
                cursorColor = colors.userBlue,
            ),
    )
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
        SearchField(
            query,
            onQuery,
            tr("Search events, towns, courses"),
            Modifier.padding(horizontal = 16.dp, vertical = 6.dp),
        )
    }
    item("foryou") {
        CommunitySectionHeader(tr("Events for you"))
        LazyRow(
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            contentPadding = PaddingValues(horizontal = 16.dp),
        ) {
            items(forYouSwitches, key = { it.title }) { s ->
                val badge = forYouBadge(s.title)
                val dark = santiagoColors.isDark
                CommunityFilterPill(
                    label = tr(s.title),
                    selected = s.get(filters),
                    onClick = { onFilters(s.set(filters, !s.get(filters))) },
                    leading = { GlyphBadge(badge.glyph, pinColor(badge.fill, dark), badge.ink, 20.dp) },
                )
            }
        }
    }
    item("kinds") {
        CommunitySectionHeader(tr("Kind"))
        LazyRow(
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            contentPadding = PaddingValues(horizontal = 16.dp),
        ) {
            item("language-courses") {
                CommunityFilterPill(
                    label = tr("Language courses"),
                    selected = filters.languageCourses,
                    onClick = { onFilters(filters.copy(languageCourses = !filters.languageCourses)) },
                    leading = { CommunityKindBadge(EventKind.LANGUAGE, 20.dp) },
                )
            }
            items(EventKind.entries.toList(), key = { it.key }) { kind ->
                val on = kind.key in filters.kinds
                CommunityFilterPill(
                    label = tr(kind.label),
                    selected = on,
                    enabled = !filters.languageCourses,
                    onClick = {
                        onFilters(filters.copy(kinds = if (on) filters.kinds - kind.key else filters.kinds + kind.key))
                    },
                    leading = { CommunityKindBadge(kind, 20.dp) },
                )
            }
        }
    }
    item("layer") {
        Surface(
            modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp),
            shape = RoundedCornerShape(16.dp),
            color = santiagoColors.rowBg,
        ) {
            CommunitySwitchRow(
                title = tr("Show events on the map"),
                note = tr("Stays on after you close this"),
                checked = layerOn,
                glyphPath = CommunityGlyphs.Calendar,
                tileFill = 0xFFC55A82L,
                tileInk = 0xFFFFFFFFL,
                onCheckedChange = onLayer,
            )
        }
    }
    if (gallery.size >= 2) {
        item("gallery") {
            CommunitySectionHeader(tr("Pictures from events nearby"))
            LazyRow(
                horizontalArrangement = Arrangement.spacedBy(10.dp),
                contentPadding = PaddingValues(horizontal = 16.dp),
            ) {
                items(gallery, key = { it.id }) { GalleryCard(it) { onOpen(it) } }
            }
        }
    }
    item("count") {
        val text =
            when {
                !loaded -> tr("Loading events…")
                total == 0 -> tr("No events match. Change the filters or the search.")
                total == 1 -> tr("1 event, nearest first")
                else -> "$total ${tr("events, nearest first")}"
            }
        Text(
            text = text,
            style = MaterialTheme.typography.labelLarge,
            fontSize = 13.sp,
            fontWeight = FontWeight.SemiBold,
            color = santiagoColors.barSecondary,
            modifier =
                Modifier.padding(start = 16.dp, end = 16.dp, top = 14.dp, bottom = 6.dp).semantics {
                    liveRegion = LiveRegionMode.Polite
                },
        )
    }
    val shown = rows.take(visibleCount)
    items(shown, key = { it.event.id }) { row ->
        EventListItem(row) { onOpen(row.event) }
        HorizontalDivider(
            modifier = Modifier.padding(start = 84.dp),
            thickness = 0.5.dp,
            color = santiagoColors.hair,
        )
    }
    if (rows.size > visibleCount) {
        item("more") {
            ShowMoreButton(label = tr("Show more"), onClick = onMore)
        }
    }
    item("note") {
        Text(
            text = tr("Times and places come from the organisers’ own pages: check with them before you go."),
            style = MaterialTheme.typography.bodySmall,
            color = santiagoColors.barSecondary,
            modifier = Modifier.padding(16.dp),
        )
    }
}

@Composable
private fun ShowMoreButton(label: String, onClick: () -> Unit) {
    val colors = santiagoColors
    val reduced = isReducedMotion
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by
        animateFloatAsState(
            targetValue = rememberPressScale(interaction, 0.98f),
            animationSpec = SantiagoMotion.springTween(180, reduced),
            label = "showMoreScale",
        )
    val bg by
        animateColorAsState(
            targetValue = if (pressed) colors.settingsFill else colors.rowBg,
            animationSpec = SantiagoMotion.easeTween(120, reduced),
            label = "showMoreBg",
        )
    Box(
        modifier =
            Modifier.fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 10.dp)
                .scale(scale)
                .heightIn(min = 48.dp)
                .clip(RoundedCornerShape(14.dp))
                .background(bg)
                .clickable(
                    role = Role.Button,
                    interactionSource = interaction,
                    indication = null,
                    onClick = onClick,
                )
                .padding(horizontal = 16.dp, vertical = 10.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = label,
            color = colors.accentInk,
            fontSize = 15.sp,
            fontWeight = FontWeight.SemiBold,
        )
    }
}

@Composable
private fun GalleryCard(event: CommunityEvent, onClick: () -> Unit) {
    val colors = santiagoColors
    val reduced = isReducedMotion
    val accent = communityAccent(event.kind.fill, colors.isDark)
    val picture = rememberPicture(event.image, 360)
    val interaction = remember { MutableInteractionSource() }
    val scale by
        animateFloatAsState(
            targetValue = rememberPressScale(interaction, 0.97f),
            animationSpec = SantiagoMotion.springTween(180, reduced),
            label = "galleryCardScale",
        )
    Surface(
        shape = RoundedCornerShape(16.dp),
        color = colors.barBg,
        border = BorderStroke(0.5.dp, colors.hair),
        shadowElevation = 2.dp,
        modifier =
            Modifier.width(156.dp)
                .scale(scale)
                .clip(RoundedCornerShape(16.dp))
                .clickable(
                    role = Role.Button,
                    interactionSource = interaction,
                    indication = null,
                    onClick = onClick,
                )
                .semantics(mergeDescendants = true) {},
    ) {
        Column {
            Box(
                modifier =
                    Modifier.fillMaxWidth()
                        .height(100.dp)
                        .background(Brush.linearGradient(listOf(accent, eventHeroEndColor(accent)))),
                contentAlignment = Alignment.Center,
            ) {
                if (picture != null) {
                    Image(picture, null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
                } else {
                    GlyphIcon(event.kind.glyph, Color(event.kind.ink), Modifier.size(38.dp), 1.8f)
                }
            }
            Column(Modifier.padding(horizontal = 9.dp, vertical = 7.dp)) {
                Text(
                    text = tr(event.title),
                    color = colors.barText,
                    fontSize = 13.sp,
                    lineHeight = 16.sp,
                    fontWeight = FontWeight.Bold,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
                Text(
                    text = (if (event.areaOnly) tr("Town area") + " · " else "") + eventWhen(event.whenText),
                    color = colors.barSecondary,
                    fontSize = 11.sp,
                    lineHeight = 14.sp,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.padding(top = 3.dp),
                )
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
        CommunityKindBadge(event.kind, 56.dp)
    }
}

@Composable
private fun EventListItem(row: EventRow, onClick: () -> Unit) {
    val e = row.event
    val colors = santiagoColors
    val reduced = isReducedMotion
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val bg by
        animateColorAsState(
            targetValue = if (pressed) colors.pressed else Color.Transparent,
            animationSpec = SantiagoMotion.easeTween(120, reduced),
            label = "eventRowBg",
        )
    Row(
        modifier =
            Modifier.fillMaxWidth()
                .background(bg)
                .clickable(
                    role = Role.Button,
                    interactionSource = interaction,
                    indication = null,
                    onClick = onClick,
                )
                .semantics(mergeDescendants = true) {}
                .padding(horizontal = 16.dp, vertical = 11.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        EventThumb(e)
        Column(Modifier.weight(1f)) {
            Text(
                text = tr(e.title),
                style = MaterialTheme.typography.titleSmall,
                fontWeight = FontWeight.SemiBold,
                color = colors.barText,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
            Text(
                text = (if (e.areaOnly) tr("Town area") + " · " else "") + eventWhen(e.whenText),
                style = MaterialTheme.typography.bodySmall,
                color = colors.barSecondary,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.padding(top = 2.dp),
            )
            val meta = listOf(e.city, distanceText(row.meters)).filter { it.isNotEmpty() }.joinToString(" · ")
            if (meta.isNotEmpty()) {
                Text(
                    text = meta,
                    style = MaterialTheme.typography.bodySmall,
                    color = colors.barSecondary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
    }
}

@Composable
private fun EventInfoRow(glyphPath: String, primary: String, secondary: String? = null) {
    val colors = santiagoColors
    Row(
        modifier = Modifier.fillMaxWidth().semantics(mergeDescendants = true) {}.padding(vertical = 10.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        GlyphIcon(
            path = glyphPath,
            tint = colors.barText,
            modifier = Modifier.size(22.dp),
            stroke = 2.4f,
        )
        Column(Modifier.weight(1f)) {
            Text(
                text = primary,
                fontSize = 16.sp,
                lineHeight = 21.sp,
                color = colors.barText,
            )
            if (!secondary.isNullOrEmpty()) {
                Text(
                    text = secondary,
                    fontSize = 13.sp,
                    lineHeight = 18.sp,
                    color = colors.barSecondary,
                    modifier = Modifier.padding(top = 1.dp),
                )
            }
        }
    }
}

internal fun hostOf(url: String): String = runCatching { URI(url).host?.removePrefix("www.") }.getOrNull() ?: url

/**
 * An event's own page (web `.ev-page`): hero with pinned Back FAB, grouped rows, who it's for, pin siblings, actions,
 * and credits.
 */
@Composable
internal fun EventDetail(
    event: CommunityEvent,
    atPin: List<CommunityEvent>,
    onSelect: (CommunityEvent) -> Unit,
    onBack: () -> Unit,
    onDirections: () -> Unit,
    onOpenUrl: (String) -> Unit,
) {
    val colors = santiagoColors
    val compactHeight = LocalConfiguration.current.screenHeightDp < 520
    val heroHeight = if (compactHeight) 140.dp else 204.dp
    val rtl = LocalLayoutDirection.current == LayoutDirection.Rtl
    val language = currentTranslationSnapshot().language
    val locale = remember(language) { Locale.forLanguageTag(language) }
    val picture = rememberPicture(event.image, 960)
    val accent = communityAccent(event.kind.fill, colors.isDark)
    val scrollState = rememberScrollState()
    LaunchedEffect(event.id) { scrollState.scrollTo(0) }

    Box(Modifier.fillMaxWidth().testTag("community-event-detail")) {
        Column(Modifier.fillMaxWidth().verticalScroll(scrollState)) {
            // Web .ev-hero: diagonal gradient + decorative circles + 84dp glyph (or event photo)
            Box(
                modifier =
                    Modifier.fillMaxWidth()
                        .height(heroHeight)
                        .background(Brush.linearGradient(listOf(accent, eventHeroEndColor(accent)))),
            ) {
                if (picture != null) {
                    Image(picture, null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
                } else {
                    Canvas(Modifier.fillMaxSize()) {
                        val ringColor = Color.White.copy(alpha = 0.13f)
                        val beforeRadius = 130.dp.toPx()
                        val afterRadius = 75.dp.toPx()
                        val beforeX = if (rtl) 50.dp.toPx() else size.width - 50.dp.toPx()
                        val afterX = if (rtl) size.width - 35.dp.toPx() else 35.dp.toPx()
                        drawCircle(ringColor, beforeRadius, Offset(beforeX, 40.dp.toPx()))
                        drawCircle(ringColor, afterRadius, Offset(afterX, size.height - 15.dp.toPx()))
                    }
                    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                        GlyphIcon(event.kind.glyph, Color(event.kind.ink), Modifier.size(84.dp), 1.8f)
                    }
                }
            }

            Column(Modifier.padding(horizontal = 20.dp, vertical = 18.dp)) {
                Text(
                    text = tr(event.kind.label).uppercase(locale),
                    fontSize = 13.sp,
                    lineHeight = 17.sp,
                    fontWeight = FontWeight.Bold,
                    letterSpacing = 0.5.sp,
                    color = eventCategoryInk(accent, colors.barText),
                )
                Text(
                    text = tr(event.title),
                    fontSize = 26.sp,
                    lineHeight = 30.sp,
                    fontWeight = FontWeight.Bold,
                    letterSpacing = (-0.25).sp,
                    color = colors.barText,
                    modifier = Modifier.padding(top = 6.dp, bottom = 18.dp).semantics { heading() },
                )

                // Web .ev-rows grouped rounded info card
                Surface(
                    modifier = Modifier.fillMaxWidth().padding(bottom = 20.dp),
                    shape = RoundedCornerShape(14.dp),
                    color = colors.rowBg,
                ) {
                    Column(Modifier.padding(horizontal = 14.dp, vertical = 4.dp)) {
                        EventInfoRow(CommunityGlyphs.Calendar, eventWhen(event.whenText))
                        HorizontalDivider(thickness = 0.5.dp, color = colors.hair)
                        EventInfoRow(
                            glyphPath = CommunityGlyphs.Pin,
                            primary = event.venue,
                            secondary =
                                if (event.venue.lowercase().contains(event.city.lowercase())) null else event.city,
                        )
                        HorizontalDivider(thickness = 0.5.dp, color = colors.hair)
                        EventInfoRow(CommunityGlyphs.Ticket, tr(event.cost), tr(event.attendance))
                    }
                }

                if (event.areaOnly) {
                    Text(
                        text = tr("Only the town is known: the pin is in the town, not at the venue."),
                        style = MaterialTheme.typography.bodySmall,
                        color = colors.barSecondary,
                        modifier = Modifier.padding(bottom = 12.dp),
                    )
                }

                if (event.about.isNotBlank()) {
                    Text(
                        text = tr(event.about),
                        fontSize = 16.sp,
                        lineHeight = 23.sp,
                        color = colors.barText,
                        modifier = Modifier.padding(bottom = 20.dp),
                    )
                }

                if (event.audience.isNotBlank()) {
                    Text(
                        text = tr("Who it’s for"),
                        fontSize = 20.sp,
                        lineHeight = 25.sp,
                        fontWeight = FontWeight.Bold,
                        color = colors.barText,
                        modifier = Modifier.padding(bottom = 6.dp).semantics { heading() },
                    )
                    Text(
                        text = tr(event.audience),
                        fontSize = 16.sp,
                        lineHeight = 23.sp,
                        color = colors.barText,
                        modifier = Modifier.padding(bottom = 20.dp),
                    )
                }

                if (atPin.size > 1) {
                    Text(
                        text = tr("Events at this map pin"),
                        fontSize = 18.sp,
                        lineHeight = 23.sp,
                        fontWeight = FontWeight.Bold,
                        color = colors.barText,
                        modifier = Modifier.padding(bottom = 8.dp).semantics { heading() },
                    )
                    Surface(
                        modifier = Modifier.fillMaxWidth().padding(bottom = 20.dp),
                        shape = RoundedCornerShape(14.dp),
                        color = colors.rowBg,
                    ) {
                        Column {
                            atPin.forEachIndexed { index, other ->
                                if (index > 0) {
                                    HorizontalDivider(
                                        modifier = Modifier.padding(start = 52.dp),
                                        thickness = 0.5.dp,
                                        color = colors.hair,
                                    )
                                }
                                PinEventRow(
                                    event = other,
                                    isCurrent = other.id == event.id,
                                    onClick = { onSelect(other) },
                                )
                            }
                        }
                    }
                }

                // Web hierarchy: plain accent link above full-width primary CTA
                if (event.url.isNotBlank()) {
                    CommunityTextLink(
                        label = tr("Organiser details"),
                        onClick = { onOpenUrl(event.url) },
                        trailingGlyph = CommunityGlyphs.ExternalLink,
                        fontSizeSp = 17f,
                        modifier = Modifier.fillMaxWidth().padding(bottom = 10.dp),
                    )
                }
                CommunityPrimaryButton(
                    label = tr("Directions"),
                    onClick = onDirections,
                    minHeight = 52.dp,
                    cornerRadius = 14.dp,
                )

                Text(
                    text =
                        buildString {
                            append(tr("Source")).append(": ").append(hostOf(event.url))
                            if (event.imageSource != null)
                                append(" · ").append(tr("Picture")).append(": ").append(hostOf(event.imageSource))
                        },
                    style = MaterialTheme.typography.bodySmall,
                    color = colors.barSecondary,
                    modifier = Modifier.padding(top = 14.dp, bottom = 8.dp),
                )
            }
        }

        // Pinned .fab.ev-back button stays reachable as the event page scrolls
        CommunityCircleButton(
            glyphPath = CommunityGlyphs.BackChevron,
            contentDescriptionText = tr("Back"),
            onClick = onBack,
            circleSize = 44.dp,
            iconSize = 22.dp,
            stroke = 2.8f,
            elevated = true,
            mirrorInRtl = true,
            modifier = Modifier.align(Alignment.TopStart).padding(8.dp).testTag("community-event-back"),
        )
    }
}

@Composable
private fun PinEventRow(
    event: CommunityEvent,
    isCurrent: Boolean,
    onClick: () -> Unit,
) {
    val colors = santiagoColors
    val reduced = isReducedMotion
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val bg by
        animateColorAsState(
            targetValue = if (pressed) colors.settingsFill else Color.Transparent,
            animationSpec = SantiagoMotion.easeTween(120, reduced),
            label = "pinEventRowBg",
        )
    Row(
        modifier =
            Modifier.fillMaxWidth()
                .background(bg)
                .clickable(
                    role = Role.Button,
                    interactionSource = interaction,
                    indication = null,
                    onClick = onClick,
                )
                .semantics(mergeDescendants = true) { selected = isCurrent }
                .heightIn(min = 52.dp)
                .padding(horizontal = 12.dp, vertical = 10.dp),
        horizontalArrangement = Arrangement.spacedBy(10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        CommunityKindBadge(event.kind, 30.dp)
        Column(Modifier.weight(1f)) {
            Text(
                text = tr(event.title),
                style = MaterialTheme.typography.bodyMedium,
                fontWeight = if (isCurrent) FontWeight.Bold else FontWeight.Normal,
                color = if (isCurrent) colors.accentInk else colors.barText,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
            Text(
                text = eventWhen(event.whenText),
                style = MaterialTheme.typography.bodySmall,
                color = colors.barSecondary,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
        if (isCurrent) {
            GlyphIcon(
                path = CommunityGlyphs.Check,
                tint = colors.accentInk,
                modifier = Modifier.size(18.dp),
                stroke = 2.6f,
            )
        }
    }
}

/**
 * An event's "when" in the reader's language: the bundled dictionary has the organisers' English ("Weekdays from {1}"),
 * numbers kept by [tr]; the year is dropped afterwards as before.
 */
@Composable internal fun eventWhen(english: String): String = EventRules.shortWhen(tr(english))
