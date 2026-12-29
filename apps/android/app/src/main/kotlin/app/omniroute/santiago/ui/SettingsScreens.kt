package app.omniroute.santiago.ui

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.animateContentSize
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.animateScrollBy
import androidx.compose.foundation.gestures.scrollBy
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.FormatListBulleted
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.rounded.BrightnessAuto
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.DarkMode
import androidx.compose.material.icons.rounded.LightMode
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.DpOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.BuildConfig
import app.omniroute.santiago.Effect
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.community.CommunityLayers
import app.omniroute.santiago.community.GlyphIcon
import app.omniroute.santiago.community.PlaceCatalog
import app.omniroute.santiago.community.rememberCommunityLayers
import app.omniroute.santiago.fares.FareHistoryRevision
import app.omniroute.santiago.fares.FareHistoryStore
import app.omniroute.santiago.i18n.languageTagOf
import app.omniroute.santiago.intro.replayIntroduction
import app.omniroute.santiago.places.localizedPlaceDetail
import app.omniroute.santiago.storage.SavedPlace
import app.omniroute.santiago.storage.addonNames
import app.omniroute.santiago.storage.paces
import java.util.Locale
import kotlin.math.abs
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

private val speedPresetItems: List<Pair<String, Double>> =
    listOf(
        "Slow" to paces[0],
        "Relaxed" to paces[1],
        "Normal" to paces[2],
        "Brisk" to paces[3],
        "Fast" to paces[4],
    )

private val accessChoices: List<Pair<String, String>> =
    listOf(
        "any" to "No preference",
        "fewer" to "Fewer stairs",
        "noEsc" to "No escalators",
        "both" to "Fewer stairs, no escalators",
        "stepFree" to "Step-free",
        "wheelchair" to "Wheelchair accessible",
    )

private val hillChoices: List<Pair<String, String>> =
    listOf(
        "balanced" to "Balanced",
        "changes" to "Flatter at transfers",
        "avoid" to "Prefer flatter routes",
        "ignore" to "Quickest route",
    )

private val transportRows: List<Triple<String, String, String>> =
    listOf(
        Triple("train", "Train", WebIcons.Train),
        Triple("tram", "Tram", WebIcons.Tram),
        Triple("bus", "Bus", WebIcons.Bus),
        Triple("ship", "Boat", WebIcons.Boat),
        Triple("cableway", "Cable car and funicular", WebIcons.Cableway),
    )

private fun nearestPaceIndex(kmh: Double): Int = paces.indices.minByOrNull { abs(paces[it] - kmh) } ?: 2

private fun languageName(code: String): String {
    val locale = Locale.forLanguageTag(languageTagOf(code))
    return locale.getDisplayName(locale).replaceFirstChar { it.titlecase(locale) }
}

private fun addonTileColor(id: String, colors: SantiagoColors): Color =
    when (id) {
        "ar",
        "places" -> colors.rose
        "events" -> colors.tang
        "hiking" -> colors.sun
        else -> colors.navy
    }

private fun catalogColor(name: String, colors: SantiagoColors): Color =
    when (name) {
        "rose" -> colors.rose
        "sun" -> colors.sun
        "tang" -> colors.tang
        else -> colors.navy
    }

private fun modeTileColor(mode: String, colors: SantiagoColors): Color =
    when (mode) {
        "train",
        "cableway" -> colors.rose
        "tram" -> colors.tang
        "ship" -> colors.sun
        else -> colors.navy
    }

private val SettingsListBottomPadding = 28.dp

/** Empty space above the Dev switch row's icon and text: 2dp card padding plus 10dp row padding. */
private val DevCardBlankTop = 12.dp

internal const val SETTINGS_SECTION_NAV_TAG = "settings-section-nav-button"

internal fun addonAboutTag(id: String): String = "addon-about-$id"

internal const val SETTINGS_RESET_DIALOG_TEXT =
    "This resets preferences, theme, Half Fare Travelcard, event filters, map layers and Dev settings (including Liquid Glass). Your saved places, journeys, search history, language and add-ons stay on this device."
internal const val SETTINGS_RESET_FOOTNOTE_TEXT =
    "Resets preferences, Half Fare, event filters, map layers and Dev settings. Saved places, journeys, search history, language and add-ons stay."
internal const val SETTINGS_ALTERNATIVE_BAR_DETAIL =
    "Drag to switch Satellite, Maps or Settings. For layers, tap the pin, or slide to Maps then swipe up."

internal data class SettingsSectionTarget(
    val key: String,
    val title: String,
)

internal val settingsSectionTargets: List<SettingsSectionTarget> =
    listOf(
        SettingsSectionTarget("personal-head", "Personal preferences"),
        SettingsSectionTarget("saved-head", "Saved places"),
        SettingsSectionTarget("access-head", "Walking and accessibility"),
        SettingsSectionTarget("speed-head", "Walking speed"),
        SettingsSectionTarget("modes-head", "Transport types"),
        SettingsSectionTarget("map-head", "Map and display"),
        SettingsSectionTarget("about-head", "About"),
        SettingsSectionTarget("dev-head", "Dev"),
    )

internal fun settingsListItemKeys(
    sections: List<SettingsSectionTarget> = settingsSectionTargets,
): List<String> = buildList {
    add("top-nav")
    var hasMapSection = false
    for (section in sections) {
        when (section.key) {
            "personal-head" -> {
                add("personal-head")
                add("personal-group")
            }
            "saved-head" -> {
                add("saved-head")
                add("saved-group")
                add("saved-foot")
            }
            "access-head" -> {
                add("access-head")
                add("access-group")
            }
            "speed-head" -> {
                add("speed-head")
                add("speed-group")
            }
            "modes-head" -> {
                add("modes-head")
                add("modes-group")
            }
            "map-head" -> {
                hasMapSection = true
                add("map-head")
                add("map-group")
            }
            "about-head" -> {
                add("about-head")
                add("about-group")
            }
            "dev-head" -> {
                add("dev-head")
                add("dev-group")
            }
        }
    }
    if (hasMapSection) {
        add("reset-group")
    }
}

internal fun resolveSettingsSectionIndex(itemKeys: List<String>, targetKey: String): Int? =
    itemKeys.indexOf(targetKey).takeIf { it >= 0 }

internal fun activeSettingsSectionKey(
    firstVisibleItemIndex: Int,
    itemKeys: List<String>,
    sections: List<SettingsSectionTarget> = settingsSectionTargets,
): String? {
    if (itemKeys.isEmpty() || sections.isEmpty()) return null
    val sectionKeys = sections.mapTo(HashSet()) { it.key }
    val clamped = firstVisibleItemIndex.coerceIn(0, itemKeys.lastIndex)
    for (i in clamped downTo 0) {
        val key = itemKeys[i]
        if (key in sectionKeys) return key
    }
    return sections.first().key
}

/** Bottom list padding above the safe-drawing edge so the last row clears the floating map bar. */
internal fun settingsBottomClearance(alternativeSettings: Boolean): Dp =
    if (alternativeSettings) {
        MAP_BAR_HEIGHT + MAP_BAR_BOTTOM_MARGIN + SettingsListBottomPadding
    } else {
        SettingsListBottomPadding
    }

/**
 * Extra downward scroll (px) needed so a trailing section card sits above [afterContentPadding]. A card too tall for
 * that space stops once its top edge is [blankTop] px above the content start, so only empty padding scrolls away and
 * never the first row's icon or text.
 */
internal fun trailingSectionOverflowPx(
    contentOffset: Int,
    contentSize: Int,
    viewportEndOffset: Int,
    afterContentPadding: Int,
    blankTop: Int = 0,
): Int {
    val safeBottom = viewportEndOffset - afterContentPadding
    val overflow = (contentOffset + contentSize) - safeBottom
    if (overflow <= 0) return 0
    return overflow.coerceAtMost((contentOffset + blankTop).coerceAtLeast(0))
}

