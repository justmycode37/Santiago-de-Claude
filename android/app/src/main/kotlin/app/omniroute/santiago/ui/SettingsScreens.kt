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
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.rounded.BrightnessAuto
import androidx.compose.material.icons.rounded.DarkMode
import androidx.compose.material.icons.rounded.LightMode
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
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
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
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

private val speedPresetItems: List<Pair<String, Double>> = listOf(
    "Slow" to paces[0],
    "Relaxed" to paces[1],
    "Normal" to paces[2],
    "Brisk" to paces[3],
    "Fast" to paces[4],
)

private val accessChoices: List<Pair<String, String>> = listOf(
    "any" to "No preference",
    "fewer" to "Fewer stairs",
    "noEsc" to "No escalators",
    "both" to "Fewer stairs, no escalators",
    "stepFree" to "Step-free",
    "wheelchair" to "Wheelchair accessible",
)

private val hillChoices: List<Pair<String, String>> = listOf(
    "balanced" to "Balanced",
    "changes" to "Flatter at transfers",
    "avoid" to "Prefer flatter routes",
    "ignore" to "Quickest route",
)

private val transportRows: List<Triple<String, String, String>> = listOf(
    Triple("train", "Train", WebIcons.Train),
    Triple("tram", "Tram", WebIcons.Tram),
    Triple("bus", "Bus", WebIcons.Bus),
    Triple("ship", "Boat", WebIcons.Boat),
    Triple("cableway", "Cable car and funicular", WebIcons.Cableway),
)

private fun nearestPaceIndex(kmh: Double): Int =
    paces.indices.minByOrNull { abs(paces[it] - kmh) } ?: 2

private fun languageName(code: String): String {
    val locale = Locale.forLanguageTag(languageTagOf(code))
    return locale.getDisplayName(locale).replaceFirstChar { it.titlecase(locale) }
}

private fun addonTileColor(id: String, colors: SantiagoColors): Color = when (id) {
    "ar", "places" -> colors.rose
    "events" -> colors.tang
    "hiking" -> colors.sun
    else -> colors.navy
}

private fun catalogColor(name: String, colors: SantiagoColors): Color = when (name) {
    "rose" -> colors.rose
    "sun" -> colors.sun
    "tang" -> colors.tang
    else -> colors.navy
}

private fun modeTileColor(mode: String, colors: SantiagoColors): Color = when (mode) {
    "train", "cableway" -> colors.rose
    "tram" -> colors.tang
    "ship" -> colors.sun
    else -> colors.navy
}

private val SettingsListBottomPadding = 28.dp

/** Bottom list padding above the safe-drawing edge so the last row clears the floating map bar. */
internal fun settingsBottomClearance(alternativeSettings: Boolean): Dp =
    if (alternativeSettings) {
        MAP_BAR_HEIGHT + MAP_BAR_BOTTOM_MARGIN + SettingsListBottomPadding
    } else {
        SettingsListBottomPadding
    }

