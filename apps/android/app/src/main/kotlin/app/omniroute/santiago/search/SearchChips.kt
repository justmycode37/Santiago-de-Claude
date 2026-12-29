package app.omniroute.santiago.search

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.storage.SavedPlace
import app.omniroute.santiago.ui.SantiagoMotion
import app.omniroute.santiago.ui.tr

/**
 * Pairs the pinned `Saved` chip onto the same line as the horizontally scrolling starred favorites whenever width
 * comfortably accommodates both without squeezing 48dp touch targets. At large font scales on compact widths, falls
 * back to placing `Saved` in the primary wrapping row so both `Saved` and favorites keep full width.
 */
internal fun shouldPairSavedWithFavorites(
    hasFavorites: Boolean,
    availableWidthDp: Float,
    fontScale: Float,
): Boolean {
    if (!hasFavorites) return false
    val scale = fontScale.coerceAtLeast(1f)
    return availableWidthDp >= 260f * scale
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun SavedChipsStrip(
    start: Boolean,
    places: List<SavedPlace>,
    palette: SearchPalette,
    reducedMotion: Boolean,
    onLocateStart: () -> Unit,
    onOnboard: () -> Unit,
    onRoleTap: (String, SavedPlace?) -> Unit,
    onFavoriteTap: (SavedPlace) -> Unit,
    onOpenSaved: () -> Unit,
    onDepartures: (() -> Unit)? = null,
    tripsCount: Int = 0,
) {
    val home = places.firstOrNull { it.role == "home" }
    val work = places.firstOrNull { it.role == "work" }
    val favs = remember(places) { places.filter { it.role == "fav" } }
    val savedTotal = places.size + tripsCount
    val fontScale = LocalDensity.current.fontScale.coerceAtLeast(1f)

    @Composable
    fun SavedChip(maxWidth: Dp) {
        SavedCapsuleChip(
            label = tr("Saved"),
            badge = SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.BOOKMARK),
            ghost = savedTotal == 0,
            count = savedTotal.takeIf { it > 0 },
            palette = palette,
            reducedMotion = reducedMotion,
            maxWidth = maxWidth,
            onClick = onOpenSaved,
        )
    }

    @Composable
    fun FavoriteChips() {
        for (fav in favs) {
            SavedCapsuleChip(
                label = fav.label,
                badge = SearchBadgeSpec(palette.sun, palette.onSun, SearchGlyphs.STAR),
                ghost = false,
                palette = palette,
                reducedMotion = reducedMotion,
                singleLine = true,
                onClick = { onFavoriteTap(fav) },
            )
        }
    }

    BoxWithConstraints(
        modifier = Modifier.fillMaxWidth().padding(top = 2.dp, bottom = 2.dp),
    ) {
        val pairSavedWithFavs =
            shouldPairSavedWithFavorites(
                hasFavorites = favs.isNotEmpty(),
                availableWidthDp = maxWidth.value,
                fontScale = fontScale,
            )

        Column(Modifier.fillMaxWidth()) {
            // Everyday actions wrap cleanly at 360dp with 36dp visual capsules inside 48dp touch targets
            // so rows stay compact (well under 200dp even with favorites) and leave room for Saved journeys + Recents.
            FlowRow(
                modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalArrangement = Arrangement.spacedBy(0.dp),
                itemVerticalAlignment = Alignment.CenterVertically,
            ) {
                if (start) {
                    SavedCapsuleChip(
                        label = tr("Your location"),
                        badge = SearchBadgeSpec(palette.you, 0xFFFFFFFFL, SearchGlyphs.LOCATE),
                        ghost = false,
                        accented = true,
                        palette = palette,
                        reducedMotion = reducedMotion,
                        onClick = onLocateStart,
                    )
                    SavedCapsuleChip(
                        label = tr("Already on board?"),
                        badge = SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.TRAIN),
                        ghost = false,
                        palette = palette,
                        reducedMotion = reducedMotion,
                        onClick = onOnboard,
                    )
                } else if (onDepartures != null) {
                    SavedCapsuleChip(
                        label = tr("Departures"),
                        badge = SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.DEPARTURES_BOARD),
                        ghost = false,
                        accented = true,
                        palette = palette,
                        reducedMotion = reducedMotion,
                        onClick = onDepartures,
                    )
                }

                SavedCapsuleChip(
                    label = tr(if (home != null) "Home" else "Set home"),
                    badge = SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.HOME),
                    ghost = home == null,
                    palette = palette,
                    reducedMotion = reducedMotion,
                    onClick = { onRoleTap("home", home) },
                )

                SavedCapsuleChip(
                    label = tr(if (work != null) "Work" else "Set work"),
                    badge = SearchBadgeSpec(palette.navy, 0xFFFFFFFFL, SearchGlyphs.WORK),
                    ghost = work == null,
                    palette = palette,
                    reducedMotion = reducedMotion,
                    onClick = { onRoleTap("work", work) },
                )

                if (!pairSavedWithFavs) SavedChip(Dp.Unspecified)
            }

            if (favs.isNotEmpty()) {
                if (pairSavedWithFavs) {
                    // Pack Saved (pinned at the start edge for one-tap access without horizontal hunting)
                    // onto the same line as the horizontally scrolling starred favorites (mirrored in RTL).
                    val savedMaxWidth = (this@BoxWithConstraints.maxWidth * 0.48f).coerceAtLeast(120.dp)
                    Row(
                        modifier = Modifier.fillMaxWidth().padding(start = 12.dp),
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        SavedChip(savedMaxWidth)
                        Row(
                            modifier = Modifier.weight(1f).horizontalScroll(rememberScrollState()).padding(end = 12.dp),
                            horizontalArrangement = Arrangement.spacedBy(6.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            FavoriteChips()
                        }
                    }
                } else {
                    // Large font on narrow width: give both Saved (in FlowRow above) and favourites full width.
                    Row(
                        modifier =
                            Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 12.dp),
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        FavoriteChips()
                    }
                }
            }
        }
    }
}