internal suspend fun jumpToSettingsSection(
    listState: LazyListState,
    itemKeys: List<String>,
    targetKey: String,
    reducedMotion: Boolean,
    devCardBlankTopPx: Int,
) {
    suspend fun scrollTo(index: Int) {
        if (reducedMotion) listState.scrollToItem(index) else listState.animateScrollToItem(index)
    }

    val index = resolveSettingsSectionIndex(itemKeys, targetKey) ?: return
    scrollTo(index)
    // Dev is the last jump target, but the reset footer follows its card, so match by key, not position.
    if (targetKey != "dev-head") return
    val contentIndex = resolveSettingsSectionIndex(itemKeys, "dev-group") ?: return
    if (listState.layoutInfo.visibleItemsInfo.none { it.index == contentIndex }) scrollTo(contentIndex)
    val layout = listState.layoutInfo
    val contentItem = layout.visibleItemsInfo.firstOrNull { it.index == contentIndex } ?: return
    // Zero when the card already clears the insets and bar; a tall card stops at its first control.
    val extra =
        trailingSectionOverflowPx(
            contentOffset = contentItem.offset,
            contentSize = contentItem.size,
            viewportEndOffset = layout.viewportEndOffset,
            afterContentPadding = layout.afterContentPadding,
            blankTop = layout.beforeContentPadding + devCardBlankTopPx,
        )
    if (extra > 0) {
        if (reducedMotion) listState.scrollBy(extra.toFloat()) else listState.animateScrollBy(extra.toFloat())
    }
}

@Composable internal fun SettingsRowDivider() = GroupDivider(startInset = 58.dp)

