package app.omniroute.santiago.community

import androidx.compose.animation.animateColorAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.places.localizedPlaceDetail
import app.omniroute.santiago.places.localizedPlaceNote
import app.omniroute.santiago.places.placeKindTr
import app.omniroute.santiago.places.placeUiTr
import app.omniroute.santiago.ui.SantiagoMotion
import app.omniroute.santiago.ui.currentTranslationSnapshot
import app.omniroute.santiago.ui.isReducedMotion
import app.omniroute.santiago.ui.santiagoColors
import app.omniroute.santiago.ui.tr
import java.util.Locale
import kante.v1.Place

/** The switches of "Events and places", the search, and what the map shows now. */
@OptIn(ExperimentalLayoutApi::class)
internal fun LazyListScope.placesContent(
    layers: CommunityLayers,
    onLayer: (String, Boolean) -> Unit,
    query: String,
    onQuery: (String) -> Unit,
    results: List<Pins.PlaceResult>?,
    searching: Boolean,
    pinCount: Int,
    tooWide: Boolean,
    credits: String,
    onOpen: (Pins.PlaceResult) -> Unit,
    onAllOff: () -> Unit,
    onDefaults: () -> Unit,
) {
    item("search") {
        SearchField(
            query,
            onQuery,
            tr("Search toilets, water, pharmacies…"),
            Modifier.padding(horizontal = 16.dp, vertical = 6.dp),
        )
    }
    if (query.isNotBlank()) {
        item("results-head") {
            Text(
                text =
                    when {
                        searching -> tr("Searching…")
                        results.isNullOrEmpty() -> tr("Nothing found near the map’s centre.")
                        else -> tr("Near the map’s centre")
                    },
                style = MaterialTheme.typography.labelLarge,
                fontSize = 13.sp,
                fontWeight = FontWeight.SemiBold,
                color = santiagoColors.barSecondary,
                modifier =
                    Modifier.padding(horizontal = 16.dp, vertical = 8.dp).semantics {
                        liveRegion = LiveRegionMode.Polite
                    },
            )
        }
        itemsIndexed(results.orEmpty(), key = { index, result -> "${result.pin.id}:$index" }) { _, result ->
            PlaceResultRow(result.pin) { onOpen(result) }
            HorizontalDivider(
                modifier = Modifier.padding(start = 64.dp),
                thickness = 0.5.dp,
                color = santiagoColors.hair,
            )
        }
    }
    item("status") {
        Text(
            text =
                when {
                    !layers.places -> tr("No kind of place is switched on.")
                    tooWide -> tr("Zoom in to see places on the map.")
                    else -> "$pinCount ${tr("places on the map")}"
                },
            style = MaterialTheme.typography.labelLarge,
            fontSize = 13.sp,
            fontWeight = FontWeight.SemiBold,
            color = santiagoColors.barSecondary,
            modifier =
                Modifier.padding(start = 16.dp, end = 16.dp, top = 12.dp, bottom = 2.dp).semantics {
                    liveRegion = LiveRegionMode.Polite
                },
        )
    }
    item("actions") {
        FlowRow(
            modifier = Modifier.fillMaxWidth().padding(horizontal = 6.dp, vertical = 2.dp),
            horizontalArrangement = Arrangement.spacedBy(4.dp),
            verticalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            CommunityTextLink(label = tr("Toilets and water"), onClick = onDefaults)
            CommunityTextLink(label = tr("All off"), onClick = onAllOff, enabled = layers.places)
        }
        HorizontalDivider(thickness = 0.5.dp, color = santiagoColors.hair)
    }
    itemsIndexed(placeGroups, key = { _, g -> g.key }) { index, group ->
        if (index > 0) {
            HorizontalDivider(
                modifier = Modifier.padding(start = 62.dp),
                thickness = 0.5.dp,
                color = santiagoColors.hair,
            )
        }
        val (fill, ink) = PlaceCatalog.colors[group.color] ?: (0xFF344D77L to 0xFFFFFFFFL)
        CommunitySwitchRow(
            title = tr(group.label),
            note = group.note?.let { tr(it) },
            checked = group.key in layers.on,
            glyphPath = PlaceCatalog.glyphs[group.glyph].orEmpty(),
            tileFill = fill,
            tileInk = ink,
            onCheckedChange = { onLayer(group.key, it) },
        )
    }
    item("credits") {
        HorizontalDivider(modifier = Modifier.padding(top = 6.dp), thickness = 0.5.dp, color = santiagoColors.hair)
        Text(
            text = credits,
            style = MaterialTheme.typography.bodySmall,
            color = santiagoColors.barSecondary,
            modifier = Modifier.padding(16.dp),
        )
    }
}

