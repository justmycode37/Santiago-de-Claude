package app.omniroute.santiago.ui

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.*
import app.omniroute.santiago.storage.*
import app.omniroute.santiago.tracking.FollowState
import kotlin.math.abs

@Composable
private fun EndField(placeholder: String, value: String?, start: Boolean, modifier: Modifier,
                     trailing: @Composable () -> Unit, choose: () -> Unit) {
    val colors = MaterialTheme.colorScheme
    Row(modifier.heightIn(min = 47.dp).clickable(role = Role.Button, onClick = choose)
        .padding(start = 12.dp), verticalAlignment = Alignment.CenterVertically) {
        Box(Modifier.size(23.dp), contentAlignment = Alignment.Center) {
            if (start) {
                Box(Modifier.size(14.dp).border(3.dp, colors.primary, CircleShape))
            } else Icon(Icons.Rounded.LocationOn, null, Modifier.size(23.dp), tint = colors.error)
        }
        Spacer(Modifier.width(11.dp))
        Text(value ?: tr(placeholder), Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis,
            fontSize = 16.sp, color = if (value.isNullOrBlank()) colors.onSurfaceVariant else colors.onSurface,
            fontWeight = if (value == null) FontWeight.Normal else FontWeight.SemiBold)
        trailing()
    }
}

@Composable
internal fun PlannerBar(model: Planner, modifier: Modifier = Modifier) {
    val start = model.onboard?.let { model.onLine.ifEmpty { tr("On board") } } ?: model.origin?.displayName()
    val end = model.destination?.displayName()
    val colors = MaterialTheme.colorScheme
    val compact = model.settings.prefs.alternativeSettings && start == null && end == null
    Surface(modifier, shape = RoundedCornerShape(24.dp), shadowElevation = 6.dp) {
        Column {
            if (compact) {
                Row(Modifier.fillMaxWidth().heightIn(min = 54.dp), verticalAlignment = Alignment.CenterVertically) {
                    ActionIcon(Icons.Rounded.Menu, "Menu") { model.push(Panel.Menu) }
                    Row(Modifier.weight(1f).clickable { model.search(false) }.heightIn(min = 52.dp),
                        verticalAlignment = Alignment.CenterVertically) {
                        Icon(Icons.Rounded.Search, null, tint = colors.primary)
                        Spacer(Modifier.width(10.dp))
                        Text(tr("Search places"), color = colors.onSurfaceVariant)
                    }
                    ActionIcon(Icons.Rounded.TripOrigin, "Starting point") { model.search(true) }
                }
            } else {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        EndField("Your location", start, true, Modifier.fillMaxWidth(), {
                            if (start != null) ActionIcon(Icons.Rounded.Close, "Clear starting point") {
                                model.onboard = null
                                model.origin = null
                                if (model.destination != null) model.locate(Locate.Start)
                            }
                        }) { model.search(true) }
                        HorizontalDivider(Modifier.padding(start = 46.dp), color = colors.outlineVariant)
                        EndField("Search places", end, false, Modifier.fillMaxWidth(), {
                            if (end != null) ActionIcon(Icons.Rounded.Close, "Clear destination") {
                                model.home()
                                model.destination = null
                            } else Icon(Icons.Rounded.Search, null, Modifier.padding(end = 12.dp), tint = colors.primary)
                        }) { model.search(false) }
                    }
                    Column(Modifier.padding(end = 1.dp)) {
                        ActionIcon(Icons.Rounded.Menu, "Menu") { model.push(Panel.Menu) }
                        if (end != null) ActionIcon(Icons.Rounded.SwapVert, "Swap start and destination") { model.swap() }
                        else ActionIcon(Icons.Rounded.Tune, "Travel options") { model.push(Panel.Options) }
                    }
                }
            }
            if (!compact && (start != null || end != null || model.time != null)) {
                HorizontalDivider(color = colors.outlineVariant)
                Row(Modifier.padding(horizontal = 7.dp).fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    val time = model.time
                    TextButton(onClick = { model.push(Panel.Time) }, modifier = Modifier.weight(1f),
                        enabled = model.onboard == null, contentPadding = PaddingValues(horizontal = 8.dp)) {
                        Icon(Icons.Rounded.Schedule, null, Modifier.size(18.dp))
                        Spacer(Modifier.width(6.dp))
                        Text(if (time == null) tr("Now") else tr(if (model.arriveBy) "Arrive by" else "Depart at") +
                            " " + formatted(time, "EEE HH:mm"), maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                    TextButton(onClick = { model.push(Panel.Options) }, contentPadding = PaddingValues(horizontal = 10.dp)) {
                        Icon(Icons.Rounded.Tune, null, Modifier.size(18.dp))
                        Spacer(Modifier.width(6.dp))
                        Text(tr("Options"))
                    }
                    if (end != null && model.panel == null) FilledTonalIconButton({ model.route() }) {
                        Icon(Icons.Rounded.Directions, tr("Show journey"))
                    }
                }
            }
        }
    }
}