@Composable
internal fun SettingsScreen(
    model: Planner,
    modifier: Modifier = Modifier,
    onAppearance: () -> Unit = {},
) {
    val context = LocalContext.current.applicationContext
    val settings = model.settings
    val prefs = settings.prefs
    val colors = santiagoColors
    val reduced = isReducedMotion
    val scope = rememberCoroutineScope()
    val listState = rememberLazyListState()
    val listItemKeys = remember { settingsListItemKeys() }

    var reset by remember { mutableStateOf(false) }
    var clear by remember { mutableStateOf(false) }
    var removePlace by remember { mutableStateOf<SavedPlace?>(null) }
    var renamingId by rememberSaveable { mutableStateOf<String?>(null) }
    var renameDraft by rememberSaveable { mutableStateOf("") }

    val fareRevision by FareHistoryRevision.updates.collectAsState()
    val storedHalfFare by
        produceState(initialValue = false, context, fareRevision) {
            value =
                withContext(Dispatchers.IO) {
                    FareHistoryStore.from(context).profile().hasHalfFare == true
                }
        }
    var halfFareOverride by remember(fareRevision) { mutableStateOf<Boolean?>(null) }
    var halfFareFailed by remember { mutableStateOf(false) }

    val devCardBlankTopPx = with(LocalDensity.current) { DevCardBlankTop.roundToPx() }
    val barClearance by
        animateDpAsState(
            targetValue = settingsBottomClearance(prefs.alternativeSettings),
            animationSpec = SantiagoMotion.springTween(280, reduced),
            label = "settingsBarClearance",
        )

    val speedIndex = nearestPaceIndex(prefs.walkKmh)
    val activeLang = currentTranslationSnapshot().language
    val enabledAddonsCount = settings.addons.count { it.value }
    val addonsValue =
        when {
            enabledAddonsCount == 0 -> tr("None")
            activeLang.startsWith("fr") -> if (enabledAddonsCount == 1) "1 activée" else "$enabledAddonsCount activées"
            activeLang.startsWith("it") -> if (enabledAddonsCount == 1) "1 attiva" else "$enabledAddonsCount attive"
            else -> tr("{1} on").replace("{1}", enabledAddonsCount.toString())
        }

    val homePlace = model.library.places.firstOrNull { it.role == "home" }
    val workPlace = model.library.places.firstOrNull { it.role == "work" }
    val favPlaces = model.library.places.filter { it.role == "fav" }

    val accessChoice =
        when {
            prefs.wheelchair -> "wheelchair"
            prefs.stepFree -> "stepFree"
            prefs.noEscalators && prefs.fewerStairs -> "both"
            prefs.noEscalators -> "noEsc"
            prefs.fewerStairs -> "fewer"
            else -> "any"
        }
    val hillChoice =
        when {
            prefs.avoidHills -> "avoid"
            prefs.ignoreHills -> "ignore"
            prefs.flatterChanges -> "changes"
            else -> "balanced"
        }

    val hPad = settingsHorizontalPadding()
    BoxWithConstraints(
        modifier = modifier.fillMaxSize().background(colors.settingsBg).navigationBarsPadding(),
        contentAlignment = Alignment.TopCenter,
    ) {
        val columnWidth = minOf(maxWidth, 632.dp)
        val groupWidth = (columnWidth - hPad * 2).coerceAtLeast(0.dp)
        Column(
            modifier = Modifier.widthIn(max = 632.dp).fillMaxSize(),
        ) {
            SantiagoPageHeader(
                title = tr("Settings"),
                onBack = { model.back() },
                closeAtEnd = true,
                actions = {
                    SettingsSectionNavigator(
                        sections = settingsSectionTargets,
                        activeKeyProvider = {
                            activeSettingsSectionKey(listState.firstVisibleItemIndex, listItemKeys)
                        },
                        onSelect = { target ->
                            scope.launch {
                                jumpToSettingsSection(
                                    listState = listState,
                                    itemKeys = listItemKeys,
                                    targetKey = target.key,
                                    reducedMotion = reduced,
                                    devCardBlankTopPx = devCardBlankTopPx,
                                )
                            }
                        },
                    )
                },
            )
            LazyColumn(
                state = listState,
                modifier = Modifier.weight(1f).testTag("settings-list"),
                contentPadding = PaddingValues(top = 4.dp, bottom = barClearance),
            ) {
                listItemKeys.forEach { key ->
                    when (key) {
                        "top-nav" ->
                            item(key = key, contentType = "top-nav") {
                                Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                                    SettingsAppearanceCard(
                                        liquidGlassEnabled = settings.liquidGlass,
                                        highContrastActive = LocalLiquidGlassPolicy.current.highContrastActive,
                                        appearance = settings.glassAppearance,
                                        onClick = onAppearance,
                                        availableWidth = columnWidth,
                                    )
                                    Group {
                                        AppThemeControl(
                                            selected = settings.theme,
                                            onSelect = settings::chooseTheme,
                                            availableWidth = groupWidth,
                                        )
                                    }
                                    Group {
                                        WebSettingsEntry(
                                            title = tr("Language"),
                                            iconPath = WebIcons.Language,
                                            iconColor = colors.you,
                                            glyphStyle = SettingsGlyphStyle.Tinted,
                                            value = languageName(settings.language),
                                            onClick = { model.push(Panel.Language) },
                                        )
                                        SettingsRowDivider()
                                        WebSettingsEntry(
                                            title = tr("Add-ons"),
                                            iconPath = WebIcons.Addons,
                                            iconColor = colors.rose,
                                            glyphStyle = SettingsGlyphStyle.Tinted,
                                            value = addonsValue,
                                            onClick = { model.push(Panel.Addons) },
                                        )
                                    }
                                }
                            }

                        "personal-head" ->
                            item(key = key, contentType = "section") {
                                SettingsSectionHeader("Personal preferences", accentColor = colors.navy)
                            }

                        "personal-group" ->
                            item(key = key, contentType = "group") {
                                Column {
                                    Group {
                                        // Read here so a late-loading card redraws only this group.
                                        WebSettingsToggle(
                                            title = "Half Fare Travelcard",
                                            checked = halfFareOverride ?: storedHalfFare,
                                            iconPath = WebIcons.HalfFare,
                                            iconColor = colors.rose,
                                            glyphStyle = SettingsGlyphStyle.Tinted,
                                            detail = "Show reduced prices on journeys.",
                                        ) { next ->
                                            halfFareOverride = next
                                            scope.launch(Dispatchers.IO) {
                                                val saved = FareHistoryStore.from(context).setHalfFare(next)
                                                withContext(Dispatchers.Main) {
                                                    halfFareFailed = !saved
                                                    if (!saved) halfFareOverride = null
                                                }
                                            }
                                        }
                                        SettingsRowDivider()
                                        WebSettingsToggle(
                                            title = "New to Switzerland",
                                            checked = prefs.newcomer,
                                            iconPath = WebIcons.Newcomer,
                                            iconColor = colors.navy,
                                            glyphStyle = SettingsGlyphStyle.Tinted,
                                            detail =
                                                "Migration offices first in the search, and language courses with the Events add-on.",
                                        ) {
                                            settings.update(prefs.copy(newcomer = it))
                                        }
                                        SettingsRowDivider()
                                        WebSettingsToggle(
                                            title = "Remember searches",
                                            checked = prefs.searchHistory,
                                            iconPath = WebIcons.History,
                                            iconColor = colors.barSecondary,
                                            glyphStyle = SettingsGlyphStyle.Tinted,
                                            detail = "Keep recent places and trips on this device until cleared.",
                                        ) {
                                            settings.update(prefs.copy(searchHistory = it))
                                            if (!it) app.omniroute.santiago.now.NowCache.clear(context)
                                        }
                                        SantiagoSectionVisibility(model.library.recents.isNotEmpty()) {
                                            Column {
                                                GroupDivider(insetWithIcon = false)
                                                GroupActionButton(
                                                    label = tr("Clear search history"),
                                                    onClick = { clear = true },
                                                    destructive = true,
                                                )
                                            }
                                        }
                                    }
                                    if (halfFareFailed) {
                                        GroupFootnote(
                                            text = tr("Could not save your ticket preference."),
                                            modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                                        )
                                    }
                                }
                            }

                        "saved-head" ->
                            item(key = key, contentType = "section") {
                                SettingsSectionHeader("Saved places", accentColor = colors.sun)
                            }

                        "saved-group" ->
                            item(key = key, contentType = "group") {
                                Group {
                                    InlineRolePlaceRow(
                                        title = tr("Home"),
                                        iconPath = WebIcons.Home,
                                        iconColor = colors.navy,
                                        record = homePlace,
                                        onSetOrChange = { model.search(false, role = "home") },
                                        onChoose = homePlace?.let { p -> { model.choose(p.place, false) } },
                                        onRemove = homePlace?.let { p -> { removePlace = p } },
                                    )
                                    SettingsRowDivider()
                                    InlineRolePlaceRow(
                                        title = tr("Work"),
                                        iconPath = WebIcons.Work,
                                        iconColor = colors.tang,
                                        record = workPlace,
                                        onSetOrChange = { model.search(false, role = "work") },
                                        onChoose = workPlace?.let { p -> { model.choose(p.place, false) } },
                                        onRemove = workPlace?.let { p -> { removePlace = p } },
                                    )
                                    for (record in favPlaces) {
                                        SettingsRowDivider()
                                        val detail =
                                            record.place.name.takeIf { record.name.isNotBlank() && it != record.label }
                                                ?: localizedPlaceDetail(record.place.detail, activeLang)
                                        InlineStarredPlaceRow(
                                            record = record,
                                            detail = detail,
                                            renaming = renamingId == record.id,
                                            renameDraft = renameDraft,
                                            onRenameDraftChange = { renameDraft = it.take(60) },
                                            onStartRename = {
                                                renamingId = record.id
                                                renameDraft = record.label
                                            },
                                            onCommitRename = {
                                                model.library.rename(record.id, renameDraft)
                                                renamingId = null
                                            },
                                            onCancelRename = { renamingId = null },
                                            onChoose = { model.choose(record.place, false) },
                                            onRemove = { removePlace = record },
                                        )
                                    }
                                }
                            }

                        "saved-foot" ->
                            item(key = key, contentType = "footnote") {
                                GroupFootnote(
                                    tr(
                                        "Home, Work and the places you star. Kept on this device; clearing the search history keeps them.",
                                    ),
                                )
                            }

                        "access-head" ->
                            item(key = key, contentType = "section") {
                                SettingsSectionHeader("Walking and accessibility", accentColor = colors.tang)
                            }

                        "access-group" ->
                            item(key = key, contentType = "group") {
                                Column {
                                    Group {
                                        WebSettingsChoiceRow(
                                            title = "Stairs and access",
                                            iconPath = WebIcons.Stairs,
                                            iconColor = colors.navy,
                                            glyphStyle = SettingsGlyphStyle.Tinted,
                                            options = accessChoices,
                                            selected = accessChoice,
                                            onSelect = { choice ->
                                                settings.update(
                                                    prefs.copy(
                                                        wheelchair = choice == "wheelchair",
                                                        stepFree = choice == "stepFree",
                                                        fewerStairs = choice == "fewer" || choice == "both",
                                                        noEscalators = choice == "noEsc" || choice == "both",
                                                    ),
                                                )
                                            },
                                        )
                                        SettingsRowDivider()
                                        WebSettingsChoiceRow(
                                            title = "Hills",
                                            iconPath = WebIcons.Hills,
                                            iconColor = colors.tang,
                                            glyphStyle = SettingsGlyphStyle.Tinted,
                                            options = hillChoices,
                                            selected = hillChoice,
                                            onSelect = { choice ->
                                                settings.update(
                                                    prefs.copy(
                                                        avoidHills = choice == "avoid",
                                                        ignoreHills = choice == "ignore",
                                                        flatterChanges = choice == "changes",
                                                    ),
                                                )
                                            },
                                        )
                                        SettingsRowDivider()
                                        WebSettingsEntry(
                                            title = tr("Extra change time"),
                                            iconPath = WebIcons.Clock,
                                            iconColor = colors.tang,
                                            glyphStyle = SettingsGlyphStyle.Tinted,
                                            detail = "${prefs.extraChangeMin} min",
                                            stackEndWhenTight = true,
                                            end = {
                                                SantiagoStepper(
                                                    value = prefs.extraChangeMin,
                                                    min = 0,
                                                    max = 15,
                                                    step = 1,
                                                    decreaseLabel = "Less extra change time",
                                                    increaseLabel = "More extra change time",
                                                    valueLabel = "${prefs.extraChangeMin} min",
                                                    onChange = { settings.update(prefs.copy(extraChangeMin = it)) },
                                                )
                                            },
                                        )
                                        SettingsRowDivider()
                                        WebSettingsEntry(
                                            title = tr("Maximum walk"),
                                            iconPath = WebIcons.Walk,
                                            iconColor = colors.sun,
                                            glyphStyle = SettingsGlyphStyle.Tinted,
                                            detail = "${prefs.maxWalkMin} min",
                                            stackEndWhenTight = true,
                                            end = {
                                                SantiagoStepper(
                                                    value = prefs.maxWalkMin,
                                                    min = 5,
                                                    max = 60,
                                                    step = 5,
                                                    decreaseLabel = "Shorter maximum walk",
                                                    increaseLabel = "Longer maximum walk",
                                                    valueLabel = "${prefs.maxWalkMin} min",
                                                    onChange = { settings.update(prefs.copy(maxWalkMin = it)) },
                                                )
                                            },
                                        )
                                        SettingsRowDivider()
                                        WebSettingsToggle(
                                            title = "Vibrate before getting off",
                                            checked = prefs.alightBuzz,
                                            iconPath = WebIcons.Vibrate,
                                            iconColor = colors.rose,
                                            glyphStyle = SettingsGlyphStyle.Tinted,
                                        ) {
                                            settings.update(prefs.copy(alightBuzz = it))
                                        }
                                        SettingsRowDivider()
                                        WebSettingsToggle(
                                            title = "Journey notification",
                                            checked = prefs.tripNotice,
                                            iconPath = WebIcons.LockNotice,
                                            iconColor = colors.you,
                                            glyphStyle = SettingsGlyphStyle.Tinted,
                                            detail = "Show directions on the lock screen.",
                                        ) {
                                            settings.update(prefs.copy(tripNotice = it))
                                        }
                                    }
                                    if (prefs.needsStepFree) {
                                        GroupFootnote(
                                            tr(
                                                "Step-free boarding and paths can’t be guaranteed. Check with the operator.",
                                            ),
                                        )
                                    }
                                }
                            }

                        "speed-head" ->
                            item(key = key, contentType = "section") {
                                SettingsSectionHeader("Walking speed", accentColor = colors.you)
                            }

                        "speed-group" ->
                            item(key = key, contentType = "group") {
                                Column {
                                    Group {
                                        SantiagoSpeedSlider(
                                            presets = speedPresetItems,
                                            selectedIndex = speedIndex,
                                            onSelectIndex = { idx ->
                                                settings.update(prefs.copy(walkKmh = paces[idx], autoSpeed = false))
                                            },
                                        )
                                        GroupDivider(insetWithIcon = false)
                                        WebSettingsToggle(
                                            title = "Adjust to how I walk",
                                            checked = prefs.autoSpeed,
                                            iconPath = WebIcons.AutoSpeed,
                                            iconColor = colors.you,
                                            glyphStyle = SettingsGlyphStyle.Tinted,
                                            detail = "Use my measured pace.",
                                        ) {
                                            settings.update(prefs.copy(autoSpeed = it))
                                        }
                                    }
                                    SantiagoExpandableFootnote(
                                        summary = tr("Walking map credits"),
                                        body =
                                            "${tr("Walking routes follow paths from ©")} OpenStreetMap ${tr("contributors (ODbL); building entrances also from swisstopo (Amtliches Gebäudeadressverzeichnis).")}",
                                    )
                                    GroupFootnote(
                                        text = tr("Pace stays on this device and is deleted when switched off."),
                                        leadingIconPath = WebIcons.Lock,
                                        strong = true,
                                    )
                                }
                            }

                        "modes-head" ->
                            item(key = key, contentType = "section") {
                                SettingsSectionHeader("Transport types", accentColor = colors.rose)
                            }

                        "modes-group" ->
                            item(key = key, contentType = "group") {
                                Group {
                                    transportRows.forEachIndexed { index, (mode, title, iconPath) ->
                                        if (index > 0) SettingsRowDivider()
                                        val checked = mode in prefs.modes
                                        val canTurnOff = !checked || prefs.modes.size > 1
                                        WebSettingsToggle(
                                            title = title,
                                            checked = checked,
                                            iconPath = iconPath,
                                            iconColor = modeTileColor(mode, colors),
                                            glyphStyle = SettingsGlyphStyle.Tile,
                                            badgeSize = 30.dp,
                                            compactTypography = true,
                                            switchEnabled = canTurnOff,
                                        ) { on ->
                                            val next = if (on) prefs.modes + mode else prefs.modes - mode
                                            if (next.isNotEmpty()) settings.update(prefs.copy(modes = next))
                                        }
                                    }
                                }
                            }

                        "map-head" ->
                            item(key = key, contentType = "section") {
                                SettingsSectionHeader("Map and display", accentColor = colors.you)
                            }

                        "map-group" ->
                            item(key = key, contentType = "group") {
                                Group {
                                    WebSettingsToggle(
                                        title = "Live vehicles",
                                        checked = prefs.liveVehicles,
                                        iconPath = WebIcons.LiveVehicles,
                                        iconColor = colors.you,
                                        glyphStyle = SettingsGlyphStyle.Tinted,
                                        detail = "Show nearby vehicles when zoomed in.",
                                    ) {
                                        settings.update(prefs.copy(liveVehicles = it))
                                    }
                                    SettingsRowDivider()
                                    WebSettingsToggle(
                                        title = "3D stations when tilted",
                                        checked = prefs.stations3dMap,
                                        iconPath = WebIcons.Stations3d,
                                        iconColor = colors.navy,
                                        glyphStyle = SettingsGlyphStyle.Tinted,
                                        detail =
                                            "Train stations as outlines, outside and in, and your walk at its floors. Off: the tilted map shows the route as the flat map does.",
                                    ) {
                                        settings.update(prefs.copy(stations3dMap = it))
                                    }
                                    SettingsRowDivider()
                                    WebSettingsToggle(
                                        title = "3D buildings",
                                        checked = prefs.buildings3d,
                                        iconPath = WebIcons.Buildings3d,
                                        iconColor = colors.barSecondary,
                                        glyphStyle = SettingsGlyphStyle.Tinted,
                                    ) {
                                        settings.update(prefs.copy(buildings3d = it))
                                    }
                                    SettingsRowDivider()
                                    WebSettingsToggle(
                                        title = "Rotate with two fingers",
                                        checked = prefs.twoFingerTurn,
                                        iconPath = WebIcons.TwoFingerTurn,
                                        iconColor = colors.barSecondary,
                                        glyphStyle = SettingsGlyphStyle.Tinted,
                                    ) {
                                        settings.update(prefs.copy(twoFingerTurn = it))
                                    }
                                    SettingsRowDivider()
                                    WebSettingsToggle(
                                        title = "Bottom map bar (experimental)",
                                        checked = prefs.alternativeSettings,
                                        iconPath = WebIcons.AlternativeBar,
                                        iconColor = colors.tang,
                                        glyphStyle = SettingsGlyphStyle.Tinted,
                                        detail = SETTINGS_ALTERNATIVE_BAR_DETAIL,
                                    ) {
                                        settings.update(prefs.copy(alternativeSettings = it))
                                    }
                                    SettingsRowDivider()
                                    WebSettingsEntry(
                                        title = tr("3D terrain"),
                                        iconPath = WebIcons.Terrain,
                                        iconColor = colors.sun,
                                        glyphStyle = SettingsGlyphStyle.Tinted,
                                        onClick = { model.openTerrain() },
                                    )
                                }
                            }

                        "about-head" ->
                            item(key = key, contentType = "section") {
                                SettingsSectionHeader("About", accentColor = colors.barSecondary)
                            }

                        "about-group" ->
                            item(key = key, contentType = "group") {
                                Group {
                                    WebSettingsEntry(
                                        title = tr("Privacy"),
                                        iconPath = WebIcons.Lock,
                                        iconColor = colors.barSecondary,
                                        glyphStyle = SettingsGlyphStyle.Tinted,
                                        onClick = { model.push(Panel.Privacy) },
                                    )
                                    SettingsRowDivider()
                                    WebSettingsEntry(
                                        title = tr("Show the introduction again"),
                                        iconPath = WebIcons.Play,
                                        iconColor = colors.barSecondary,
                                        glyphStyle = SettingsGlyphStyle.Tinted,
                                        onClick = { model.replayIntroduction() },
                                    )
                                    SettingsRowDivider()
                                    WebSettingsEntry(
                                        title = "Santiago",
                                        iconPath = WebIcons.Info,
                                        iconColor = colors.barSecondary,
                                        glyphStyle = SettingsGlyphStyle.Tinted,
                                        detail = "Android · ${BuildConfig.VERSION_NAME}",
                                        onClick = {
                                            model.send(
                                                Effect.Browse("https://github.com/justmycode37/Santiago-de-Claude"),
                                            )
                                        },
                                    )
                                    SettingsRowDivider()
                                    WebSettingsEntry(
                                        title = tr("Map credits"),
                                        iconPath = WebIcons.MapPin,
                                        iconColor = colors.barSecondary,
                                        glyphStyle = SettingsGlyphStyle.Tinted,
                                        detail = "© swisstopo · © OpenStreetMap · MapLibre",
                                        onClick = {
                                            model.send(Effect.Browse("https://www.openstreetmap.org/copyright"))
                                        },
                                    )
                                }
                            }

                        "dev-head" ->
                            item(key = key, contentType = "section") {
                                SettingsSectionHeader("Dev", accentColor = colors.navy)
                            }

                        "dev-group" ->
                            item(key = key, contentType = "group") {
                                val highContrast = LocalLiquidGlassPolicy.current.highContrastActive
                                LiquidGlassDevRow(
                                    checked = settings.liquidGlass,
                                    highContrastActive = highContrast,
                                    onCheckedChange = settings::setLiquidGlass,
                                    modifier = Modifier.testTag(LIQUID_GLASS_DEV_SECTION_TAG),
                                )
                            }

                        "reset-group" ->
                            item(key = key, contentType = "reset") {
                                Column(modifier = Modifier.padding(top = 28.dp)) {
                                    Surface(
                                        modifier =
                                            Modifier.fillMaxWidth().padding(horizontal = settingsHorizontalPadding()),
                                        shape = RoundedCornerShape(20.dp),
                                        color = Color.Transparent,
                                        border = BorderStroke(0.75.dp, colors.hair),
                                    ) {
                                        GroupActionButton(
                                            label = tr("Reset all settings"),
                                            onClick = { reset = true },
                                            destructive = true,
                                        )
                                    }
                                    GroupFootnote(tr(SETTINGS_RESET_FOOTNOTE_TEXT))
                                }
                            }
                    }
                }
            }
        }
    }

    if (clear || reset) {
        val body =
            if (clear) {
                "Your saved places and journeys will stay on this device."
            } else {
                SETTINGS_RESET_DIALOG_TEXT
            }
        AlertDialog(
            onDismissRequest = {
                clear = false
                reset = false
            },
            title = { Text(tr(if (clear) "Clear search history?" else "Reset all settings?")) },
            text = { Text(tr(body)) },
            confirmButton = {
                TextButton(
                    onClick = {
                        if (clear) {
                            model.library.clear()
                            app.omniroute.santiago.now.NowCache.clear(context)
                        } else {
                            settings.reset()
                        }
                        clear = false
                        reset = false
                    },
                ) {
                    Text(tr(if (clear) "Clear" else "Reset"), color = colors.alert, fontWeight = FontWeight.SemiBold)
                }
            },
            dismissButton = {
                TextButton({
                    clear = false
                    reset = false
                }) {
                    Text(tr("Cancel"), color = colors.accentInk)
                }
            },
        )
    }

    removePlace?.let { record ->
        AlertDialog(
            onDismissRequest = { removePlace = null },
            title = { Text(record.label) },
            text = { Text(tr("Remove this saved place?")) },
            confirmButton = {
                TextButton(
                    onClick = {
                        model.library.removePlace(record.id)
                        removePlace = null
                    },
                ) {
                    Text(tr("Remove"), color = colors.alert, fontWeight = FontWeight.SemiBold)
                }
            },
            dismissButton = {
                TextButton(onClick = { removePlace = null }) {
                    Text(tr("Cancel"), color = colors.accentInk)
                }
            },
        )
    }
}

