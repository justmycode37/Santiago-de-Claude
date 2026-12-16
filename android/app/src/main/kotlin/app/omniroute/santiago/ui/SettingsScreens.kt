package app.omniroute.santiago.ui

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.*
import app.omniroute.santiago.storage.*
import app.omniroute.santiago.intro.replayIntroduction
import java.util.Locale

private fun languageName(code: String): String {
    val locale = Locale.forLanguageTag(code)
    return locale.getDisplayName(locale).replaceFirstChar { it.titlecase(locale) }
}

@Composable
internal fun SettingsScreen(model: Planner, modifier: Modifier = Modifier) {
    val settings = model.settings
    val prefs = settings.prefs
    var reset by remember { mutableStateOf(false) }
    var clear by remember { mutableStateOf(false) }
    Column(modifier) {
        TopBar(tr("Settings"), { model.back() })
        Column(Modifier.verticalScroll(rememberScrollState()).padding(bottom = 24.dp)) {
            Group {
                Entry(tr("Language"), Icons.Rounded.Translate, languageName(settings.language),
                    { model.push(Panel.Language) })
                Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 14.dp),
                    horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    for ((theme, name) in listOf("system" to "System", "light" to "Light", "dark" to "Dark"))
                        FilterChip(settings.theme == theme, { settings.chooseTheme(theme) },
                            label = { Text(tr(name)) }, leadingIcon = {
                                Icon(when (theme) {
                                    "dark" -> Icons.Rounded.DarkMode
                                    "light" -> Icons.Rounded.LightMode
                                    else -> Icons.Rounded.BrightnessAuto
                                }, null, Modifier.size(17.dp))
                            })
                }
                Entry(tr("Walking and accessibility"), Icons.Rounded.Tune, "${prefs.walkKmh} km/h · ${prefs.maxWalkMin} min",
                    { model.push(Panel.Options) })
                Entry(tr("Saved places"), Icons.Rounded.Star, onClick = { model.push(Panel.Saved) })
                Entry(tr("Add-ons"), Icons.Rounded.Extension, onClick = { model.push(Panel.Addons) })
            }
            Group {
                app.omniroute.santiago.fares.HalfFareSetting()
                Toggle("New to Switzerland", prefs.newcomer, icon = Icons.Rounded.Explore) {
                    settings.update(prefs.copy(newcomer = it))
                }
            }
            Section("Map")
            Group {
                Toggle("Live vehicles", prefs.liveVehicles, "Show trains, buses and trams moving on the map.") {
                    settings.update(prefs.copy(liveVehicles = it))
                }
                Toggle("3D buildings", prefs.buildings3d) { settings.update(prefs.copy(buildings3d = it)) }
                Toggle("Rotate with two fingers", prefs.twoFingerTurn) { settings.update(prefs.copy(twoFingerTurn = it)) }
                Toggle("Compact controls", prefs.alternativeSettings, "Keep more of the map visible.") {
                    settings.update(prefs.copy(alternativeSettings = it))
                }
                if (settings.addons["station-3d"] == true) {
                    Toggle("3D stations on the map", prefs.stations3dMap) { settings.update(prefs.copy(stations3dMap = it)) }
                    Toggle("First-person walk-through", prefs.firstPerson,
                        "In the 3D station view, a button to walk the way at eye height.") {
                        settings.update(prefs.copy(firstPerson = it))
                    }
                }
            }
            Section("Navigation")
            Group {
                Toggle("Journey notification", prefs.tripNotice, "Show directions on the lock screen.") {
                    settings.update(prefs.copy(tripNotice = it))
                }
                Toggle("Vibrate before getting off", prefs.alightBuzz) { settings.update(prefs.copy(alightBuzz = it)) }
            }
            Section("Privacy")
            Group {
                Toggle("Search history", prefs.searchHistory, "Save recent places and journeys on this device.") {
                    settings.update(prefs.copy(searchHistory = it))
                }
                if (model.library.recents.isNotEmpty())
                    Entry(tr("Clear search history"), Icons.Rounded.History, onClick = { clear = true })
                if (settings.addons["fares"] == true) {
                    Toggle("Trip history", prefs.fareTracking, "Save rides you confirm on this device for fare suggestions.") {
                        settings.update(prefs.copy(fareTracking = it))
                    }
                }
                Entry(tr("Reset all settings"), Icons.Rounded.RestartAlt, onClick = { reset = true })
            }
            if (settings.addons["ski"] == true || settings.addons["mtb"] == true) {
                Section("Add-ons")
                Group {
                    if (settings.addons["ski"] == true) app.omniroute.santiago.sports.SportsSpeedSettings(false)
                    if (settings.addons["mtb"] == true) app.omniroute.santiago.sports.SportsSpeedSettings(true)
                }
            }
            Section("About")
            Group {
                Entry(tr("Show the introduction again"), Icons.Rounded.PlayCircle, onClick = { model.replayIntroduction() })
                Entry("Santiago", Icons.Rounded.Info, "Android · ${BuildConfig.VERSION_NAME}",
                    { model.send(Effect.Browse("https://github.com/justmycode37/Santiago-de-Claude")) })
                Entry(tr("Classic map"), Icons.Rounded.Layers, tr("Open the web version included in the app."),
                    { model.classic() })
                Entry(tr("Map credits"), Icons.Rounded.Map, "© swisstopo · © OpenStreetMap · MapLibre",
                    { model.send(Effect.Browse("https://www.openstreetmap.org/copyright")) })
            }
        }
    }
    if (clear || reset) {
        AlertDialog(onDismissRequest = { clear = false; reset = false },
            title = { Text(tr(if (clear) "Clear search history?" else "Reset all settings?")) },
            text = { Text(tr("Your saved places and journeys will stay on this device.")) },
            confirmButton = {
                TextButton(onClick = {
                    if (clear) model.library.clear() else settings.reset()
                    clear = false
                    reset = false
                }) { Text(tr(if (clear) "Clear" else "Reset")) }
            }, dismissButton = { TextButton({ clear = false; reset = false }) { Text(tr("Cancel")) } })
    }
}

