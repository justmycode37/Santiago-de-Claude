package app.omniroute.santiago.ui

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.*
import app.omniroute.santiago.stations.trf
import app.omniroute.santiago.storage.*

@Composable
internal fun coverageText(coverage: TimetableWindow): String = when {
    coverage.first != null && coverage.last != null ->
        trf("The timetable covers trips from {1} to {2}.", coverage.first, coverage.last)
    coverage.last != null -> trf("The timetable ends on {1}.", coverage.last)
    coverage.first != null -> trf("The timetable starts on {1}.", coverage.first)
    else -> ""
}

@Composable
internal fun TimeScreen(model: Planner, modifier: Modifier = Modifier) {
    TripTimeSheet(model = model, modifier = modifier)
}

private val optionSpeedPresets: List<Pair<String, Double>> = listOf(
    "Slow" to paces[0],
    "Relaxed" to paces[1],
    "Normal" to paces[2],
    "Brisk" to paces[3],
    "Fast" to paces[4],
)

private val optionModeTitles = linkedMapOf(
    "train" to ("Train" to WebIcons.Train),
    "tram" to ("Tram" to WebIcons.Tram),
    "bus" to ("Bus" to WebIcons.Bus),
    "ship" to ("Boat" to WebIcons.Boat),
    "cableway" to ("Cableway" to WebIcons.Cableway),
)

private fun optionModeColor(mode: String, colors: SantiagoColors): Color = when (mode) {
    "train", "cableway" -> colors.rose
    "tram" -> colors.tang
    "ship" -> colors.sun
    else -> colors.navy
}