/** The one light or dark choice for the whole app. Near the Appearance card, since automatic glass color follows it. */
@Composable
internal fun AppThemeControl(
    selected: String,
    onSelect: (String) -> Unit,
    modifier: Modifier = Modifier,
    availableWidth: Dp = Dp.Unspecified,
) {
    val fontScale = LocalDensity.current.fontScale
    val systemLabel = tr("System")
    val lightLabel = tr("Light")
    val darkLabel = tr("Dark")

    @Composable
    fun Content(innerWidth: Dp) {
        val inline = innerWidth >= 440.dp * fontScale
        val controlWidth = if (inline) 336.dp else innerWidth
        // A long translation needs the room more than the icons do.
        val showIcons = controlWidth >= 330.dp * fontScale
        val options =
            remember(systemLabel, lightLabel, darkLabel, showIcons) {
                listOf(
                    Triple("system", systemLabel, Icons.Rounded.BrightnessAuto.takeIf { showIcons }),
                    Triple("light", lightLabel, Icons.Rounded.LightMode.takeIf { showIcons }),
                    Triple("dark", darkLabel, Icons.Rounded.DarkMode.takeIf { showIcons }),
                )
            }
        val label =
            @Composable { labelModifier: Modifier ->
                Text(
                    text = tr("App theme"),
                    modifier = labelModifier,
                    style = MaterialTheme.typography.bodyLarge,
                    letterSpacing = (-0.1).sp,
                    fontWeight = FontWeight.Medium,
                    color = santiagoColors.barText,
                )
            }
        val control =
            @Composable {
                SantiagoSegmentedControl(
                    options = options,
                    selected = selected,
                    onSelect = onSelect,
                    modifier = Modifier.width(controlWidth).selectableGroup(),
                    equalSegments = true,
                    availableWidth = controlWidth,
                )
            }
        if (inline) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                label(Modifier.weight(1f))
                control()
            }
        } else {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                label(Modifier)
                control()
            }
        }
    }

    val containerMod = modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp)
    if (availableWidth != Dp.Unspecified) {
        Box(containerMod) {
            Content((availableWidth - 32.dp).coerceAtLeast(0.dp))
        }
    } else {
        BoxWithConstraints(containerMod) {
            Content(maxWidth)
        }
    }
}