@Composable
internal fun AddonsScreen(model: Planner, modifier: Modifier = Modifier) {
    val settings = model.settings
    val addons = settings.addons
    val descriptions = mapOf(
        "station-3d" to "Explore platforms and find a step-free way to change trains.",
        "ar" to "Scan stop signs and check your vehicle with the camera.",
        "events" to "Find community events near you.",
        "places" to "See drinking water, toilets, health services and more.",
        "fares" to "Compare fares based on the trips you choose to save.",
        "hiking" to "Explore walking trails, elevation profiles and GPX files.",
        "ski" to "Browse ski runs and lifts and plan a route.",
        "mtb" to "Explore bike trails and find a route through a park.",
    )
    Column(modifier.fillMaxSize()) {
        TopBar(tr("Add-ons"), { model.back() }) {
            if (addons.count { it.value } != addonNames.size) {
                TextButton({ addonNames.keys.forEach { settings.addon(it, true) } }) { Text(tr("Enable all")) }
            }
        }
        Column(Modifier.verticalScroll(rememberScrollState()).padding(bottom = 24.dp)) {
            for ((id, name) in addonNames) {
                val enabled = addons[id] == true
                Spacer(Modifier.height(8.dp))
                Group {
                    Toggle(name, enabled, descriptions[id].orEmpty(), addonIcon(id)) { settings.addon(id, it) }
                    if (id in addons) {
                        Row(Modifier.fillMaxWidth().padding(start = 10.dp, end = 8.dp),
                            verticalAlignment = Alignment.CenterVertically) {
                            TextButton({ settings.addon(id, null) }) { Text(tr("Remove")) }
                            Spacer(Modifier.weight(1f))
                            if (enabled) FilledTonalButton(onClick = {
                                if (model.stack.any { it == Panel.Intro }) settings.completeIntro()
                                model.stack.removeAll { it == Panel.Intro || it == Panel.Menu || it == Panel.Addons || it == Panel.Settings }
                                model.push(Panel.Addon(id))
                            }) { Text(tr("Open")) }
                        }
                    }
                }
            }
        }
    }
}