@Composable
private fun DockItem(icon: ImageVector, title: String, stacked: Boolean, modifier: Modifier, click: () -> Unit) {
    val target = modifier.clickable(role = Role.Button, onClick = click)
    val label = MaterialTheme.typography.labelMedium
    if (stacked) {
        Row(target.heightIn(min = 48.dp).padding(horizontal = 8.dp, vertical = 4.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Icon(icon, null, Modifier.size(21.dp), tint = MaterialTheme.colorScheme.primary)
            Text(title, style = label, maxLines = 2, overflow = TextOverflow.Ellipsis)
        }
    } else {
        Column(target.heightIn(min = 58.dp).padding(vertical = 7.dp), horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(3.dp, Alignment.CenterVertically)) {
            Icon(icon, null, Modifier.size(22.dp), tint = MaterialTheme.colorScheme.primary)
            Text(title, style = label, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}

@Composable
internal fun QuickActions(model: Planner, follow: FollowState?, modifier: Modifier = Modifier) {
    val names = listOf(tr("Departures"), tr("Time"), tr("Saved"), if (follow == null) tr("Add-ons") else tr("Resume"))
    val label = MaterialTheme.typography.labelMedium
    val measurer = rememberTextMeasurer()
    Surface(modifier, shape = RoundedCornerShape(25.dp), shadowElevation = 5.dp) {
        BoxWithConstraints(Modifier.padding(horizontal = 5.dp)) {
            val widths = with(LocalDensity.current) {
                names.map { maxOf(48.dp.toPx(), measurer.measure(it, label, maxLines = 1).size.width + 12.dp.toPx()) }
            }
            val stacked = widths.sum() > constraints.maxWidth
            val share = ((constraints.maxWidth - widths.sum()) / 4f).coerceAtLeast(0f)
            Column {
                for (row in 0..(if (stacked) 1 else 0)) Row(verticalAlignment = Alignment.CenterVertically) {
                    fun cell(i: Int) = Modifier.weight(if (stacked) 1f else widths[i] + share)
                    if (row == 0) {
                        DockItem(Icons.Rounded.DepartureBoard, names[0], stacked, cell(0)) { model.push(Panel.Nearby) }
                        DockItem(Icons.Rounded.Schedule, names[1], stacked, cell(1)) { model.push(Panel.Time) }
                    }
                    if (!stacked || row == 1) {
                        DockItem(Icons.Rounded.BookmarkBorder, names[2], stacked, cell(2)) { model.push(Panel.Saved) }
                        if (follow != null) DockItem(Icons.Rounded.Navigation, names[3], stacked, cell(3)) {
                            model.lockPosition = true
                            model.push(Panel.FollowRide)
                        } else DockItem(Icons.Rounded.Extension, names[3], stacked, cell(3)) { model.push(Panel.Addons) }
                    }
                }
            }
        }
    }
}

@Composable
internal fun MapButtons(model: Planner, modifier: Modifier = Modifier, room: Int = 4) {
    val palette = MaterialTheme.colorScheme
    val extras = model.settings.addons
    val follow = model.panel == Panel.FollowRide
    val trail = (model.panel as? Panel.Addon)?.id in setOf("hiking", "mtb", "ski")
    Column(modifier, horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(10.dp)) {
        if (room > 2 && abs(model.bearing) > 2 && abs(model.bearing) < 358) {
            Surface(onClick = { model.faceForward = false; model.move(direction = 0.0) },
                shape = CircleShape, shadowElevation = 4.dp, modifier = Modifier.size(46.dp)) {
                Box(contentAlignment = Alignment.Center) {
                    Icon(Icons.Rounded.Navigation, tr("North"), Modifier.rotate(-model.bearing.toFloat()), tint = palette.error)
                }
            }
        }
        if (room > 1) Surface(shape = RoundedCornerShape(24.dp), shadowElevation = 4.dp) {
            Column(horizontalAlignment = Alignment.CenterHorizontally) {
                if (trail) {
                    ActionIcon(Icons.Rounded.Terrain, "3D terrain") { model.openTerrain() }
                    HorizontalDivider(Modifier.width(25.dp))
                } else if (room >= 4 && extras["ar"] == true) {
                    ActionIcon(Icons.Rounded.PhotoCamera, "Camera") { model.push(Panel.Addon("ar")) }
                    HorizontalDivider(Modifier.width(25.dp))
                }
                if (room >= 3 && !trail) {
                    IconButton(onClick = {
                        model.gesture()
                        model.move(level = if (model.tilt < 10) maxOf(model.zoom, 15.0) else null,
                            pitch = if (model.tilt < 10) 54.0 else 0.0)
                    }) { Text(if (model.tilt < 10) "3D" else "2D", fontWeight = FontWeight.Bold, color = palette.primary) }
                    HorizontalDivider(Modifier.width(25.dp))
                }
                ActionIcon(Icons.Rounded.Layers, "Map layers", model.satellite) { model.push(Panel.Menu) }
            }
        }
        if (room > 0) Surface(onClick = {
            if (follow) { model.lockPosition = true; model.faceForward = !model.faceForward }
            else model.locate(Locate.Center)
        }, shape = CircleShape, shadowElevation = 4.dp, modifier = Modifier.size(50.dp),
            color = if (model.lockPosition) palette.primary else palette.surface) {
            Box(contentAlignment = Alignment.Center) {
                if (model.waitingFor == Locate.Center) CircularProgressIndicator(Modifier.size(22.dp), strokeWidth = 2.dp)
                else Icon(if (model.faceForward) Icons.Rounded.Navigation else Icons.Rounded.MyLocation, tr("Your location"),
                    tint = if (model.lockPosition) palette.onPrimary else palette.primary)
            }
        }
    }
}

@Composable
internal fun Menu(model: Planner, modifier: Modifier = Modifier) {
    val settings = model.settings
    val prefs = settings.prefs
    fun open(sheet: Panel) { model.back(); model.push(sheet) }
    Column(modifier) {
        TopBar("Santiago", { model.back() }, true) {
            ActionIcon(Icons.Rounded.Settings, "Settings") { open(Panel.Settings) }
        }
        Column(Modifier.verticalScroll(rememberScrollState()).padding(bottom = 12.dp)) {
            Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 14.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                FilterChip(!model.satellite, { model.selectMap(false) }, { Text(tr("Map")) },
                    leadingIcon = { Icon(Icons.Rounded.Map, null, Modifier.size(18.dp)) })
                FilterChip(model.satellite, { model.selectMap(true) }, { Text(tr("Satellite")) },
                    leadingIcon = { Icon(Icons.Rounded.SatelliteAlt, null, Modifier.size(18.dp)) })
                FilterChip(prefs.liveVehicles, { settings.update(prefs.copy(liveVehicles = !prefs.liveVehicles)) },
                    { Text(tr("Live vehicles")) }, leadingIcon = {
                        Icon(Icons.Rounded.Train, null, Modifier.size(18.dp))
                    })
            }
            Entry(tr("3D terrain"), Icons.Rounded.Terrain, onClick = model::openTerrain)
            val events = settings.addons["events"] == true
            val places = settings.addons["places"] == true
            if (events || places) {
                val label = if (events && places) "Events and places" else if (events) "Events" else "Places"
                Toggle(label, settings.overlays, icon = Icons.Rounded.Place, onChange = settings::toggleOverlays)
            }
            Entry(tr("Travel options"), Icons.Rounded.Tune, onClick = { open(Panel.Options) })
            Entry(tr("Already on board?"), Icons.Rounded.DirectionsTransit, onClick = { open(Panel.Onboard) })
            Entry(tr("Saved"), Icons.Rounded.BookmarkBorder, onClick = { open(Panel.Saved) })
            Entry(tr("Add-ons"), Icons.Rounded.Extension, onClick = { open(Panel.Addons) })
            val active = addonNames.filterKeys { settings.addons[it] == true }
            if (active.isNotEmpty()) {
                HorizontalDivider(Modifier.padding(horizontal = 16.dp))
                for ((id, name) in active) {
                    Entry(tr(name), addonIcon(id), onClick = { open(Panel.Addon(id)) })
                }
            }
            HorizontalDivider(Modifier.padding(horizontal = 16.dp))
            Entry(tr("Settings"), Icons.Rounded.Settings, onClick = { open(Panel.Settings) })
            Entry(tr("Classic map"), Icons.Rounded.OpenInNew, tr("Open the web version included in the app."),
                { model.back(); model.classic() })
        }
    }
}
