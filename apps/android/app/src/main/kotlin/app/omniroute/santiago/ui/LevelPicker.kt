package app.omniroute.santiago.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Apartment
import androidx.compose.material.icons.rounded.KeyboardArrowUp
import androidx.compose.material.icons.rounded.Stairs
import androidx.compose.material3.Icon
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.hideFromAccessibility
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.map.levels.LevelPickerFloor
import app.omniroute.santiago.map.levels.LevelPickerState
import app.omniroute.santiago.map.levels.LevelWords
import app.omniroute.santiago.rendering.glass.GlassKind
import app.omniroute.santiago.ui.glass.liquidGlassSurface
import kotlin.math.abs

/**
 * Station level picker at the trailing map edge, matching the iPhone's behaviour and level names in Android's own
 * `MapChrome` look (plain chrome & Liquid Glass, day & night, TalkBack, small-phone scroll).
 */
@Composable
internal fun MapLevelPicker(
    levels: LevelPickerState,
    onToggle: () -> Unit,
    onChoose: (Double?) -> Unit,
    onClose: () -> Unit,
    modifier: Modifier = Modifier,
    availableHeight: Dp = Dp.Unspecified,
    availableWidth: Dp = Dp.Unspecified,
    enabled: Boolean = true,
    liveBackdrop: Boolean = true,
) {
    val glass = LocalLiquidGlassEnabled.current
    val palette = rememberChromePalette(glass)
    val translation = currentTranslationSnapshot()
    val language = translation.language

    val fromAboveLabel = tr("From above")
    val floorsLabel = tr("Floors")
    val closeLabel = tr("Close")
    val youAreHereLabel = tr("You are here")
    val platformOneTpl = tr("Platform {1}")
    val platformsManyTpl = tr("Platforms {1}")
    val levelPosTpl = tr("Level {1}")
    val levelNegTpl = tr("Level −{1}")
    val levelWithNameTpl = tr("Level {1}, {2}")

    fun formatFloorName(floor: LevelPickerFloor): String =
        LevelWords.floorName(
            displayLevel = floor.displayId,
            platformRefs = floor.platformRefs,
            modelLevelName = floor.modelName,
            language = language,
        ) { key, arg ->
            when (key) {
                "Platform {1}" -> platformOneTpl.replace("{1}", arg)
                "Platforms {1}" -> platformsManyTpl.replace("{1}", arg)
                "Level −{1}" -> levelNegTpl.replace("{1}", arg)
                else -> levelPosTpl.replace("{1}", arg)
            }
        }

    fun isSameFloor(a: Double?, b: Double?): Boolean = a != null && b != null && abs(a - b) < 0.05

    BackHandler(enabled = levels.expanded) { onClose() }

    val selectedFloor = levels.selectedFloor
    val selectedIsHere = isSameFloor(levels.selectedId, levels.hereId)
    val triggerStateDesc =
        if (selectedFloor == null) {
            fromAboveLabel
        } else {
            val base = levelWithNameTpl.replace("{1}", selectedFloor.tag).replace("{2}", formatFloorName(selectedFloor))
            if (selectedIsHere) "$base, $youAreHereLabel" else base
        }

    val maxLabelWidth =
        if (availableWidth != Dp.Unspecified) {
            (availableWidth - 70.dp).coerceIn(110.dp, 220.dp)
        } else {
            210.dp
        }
    val maxListHeight =
        if (availableHeight != Dp.Unspecified) {
            (availableHeight - 54.dp).coerceAtLeast(110.dp)
        } else {
            340.dp
        }

    Column(
        modifier = modifier,
        horizontalAlignment = Alignment.End,
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        // Trigger button (44dp circular MapFab, blue ring when on traveller's current floor, navy fill when by hand).
        val triggerActive = !levels.expanded && selectedFloor != null && levels.byHand
        val triggerRing = !levels.expanded && selectedIsHere
        MapFab(
            description = if (levels.expanded) closeLabel else floorsLabel,
            onClick = onToggle,
            active = triggerActive,
            enabled = enabled,
            liveBackdrop = liveBackdrop && !levels.expanded,
            modifier =
                Modifier.then(
                        if (triggerRing) Modifier.border(2.5.dp, palette.you, CircleShape) else Modifier,
                    )
                    .semantics {
                        stateDescription = triggerStateDesc
                        if (!levels.expanded && !levels.byHand && selectedFloor != null) {
                            liveRegion = LiveRegionMode.Polite
                        }
                    },
        ) {
            when {
                levels.expanded ->
                    Icon(
                        imageVector = Icons.Rounded.KeyboardArrowUp,
                        contentDescription = null,
                        modifier = Modifier.size(22.dp),
                        tint = LocalContentColor.current,
                    )
                selectedFloor != null ->
                    Text(
                        text = selectedFloor.tag,
                        color = LocalContentColor.current,
                        fontSize = 15.sp,
                        fontWeight = FontWeight.Bold,
                        maxLines = 1,
                        modifier = Modifier.clearAndSetSemantics {},
                    )
                else ->
                    Icon(
                        imageVector = Icons.Rounded.Stairs,
                        contentDescription = null,
                        modifier = Modifier.size(21.dp),
                        tint = LocalContentColor.current,
                    )
            }
        }

        // Expanded scrollable fan/list: "From above" first, then floors uppermost-first.
        if (levels.expanded) {
            val scrollState = rememberScrollState()
            Column(
                modifier = Modifier.heightIn(max = maxListHeight).verticalScroll(scrollState).padding(vertical = 2.dp),
                horizontalAlignment = Alignment.End,
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                LevelOptionRow(
                    label = fromAboveLabel,
                    badgeTag = null,
                    isSelected = levels.selectedId == null,
                    isHere = false,
                    accessibilityLabel = fromAboveLabel,
                    stateDesc = null,
                    palette = palette,
                    glass = glass,
                    maxLabelWidth = maxLabelWidth,
                    enabled = enabled,
                    onClick = { onChoose(null) },
                )
                for (floor in levels.floors) {
                    val floorName = formatFloorName(floor)
                    val isSelected = isSameFloor(levels.selectedId, floor.id)
                    val isHere = isSameFloor(levels.hereId, floor.id)
                    val a11yLabel = levelWithNameTpl.replace("{1}", floor.tag).replace("{2}", floorName)
                    LevelOptionRow(
                        label = floorName,
                        badgeTag = floor.tag,
                        isSelected = isSelected,
                        isHere = isHere,
                        accessibilityLabel = a11yLabel,
                        stateDesc = if (isHere) youAreHereLabel else null,
                        palette = palette,
                        glass = glass,
                        maxLabelWidth = maxLabelWidth,
                        enabled = enabled,
                        onClick = { onChoose(floor.id) },
                    )
                }
            }
        }
    }
}