@Composable
private fun PlaceResultRow(place: Place, onClick: () -> Unit) {
    val colors = santiagoColors
    val reduced = isReducedMotion
    val language = currentTranslationSnapshot().language
    val style = communityPinStyle(place)
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val bg by
        animateColorAsState(
            targetValue = if (pressed) colors.pressed else Color.Transparent,
            animationSpec = SantiagoMotion.easeTween(120, reduced),
            label = "placeResultBg",
        )
    val title = if (place.category.isNotEmpty() && place.name == place.category) placeKindTr(place.name) else place.name
    val localDetail = remember(language, place.detail) { localizedPlaceDetail(place.detail, language) }
    val sub =
        listOf(localDetail, if (place.hasDistM()) distanceText(place.distM.toDouble()) else "")
            .filter { it.isNotEmpty() }
            .joinToString(" · ")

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
                .heightIn(min = 56.dp)
                .padding(horizontal = 16.dp, vertical = 9.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (style != null) {
            GlyphBadge(style.glyph, pinColor(style.fill, colors.isDark), style.ink, 36.dp)
        } else {
            Box(Modifier.size(36.dp))
        }
        Column(Modifier.weight(1f)) {
            Text(
                text = title,
                style = MaterialTheme.typography.titleSmall,
                fontWeight = FontWeight.SemiBold,
                color = colors.barText,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
            if (sub.isNotEmpty()) {
                Text(
                    text = sub,
                    style = MaterialTheme.typography.bodySmall,
                    color = colors.barSecondary,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.padding(top = 1.dp),
                )
            }
        }
    }
}

/** What the sheet shows for a place that has no record in the tiles: what the pin itself says. */
internal fun fallbackCard(place: Place): PlaceCard {
    val ref = parsePlaceId(place.id)
    val group = PlaceCatalog.groups.firstOrNull { it.key == ref?.group }
    val lines = ArrayList<PlaceLine>()
    if (place.detail.isNotEmpty()) lines += PlaceLine("About", place.detail)
    if (place.info.openingHours.isNotEmpty()) {
        val hours = place.info.openingHours
        lines +=
            if (hours == "24/7") PlaceLine("Open", "Day and night", translate = true)
            else PlaceLine("Opening hours", hours)
    }
    if (place.info.phone.isNotEmpty()) {
        lines += PlaceLine("Phone", place.info.phone, "tel:" + place.info.phone.replace(Regex("[^\\d+]"), ""))
    }
    if (place.info.website.isNotEmpty()) {
        val url = place.info.website
        lines += PlaceLine("Website", hostOf(url), url.takeIf { it.startsWith("http://") || it.startsWith("https://") })
    }
    return PlaceCard(
        title = place.name,
        subtitle = place.category.takeIf { it.isNotEmpty() && it != place.name },
        label = place.category,
        group = ref?.group.orEmpty(),
        glyph = place.icon.ifEmpty { group?.glyph.orEmpty() },
        lon = ref?.lon ?: 0.0,
        lat = ref?.lat ?: 0.0,
        tags = emptyList(),
        lines = lines,
        source = "OpenStreetMap",
    )
}

/** A place's full card inside the community sheet, matching web `.pl-body` (`apps/web/src/app/map-places.ts`). */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun PlaceDetail(card: PlaceCard, onBack: () -> Unit, onDirections: () -> Unit, onOpenUrl: (String) -> Unit) {
    val colors = santiagoColors
    val language = currentTranslationSnapshot().language
    val locale = remember(language) { Locale.forLanguageTag(language) }
    val title = if (card.title == card.label) placeKindTr(card.title) else card.title

    Column(
        modifier =
            Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp).testTag("community-place-detail"),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            CommunityCircleButton(
                glyphPath = CommunityGlyphs.BackChevron,
                contentDescriptionText = tr("Back"),
                onClick = onBack,
                circleSize = 36.dp,
                iconSize = 18.dp,
                stroke = 2.6f,
                mirrorInRtl = true,
                modifier = Modifier.testTag("community-place-back"),
            )
            CommunityPlaceDot(card.group, card.glyph, 36.dp)
            Column(Modifier.weight(1f)) {
                Text(
                    text = title,
                    style = MaterialTheme.typography.titleLarge,
                    fontWeight = FontWeight.Bold,
                    color = colors.barText,
                    modifier = Modifier.semantics { heading() },
                )
                card.subtitle?.let {
                    Text(
                        text = placeKindTr(it),
                        style = MaterialTheme.typography.bodyMedium,
                        color = colors.barSecondary,
                    )
                }
            }
        }

        // Web .pl-tags: wrapped pills with 6dp horizontal and vertical gaps
        if (card.tags.isNotEmpty()) {
            FlowRow(
                modifier = Modifier.padding(top = 12.dp),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                card.tags.forEach { tag ->
                    val text = if (tag.startsWith("Fee ")) placeUiTr("Fee") + tag.drop(3) else placeUiTr(tag)
                    Surface(shape = RoundedCornerShape(10.dp), color = colors.rowBg) {
                        Text(
                            text = text,
                            fontSize = 12.sp,
                            lineHeight = 16.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = colors.barText,
                            modifier = Modifier.padding(horizontal = 9.dp, vertical = 4.dp),
                        )
                    }
                }
            }
        }

        // Web .pl-rows: hairline-separated rows, uppercase 11sp captions, full-row tappable links
        if (card.lines.isNotEmpty()) {
            Column(Modifier.fillMaxWidth().padding(top = 10.dp)) {
                card.lines.forEach { line ->
                    PlaceDetailRow(line, language, locale, onOpenUrl)
                }
            }
        }

        // Web .pl-go: full-width primary Directions button
        CommunityPrimaryButton(
            label = tr("Directions"),
            onClick = onDirections,
            minHeight = 48.dp,
            cornerRadius = 12.dp,
            modifier = Modifier.padding(top = 14.dp),
        )

        // Web .pl-src
        Text(
            text = "${placeUiTr("Source")}: ${card.source}",
            fontSize = 11.sp,
            lineHeight = 15.sp,
            color = colors.barSecondary,
            modifier = Modifier.padding(top = 10.dp, bottom = 6.dp),
        )
    }
}