@Composable
private fun SavedCapsuleChip(
    label: String,
    badge: SearchBadgeSpec,
    ghost: Boolean,
    palette: SearchPalette,
    reducedMotion: Boolean,
    accented: Boolean = false,
    count: Int? = null,
    singleLine: Boolean = false,
    maxWidth: Dp = if (singleLine) 240.dp else Dp.Unspecified,
    onClick: () -> Unit,
) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by
        animateFloatAsState(
            targetValue = if (pressed) 0.96f else 1f,
            animationSpec = SantiagoMotion.springTween(160, reducedMotion),
            label = "savedChipScale",
        )
    val shape = RoundedCornerShape(18.dp)
    val bgColor =
        when {
            ghost -> Color.Transparent
            accented -> Color(badge.fill).copy(alpha = if (palette.dark) 0.24f else 0.11f)
            else -> null
        }
    val borderStroke =
        when {
            ghost -> BorderStroke(1.dp, palette.hair)
            accented -> BorderStroke(1.dp, Color(badge.fill).copy(alpha = if (palette.dark) 0.45f else 0.24f))
            else -> null
        }
    Box(
        modifier =
            Modifier.heightIn(min = 48.dp)
                .widthIn(min = 48.dp, max = maxWidth)
                .scale(scale)
                .clickable(
                    interactionSource = interaction,
                    indication = null,
                    role = Role.Button,
                    onClick = onClick,
                )
                .padding(vertical = 5.dp),
        contentAlignment = Alignment.Center,
    ) {
        Row(
            modifier =
                Modifier.heightIn(min = 36.dp)
                    .clip(shape)
                    .then(
                        if (bgColor != null) Modifier.background(bgColor)
                        else Modifier.chipWash(palette, shape, pressed),
                    )
                    .then(if (borderStroke != null) Modifier.border(borderStroke, shape) else Modifier)
                    .padding(start = if (ghost) 10.dp else 7.dp, end = 11.dp, top = 5.dp, bottom = 5.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            if (ghost) {
                StrokedGlyph(
                    path = badge.path,
                    tint = palette.barSecondary,
                    modifier = Modifier.size(15.dp),
                    strokeWidth = 2.0f,
                )
            } else {
                SearchDiscBadge(
                    spec = badge,
                    discSize = 22.dp,
                    glyphSize = 12.5.dp,
                    strokeWidth = 2.2f,
                )
            }
            Text(
                text = label,
                modifier = Modifier.weight(1f, fill = false),
                fontSize = 13.5.sp,
                lineHeight = 17.sp,
                fontWeight = if (ghost) FontWeight.Medium else FontWeight.SemiBold,
                color = if (ghost) palette.barSecondary else palette.barText,
                softWrap = !singleLine,
                maxLines = if (singleLine) 1 else 3,
                overflow = TextOverflow.Ellipsis,
            )
            if (count != null && count > 0) {
                Box(
                    modifier =
                        Modifier.clip(RoundedCornerShape(999.dp))
                            .background(palette.barBg.copy(alpha = if (palette.dark) 0.65f else 0.9f))
                            .padding(horizontal = 6.dp, vertical = 1.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    Text(
                        text = count.toString(),
                        fontSize = 11.sp,
                        fontWeight = FontWeight.Bold,
                        color = palette.barSecondary,
                        maxLines = 1,
                    )
                }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun CategoryChipGrid(
    items: List<ExploreItem>,
    palette: SearchPalette,
    reducedMotion: Boolean,
    onExplore: (ExploreItem) -> Unit,
) {
    FlowRow(
        modifier = Modifier.fillMaxWidth().padding(start = 12.dp, end = 12.dp, top = 2.dp, bottom = 8.dp),
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        verticalArrangement = Arrangement.spacedBy(0.dp),
        itemVerticalAlignment = Alignment.CenterVertically,
    ) {
        for (item in items) {
            CategoryCapsuleChip(
                label = tr(item.label),
                badge = exploreBadge(item, palette),
                palette = palette,
                reducedMotion = reducedMotion,
                onClick = { onExplore(item) },
            )
        }
    }
}

@Composable
internal fun CategoryCapsuleChip(
    label: String,
    badge: SearchBadgeSpec,
    palette: SearchPalette,
    reducedMotion: Boolean,
    onClick: () -> Unit,
) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by
        animateFloatAsState(
            targetValue = if (pressed) 0.96f else 1f,
            animationSpec = SantiagoMotion.springTween(170, reducedMotion),
            label = "catChipScale",
        )
    Box(
        modifier =
            Modifier.heightIn(min = 48.dp)
                .widthIn(min = 48.dp)
                .scale(scale)
                .clickable(
                    interactionSource = interaction,
                    indication = null,
                    role = Role.Button,
                    onClick = onClick,
                )
                .padding(vertical = 5.dp),
        contentAlignment = Alignment.Center,
    ) {
        Row(
            modifier =
                Modifier.heightIn(min = 36.dp)
                    .clip(RoundedCornerShape(18.dp))
                    .chipWash(palette, RoundedCornerShape(18.dp), pressed)
                    .padding(start = 7.dp, end = 12.dp, top = 5.dp, bottom = 5.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            SearchDiscBadge(spec = badge, discSize = 22.dp, glyphSize = 12.5.dp, strokeWidth = 2.2f)
            Text(
                text = label,
                fontSize = 13.5.sp,
                lineHeight = 17.sp,
                fontWeight = FontWeight.SemiBold,
                color = palette.barText,
                softWrap = true,
                maxLines = 3,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}