/**
 * Where the picker stands among the map's buttons. Only this reads the levels, so the other buttons stay as they are.
 */
@Composable
internal fun MapLevelsSlot(
    levelsProvider: () -> LevelPickerState?,
    onToggle: () -> Unit,
    onChoose: (Double?) -> Unit,
    onClose: () -> Unit,
    modifier: Modifier = Modifier,
    availableHeight: Dp = Dp.Unspecified,
    availableWidth: Dp = Dp.Unspecified,
    enabled: Boolean = true,
    liveBackdrop: Boolean = true,
) {
    val levels = levelsProvider() ?: return
    MapLevelPicker(
        levels = levels,
        onToggle = onToggle,
        onChoose = onChoose,
        onClose = onClose,
        modifier = modifier,
        availableHeight = availableHeight,
        availableWidth = availableWidth,
        enabled = enabled,
        liveBackdrop = liveBackdrop,
    )
}

@Composable
private fun LevelOptionRow(
    label: String,
    badgeTag: String?,
    isSelected: Boolean,
    isHere: Boolean,
    accessibilityLabel: String,
    stateDesc: String?,
    palette: ChromePalette,
    glass: Boolean,
    maxLabelWidth: Dp,
    enabled: Boolean,
    onClick: () -> Unit,
) {
    Row(
        modifier =
            Modifier.heightIn(min = 48.dp)
                .clip(RoundedCornerShape(24.dp))
                .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
                .semantics(mergeDescendants = true) {
                    contentDescription = accessibilityLabel
                    selected = isSelected
                    if (stateDesc != null) stateDescription = stateDesc
                },
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Surface(
            modifier =
                Modifier.widthIn(max = maxLabelWidth)
                    .then(
                        if (glass) {
                            Modifier.liquidGlassSurface(GlassKind.CARD, 16.dp, liveBackdrop = false)
                        } else {
                            Modifier
                        },
                    ),
            shape = RoundedCornerShape(16.dp),
            color = if (glass) Color.Transparent else palette.barBg,
            contentColor = palette.barText,
            border = if (glass) null else BorderStroke(0.5.dp, palette.hair),
            shadowElevation = if (glass) 0.dp else 6.dp,
        ) {
            Text(
                text = label,
                color = palette.barText,
                fontSize = 14.sp,
                lineHeight = 19.sp,
                fontWeight = if (isSelected) FontWeight.Bold else FontWeight.SemiBold,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.semantics { hideFromAccessibility() }.padding(horizontal = 12.dp, vertical = 6.dp),
            )
        }

        val discBg =
            when {
                isSelected -> palette.navy
                glass -> Color.Transparent
                else -> palette.barBg
            }
        val discInk = if (isSelected) Color.White else palette.barText
        Surface(
            modifier =
                Modifier.size(44.dp)
                    .then(
                        if (glass && !isSelected) {
                            Modifier.liquidGlassSurface(GlassKind.PILL, 22.dp, liveBackdrop = false)
                        } else {
                            Modifier
                        },
                    )
                    .then(if (isHere) Modifier.border(2.5.dp, palette.you, CircleShape) else Modifier),
            shape = CircleShape,
            color = discBg,
            contentColor = discInk,
            border =
                when {
                    isHere || isSelected || glass -> null
                    else -> BorderStroke(0.5.dp, palette.hair)
                },
            shadowElevation = if (glass && !isSelected) 0.dp else 6.dp,
        ) {
            Box(
                modifier =
                    Modifier.background(
                        if (glass && isSelected) mapFabActiveBackground(palette, LocalGlassLight.current)
                        else Color.Transparent,
                    ),
                contentAlignment = Alignment.Center,
            ) {
                if (badgeTag == null) {
                    Icon(
                        imageVector = Icons.Rounded.Apartment,
                        contentDescription = null,
                        modifier = Modifier.size(20.dp),
                        tint = discInk,
                    )
                } else {
                    Text(
                        text = badgeTag,
                        color = discInk,
                        fontSize = 15.sp,
                        fontWeight = FontWeight.Bold,
                        maxLines = 1,
                        modifier = Modifier.clearAndSetSemantics {},
                    )
                }
            }
        }
    }
}
