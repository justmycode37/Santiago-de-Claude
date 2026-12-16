package app.omniroute.santiago.sports

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Directions
import androidx.compose.material.icons.rounded.MyLocation
import androidx.compose.material.icons.rounded.Place
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.SwapVert
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.AssistChip
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.ui.tr
import kotlin.math.roundToInt

// ---- the list of areas ----

@Composable
internal fun AreasScreen(c: SportsController, centerLon: Double, centerLat: Double, view: GeoBox?, modifier: Modifier = Modifier) {
    // (the list does not reorder at every pan of the map: the centre and the box are rounded)
    val lon = (centerLon * 50).roundToInt() / 50.0
    val lat = (centerLat * 50).roundToInt() / 50.0
    val box = view?.let { GeoBox((it.west * 20).roundToInt() / 20.0, (it.south * 20).roundToInt() / 20.0, (it.east * 20).roundToInt() / 20.0, (it.north * 20).roundToInt() / 20.0) }
    val ranked = remember(c.areas, c.query, lon, lat, box) { rankAreas(c.areas, c.query, lon, lat, box) }
    val bike = c.sport == Sport.BIKE
    Column(modifier) {
        SearchField(c.query, { c.query = it }, tr(if (bike) "Search a bike area" else "Search a ski area"), Modifier.padding(horizontal = 16.dp))
        when (c.indexState) {
            Load.LOADING -> Loading(tr("Loading areas…"))
            Load.FAILED -> Failure(tr("The areas are not in this app’s files."), c::retryIndex)
            Load.READY -> LazyColumn(Modifier.weight(1f).fillMaxWidth()) {
                item {
                    Text(
                        tr(if (c.query.isBlank()) "In view first, then nearest" else "Best match first") + " · ${ranked.size}",
                        Modifier.padding(horizontal = 16.dp, vertical = 8.dp), style = MaterialTheme.typography.labelMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                if (ranked.isEmpty()) item { Text(tr("No area matches."), Modifier.padding(16.dp), color = MaterialTheme.colorScheme.onSurfaceVariant) }
                items(ranked, key = { it.info.id }) { r ->
                    val others = r.info.name.substringAfter('/', "").replace("/", ", ")
                    val where = when {
                        r.inView && r.distanceM == 0.0 -> tr("In view")
                        r.inView -> tr("In view")
                        r.distanceM == 0.0 -> tr("Around the map’s centre")
                        else -> SportsText.distance(r.distanceM) + " " + tr("away")
                    }
                    Row(
                        Modifier.fillMaxWidth().clickable { c.openArea(r.info) }.padding(horizontal = 16.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        TwoLines(r.info.shortName, listOf(others, where).filter { it.isNotEmpty() }.joinToString(" · "), Modifier.weight(1f))
                        Icon(Icons.AutoMirrored.Rounded.KeyboardArrowRight, null, tint = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
                item { Attribution(c, false) }
            }
        }
    }
}

// ---- one area ----

@Composable
internal fun SheetHeader(title: String, subtitle: String, onBack: (() -> Unit)?, actions: @Composable RowScope.() -> Unit) {
    Row(Modifier.fillMaxWidth().padding(start = if (onBack == null) 16.dp else 4.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        if (onBack != null) IconButton(onClick = onBack) { Icon(Icons.AutoMirrored.Rounded.ArrowBack, tr("Back")) }
        TwoLines(title, subtitle, Modifier.weight(1f).padding(vertical = 2.dp))
        actions()
    }
}

@Composable
internal fun AreaScreen(
    c: SportsController,
    onDirections: (Endpoint) -> Unit,
    onLink: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    val info = c.open ?: return
    val area = c.area
    var viewing by remember { mutableStateOf<Pair<PisteMap, DoubleArray?>?>(null) }
    viewing?.let { (m, xy) -> PisteMapViewer(m, xy, onLink) { viewing = null } }
    Column(modifier) {
        val stats = if (area == null) "" else listOf(
            "${area.lifts.size} " + tr(if (area.lifts.size == 1) "mountain lift" else "mountain lifts"),
            SportsText.distance(area.gradedKm * 1000) + " " + tr(if (c.sport == Sport.SKI) "of runs" else "of trails"),
        ).joinToString(" · ")
        SheetHeader(info.shortName, stats, onBack = { c.closeArea() }) {
            if (c.pisteMap.isNotEmpty()) TextButton(onClick = {
                // a picture with you on it, natively; else (a PDF or a page) the operator's own page
                val m = c.pisteMapToShow()
                if (m != null && m.first.placed) viewing = m else onLink(m?.first?.url ?: c.pisteMap.first())
            }) { Text(tr("Piste map")) }
            if (area != null) TextButton(onClick = { c.beginRoute() }) { Text(tr(if (c.sport == Sport.SKI) "Way on skis" else "Way by bike")) }
        }
        when (c.areaState) {
            Load.LOADING -> Loading(tr("Loading the area…"))
            Load.FAILED -> Failure(tr("This area could not be read."), { c.openArea(info) })
            Load.READY -> if (area != null) AreaContent(c, area, onDirections)
        }
    }
}

@Composable
private fun AreaContent(c: SportsController, area: Area, onDirections: (Endpoint) -> Unit) {
    val sport = c.sport
    val state = rememberLazyListState()
    LaunchedEffect(c.picked) { if (c.picked != null) state.scrollToItem(0) }
    ChipRow(AreaTab.values().toList()) { t ->
        val n = when (t) {
            AreaTab.RUNS -> area.tracks.size
            AreaTab.LIFTS -> area.lifts.size
            AreaTab.PLACES -> area.spots.size
        }
        FilterChip(
            selected = c.tab == t, onClick = { c.tab = t },
            label = {
                Text(
                    tr(
                        when (t) {
                            AreaTab.RUNS -> if (sport == Sport.SKI) "Runs" else "Trails"
                            AreaTab.LIFTS -> "Lifts"
                            AreaTab.PLACES -> "Places"
                        },
                    ) + " $n",
                )
            },
        )
    }
    SearchField(c.inQuery, { c.inQuery = it }, tr("Search by name"), Modifier.padding(horizontal = 16.dp, vertical = 6.dp))
    if (c.tab == AreaTab.RUNS) {
        ChipRow(gradeGroups(sport)) { (label, set) ->
            val on = c.grades.containsAll(set)
            FilterChip(
                selected = on, onClick = { c.grades = if (on) c.grades - set else c.grades + set },
                label = { Text(tr(label)) },
                leadingIcon = { Dot(SportsColors.grade(sport, set.first(), isDark()), size = 10) },
            )
        }
    }
    // the rows of the tab shown, indices into the area's runs, lifts or places (worked out only when something they depend on changes)
    val shown = remember(area, c.tab, c.grades, c.inQuery, c.roads) {
        val q = SportsText.fold(c.inQuery).split(' ').filter { it.isNotEmpty() }
        when (c.tab) {
            AreaTab.RUNS -> filterTracks(area, c.grades, c.inQuery, c.roads)
            AreaTab.LIFTS -> area.lifts.indices.filter { i -> val n = SportsText.fold(area.lifts[i].name); q.all { it in n } }
                .sortedBy { SportsText.fold(area.lifts[it].name.ifEmpty { "~" }) }
            AreaTab.PLACES -> area.spots.indices.filter { i -> val n = SportsText.fold(area.spots[i].name); q.all { it in n } }
                .sortedBy { SportsText.fold(area.spots[it].name.ifEmpty { "~" }) }
        }
    }
    LazyColumn(Modifier.fillMaxSize(), state = state) {
        c.picked?.let { p -> item(key = "picked") { SelectionCard(c, area, p, onDirections) } }
        when (c.tab) {
            AreaTab.RUNS -> {
                if (sport == Sport.BIKE) item {
                    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text(tr("Roads and tracks for getting about"), Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium)
                        Switch(checked = c.roads, onCheckedChange = { c.roads = it })
                    }
                }
                if (shown.isEmpty()) item { Empty(tr("Nothing matches.")) }
                items(shown, key = { "t$it" }) { i ->
                    val t = area.tracks[i]
                    val drop = descentM(t)
                    val sub = listOfNotNull(
                        tr(SportsText.gradeName(sport, t.grade)), SportsText.distance(t.line.lengthM()),
                        drop?.takeIf { it >= 10 }?.let { "↓ ${it.roundToInt()} m" },
                    ).joinToString(" · ")
                    Row(
                        Modifier.fillMaxWidth().background(if (c.picked == Pick(PickType.TRACK, i)) MaterialTheme.colorScheme.secondaryContainer else androidx.compose.ui.graphics.Color.Transparent)
                            .clickable { c.pick(Pick(PickType.TRACK, i)) }.padding(horizontal = 16.dp, vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Dot(SportsColors.grade(sport, t.grade, isDark()))
                        TwoLines(t.label.ifEmpty { tr(SportsText.gradeName(sport, t.grade)) }, sub, Modifier.weight(1f).padding(start = 12.dp))
                    }
                }
            }
            AreaTab.LIFTS -> {
                item { LiftStatusRow(c) }
                if (shown.isEmpty()) item { Empty(tr("Nothing matches.")) }
                items(shown, key = { "l$it" }) { i ->
                    val l = area.lifts[i]
                    val ride = if (l.seconds > 0) l.seconds.toDouble() else l.line.lengthM() / 4.5
                    val busy = if (c.liftStatusOn && c.status != null && sport == Sport.SKI) liftBusyLine(area, i, c.status) else null
                    val sub = listOfNotNull(
                        tr(SportsText.liftKind(l.kind)), SportsText.distance(l.line.lengthM()), SportsText.duration(ride),
                        if (l.unconfirmed) tr("Bikes: check with the operator") else null,
                    ).joinToString(" · ")
                    Row(
                        Modifier.fillMaxWidth().background(if (c.picked == Pick(PickType.LIFT, i)) MaterialTheme.colorScheme.secondaryContainer else androidx.compose.ui.graphics.Color.Transparent)
                            .clickable { c.pick(Pick(PickType.LIFT, i)) }.padding(horizontal = 16.dp, vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Dot(SportsColors.lift(isDark()), size = 12)
                        TwoLines(
                            l.name.ifEmpty { tr(SportsText.liftKind(l.kind)) },
                            listOfNotNull(sub, busy).joinToString("\n"), Modifier.weight(1f).padding(start = 12.dp),
                        )
                    }
                }
            }
            AreaTab.PLACES -> {
                if (shown.isEmpty()) item { Empty(tr("Nothing matches.")) }
                items(shown, key = { "s$it" }) { i ->
                    val s = area.spots[i]
                    Row(
                        Modifier.fillMaxWidth().background(if (c.picked == Pick(PickType.SPOT, i)) MaterialTheme.colorScheme.secondaryContainer else androidx.compose.ui.graphics.Color.Transparent)
                            .clickable { c.pick(Pick(PickType.SPOT, i)) }.padding(horizontal = 16.dp, vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Dot(if (SportsText.isBikeService(s.kind)) "#1a9aa0" else "#e8710a", size = 12)
                        TwoLines(s.name.ifEmpty { tr(SportsText.spotKind(s.kind)) }, tr(SportsText.spotKind(s.kind)), Modifier.weight(1f).padding(start = 12.dp))
                    }
                }
            }
        }
        item { Attribution(c, true) }
    }
}

@Composable
private fun Empty(text: String) {
    Text(text, Modifier.padding(16.dp), color = MaterialTheme.colorScheme.onSurfaceVariant)
}

@Composable
private fun LiftStatusRow(c: SportsController) {
    if (c.sport != Sport.SKI) return
    Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text(tr("Lift status"), style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.Medium)
                Text(
                    tr("Which lifts are open, from infosnow via LiftRadar. Waits are our estimate: no resort publishes its queues."),
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            Switch(checked = c.liftStatusOn, onCheckedChange = { c.setLiftStatus(it) })
        }
        if (c.liftStatusOn && c.statusLoading) Text(tr("Checking which lifts are open…"), style = MaterialTheme.typography.bodySmall)
        else if (c.liftStatusOn && c.status == null) Text(tr("LiftRadar has no current status for this area."), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@Composable
private fun Attribution(c: SportsController, inArea: Boolean) {
    val lines = ArrayList<String>()
    lines.add("© OpenStreetMap contributors (ODbL)")
    if (c.sport == Sport.BIKE && inArea) lines.add(tr("Heights: swisstopo"))
    if (c.sport == Sport.SKI && c.liftStatusOn && inArea) lines.add("Lift status: infosnow via LiftRadar (CC BY 4.0)")
    Text(
        lines.joinToString(" · "), Modifier.fillMaxWidth().padding(16.dp), style = MaterialTheme.typography.labelSmall,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
    )
}

// ---- what is picked ----

@Composable
private fun SelectionCard(c: SportsController, area: Area, p: Pick, onDirections: (Endpoint) -> Unit) {
    val sport = c.sport
    val (title, sub) = when (p.type) {
        PickType.TRACK -> area.tracks.getOrNull(p.index)?.let { t ->
            val drop = descentM(t)
            t.label.ifEmpty { tr(SportsText.gradeName(sport, t.grade)) } to
                listOfNotNull(
                    tr(SportsText.gradeName(sport, t.grade)) + " · " + tr(SportsText.gradeHint(sport, t.grade)), SportsText.distance(t.line.lengthM()),
                    drop?.takeIf { it >= 10 }?.let { "↓ ${it.roundToInt()} m" },
                ).joinToString(" · ")
        }
        PickType.LIFT -> area.lifts.getOrNull(p.index)?.let { l ->
            val busy = if (c.liftStatusOn && sport == Sport.SKI && c.status != null) "\n" + liftBusyLine(area, p.index, c.status) else ""
            l.name.ifEmpty { tr(SportsText.liftKind(l.kind)) } to
                listOfNotNull(tr(SportsText.liftKind(l.kind)), SportsText.distance(l.line.lengthM()), if (l.unconfirmed) tr("Bikes: check with the operator") else null)
                    .joinToString(" · ") + busy
        }
        PickType.SPOT -> area.spots.getOrNull(p.index)?.let { s -> s.name.ifEmpty { tr(SportsText.spotKind(s.kind)) } to tr(SportsText.spotKind(s.kind)) }
    } ?: return
    Surface(
        Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 6.dp), shape = RoundedCornerShape(16.dp),
        color = MaterialTheme.colorScheme.surfaceContainerHigh,
    ) {
        Column(Modifier.padding(top = 10.dp, bottom = 6.dp)) {
            Row(Modifier.padding(start = 16.dp, end = 4.dp), verticalAlignment = Alignment.Top) {
                TwoLines(title, sub, Modifier.weight(1f).padding(top = 4.dp))
                IconButton(onClick = { c.pick(null) }) { Icon(Icons.Rounded.Close, tr("Close")) }
            }
            val dest = c.endpoint(p, false)
            val from = c.endpoint(p, true)
            ChipRow(listOf(0, 1, 2)) { k ->
                when (k) {
                    0 -> AssistChip(
                        onClick = { c.beginRoute(to = dest) }, label = { Text(tr(if (sport == Sport.SKI) "Ski here" else "Ride here")) },
                        leadingIcon = { Icon(Icons.Rounded.Place, null) },
                    )
                    1 -> AssistChip(onClick = { c.beginRoute(from = from) }, label = { Text(tr("Start here")) }, leadingIcon = { Icon(Icons.Rounded.MyLocation, null) })
                    else -> if (dest != null) AssistChip(
                        onClick = { onDirections(dest) }, label = { Text(tr("Public transport")) },
                        leadingIcon = { Icon(Icons.Rounded.Directions, null) },
                    )
                }
            }
        }
    }
}

// ---- a route ----

@Composable
internal fun RouteScreen(c: SportsController, onDirections: (Endpoint) -> Unit, modifier: Modifier = Modifier) {
    val sport = c.sport
    var choose by remember { mutableStateOf<Side?>(null) }
    Column(modifier) {
        SheetHeader(
            tr(if (sport == Sport.SKI) "Way on skis" else "Way by bike"), (c.routedIn ?: c.open)?.shortName.orEmpty(), onBack = { c.back() },
        ) {}
        LazyColumn(Modifier.fillMaxSize()) {
            item { EndpointRow(c, Side.START, { choose = Side.START }) }
            item {
                Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
                    HorizontalDivider(Modifier.weight(1f))
                    IconButton(onClick = { c.swap() }) { Icon(Icons.Rounded.SwapVert, tr("Swap start and end")) }
                    HorizontalDivider(Modifier.weight(1f))
                }
            }
            item { EndpointRow(c, Side.END, { choose = Side.END }) }
            c.picking?.let { side ->
                item {
                    Row(
                        Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp).background(MaterialTheme.colorScheme.tertiary.copy(alpha = .12f), RoundedCornerShape(12.dp)).padding(start = 12.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(tr(if (side == Side.START) "Tap the map to set the start." else "Tap the map to set the end."), Modifier.weight(1f))
                        TextButton(onClick = { c.picking = null }) { Text(tr("Cancel")) }
                    }
                }
            }
            if (c.computing) item { Loading(tr("Working out the way…")) }
            c.note?.let { n -> item { Text(tr(n), Modifier.padding(16.dp), color = MaterialTheme.colorScheme.onSurfaceVariant) } }
            if (c.options.isNotEmpty()) {
                item {
                    ChipRow(c.options.indices.toList(), Modifier.padding(top = 8.dp)) { i ->
                        val r = c.options[i]
                        FilterChip(
                            selected = c.chosen == i, onClick = { c.choose(i) },
                            label = { Text(tr(SportsText.optionName(sport, r.hardest)) + " · " + SportsText.duration(r.s)) },
                            leadingIcon = if (r.hardest >= 0) ({ Dot(SportsColors.grade(sport, r.hardest, isDark()), size = 10) }) else null,
                        )
                    }
                }
                val r = c.options.getOrNull(c.chosen) ?: c.options.first()
                item { Summary(c, r) }
                item { SpeedRow(c) }
                item { MeasureRow(c) }
                item {
                    Text(
                        tr("Steps") + " · ${r.legs.size}", Modifier.padding(start = 16.dp, top = 12.dp, bottom = 4.dp),
                        style = MaterialTheme.typography.titleSmall,
                    )
                }
                items(r.legs.size) { i -> StepRow(sport, r.legs[i]) }
                item {
                    Text(
                        tr(if (sport == Sport.SKI) "Times are at your speed on an easy run; harder runs are slower, lifts count a wait." else "Times are at your speed and climbing rate; steeper trails are slower, lifts count 4 minutes to load the bike.") +
                            (if (sport == Sport.SKI && c.liftStatusOn) " " + tr("Closed lifts are left out; waits are estimates.") else ""),
                        Modifier.padding(16.dp), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
            c.end?.let { e ->
                item {
                    OutlinedButton(onClick = { onDirections(e) }, Modifier.padding(horizontal = 16.dp)) {
                        Icon(Icons.Rounded.Directions, null)
                        Spacer(Modifier.width(8.dp))
                        Text(tr("Get there by public transport"))
                    }
                }
            }
            item { Attribution(c, true) }
        }
    }
    choose?.let { side -> PlacePicker(c, side) { choose = null } }
}

@Composable
private fun EndpointRow(c: SportsController, side: Side, onChoose: () -> Unit) {
    val e = if (side == Side.START) c.start else c.end
    val picking = c.picking == side
    Row(
        Modifier.fillMaxWidth().padding(start = 16.dp, end = 4.dp, top = 2.dp, bottom = 2.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Dot(if (side == Side.START) "#2a6fdb" else "#d8312b", size = 14)
        Column(Modifier.weight(1f).padding(start = 12.dp)) {
            Text(tr(if (side == Side.START) "From" else "To"), style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            Text(
                if (picking) tr("Tap the map…") else e?.let { if (it.you) tr(it.title) else it.title } ?: tr("Not set"),
                style = MaterialTheme.typography.titleMedium, maxLines = 1, overflow = TextOverflow.Ellipsis,
            )
        }
        if (side == Side.START && c.yourPosition() != null) {
            IconButton(onClick = { c.setEndpoint(Side.START, c.yourPosition()) }) { Icon(Icons.Rounded.MyLocation, tr("Use my position")) }
        }
        IconButton(onClick = onChoose) { Icon(Icons.Rounded.Search, tr("Choose a place, lift or run")) }
        IconButton(onClick = { c.beginPicking(side) }) { Icon(Icons.Rounded.Place, tr("Pick on the map")) }
    }
}

@Composable
private fun Summary(c: SportsController, r: Route) {
    val bike = c.sport == Sport.BIKE
    Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp)) {
        Row(verticalAlignment = Alignment.Bottom) {
            Text(SportsText.duration(r.s), style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.SemiBold)
            Text(
                " · " + SportsText.distance(r.m), Modifier.padding(bottom = 4.dp),
                style = MaterialTheme.typography.titleMedium, color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        val parts = ArrayList<String>()
        if (bike) {
            parts.add("↑ ${r.up.roundToInt()} m")
            parts.add("↓ ${r.down.roundToInt()} m")
        }
        if (r.hardest >= 0) parts.add(tr("Hardest") + ": " + tr(SportsText.gradeName(c.sport, r.hardest)))
        val lifts = r.liftCount
        if (lifts > 0) parts.add("$lifts " + tr(if (lifts == 1) "mountain lift" else "mountain lifts"))
        Text(parts.joinToString(" · "), style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@Composable
private fun SpeedRow(c: SportsController) {
    // "Mine" only while a speed is measured (-1 in the row)
    val mine = c.mineKmh
    val mineOn = c.useMine && mine != null
    if (c.sport == Sport.SKI) {
        ChipRow(SkiRouter.SPEEDS.indices.toList() + listOfNotNull(if (mine != null) -1 else null)) { i ->
            if (i < 0) FilterChip(selected = mineOn, onClick = { c.setMine(true) }, label = { Text(tr("Mine") + " " + kmhText(mine!!)) })
            else {
                val kmh = SkiRouter.SPEEDS[i]
                FilterChip(
                    selected = !mineOn && c.skiKmh == kmh, onClick = { c.setSkiSpeed(kmh) },
                    label = { Text(tr(listOf("Relaxed", "Steady", "Fast")[i]) + " " + kmhText(kmh)) },
                )
            }
        }
    } else {
        ChipRow(MtbRouter.PRESETS.indices.toList() + listOfNotNull(if (mine != null) -1 else null)) { i ->
            if (i < 0) {
                val (kmh, climb) = c.bikeSpeedInUse.takeIf { mineOn } ?: (mine!! to (c.speed?.climb ?: mine * MtbRouter.CLIMB_PER_KMH))
                FilterChip(selected = mineOn, onClick = { c.setMine(true) }, label = { Text(tr("Mine") + " " + kmhText(kmh) + " · ${climb.roundToInt()} m/h") })
            } else {
                val p = MtbRouter.PRESETS[i]
                FilterChip(
                    selected = !mineOn && c.bikePreset == i, onClick = { c.setBikeSpeed(i) },
                    label = { Text(tr(p.name) + " " + kmhText(p.kmh) + " · ${p.climb.roundToInt()} m/h") },
                )
            }
        }
    }
}

/** Measuring your speed: off until you switch it on; then "Mine" comes once enough is measured. */
@Composable
private fun MeasureRow(c: SportsController) {
    val sp = c.speed ?: return
    if (sp.tracking && c.mineKmh != null) return
    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text(tr("Measure my speed"), style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.Medium)
            Text(
                tr(
                    if (!sp.tracking) "From this device’s location, kept on it: a sum per day and kind of run, no track. “Mine” comes once you have skied or ridden enough."
                    else "Measuring. “Mine” comes after about 10 minutes on the move.",
                ),
                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        Switch(checked = sp.tracking, onCheckedChange = { sp.setTracking(it) })
    }
}

@Composable
private fun StepRow(sport: Sport, leg: Leg) {
    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
        when (leg.kind) {
            LegKind.TRACK -> Dot(SportsColors.grade(sport, leg.grade, isDark()))
            LegKind.LIFT -> Dot(SportsColors.lift(isDark()))
            LegKind.WALK -> Dot("#5b6b8c")
        }
        val name = when (leg.kind) {
            LegKind.LIFT -> listOf(tr(SportsText.liftKind(leg.what.orEmpty())), leg.name).filter { it.isNotEmpty() }.joinToString(" · ")
            LegKind.WALK -> tr(if (sport == Sport.BIKE) "Push the bike" else "Walk or sidestep")
            LegKind.TRACK -> listOf(tr(SportsText.gradeName(sport, leg.grade)), leg.name).filter { it.isNotEmpty() }.joinToString(" · ")
        }
        val detail = listOfNotNull(
            SportsText.duration(leg.s), SportsText.distance(leg.m),
            if (sport == Sport.BIKE && leg.up >= 10) "↑ ${leg.up.roundToInt()} m" else null,
            if (sport == Sport.BIKE && leg.down >= 10) "↓ ${leg.down.roundToInt()} m" else null,
        ).joinToString(" · ")
        TwoLines(name, detail, Modifier.weight(1f).padding(start = 12.dp))
    }
}

/** Choose a place, a lift or a run by name for the start or the end of a route. */
@Composable
private fun PlacePicker(c: SportsController, side: Side, onDismiss: () -> Unit) {
    val area = c.area ?: return
    var q by remember { mutableStateOf("") }
    val hits = remember(area, q) {
        if (q.isBlank()) {
            (area.spots.indices.filter { area.spots[it].name.isNotEmpty() }.take(30).map { Hit(Pick(PickType.SPOT, it), area.spots[it].name, SportsText.spotKind(area.spots[it].kind)) } +
                area.lifts.indices.filter { area.lifts[it].name.isNotEmpty() }.take(30).map { Hit(Pick(PickType.LIFT, it), area.lifts[it].name, SportsText.liftKind(area.lifts[it].kind)) })
        } else searchArea(area, q)
    }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(tr(if (side == Side.START) "Start at…" else "End at…")) },
        text = {
            Column {
                SearchField(q, { q = it }, tr("Search by name"))
                LazyColumn(Modifier.heightIn(max = 320.dp)) {
                    items(hits, key = { "${it.pick.type}${it.pick.index}" }) { h ->
                        TwoLines(
                            h.title, tr(h.subtitle),
                            Modifier.fillMaxWidth().clickable {
                                c.setEndpoint(side, c.endpoint(h.pick, side == Side.START))
                                onDismiss()
                            }.padding(vertical = 8.dp),
                        )
                    }
                    if (hits.isEmpty()) item { Empty(tr("Nothing matches.")) }
                }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text(tr("Close")) } },
    )
}