@Composable
internal fun SettingsScreen(model: Planner, modifier: Modifier = Modifier) {
    val context = LocalContext.current.applicationContext
    val settings = model.settings
    val prefs = settings.prefs
    val colors = santiagoColors
    val reduced = isReducedMotion
    val scope = rememberCoroutineScope()

    var reset by remember { mutableStateOf(false) }
    var clear by remember { mutableStateOf(false) }
    var removePlace by remember { mutableStateOf<SavedPlace?>(null) }
    var renamingId by rememberSaveable { mutableStateOf<String?>(null) }
    var renameDraft by rememberSaveable { mutableStateOf("") }

    val fareRevision by FareHistoryRevision.updates.collectAsState()
    val storedHalfFare by produceState(initialValue = false, context, fareRevision) {
        value = withContext(Dispatchers.IO) {
            FareHistoryStore.from(context).profile().hasHalfFare == true
        }
    }
    var halfFareOverride by remember(fareRevision) { mutableStateOf<Boolean?>(null) }
    var halfFareFailed by remember { mutableStateOf(false) }
    val halfFareChecked = halfFareOverride ?: storedHalfFare

    val barClearance by animateDpAsState(
        targetValue = settingsBottomClearance(prefs.alternativeSettings),
        animationSpec = SantiagoMotion.springTween(280, reduced),
        label = "settingsBarClearance",
    )

    val speedIndex = nearestPaceIndex(prefs.walkKmh)
    val activeLang = currentTranslationSnapshot().language
    val enabledAddonsCount = settings.addons.count { it.value }
    val addonsValue = when {
        enabledAddonsCount == 0 -> tr("None")
        activeLang.startsWith("fr") -> if (enabledAddonsCount == 1) "1 activée" else "$enabledAddonsCount activées"
        activeLang.startsWith("it") -> if (enabledAddonsCount == 1) "1 attiva" else "$enabledAddonsCount attive"
        else -> tr("{1} on").replace("{1}", enabledAddonsCount.toString())
    }

    val homePlace = model.library.places.firstOrNull { it.role == "home" }
    val workPlace = model.library.places.firstOrNull { it.role == "work" }
    val favPlaces = model.library.places.filter { it.role == "fav" }

    val accessChoice = when {
        prefs.wheelchair -> "wheelchair"
        prefs.stepFree -> "stepFree"
        prefs.noEscalators && prefs.fewerStairs -> "both"
        prefs.noEscalators -> "noEsc"
        prefs.fewerStairs -> "fewer"
        else -> "any"
    }
    val hillChoice = when {
        prefs.avoidHills -> "avoid"
        prefs.ignoreHills -> "ignore"
        prefs.flatterChanges -> "changes"
        else -> "balanced"
    }

    Box(
        modifier = modifier
            .fillMaxSize()
            .background(colors.settingsBg)
            .navigationBarsPadding(),
        contentAlignment = Alignment.TopCenter,
    ) {
        Column(
            modifier = Modifier
                .widthIn(max = 632.dp)
                .fillMaxSize(),
        ) {
            SantiagoPageHeader(
                title = tr("Settings"),
                onBack = { model.back() },
                closeAtEnd = true,
            )
            LazyColumn(
                modifier = Modifier
                    .weight(1f)
                    .testTag("settings-list"),
                contentPadding = PaddingValues(top = 4.dp, bottom = barClearance),
            ) {
                item(key = "top-nav", contentType = "group") {
                    Group {
                        WebSettingsEntry(
                            title = tr("Language"),
                            iconPath = WebIcons.Language,
                            iconColor = colors.navy,
                            value = languageName(settings.language),
                            onClick = { model.push(Panel.Language) },
                        )
                        GroupDivider()
                        WebSettingsEntry(
                            title = tr("Add-ons"),
                            iconPath = WebIcons.Addons,
                            iconColor = colors.rose,
                            value = addonsValue,
                            onClick = { model.push(Panel.Addons) },
                        )
                    }
                }

                item(key = "personal-head", contentType = "section") {
                    Section("Personal preferences")
                }
                item(key = "personal-group", contentType = "group") {
                    Column {
                        Group {
                            WebSettingsToggle(
                                title = "Half Fare Travelcard",
                                checked = halfFareChecked,
                                iconPath = WebIcons.HalfFare,
                                iconColor = colors.navy,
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
                            GroupDivider()
                            WebSettingsToggle(
                                title = "New to Switzerland",
                                checked = prefs.newcomer,
                                iconPath = WebIcons.Newcomer,
                                iconColor = colors.navy,
                                detail = "Migration offices first in the search, and language courses with the Events add-on.",
                            ) {
                                settings.update(prefs.copy(newcomer = it))
                            }
                            GroupDivider()
                            WebSettingsToggle(
                                title = "Remember searches",
                                checked = prefs.searchHistory,
                                iconPath = WebIcons.History,
                                iconColor = colors.navy,
                                detail = "Keep recent places and trips on this device until cleared.",
                            ) {
                                settings.update(prefs.copy(searchHistory = it))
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

                item(key = "saved-head", contentType = "section") {
                    Section("Saved places")
                }
                item(key = "saved-group", contentType = "group") {
                    Group {
                        InlineRolePlaceRow(
                            title = tr("Home"),
                            iconPath = WebIcons.Home,
                            record = homePlace,
                            onSetOrChange = { model.search(false, role = "home") },
                            onChoose = homePlace?.let { p -> { model.choose(p.place, false) } },
                            onRemove = homePlace?.let { p -> { removePlace = p } },
                        )
                        GroupDivider()
                        InlineRolePlaceRow(
                            title = tr("Work"),
                            iconPath = WebIcons.Work,
                            record = workPlace,
                            onSetOrChange = { model.search(false, role = "work") },
                            onChoose = workPlace?.let { p -> { model.choose(p.place, false) } },
                            onRemove = workPlace?.let { p -> { removePlace = p } },
                        )
                        for (record in favPlaces) {
                            GroupDivider()
                            val detail = record.place.name.takeIf { record.name.isNotBlank() && it != record.label }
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
                item(key = "saved-foot", contentType = "footnote") {
                    GroupFootnote(
                        tr("Home, Work and the places you star. Kept on this device; clearing the search history keeps them."),
                    )
                }

                item(key = "access-head", contentType = "section") {
                    Section("Walking and accessibility")
                }
                item(key = "access-group", contentType = "group") {
                    Column {
                        Group {
                            WebSettingsChoiceRow(
                                title = "Stairs and access",
                                iconPath = WebIcons.Stairs,
                                iconColor = colors.navy,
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
                            GroupDivider()
                            WebSettingsChoiceRow(
                                title = "Hills",
                                iconPath = WebIcons.Hills,
                                iconColor = colors.tang,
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
                            GroupDivider()
                            WebSettingsEntry(
                                title = tr("Extra change time"),
                                iconPath = WebIcons.Clock,
                                iconColor = colors.tang,
                                detail = "${prefs.extraChangeMin} min",
                                end = {
                                    SantiagoStepper(
                                        value = prefs.extraChangeMin,
                                        min = 0,
                                        max = 15,
                                        step = 1,
                                        decreaseLabel = "Less extra change time",
                                        increaseLabel = "More extra change time",
                                        onChange = { settings.update(prefs.copy(extraChangeMin = it)) },
                                    )
                                },
                            )
                            GroupDivider()
                            WebSettingsEntry(
                                title = tr("Maximum walk"),
                                iconPath = WebIcons.Walk,
                                iconColor = colors.sun,
                                detail = "${prefs.maxWalkMin} min",
                                end = {
                                    SantiagoStepper(
                                        value = prefs.maxWalkMin,
                                        min = 5,
                                        max = 60,
                                        step = 5,
                                        decreaseLabel = "Shorter maximum walk",
                                        increaseLabel = "Longer maximum walk",
                                        onChange = { settings.update(prefs.copy(maxWalkMin = it)) },
                                    )
                                },
                            )
                            GroupDivider()
                            WebSettingsToggle(
                                title = "Vibrate before getting off",
                                checked = prefs.alightBuzz,
                                iconPath = WebIcons.Vibrate,
                                iconColor = colors.rose,
                            ) {
                                settings.update(prefs.copy(alightBuzz = it))
                            }
                            GroupDivider()
                            WebSettingsToggle(
                                title = "Journey notification",
                                checked = prefs.tripNotice,
                                iconPath = WebIcons.LockNotice,
                                iconColor = colors.rose,
                                detail = "Show directions on the lock screen.",
                            ) {
                                settings.update(prefs.copy(tripNotice = it))
                            }
                        }
                        if (prefs.needsStepFree) {
                            GroupFootnote(tr("Step-free boarding and paths can’t be guaranteed. Check with the operator."))
                        }
                    }
                }

                item(key = "speed-head", contentType = "section") {
                    Section("Walking speed")
                }
                item(key = "speed-group", contentType = "group") {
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
                                iconColor = colors.navy,
                                detail = "Use my measured pace.",
                            ) {
                                settings.update(prefs.copy(autoSpeed = it))
                            }
                        }
                        SantiagoExpandableFootnote(
                            summary = tr("Walking map credits"),
                            body = "${tr("Walking routes follow paths from ©")} OpenStreetMap ${tr("contributors (ODbL); building entrances also from swisstopo (Amtliches Gebäudeadressverzeichnis).")}",
                        )
                        GroupFootnote(
                            text = tr("Pace stays on this device and is deleted when switched off."),
                            leadingIconPath = WebIcons.Lock,
                            strong = true,
                        )
                    }
                }

                item(key = "modes-head", contentType = "section") {
                    Section("Transport types")
                }
                item(key = "modes-group", contentType = "group") {
                    Group {
                        transportRows.forEachIndexed { index, (mode, title, iconPath) ->
                            if (index > 0) GroupDivider()
                            val checked = mode in prefs.modes
                            val canTurnOff = !checked || prefs.modes.size > 1
                            WebSettingsToggle(
                                title = title,
                                checked = checked,
                                iconPath = iconPath,
                                iconColor = modeTileColor(mode, colors),
                                switchEnabled = canTurnOff,
                            ) { on ->
                                val next = if (on) prefs.modes + mode else prefs.modes - mode
                                if (next.isNotEmpty()) settings.update(prefs.copy(modes = next))
                            }
                        }
                    }
                }

                item(key = "map-head", contentType = "section") {
                    Section("Map and display")
                }
                item(key = "map-group", contentType = "group") {
                    Group {
                        Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp)) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(14.dp),
                            ) {
                                WebGlyph(WebIcons.Moon, colors.navy)
                                Text(
                                    text = tr("Dark mode"),
                                    style = MaterialTheme.typography.bodyLarge,
                                    fontSize = 17.sp,
                                    color = colors.barText,
                                    modifier = Modifier.weight(1f),
                                )
                            }
                            Spacer(Modifier.height(10.dp))
                            SantiagoSegmentedControl(
                                options = listOf(
                                    Triple("system", tr("System"), Icons.Rounded.BrightnessAuto),
                                    Triple("light", tr("Light"), Icons.Rounded.LightMode),
                                    Triple("dark", tr("Dark"), Icons.Rounded.DarkMode),
                                ),
                                selected = settings.theme,
                                onSelect = settings::chooseTheme,
                            )
                        }
                        GroupDivider()
                        WebSettingsToggle(
                            title = "Live vehicles",
                            checked = prefs.liveVehicles,
                            iconPath = WebIcons.LiveVehicles,
                            iconColor = colors.navy,
                            detail = "Show nearby vehicles when zoomed in.",
                        ) {
                            settings.update(prefs.copy(liveVehicles = it))
                        }
                        GroupDivider()
                        WebSettingsToggle(
                            title = "3D stations when tilted",
                            checked = prefs.stations3dMap,
                            iconPath = WebIcons.Stations3d,
                            iconColor = colors.navy,
                            detail = "Train stations as outlines, outside and in, and your walk at its floors. Off: the tilted map shows the route as the flat map does.",
                        ) {
                            settings.update(prefs.copy(stations3dMap = it))
                        }
                        GroupDivider()
                        WebSettingsToggle(
                            title = "3D buildings",
                            checked = prefs.buildings3d,
                            iconPath = WebIcons.Buildings3d,
                            iconColor = colors.navy,
                        ) {
                            settings.update(prefs.copy(buildings3d = it))
                        }
                        GroupDivider()
                        WebSettingsToggle(
                            title = "Rotate with two fingers",
                            checked = prefs.twoFingerTurn,
                            iconPath = WebIcons.TwoFingerTurn,
                            iconColor = colors.navy,
                        ) {
                            settings.update(prefs.copy(twoFingerTurn = it))
                        }
                        GroupDivider()
                        WebSettingsToggle(
                            title = "Experimental alternative settings",
                            checked = prefs.alternativeSettings,
                            iconPath = WebIcons.AlternativeBar,
                            iconColor = colors.navy,
                            detail = "Drag across the bar to preview Satellite, Maps or Settings. Tap the pin to see layers, or hold it and slide up to choose one.",
                        ) {
                            settings.update(prefs.copy(alternativeSettings = it))
                        }
                        GroupDivider()
                        WebSettingsEntry(
                            title = tr("3D terrain"),
                            iconPath = WebIcons.Terrain,
                            iconColor = colors.navy,
                            onClick = { model.openTerrain() },
                        )
                    }
                }

                item(key = "reset-group", contentType = "group") {
                    Column {
                        Spacer(Modifier.height(22.dp))
                        Group {
                            GroupActionButton(
                                label = tr("Reset all settings"),
                                onClick = { reset = true },
                                destructive = true,
                            )
                        }
                        GroupFootnote(tr("Your saved places, journeys and search history stay."))
                    }
                }

                item(key = "about-head", contentType = "section") {
                    Section("About")
                }
                item(key = "about-group", contentType = "group") {
                    Group {
                        WebSettingsEntry(
                            title = tr("Show the introduction again"),
                            iconPath = WebIcons.Play,
                            iconColor = colors.navy,
                            onClick = { model.replayIntroduction() },
                        )
                        GroupDivider()
                        WebSettingsEntry(
                            title = "Santiago",
                            iconPath = WebIcons.Info,
                            iconColor = colors.navy,
                            detail = "Android · ${BuildConfig.VERSION_NAME}",
                            onClick = { model.send(Effect.Browse("https://github.com/justmycode37/Santiago-de-Claude")) },
                        )
                        GroupDivider()
                        WebSettingsEntry(
                            title = tr("Classic map"),
                            iconPath = WebIcons.Stations3d,
                            iconColor = colors.navy,
                            detail = tr("Open the web version included in the app."),
                            onClick = { model.classic() },
                        )
                        GroupDivider()
                        WebSettingsEntry(
                            title = tr("Map credits"),
                            iconPath = WebIcons.MapPin,
                            iconColor = colors.navy,
                            detail = "© swisstopo · © OpenStreetMap · MapLibre",
                            onClick = { model.send(Effect.Browse("https://www.openstreetmap.org/copyright")) },
                        )
                    }
                }
            }
        }
    }

    if (clear || reset) {
        AlertDialog(
            onDismissRequest = { clear = false; reset = false },
            title = { Text(tr(if (clear) "Clear search history?" else "Reset all settings?")) },
            text = { Text(tr("Your saved places and journeys will stay on this device.")) },
            confirmButton = {
                TextButton(onClick = {
                    if (clear) model.library.clear() else settings.reset()
                    clear = false
                    reset = false
                }) {
                    Text(tr(if (clear) "Clear" else "Reset"), color = colors.alert, fontWeight = FontWeight.SemiBold)
                }
            },
            dismissButton = {
                TextButton({ clear = false; reset = false }) {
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
                TextButton(onClick = {
                    model.library.removePlace(record.id)
                    removePlace = null
                }) {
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

@Composable
private fun InlineRolePlaceRow(
    title: String,
    iconPath: String,
    record: SavedPlace?,
    onSetOrChange: () -> Unit,
    onChoose: (() -> Unit)?,
    onRemove: (() -> Unit)?,
) {
    val colors = santiagoColors
    val config = LocalConfiguration.current
    val wrapActions = config.fontScale >= 1.35f || config.screenWidthDp < 340
    val detail = record?.place?.name ?: tr("Not set")
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .then(if (onChoose != null) Modifier.clickable(role = Role.Button, onClick = onChoose) else Modifier)
            .heightIn(min = 60.dp)
            .padding(horizontal = 16.dp, vertical = 10.dp),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            WebGlyph(iconPath, colors.navy)
            Column(Modifier.weight(1f)) {
                Text(
                    text = title,
                    style = MaterialTheme.typography.bodyLarge,
                    fontSize = 17.sp,
                    color = colors.barText,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                Muted(detail, Modifier.padding(top = 2.dp), lines = 1)
            }
            if (!wrapActions) {
                Row(horizontalArrangement = Arrangement.spacedBy(2.dp), verticalAlignment = Alignment.CenterVertically) {
                    SantiagoMiniButton(
                        text = tr(if (record == null) "Set" else "Change"),
                        onClick = onSetOrChange,
                    )
                    if (onRemove != null) {
                        SantiagoMiniButton(text = tr("Remove"), onClick = onRemove)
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
                    text = tr(if (record == null) "Set" else "Change"),
                    onClick = onSetOrChange,
                )
                if (onRemove != null) {
                    SantiagoMiniButton(text = tr("Remove"), onClick = onRemove)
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
    val wrapActions = config.fontScale >= 1.35f || config.screenWidthDp < 350 || record.label.length > 18
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .then(if (!renaming) Modifier.clickable(role = Role.Button, onClick = onChoose) else Modifier)
            .heightIn(min = 60.dp)
            .padding(horizontal = 16.dp, vertical = 10.dp),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            WebGlyph(WebIcons.Star, colors.sun)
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
                        fontSize = 17.sp,
                        color = colors.barText,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    if (detail.isNotBlank()) {
                        Muted(detail, Modifier.padding(top = 2.dp), lines = 1)
                    }
                }
            }
            if (!renaming && !wrapActions) {
                Row(horizontalArrangement = Arrangement.spacedBy(2.dp), verticalAlignment = Alignment.CenterVertically) {
                    SantiagoMiniButton(text = tr("Rename"), onClick = onStartRename)
                    SantiagoMiniButton(text = tr("Remove"), onClick = onRemove)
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
                SantiagoMiniButton(text = tr("Rename"), onClick = onStartRename)
                SantiagoMiniButton(text = tr("Remove"), onClick = onRemove)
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

    val descriptions = remember {
        mapOf(
            "station-3d" to "Explore Swiss station layouts in 3D and follow your journey through the station floor by floor.",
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
    val savedFaresCount by produceState(initialValue = 0, context, fareRevision) {
        value = withContext(Dispatchers.IO) { FareHistoryStore.from(context).list().size }
    }
    val communityLayers = rememberCommunityLayers(context)

    val installed = addonNames.entries.filter { it.key in addons }
    val available = addonNames.entries.filter { it.key !in addons }

    fun updateLayers(transform: (CommunityLayers) -> CommunityLayers) {
        settings.updateCommunityLayers(context, transform)
    }

    Box(
        modifier = modifier
            .fillMaxSize()
            .background(colors.settingsBg)
            .navigationBarsPadding(),
        contentAlignment = Alignment.TopCenter,
    ) {
        Column(
            modifier = Modifier
                .widthIn(max = 632.dp)
                .fillMaxSize(),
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
                modifier = Modifier
                    .weight(1f)
                    .testTag("addons-list"),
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
                                        expandedAbout = if (id in expandedAbout) expandedAbout - id else expandedAbout + id
                                    },
                                    onPrimaryAction = { settings.addon(id, !enabled) },
                                    onRemove = { confirmRemove = id to name },
                                    onOpen = {
                                        if (model.stack.any { it == Panel.Intro }) settings.completeIntro()
                                        model.stack.removeAll { it == Panel.Intro || it == Panel.Menu || it == Panel.Addons || it == Panel.Settings }
                                        model.push(Panel.Addon(id))
                                    },
                                    inlinePrefs = if (enabled) {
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
                                        expandedAbout = if (id in expandedAbout) expandedAbout - id else expandedAbout + id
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
                TextButton(onClick = {
                    settings.addon(id, null)
                    confirmRemove = null
                }) {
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
                TextButton(onClick = {
                    confirmClearFares = false
                    scope.launch(Dispatchers.IO) { FareHistoryStore.from(context).clear() }
                }) {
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
                    val countNote = if (savedFaresCount > 0) {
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
                ) { settings.update(prefs.copy(lowVision = it)) }
                GroupDivider()
                WebSettingsToggle(
                    title = "Free food",
                    checked = prefs.freeFood,
                    iconPath = WebIcons.Food,
                    iconColor = colors.sun,
                ) { settings.update(prefs.copy(freeFood = it)) }
                GroupDivider()
                WebSettingsToggle(
                    title = "Women’s groups",
                    checked = prefs.women,
                    iconPath = WebIcons.Women,
                    iconColor = colors.rose,
                ) { settings.update(prefs.copy(women = it)) }
                GroupDivider()
                WebSettingsToggle(
                    title = "Adaptive sport",
                    checked = prefs.adaptiveSport,
                    iconPath = WebIcons.AdaptiveSport,
                    iconColor = colors.navy,
                    detail = "Sport for disabled people",
                ) { settings.update(prefs.copy(adaptiveSport = it)) }
                Text(
                    text = tr("You see events matching any option you turn on, and language courses with “New to Switzerland”. With all off, you see every event."),
                    style = MaterialTheme.typography.bodySmall,
                    color = colors.barSecondary,
                    modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp),
                )
            }
        }

        "places" -> {
            val placeGroups = remember { PlaceCatalog.groups.filter { it.key != "events" } }
            val shownCount = placeGroups.count { it.key in communityLayers.on }
            val chevAngle by animateFloatAsState(
                targetValue = if (layersExpanded) 90f else 0f,
                animationSpec = SantiagoMotion.springTween(240, reduced),
                label = "layersChev",
            )
            Column(Modifier.fillMaxWidth().padding(top = 6.dp)) {
                GroupDivider(insetWithIcon = false)
                WebSettingsEntry(
                    title = tr("Map layers"),
                    iconPath = WebIcons.MapPin,
                    iconColor = colors.rose,
                    onClick = onToggleLayersExpanded,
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
                            modifier = Modifier.size(18.dp).rotate(chevAngle),
                        )
                    },
                )
                SantiagoSectionVisibility(layersExpanded) {
                    Column {
                        GroupDivider(insetWithIcon = false)
                        val anyHidden = placeGroups.any { it.key !in communityLayers.on }
                        Row(
                            Modifier
                                .fillMaxWidth()
                                .padding(start = 16.dp, end = 8.dp, top = 6.dp, bottom = 2.dp),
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
                                modifier = Modifier
                                    .fillMaxWidth()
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
    val rowBg by animateColorAsState(
        targetValue = if (pressed) colors.settingsFill else Color.Transparent,
        animationSpec = SantiagoMotion.easeTween(120, reduced),
        label = "addonTopBg",
    )
    val chevAngle by animateFloatAsState(
        targetValue = if (aboutOpen) 90f else 0f,
        animationSpec = SantiagoMotion.springTween(220, reduced),
        label = "addonAboutChev",
    )

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .animateContentSize(animationSpec = SantiagoMotion.sizeSpring(reduced))
            .padding(vertical = 4.dp),
    ) {
        val topModifier = if (installed) {
            Modifier
                .fillMaxWidth()
                .background(rowBg)
                .toggleable(
                    value = enabled,
                    role = Role.Switch,
                    interactionSource = interaction,
                    indication = null,
                    onValueChange = { onPrimaryAction() },
                )
        } else {
            Modifier
                .fillMaxWidth()
                .background(rowBg)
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
                if (description.isNotBlank()) {
                    Muted(tr(description), Modifier.padding(top = 2.dp), lines = if (aboutOpen) 1 else 2)
                }
            }
            if (installed) {
                SantiagoSwitch(
                    checked = enabled,
                    onCheckedChange = null,
                    pressed = pressed,
                )
            } else {
                val getAlpha by animateFloatAsState(
                    targetValue = if (pressed) 0.65f else 1f,
                    animationSpec = SantiagoMotion.easeTween(120, reduced),
                    label = "getAlpha",
                )
                Box(
                    modifier = Modifier
                        .widthIn(min = 72.dp)
                        .heightIn(min = 32.dp)
                        .clip(RoundedCornerShape(16.dp))
                        .background(colors.settingsFill)
                        .alpha(getAlpha)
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

        Row(
            modifier = Modifier
                .fillMaxWidth()
                .clickable(role = Role.Button, onClick = onToggleAbout)
                .heightIn(min = 44.dp)
                .padding(start = 62.dp, end = 16.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Icon(
                imageVector = Icons.AutoMirrored.Rounded.KeyboardArrowRight,
                contentDescription = null,
                modifier = Modifier.size(16.dp).rotate(chevAngle),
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
            enter = if (reduced) fadeIn(tween(150)) else expandVertically(SantiagoMotion.sizeSpring(false)) + fadeIn(tween(160)),
            exit = if (reduced) fadeOut(tween(120)) else shrinkVertically(SantiagoMotion.sizeSpring(false)) + fadeOut(tween(120)),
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
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(start = 52.dp, end = 16.dp, bottom = 6.dp),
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
                        colors = ButtonDefaults.filledTonalButtonColors(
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
