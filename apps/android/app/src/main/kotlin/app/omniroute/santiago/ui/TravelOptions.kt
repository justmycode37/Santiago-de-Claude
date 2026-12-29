package app.omniroute.santiago.ui

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.*
import app.omniroute.santiago.stations.trf
import app.omniroute.santiago.storage.*
import kotlin.math.abs

/** Stroked 24×24 wheelchair glyph matching `apps/web/src/map-layers.ts` (`wheelchair`). */
private const val WHEELCHAIR_ICON_PATH =
    "M8.4 4.5a1.6 1.6 0 1 0 3.2 0a1.6 1.6 0 1 0-3.2 0M10 8v6h5.5l2.5 5M10 10.8h4.5M7.3 12.2a5 5 0 1 0 5.9 7"

@Composable
internal fun coverageText(coverage: TimetableWindow): String =
    when {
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

private val optionSpeedPresets: List<Pair<String, Double>> =
    listOf(
        "Slow" to paces[0],
        "Relaxed" to paces[1],
        "Normal" to paces[2],
        "Brisk" to paces[3],
        "Fast" to paces[4],
    )

private val optionModeTitles =
    linkedMapOf(
        "train" to ("Train" to WebIcons.Train),
        "tram" to ("Tram" to WebIcons.Tram),
        "bus" to ("Bus" to WebIcons.Bus),
        "ship" to ("Boat" to WebIcons.Boat),
        "cableway" to ("Cableway" to WebIcons.Cableway),
    )

private fun nearestOptionPaceIndex(kmh: Double): Int = paces.indices.minByOrNull { abs(paces[it] - kmh) } ?: 2

private fun optionModeColor(mode: String, colors: SantiagoColors): Color =
    when (mode) {
        "train",
        "cableway" -> colors.rose
        "tram" -> colors.tang
        "ship" -> colors.sun
        else -> colors.navy
    }

@Composable
internal fun OptionsScreen(model: Planner, modifier: Modifier = Modifier) {
    val colors = santiagoColors
    var draft by remember { mutableStateOf(model.routePreferences) }
    val original = model.routePreferences
    var save by remember { mutableStateOf(false) }
    val select = nearestOptionPaceIndex(draft.walkKmh)
    val maxWalkDetail = "${draft.maxWalkMin} min"
    val extraChangeDetail = "${draft.extraChangeMin} min"
    val hasSupersededStairOptions = draft.wheelchair || (draft.stepFree && (draft.fewerStairs || draft.noEscalators))

    Box(
        modifier = modifier.fillMaxSize().background(colors.settingsBg).navigationBarsPadding(),
        contentAlignment = Alignment.TopCenter,
    ) {
        Column(
            modifier = Modifier.widthIn(max = 632.dp).fillMaxSize(),
        ) {
            SantiagoPageHeader(
                title = tr("Travel options"),
                onBack = { model.back() },
            ) {
                TextButton(
                    onClick = {
                        draft =
                            draft.copy(
                                walkKmh = 4.7,
                                wheelchair = false,
                                stepFree = false,
                                noEscalators = false,
                                fewerStairs = false,
                                autoSpeed = false,
                                lessWalking = false,
                                fewerChanges = false,
                                lessOutside = false,
                                ignoreHills = false,
                                avoidHills = false,
                                flatterChanges = true,
                                extraChangeMin = 0,
                                maxWalkMin = 20,
                                modes = transportModes.keys,
                            )
                    },
                    modifier = Modifier.widthIn(min = 44.dp).heightIn(min = 44.dp).testTag("travel-options-reset"),
                ) {
                    Text(tr("Reset"), color = colors.accentInk, fontWeight = FontWeight.SemiBold)
                }
            }
            Column(
                modifier = Modifier.weight(1f).verticalScroll(rememberScrollState()).testTag("travel-options-scroll"),
            ) {
                Section("For this trip")
                Group {
                    WebSettingsToggle(title = "Less walking", checked = draft.lessWalking, iconPath = WebIcons.Walk) {
                        draft = draft.copy(lessWalking = it)
                    }
                    GroupDivider()
                    WebSettingsToggle(
                        title = "Flatter routes",
                        checked = draft.avoidHills,
                        iconPath = WebIcons.Hills,
                        iconColor = colors.tang,
                        modifier = Modifier.testTag("travel-options-avoid-hills"),
                    ) {
                        draft = draft.copy(avoidHills = it, ignoreHills = if (it) false else draft.ignoreHills)
                    }
                    GroupDivider()
                    WebSettingsToggle(
                        title = "Fewer changes",
                        checked = draft.fewerChanges,
                        iconPath = WebIcons.Train,
                    ) {
                        draft = draft.copy(fewerChanges = it)
                    }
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
                if (draft != draft.withPriorities(model.settings.prefs) || save) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Checkbox(checked = save, onCheckedChange = { save = it })
                        Text(tr("Use as defaults"), color = colors.barText)
                    }
                }
                Section("Transport")
                Group {
                    optionModeTitles.entries.forEachIndexed { index, (mode, labels) ->
                        if (index > 0) GroupDivider()
                        val checked = mode in draft.modes
                        val canTurnOff = !checked || draft.modes.size > 1
                        WebSettingsToggle(
                            title = labels.first,
                            checked = checked,
                            iconPath = labels.second,
                            iconColor = optionModeColor(mode, colors),
                            switchEnabled = canTurnOff,
                            modifier = Modifier.testTag("travel-options-mode-$mode"),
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
                        detail = maxWalkDetail,
                        stackEndWhenTight = true,
                        end = {
                            SantiagoStepper(
                                value = draft.maxWalkMin,
                                min = 5,
                                max = 60,
                                step = 5,
                                decreaseLabel = "Shorter maximum walk",
                                increaseLabel = "Longer maximum walk",
                                valueLabel = maxWalkDetail,
                                onChange = { draft = draft.copy(maxWalkMin = it) },
                                modifier = Modifier.testTag("travel-options-max-walk-stepper"),
                            )
                        },
                    )
                    GroupDivider()
                    WebSettingsEntry(
                        title = tr("Extra change time"),
                        iconPath = WebIcons.Clock,
                        iconColor = colors.tang,
                        detail = extraChangeDetail,
                        stackEndWhenTight = true,
                        end = {
                            SantiagoStepper(
                                value = draft.extraChangeMin,
                                min = 0,
                                max = 15,
                                step = 1,
                                decreaseLabel = "Less extra change time",
                                increaseLabel = "More extra change time",
                                valueLabel = extraChangeDetail,
                                onChange = { draft = draft.copy(extraChangeMin = it) },
                                modifier = Modifier.testTag("travel-options-extra-change-stepper"),
                            )
                        },
                    )
                }
                Section("Accessibility")
                Group {
                    WebSettingsToggle(
                        title = "Wheelchair",
                        checked = draft.wheelchair,
                        iconPath = WHEELCHAIR_ICON_PATH,
                        iconColor = colors.navy,
                        detail = "Use step-free paths and accessible boarding.",
                        modifier = Modifier.testTag("travel-options-wheelchair"),
                    ) {
                        draft = draft.copy(wheelchair = it)
                    }
                    SantiagoSectionVisibility(visible = !draft.wheelchair) {
                        Column {
                            GroupDivider()
                            WebSettingsToggle(
                                title = "Step-free",
                                checked = draft.stepFree,
                                iconPath = WebIcons.Stairs,
                                iconColor = colors.navy,
                                detail = "Avoid stairs and escalators.",
                                modifier = Modifier.testTag("travel-options-step-free"),
                            ) {
                                draft = draft.copy(stepFree = it)
                            }
                        }
                    }
                    SantiagoSectionVisibility(visible = !draft.needsStepFree) {
                        Column {
                            GroupDivider()
                            WebSettingsToggle(
                                title = "Fewer stairs",
                                checked = draft.fewerStairs,
                                iconPath = WebIcons.Stairs,
                                iconColor = colors.navy,
                                modifier = Modifier.testTag("travel-options-fewer-stairs"),
                            ) {
                                draft = draft.copy(fewerStairs = it)
                            }
                            GroupDivider()
                            WebSettingsToggle(
                                title = "No escalators",
                                checked = draft.noEscalators,
                                iconPath = WebIcons.Stairs,
                                iconColor = colors.navy,
                                modifier = Modifier.testTag("travel-options-no-escalators"),
                            ) {
                                draft = draft.copy(noEscalators = it)
                            }
                        }
                    }

                    GroupDivider()
                    WebSettingsToggle(
                        title = "Ignore hills",
                        checked = draft.ignoreHills,
                        iconPath = WebIcons.Hills,
                        iconColor = colors.tang,
                        modifier = Modifier.testTag("travel-options-ignore-hills"),
                    ) {
                        draft = draft.copy(ignoreHills = it, avoidHills = if (it) false else draft.avoidHills)
                    }
                    SantiagoSectionVisibility(visible = !draft.avoidHills && !draft.ignoreHills) {
                        Column {
                            GroupDivider()
                            WebSettingsToggle(
                                title = "Flatter changes",
                                checked = draft.flatterChanges,
                                iconPath = WebIcons.Hills,
                                iconColor = colors.tang,
                                modifier = Modifier.testTag("travel-options-flatter-changes"),
                            ) {
                                draft = draft.copy(flatterChanges = it)
                            }
                        }
                    }
                }
                if (hasSupersededStairOptions) {
                    GroupFootnote(
                        text =
                            tr(
                                "Includes step-free paths without stairs or escalators. Your other stair choices stay saved.",
                            ),
                        modifier =
                            Modifier.semantics { liveRegion = LiveRegionMode.Polite }
                                .testTag("travel-options-superseded-note"),
                    )
                }
                if (draft.needsStepFree) {
                    GroupFootnote(
                        text = tr("Step-free boarding and paths can’t be guaranteed. Check with the operator."),
                        modifier = Modifier.testTag("travel-options-step-free-disclaimer"),
                    )
                }
                Spacer(Modifier.height(16.dp))
            }
            Surface(color = colors.settingsCard, shadowElevation = 3.dp) {
                Column(Modifier.fillMaxWidth()) {
                    HorizontalDivider(thickness = 0.5.dp, color = colors.hair)
                    Button(
                        onClick = { model.applyTravelPreferences(draft, save) },
                        shape = RoundedCornerShape(14.dp),
                        colors =
                            ButtonDefaults.buttonColors(
                                containerColor = colors.userBlue,
                                contentColor = Color.White,
                            ),
                        modifier =
                            Modifier.fillMaxWidth()
                                .padding(horizontal = 16.dp, vertical = 10.dp)
                                .heightIn(min = 48.dp)
                                .testTag("travel-options-apply"),
                    ) {
                        Text(
                            text =
                                tr(
                                    if (model.destination != null && !model.editingGuidance && draft != original) {
                                        "Show journey"
                                    } else {
                                        "Done"
                                    },
                                ),
                            fontSize = 16.sp,
                            fontWeight = FontWeight.SemiBold,
                        )
                    }
                }
            }
        }
    }
}