@Composable
private fun SettingsSectionNavigator(
    sections: List<SettingsSectionTarget>,
    activeKeyProvider: () -> String?,
    onSelect: (SettingsSectionTarget) -> Unit,
) {
    val colors = santiagoColors
    var expanded by remember { mutableStateOf(false) }
    var menuComposed by remember { mutableStateOf(false) }
    if (expanded) menuComposed = true
    val jumpLabel = tr("Jump to section")
    val openStateLabel = tr(if (expanded) "Expanded" else "Collapsed")
    val menuBorderColor = if (colors.isDark) colors.barSecondary.copy(alpha = 0.26f) else colors.hair
    Box {
        IconButton(
            onClick = { expanded = true },
            modifier =
                Modifier.testTag(SETTINGS_SECTION_NAV_TAG).semantics(mergeDescendants = true) {
                    contentDescription = jumpLabel
                    stateDescription = openStateLabel
                },
        ) {
            Box(
                modifier = Modifier.size(36.dp).drawBehind { drawCircle(colors.settingsFill) },
                contentAlignment = Alignment.Center,
            ) {
                Icon(
                    imageVector = Icons.AutoMirrored.Rounded.FormatListBulleted,
                    contentDescription = null,
                    modifier = Modifier.size(18.dp),
                    tint = colors.barSecondary,
                )
            }
        }
        if (menuComposed) {
            DropdownMenu(
                expanded = expanded,
                onDismissRequest = { expanded = false },
                offset = DpOffset(0.dp, 4.dp),
                shape = RoundedCornerShape(16.dp),
                containerColor = colors.barBg,
                tonalElevation = 0.dp,
                shadowElevation = 8.dp,
                border = BorderStroke(1.dp, menuBorderColor),
            ) {
                val activeKey = if (expanded) activeKeyProvider() else null
                for (section in sections) {
                    val isCurrent = section.key == activeKey
                    DropdownMenuItem(
                        modifier =
                            Modifier.heightIn(min = 48.dp).testTag("settings-nav-${section.key}").semantics {
                                role = Role.Button
                                selected = isCurrent
                            },
                        text = {
                            Text(
                                text = tr(section.title),
                                color = if (isCurrent) colors.accentInk else colors.barText,
                                fontWeight = if (isCurrent) FontWeight.SemiBold else FontWeight.Normal,
                            )
                        },
                        trailingIcon =
                            if (isCurrent) {
                                {
                                    Icon(
                                        imageVector = Icons.Rounded.Check,
                                        contentDescription = null,
                                        tint = colors.accentInk,
                                        modifier = Modifier.size(18.dp),
                                    )
                                }
                            } else {
                                null
                            },
                        onClick = {
                            expanded = false
                            onSelect(section)
                        },
                    )
                }
            }
        }
    }
}

@Composable
private fun InlineRolePlaceRow(
    title: String,
    iconPath: String,
    iconColor: Color,
    record: SavedPlace?,
    onSetOrChange: () -> Unit,
    onChoose: (() -> Unit)?,
    onRemove: (() -> Unit)?,
) {
    val colors = santiagoColors
    val config = LocalConfiguration.current
    val wrapActions = config.fontScale >= 1.25f || config.screenWidthDp < 360
    val detail = record?.place?.name ?: tr("Not set")
    val primaryActionText = tr(if (record == null) "Set" else "Change")
    Column(
        modifier =
            Modifier.fillMaxWidth()
                .then(if (onChoose != null) Modifier.clickable(role = Role.Button, onClick = onChoose) else Modifier)
                .heightIn(min = 54.dp)
                .padding(horizontal = 16.dp, vertical = 9.dp),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            WebGlyph(iconPath, iconColor, style = SettingsGlyphStyle.Tinted, badgeSize = 30.dp)
            Column(Modifier.weight(1f)) {
                Text(
                    text = title,
                    style = MaterialTheme.typography.bodyLarge,
                    fontSize = 16.sp,
                    letterSpacing = (-0.1).sp,
                    fontWeight = FontWeight.Medium,
                    color = colors.barText,
                    maxLines = if (wrapActions) 2 else 1,
                    overflow = TextOverflow.Ellipsis,
                )
                Muted(detail, Modifier.padding(top = 2.dp), lines = if (wrapActions) 2 else 1)
            }
            if (!wrapActions) {
                Row(
                    horizontalArrangement = Arrangement.spacedBy(2.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    SantiagoMiniButton(
                        text = primaryActionText,
                        onClick = onSetOrChange,
                        onClickLabel = "$primaryActionText $title",
                    )
                    if (onRemove != null) {
                        val removeText = tr("Remove")
                        SantiagoMiniButton(
                            text = removeText,
                            onClick = onRemove,
                            onClickLabel = "$removeText $title",
                        )
                    }
                }
            }
        }
        if (wrapActions) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.End,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                SantiagoMiniButton(
                    text = primaryActionText,
                    onClick = onSetOrChange,
                    onClickLabel = "$primaryActionText $title",
                )
                if (onRemove != null) {
                    val removeText = tr("Remove")
                    SantiagoMiniButton(
                        text = removeText,
                        onClick = onRemove,
                        onClickLabel = "$removeText $title",
                    )
                }
            }
        }
    }
}