@Composable
internal fun OptionsScreen(model: Planner, modifier: Modifier = Modifier) {
    val settings = model.settings
    val colors = santiagoColors
    var draft by remember { mutableStateOf(settings.prefs) }
    val original = settings.prefs
    val select = paces.indexOf(draft.walkKmh).let { if (it < 0) 2 else it }

    Box(
        modifier = modifier
            .fillMaxSize()
            .background(colors.settingsBg),
        contentAlignment = Alignment.TopCenter,
    ) {
        Column(
            modifier = Modifier
                .widthIn(max = 632.dp)
                .fillMaxSize(),
        ) {
            SantiagoPageHeader(
                title = tr("Travel options"),
                onBack = { model.back() },
            ) {
                TextButton(onClick = {
                    draft = draft.copy(
                        walkKmh = 4.7,
                        wheelchair = false,
                        stepFree = false,
                        noEscalators = false,
                        fewerStairs = false,
                        autoSpeed = false,
                        lessOutside = false,
                        ignoreHills = false,
                        avoidHills = false,
                        flatterChanges = true,
                        extraChangeMin = 0,
                        maxWalkMin = 20,
                        modes = transportModes.keys,
                    )
                }) {
                    Text(tr("Reset"), color = colors.accentInk, fontWeight = FontWeight.SemiBold)
                }
            }
            Column(Modifier.weight(1f).verticalScroll(rememberScrollState())) {
                Section("Transport")
                Group {
                    optionModeTitles.entries.forEachIndexed { index, (mode, labels) ->
                        if (index > 0) GroupDivider()
                        val checked = mode in draft.modes
                        WebSettingsToggle(
                            title = labels.first,
                            checked = checked,
                            iconPath = labels.second,
                            iconColor = optionModeColor(mode, colors),
                        ) { check ->
                            val next = if (check) draft.modes + mode else draft.modes - mode
                            if (next.isEmpty()) model.tell("Choose at least one mode of transport")
                            else draft = draft.copy(modes = next)
                        }
                    }
                }
                Section("Walking and changes")
                Group {
                    SantiagoSpeedSlider(
                        presets = optionSpeedPresets,
                        selectedIndex = select,
                        onSelectIndex = { draft = draft.copy(walkKmh = paces[it], autoSpeed = false) },
                    )
                    GroupDivider(insetWithIcon = false)
                    WebSettingsToggle(
                        title = "Learn my walking speed",
                        checked = draft.autoSpeed,
                        iconPath = WebIcons.AutoSpeed,
                        iconColor = colors.navy,
                        detail = "Adjust from walks during navigation.",
                    ) {
                        draft = draft.copy(autoSpeed = it)
                    }
                    GroupDivider()
                    WebSettingsEntry(
                        title = tr("Maximum walk"),
                        iconPath = WebIcons.Walk,
                        iconColor = colors.sun,
                        detail = "${draft.maxWalkMin} min",
                        end = {
                            SantiagoStepper(
                                value = draft.maxWalkMin,
                                min = 5,
                                max = 60,
                                step = 5,
                                decreaseLabel = "Shorter maximum walk",
                                increaseLabel = "Longer maximum walk",
                                onChange = { draft = draft.copy(maxWalkMin = it) },
                            )
                        },
                    )
                    GroupDivider()
                    WebSettingsEntry(
                        title = tr("Extra time to change"),
                        iconPath = WebIcons.Clock,
                        iconColor = colors.tang,
                        detail = "+${draft.extraChangeMin} min",
                        end = {
                            SantiagoStepper(
                                value = draft.extraChangeMin,
                                min = 0,
                                max = 15,
                                step = 1,
                                decreaseLabel = "Less extra change time",
                                increaseLabel = "More extra change time",
                                onChange = { draft = draft.copy(extraChangeMin = it) },
                            )
                        },
                    )
                    GroupDivider()
                    WebSettingsToggle(
                        title = "Less outside",
                        checked = draft.lessOutside,
                        iconPath = WebIcons.LessOutside,
                        iconColor = colors.navy,
                        detail = "Prefer journeys with less time in the open.",
                    ) {
                        draft = draft.copy(lessOutside = it)
                    }
                }
                Section("Accessibility")
                Group {
                    SettingsToggle(
                        title = "Wheelchair",
                        enabled = draft.wheelchair,
                        detail = "Use step-free paths and accessible boarding.",
                        icon = Icons.Rounded.Accessible,
                        iconColor = colors.navy,
                    ) {
                        draft = draft.copy(wheelchair = it)
                    }
                    if (!draft.wheelchair) {
                        GroupDivider()
                        WebSettingsToggle(
                            title = "Step-free",
                            checked = draft.stepFree,
                            iconPath = WebIcons.Stairs,
                            iconColor = colors.navy,
                            detail = "Avoid stairs and escalators.",
                        ) { draft = draft.copy(stepFree = it) }
                    }
                    if (!draft.needsStepFree) {
                        GroupDivider()
                        WebSettingsToggle(
                            title = "Fewer stairs",
                            checked = draft.fewerStairs,
                            iconPath = WebIcons.Stairs,
                            iconColor = colors.navy,
                        ) { draft = draft.copy(fewerStairs = it) }
                        GroupDivider()
                        WebSettingsToggle(
                            title = "No escalators",
                            checked = draft.noEscalators,
                            iconPath = WebIcons.Stairs,
                            iconColor = colors.navy,
                        ) { draft = draft.copy(noEscalators = it) }
                    }
                    GroupDivider()
                    WebSettingsToggle(
                        title = "Avoid hills",
                        checked = draft.avoidHills,
                        iconPath = WebIcons.Hills,
                        iconColor = colors.tang,
                    ) { draft = draft.copy(avoidHills = it, ignoreHills = false) }
                    GroupDivider()
                    WebSettingsToggle(
                        title = "Ignore hills",
                        checked = draft.ignoreHills,
                        iconPath = WebIcons.Hills,
                        iconColor = colors.tang,
                    ) { draft = draft.copy(ignoreHills = it, avoidHills = false) }
                    if (!draft.avoidHills && !draft.ignoreHills) {
                        GroupDivider()
                        WebSettingsToggle(
                            title = "Flatter changes",
                            checked = draft.flatterChanges,
                            iconPath = WebIcons.Hills,
                            iconColor = colors.tang,
                        ) { draft = draft.copy(flatterChanges = it) }
                    }
                }
                Spacer(Modifier.height(16.dp))
            }
            Surface(color = colors.settingsCard, shadowElevation = 3.dp) {
                Button(
                    onClick = { model.applyTravelPreferences(draft) },
                    colors = ButtonDefaults.buttonColors(
                        containerColor = colors.userBlue,
                        contentColor = Color.White,
                    ),
                    modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 9.dp),
                ) {
                    Text(tr(if (model.destination != null && !model.editingGuidance && draft != original) "Show journey" else "Done"))
                }
            }
        }
    }
}