@Composable
private fun PlaceDetailRow(
    line: PlaceLine,
    language: String,
    locale: Locale,
    onOpenUrl: (String) -> Unit,
) {
    val colors = santiagoColors
    val reduced = isReducedMotion
    val link = line.link
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val bg by
        animateColorAsState(
            targetValue = if (link != null && pressed) colors.pressed else Color.Transparent,
            animationSpec = SantiagoMotion.easeTween(120, reduced),
            label = "placeDetailRowBg",
        )
    val labelText = if (line.label.isNotEmpty()) placeUiTr(line.label).uppercase(locale) else ""
    val valueText =
        when {
            link != null -> line.value
            line.translate -> placeUiTr(line.value)
            line.label == "Opening hours" -> remember(language, line.value) { displayMappedHours(line.value, language) }
            else -> remember(language, line.label, line.value) { localizedPlaceNote(line.label, line.value, language) }
        }
    val actionLabel = if (link != null) placeUiTr(if (link.startsWith("tel:")) "Phone" else "Website") else null

    HorizontalDivider(thickness = 0.5.dp, color = colors.hair)
    Column(
        modifier =
            Modifier.fillMaxWidth()
                .background(bg)
                .then(
                    if (link != null) {
                        Modifier.heightIn(min = 48.dp)
                            .clickable(
                                role = Role.Button,
                                onClickLabel = actionLabel,
                                interactionSource = interaction,
                                indication = null,
                                onClick = { onOpenUrl(link) },
                            )
                    } else {
                        Modifier.semantics(mergeDescendants = true) {}
                    },
                )
                .padding(vertical = 8.dp),
        verticalArrangement = Arrangement.Center,
    ) {
        if (labelText.isNotEmpty()) {
            Text(
                text = labelText,
                fontSize = 11.sp,
                lineHeight = 15.sp,
                letterSpacing = 0.35.sp,
                color = colors.barSecondary,
            )
        }
        if (link != null) {
            Row(
                modifier = Modifier.padding(top = 2.dp),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                GlyphIcon(
                    path = if (link.startsWith("tel:")) CommunityGlyphs.Phone else CommunityGlyphs.Web,
                    tint = colors.accentInk,
                    modifier = Modifier.size(16.dp),
                    stroke = 2.1f,
                )
                Text(
                    text = valueText,
                    fontSize = 14.sp,
                    lineHeight = 19.sp,
                    fontWeight = FontWeight.Medium,
                    color = colors.accentInk,
                )
            }
        } else {
            Text(
                text = valueText,
                fontSize = 14.sp,
                lineHeight = 19.sp,
                color = colors.barText,
                modifier = Modifier.padding(top = 2.dp),
            )
        }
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