@Composable
private fun InlineStarredPlaceRow(
    record: SavedPlace,
    detail: String,
    renaming: Boolean,
    renameDraft: String,
    onRenameDraftChange: (String) -> Unit,
    onStartRename: () -> Unit,
    onCommitRename: () -> Unit,
    onCancelRename: () -> Unit,
    onChoose: () -> Unit,
    onRemove: () -> Unit,
) {
    val colors = santiagoColors
    val config = LocalConfiguration.current
    val wrapActions = config.fontScale >= 1.25f || config.screenWidthDp < 360 || record.label.length > 18
    val renameText = tr("Rename")
    val removeText = tr("Remove")
    Column(
        modifier =
            Modifier.fillMaxWidth()
                .then(if (!renaming) Modifier.clickable(role = Role.Button, onClick = onChoose) else Modifier)
                .heightIn(min = 54.dp)
                .padding(horizontal = 16.dp, vertical = 9.dp),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            WebGlyph(WebIcons.Star, colors.sun, style = SettingsGlyphStyle.Tinted, badgeSize = 30.dp)
            Column(Modifier.weight(1f)) {
                if (renaming) {
                    OutlinedTextField(
                        value = renameDraft,
                        onValueChange = onRenameDraftChange,
                        label = { Text(tr("New name")) },
                        singleLine = true,
                        shape = RoundedCornerShape(10.dp),
                        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done),
                        keyboardActions = KeyboardActions(onDone = { onCommitRename() }),
                        modifier = Modifier.fillMaxWidth(),
                    )
                } else {
                    Text(
                        text = record.label,
                        style = MaterialTheme.typography.bodyLarge,
                        fontSize = 16.sp,
                        letterSpacing = (-0.1).sp,
                        fontWeight = FontWeight.Medium,
                        color = colors.barText,
                        maxLines = if (wrapActions) 2 else 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    if (detail.isNotBlank()) {
                        Muted(detail, Modifier.padding(top = 2.dp), lines = if (wrapActions) 2 else 1)
                    }
                }
            }
            if (!renaming && !wrapActions) {
                Row(
                    horizontalArrangement = Arrangement.spacedBy(2.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    SantiagoMiniButton(
                        text = renameText,
                        onClick = onStartRename,
                        onClickLabel = "$renameText ${record.label}",
                    )
                    SantiagoMiniButton(
                        text = removeText,
                        onClick = onRemove,
                        onClickLabel = "$removeText ${record.label}",
                    )
                }
            }
        }
        if (renaming) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.End,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                SantiagoMiniButton(text = tr("Cancel"), onClick = onCancelRename)
                SantiagoMiniButton(text = tr("Save"), onClick = onCommitRename)
            }
        } else if (wrapActions) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.End,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                SantiagoMiniButton(
                    text = renameText,
                    onClick = onStartRename,
                    onClickLabel = "$renameText ${record.label}",
                )
                SantiagoMiniButton(
                    text = removeText,
                    onClick = onRemove,
                    onClickLabel = "$removeText ${record.label}",
                )
            }
        }
    }
}

@Composable
internal fun AddonsScreen(model: Planner, modifier: Modifier = Modifier) {
    val context = LocalContext.current.applicationContext
    val settings = model.settings
    val prefs = settings.prefs
    val addons = settings.addons
    val colors = santiagoColors
    val reduced = isReducedMotion
    val scope = rememberCoroutineScope()
    val listState = rememberLazyListState()
    val listItemKeys = remember { settingsListItemKeys() }

    val descriptions = remember {
        mapOf(
            "station-3d" to
                "Explore Swiss station layouts in 3D and follow your journey through the station floor by floor.",
            "ar" to "Your stop, your bus and the way, through the camera.",
            "events" to "Language cafés, free meals, workshops and meetups on the map.",
            "places" to "Toilets, drinking water, help, health and more as map icons.",
            "fares" to "Which travelcard or saver ticket would pay off for you.",
            "hiking" to "Swiss hiking routes and your GPX hikes, with the journey to the start.",
            "ski" to "Pistes, lifts and the quickest way on skis to a hut or a lift.",
            "mtb" to "Bike trails, the lifts that carry bikes and the quickest way by bike to a hut, a shop or a lift.",
        )
    }

    var expandedAbout by rememberSaveable { mutableStateOf(emptySet<String>()) }
    var layersExpanded by rememberSaveable { mutableStateOf(false) }
    var confirmRemove by remember { mutableStateOf<Pair<String, String>?>(null) }
    var confirmClearFares by remember { mutableStateOf(false) }

    val fareRevision by FareHistoryRevision.updates.collectAsState()
    val savedFaresCount by
        produceState(initialValue = 0, context, fareRevision) {
            value = withContext(Dispatchers.IO) { FareHistoryStore.from(context).list().size }
        }
    val communityLayers = rememberCommunityLayers(context)

    val installed = addonNames.entries.filter { it.key in addons }
    val available = addonNames.entries.filter { it.key !in addons }

    fun updateLayers(transform: (CommunityLayers) -> CommunityLayers) {
        settings.updateCommunityLayers(context, transform)
    }

    Box(
        modifier = modifier.fillMaxSize().background(colors.settingsBg).navigationBarsPadding(),
        contentAlignment = Alignment.TopCenter,
    ) {
        Column(
            modifier = Modifier.widthIn(max = 632.dp).fillMaxSize(),
        ) {
            SantiagoPageHeader(
                title = tr("Add-ons"),
                onBack = { model.back() },
                backLabel = "Settings",
            ) {
                if (addons.count { it.value } != addonNames.size) {
                    TextButton({ addonNames.keys.forEach { settings.addon(it, true) } }) {
                        Text(tr("Enable all"), color = colors.accentInk, fontWeight = FontWeight.SemiBold)
                    }
                }
            }
            LazyColumn(
                modifier = Modifier.weight(1f).testTag("addons-list"),
                contentPadding = PaddingValues(bottom = 28.dp),
            ) {
                item(key = "addons-note", contentType = "footnote") {
                    GroupFootnote(tr("Removing an add-on keeps its saved data on this device."))
                }

                if (installed.isNotEmpty()) {
                    item(key = "installed-head", contentType = "section") {
                        Section("Installed")
                    }
                    item(key = "installed-group", contentType = "group") {
                        Group {
                            installed.forEachIndexed { index, (id, name) ->
                                if (index > 0) GroupDivider(insetWithIcon = false)
                                val enabled = addons[id] == true
                                AddonCardContent(
                                    id = id,
                                    name = name,
                                    description = descriptions[id].orEmpty(),
                                    installed = true,
                                    enabled = enabled,
                                    aboutOpen = id in expandedAbout,
                                    onToggleAbout = {
                                        expandedAbout =
                                            if (id in expandedAbout) expandedAbout - id else expandedAbout + id
                                    },
                                    onPrimaryAction = { settings.addon(id, !enabled) },
                                    onRemove = { confirmRemove = id to name },
                                    onOpen = {
                                        if (model.stack.any { it == Panel.Intro }) settings.completeIntro()
                                        model.stack.removeAll {
                                            it == Panel.Intro ||
                                                it == Panel.Menu ||
                                                it == Panel.Addons ||
                                                it == Panel.Settings
                                        }
                                        model.push(Panel.Addon(id))
                                    },
                                    inlinePrefs =
                                        if (enabled) {
                                            {
                                                AddonInlinePrefs(
                                                    id = id,
                                                    model = model,
                                                    savedFaresCount = savedFaresCount,
                                                    communityLayers = communityLayers,
                                                    layersExpanded = layersExpanded,
                                                    reduced = reduced,
                                                    onToggleLayersExpanded = { layersExpanded = !layersExpanded },
                                                    onUpdateLayers = ::updateLayers,
                                                    onRequestClearFares = { confirmClearFares = true },
                                                )
                                            }
                                        } else {
                                            null
                                        },
                                )
                            }
                        }
                    }
                }

                if (available.isNotEmpty()) {
                    item(key = "available-head", contentType = "section") {
                        Section("Available")
                    }
                    item(key = "available-group", contentType = "group") {
                        Group {
                            available.forEachIndexed { index, (id, name) ->
                                if (index > 0) GroupDivider(insetWithIcon = false)
                                AddonCardContent(
                                    id = id,
                                    name = name,
                                    description = descriptions[id].orEmpty(),
                                    installed = false,
                                    enabled = false,
                                    aboutOpen = id in expandedAbout,
                                    onToggleAbout = {
                                        expandedAbout =
                                            if (id in expandedAbout) expandedAbout - id else expandedAbout + id
                                    },
                                    onPrimaryAction = { settings.addon(id, true) },
                                    onRemove = {},
                                    onOpen = {},
                                    inlinePrefs = null,
                                )
                            }
                        }
                    }
                }
            }
        }
    }

    confirmRemove?.let { (id, name) ->
        AlertDialog(
            onDismissRequest = { confirmRemove = null },
            title = { Text(tr(name)) },
            text = { Text(tr("Removing an add-on keeps its saved data on this device.")) },
            confirmButton = {
                TextButton(
                    onClick = {
                        settings.addon(id, null)
                        confirmRemove = null
                    },
                ) {
                    Text(tr("Remove"), color = colors.alert, fontWeight = FontWeight.SemiBold)
                }
            },
            dismissButton = {
                TextButton(onClick = { confirmRemove = null }) {
                    Text(tr("Cancel"), color = colors.accentInk)
                }
            },
        )
    }

    if (confirmClearFares) {
        AlertDialog(
            onDismissRequest = { confirmClearFares = false },
            title = { Text(tr("Clear saved trips")) },
            text = { Text(tr("Clear all confirmed trips saved on this device?")) },
            confirmButton = {
                TextButton(
                    onClick = {
                        confirmClearFares = false
                        scope.launch(Dispatchers.IO) { FareHistoryStore.from(context).clear() }
                    },
                ) {
                    Text(tr("Clear"), color = colors.alert, fontWeight = FontWeight.SemiBold)
                }
            },
            dismissButton = {
                TextButton(onClick = { confirmClearFares = false }) {
                    Text(tr("Cancel"), color = colors.accentInk)
                }
            },
        )
    }
}

@Composable
private fun AddonInlinePrefs(
    id: String,
    model: Planner,
    savedFaresCount: Int,
    communityLayers: CommunityLayers,
    layersExpanded: Boolean,
    reduced: Boolean,
    onToggleLayersExpanded: () -> Unit,
    onUpdateLayers: ((CommunityLayers) -> CommunityLayers) -> Unit,
    onRequestClearFares: () -> Unit,
) {
    val settings = model.settings
    val prefs = settings.prefs
    val colors = santiagoColors

    when (id) {
        "fares" -> {
            Column(Modifier.fillMaxWidth().padding(top = 6.dp)) {
                GroupDivider(insetWithIcon = false)
                WebSettingsToggle(
                    title = "Trip history",
                    checked = prefs.fareTracking,
                    iconPath = WebIcons.TripTicket,
                    iconColor = colors.navy,
                    detail = "Save rides you confirm on this device for fare suggestions.",
                ) {
                    settings.update(prefs.copy(fareTracking = it))
                }
                if (prefs.fareTracking) {
                    GroupDivider()
                    val countNote =
                        if (savedFaresCount > 0) {
                            if (savedFaresCount == 1) tr("1 saved trip") else tr("$savedFaresCount saved trips")
                        } else {
                            tr("Compare fares based on the trips you choose to save.")
                        }
                    WebSettingsEntry(
                        title = tr("Fare suggestions"),
                        iconPath = WebIcons.AddonFares,
                        iconColor = colors.navy,
                        detail = countNote,
                        onClick = { model.push(Panel.Addon("fares")) },
                    )
                } else if (savedFaresCount > 0) {
                    GroupDivider(insetWithIcon = false)
                    GroupActionButton(
                        label = tr("Clear saved trips"),
                        onClick = onRequestClearFares,
                        destructive = true,
                    )
                }
            }
        }

        "station-3d" -> {
            Column(Modifier.fillMaxWidth().padding(top = 6.dp)) {
                GroupDivider(insetWithIcon = false)
                WebSettingsToggle(
                    title = "First-person walk-through",
                    checked = prefs.firstPerson,
                    iconPath = WebIcons.Eye,
                    iconColor = colors.navy,
                    detail = "In the 3D station view, a button to walk the way at eye height.",
                ) {
                    settings.update(prefs.copy(firstPerson = it))
                }
            }
        }

        "events" -> {
            Column(Modifier.fillMaxWidth().padding(top = 6.dp)) {
                GroupDivider(insetWithIcon = false)
                WebSettingsToggle(
                    title = "Events on the map",
                    checked = "events" in communityLayers.on,
                    iconPath = WebIcons.EventsCalendar,
                    iconColor = colors.tang,
                ) { _ ->
                    onUpdateLayers { it.with("events", "events" !in it.on) }
                }
                GroupDivider(insetWithIcon = false)
                Text(
                    text = tr("Events for you"),
                    modifier = Modifier.padding(start = 16.dp, end = 16.dp, top = 12.dp, bottom = 4.dp),
                    style = MaterialTheme.typography.bodySmall,
                    fontWeight = FontWeight.SemiBold,
                    color = colors.barSecondary,
                )
                WebSettingsToggle(
                    title = "Blind or low vision",
                    checked = prefs.lowVision,
                    iconPath = WebIcons.Eye,
                    iconColor = colors.tang,
                ) {
                    settings.update(prefs.copy(lowVision = it))
                }
                GroupDivider()
                WebSettingsToggle(
                    title = "Free food",
                    checked = prefs.freeFood,
                    iconPath = WebIcons.Food,
                    iconColor = colors.sun,
                ) {
                    settings.update(prefs.copy(freeFood = it))
                }
                GroupDivider()
                WebSettingsToggle(
                    title = "Women’s groups",
                    checked = prefs.women,
                    iconPath = WebIcons.Women,
                    iconColor = colors.rose,
                ) {
                    settings.update(prefs.copy(women = it))
                }
                GroupDivider()
                WebSettingsToggle(
                    title = "Adaptive sport",
                    checked = prefs.adaptiveSport,
                    iconPath = WebIcons.AdaptiveSport,
                    iconColor = colors.navy,
                    detail = "Sport for disabled people",
                ) {
                    settings.update(prefs.copy(adaptiveSport = it))
                }
                Text(
                    text =
                        tr(
                            "You see events matching any option you turn on, and language courses with “New to Switzerland”. With all off, you see every event.",
                        ),
                    style = MaterialTheme.typography.bodySmall,
                    color = colors.barSecondary,
                    modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp),
                )
            }
        }

        "places" -> {
            val placeGroups = remember { PlaceCatalog.groups.filter { it.key != "events" } }
            val shownCount = placeGroups.count { it.key in communityLayers.on }
            val chevAngleState =
                animateFloatAsState(
                    targetValue = if (layersExpanded) 90f else 0f,
                    animationSpec = SantiagoMotion.springTween(240, reduced),
                    label = "layersChev",
                )
            val layersStateDesc = tr(if (layersExpanded) "Expanded" else "Collapsed")
            Column(Modifier.fillMaxWidth().padding(top = 6.dp)) {
                GroupDivider(insetWithIcon = false)
                WebSettingsEntry(
                    title = tr("Map layers"),
                    iconPath = WebIcons.MapPin,
                    iconColor = colors.rose,
                    onClick = onToggleLayersExpanded,
                    modifier =
                        Modifier.semantics {
                            stateDescription = layersStateDesc
                        },
                    end = {
                        Text(
                            text = "$shownCount / ${placeGroups.size}",
                            style = MaterialTheme.typography.bodyLarge,
                            color = colors.barSecondary,
                        )
                        Icon(
                            imageVector = Icons.AutoMirrored.Rounded.KeyboardArrowRight,
                            contentDescription = null,
                            tint = colors.barSecondary.copy(alpha = 0.7f),
                            modifier = Modifier.size(18.dp).graphicsLayer { rotationZ = chevAngleState.value },
                        )
                    },
                )
                SantiagoSectionVisibility(layersExpanded) {
                    Column {
                        GroupDivider(insetWithIcon = false)
                        val anyHidden = placeGroups.any { it.key !in communityLayers.on }
                        Row(
                            Modifier.fillMaxWidth().padding(start = 16.dp, end = 8.dp, top = 6.dp, bottom = 2.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Text(
                                tr("Shown on the map"),
                                Modifier.weight(1f),
                                style = MaterialTheme.typography.bodySmall,
                                fontWeight = FontWeight.SemiBold,
                                color = colors.barSecondary,
                            )
                            SantiagoMiniButton(
                                text = tr(if (anyHidden) "Show all" else "Hide all"),
                                onClick = {
                                    onUpdateLayers { current ->
                                        if (placeGroups.any { it.key !in current.on }) {
                                            current.copy(on = current.on + placeGroups.map { it.key })
                                        } else {
                                            current.copy(on = current.on - placeGroups.mapTo(HashSet()) { it.key })
                                        }
                                    }
                                },
                            )
                        }
                        placeGroups.forEachIndexed { index, group ->
                            if (index > 0) GroupDivider()
                            val checked = group.key in communityLayers.on
                            val tileColor = catalogColor(group.color, colors)
                            val iconPath = PlaceCatalog.glyphs[group.glyph].orEmpty()
                            Row(
                                modifier =
                                    Modifier.fillMaxWidth()
                                        .toggleable(value = checked, role = Role.Switch) { _ ->
                                            onUpdateLayers { it.with(group.key, group.key !in it.on) }
                                        }
                                        .heightIn(min = 54.dp)
                                        .padding(horizontal = 16.dp, vertical = 8.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(14.dp),
                            ) {
                                Box(
                                    Modifier.size(32.dp).background(tileColor, RoundedCornerShape(9.dp)),
                                    contentAlignment = Alignment.Center,
                                ) {
                                    GlyphIcon(
                                        path = iconPath,
                                        tint = colors.iconTintFor(tileColor),
                                        modifier = Modifier.size(19.dp),
                                    )
                                }
                                Column(Modifier.weight(1f)) {
                                    Text(
                                        tr(group.label),
                                        style = MaterialTheme.typography.bodyLarge,
                                        color = colors.barText,
                                        maxLines = 2,
                                        overflow = TextOverflow.Ellipsis,
                                    )
                                    group.note?.let { Muted(tr(it), lines = 2) }
                                }
                                SantiagoSwitch(checked = checked, onCheckedChange = null)
                            }
                        }
                    }
                }
            }
        }

        "ski" -> {
            Column(Modifier.fillMaxWidth().padding(top = 6.dp)) {
                GroupDivider(insetWithIcon = false)
                app.omniroute.santiago.sports.SportsSpeedSettings(false)
            }
        }

        "mtb" -> {
            Column(Modifier.fillMaxWidth().padding(top = 6.dp)) {
                GroupDivider(insetWithIcon = false)
                app.omniroute.santiago.sports.SportsSpeedSettings(true)
            }
        }
    }
}

@Composable
private fun AddonCardContent(
    id: String,
    name: String,
    description: String,
    installed: Boolean,
    enabled: Boolean,
    aboutOpen: Boolean,
    onToggleAbout: () -> Unit,
    onPrimaryAction: () -> Unit,
    onRemove: () -> Unit,
    onOpen: () -> Unit,
    inlinePrefs: (@Composable () -> Unit)?,
) {
    val colors = santiagoColors
    val reduced = isReducedMotion
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val rowBgState =
        animateColorAsState(
            targetValue = if (pressed) colors.settingsFill else Color.Transparent,
            animationSpec = SantiagoMotion.easeTween(120, reduced),
            label = "addonTopBg",
        )
    val chevAngleState =
        animateFloatAsState(
            targetValue = if (aboutOpen) 90f else 0f,
            animationSpec = SantiagoMotion.springTween(220, reduced),
            label = "addonAboutChev",
        )

    Column(
        modifier =
            Modifier.fillMaxWidth()
                .animateContentSize(animationSpec = SantiagoMotion.sizeSpring(reduced))
                .padding(vertical = 4.dp),
    ) {
        val bgDraw = Modifier.drawBehind {
            val c = rowBgState.value
            if (c.alpha > 0f) drawRect(c)
        }
        val topModifier =
            if (installed) {
                Modifier.fillMaxWidth()
                    .then(bgDraw)
                    .toggleable(
                        value = enabled,
                        role = Role.Switch,
                        interactionSource = interaction,
                        indication = null,
                        onValueChange = { onPrimaryAction() },
                    )
            } else {
                Modifier.fillMaxWidth()
                    .then(bgDraw)
                    .clickable(
                        role = Role.Button,
                        interactionSource = interaction,
                        indication = null,
                        onClick = onPrimaryAction,
                    )
            }

        Row(
            modifier = topModifier.padding(horizontal = 16.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            WebGlyph(WebIcons.forAddon(id), addonTileColor(id, colors))
            Column(Modifier.weight(1f)) {
                Text(
                    text = tr(name),
                    style = MaterialTheme.typography.bodyLarge,
                    fontWeight = FontWeight.SemiBold,
                    color = colors.barText,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
                if (description.isNotBlank() && !aboutOpen) {
                    Muted(tr(description), Modifier.padding(top = 2.dp), lines = 2)
                }
            }
            if (installed) {
                SantiagoSwitch(
                    checked = enabled,
                    onCheckedChange = null,
                    pressed = pressed,
                )
            } else {
                val getAlphaState =
                    animateFloatAsState(
                        targetValue = if (pressed) 0.65f else 1f,
                        animationSpec = SantiagoMotion.easeTween(120, reduced),
                        label = "getAlpha",
                    )
                Box(
                    modifier =
                        Modifier.widthIn(min = 72.dp)
                            .heightIn(min = 32.dp)
                            .clip(RoundedCornerShape(16.dp))
                            .background(colors.settingsFill)
                            .graphicsLayer { alpha = getAlphaState.value }
                            .padding(horizontal = 14.dp, vertical = 6.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    Text(
                        text = tr("Get"),
                        style = MaterialTheme.typography.bodyMedium,
                        fontSize = 15.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = colors.accentInk,
                    )
                }
            }
        }

        val aboutState = tr(if (aboutOpen) "Expanded" else "Collapsed")
        Row(
            modifier =
                Modifier.fillMaxWidth()
                    .testTag(addonAboutTag(id))
                    .clickable(role = Role.Button, onClick = onToggleAbout)
                    .semantics { stateDescription = aboutState }
                    .heightIn(min = 48.dp)
                    .padding(start = 62.dp, end = 16.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Icon(
                imageVector = Icons.AutoMirrored.Rounded.KeyboardArrowRight,
                contentDescription = null,
                modifier = Modifier.size(16.dp).graphicsLayer { rotationZ = chevAngleState.value },
                tint = colors.barSecondary,
            )
            Text(
                text = tr("About this add-on"),
                style = MaterialTheme.typography.bodyMedium,
                color = colors.barText,
            )
        }

        AnimatedVisibility(
            visible = aboutOpen,
            enter =
                if (reduced) fadeIn(tween(150))
                else expandVertically(SantiagoMotion.sizeSpring(false)) + fadeIn(tween(160)),
            exit =
                if (reduced) fadeOut(tween(120))
                else shrinkVertically(SantiagoMotion.sizeSpring(false)) + fadeOut(tween(120)),
        ) {
            Text(
                text = tr(description),
                style = MaterialTheme.typography.bodyMedium,
                color = colors.barSecondary,
                modifier = Modifier.padding(start = 62.dp, end = 16.dp, bottom = 8.dp),
            )
        }

        if (installed) {
            Row(
                modifier = Modifier.fillMaxWidth().padding(start = 52.dp, end = 16.dp, bottom = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                SantiagoMiniButton(
                    text = tr("Remove"),
                    onClick = onRemove,
                    destructive = true,
                )
                Spacer(Modifier.weight(1f))
                if (enabled) {
                    FilledTonalButton(
                        onClick = onOpen,
                        shape = RoundedCornerShape(18.dp),
                        colors =
                            ButtonDefaults.filledTonalButtonColors(
                                containerColor = colors.settingsFill,
                                contentColor = colors.accentInk,
                            ),
                        contentPadding = PaddingValues(horizontal = 16.dp, vertical = 6.dp),
                    ) {
                        Text(tr("Open"), fontWeight = FontWeight.SemiBold)
                    }
                }
            }
        }

        inlinePrefs?.invoke()
    }
}
