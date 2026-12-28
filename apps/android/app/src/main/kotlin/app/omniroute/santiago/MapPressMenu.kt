package app.omniroute.santiago

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.paneTitle
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.map.MapPopup
import app.omniroute.santiago.sports.LngLat
import app.omniroute.santiago.sports.PlaceAction
import app.omniroute.santiago.sports.SportsPlaceActions
import app.omniroute.santiago.sports.SportsRepository
import app.omniroute.santiago.sports.TripRole
import app.omniroute.santiago.ui.PinArtIcon
import app.omniroute.santiago.ui.chromePalette
import app.omniroute.santiago.ui.tr

/** Holding the map is a preview. Only choosing an endpoint changes the plan or releases the camera. */
@Composable
internal fun MapPressMenu(model: Planner, popup: MapPopup, top: Dp, bottom: Dp, modifier: Modifier = Modifier) {
    DisposableEffect(popup) {
        onDispose { if (popup.pressed != null) popup.dismiss() }
    }
    val point = popup.pressed ?: return
    BackHandler { popup.dismiss() }
    val context = LocalContext.current.applicationContext
    val safe = WindowInsets.safeDrawing.asPaddingValues()
    val ski = model.settings.addons["ski"] == true
    val bike = model.settings.addons["mtb"] == true
    key(point) {
        val at = LngLat(point.lon, point.lat)
        // Keep the choice stable during a hold, even if the next GPS fix comes in.
        val extra by
            produceState<List<PlaceAction>>(emptyList(), ski, bike) {
                if (ski || bike) {
                    val start = model.origin?.takeIf { it.hasPos() }?.pos?.let { LngLat(it.lon, it.lat) }
                    val here = model.fix?.takeIf { it.current }?.point?.let { LngLat(it.lon, it.lat) }
                    value = SportsPlaceActions.forPlace(SportsRepository.of(context), ski, bike, at, true, start, here)
                }
            }
        Box(
            modifier.layout { measurable, constraints ->
                val edge = 8.dp.roundToPx()
                val topPx = (safe.calculateTopPadding() + top).roundToPx() + edge
                val limit = constraints.maxHeight - (safe.calculateBottomPadding() + bottom).roundToPx()
                val width = (constraints.maxWidth - 2 * edge).coerceAtLeast(1)
                val child =
                    measurable.measure(
                        constraints.copy(
                            minWidth = 0,
                            minHeight = 0,
                            maxWidth = width,
                            maxHeight = (limit - topPx).coerceAtLeast(1),
                        ),
                    )
                layout(constraints.maxWidth, constraints.maxHeight) {
                    val anchor = popup.anchor ?: return@layout
                    val pos =
                        popupOrigin(
                            anchor - IntOffset(edge, 0),
                            child.width,
                            child.height,
                            width,
                            topPx,
                            limit,
                            10.dp.roundToPx(),
                        )
                    child.place(pos.x + edge, pos.y)
                }
            },
        ) {
            PressChoices(
                extra,
                onPick = { start ->
                    popup.dismiss()
                    model.dropped(point, start)
                },
                onSport = { action ->
                    popup.dismiss()
                    model.push(Panel.Addon(action.addon, sportsTrip = action.request(at, "Dropped pin")))
                },
            )
        }
    }
}

@Composable
internal fun PressChoices(extra: List<PlaceAction>, onPick: (Boolean) -> Unit, onSport: (PlaceAction) -> Unit) {
    val colors = chromePalette()
    val title = tr("Dropped pin")
    Surface(
        Modifier.semantics { paneTitle = title },
        shape = RoundedCornerShape(16.dp),
        color = colors.barBg,
        contentColor = colors.barText,
        shadowElevation = 8.dp,
    ) {
        Column(Modifier.verticalScroll(rememberScrollState()).padding(5.dp)) {
            FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), maxItemsInEachRow = 2) {
                PressChoice(true, tr("From here")) { onPick(true) }
                PressChoice(false, tr("To here")) { onPick(false) }
            }
            for (pair in extra.chunked(2)) {
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), maxItemsInEachRow = 2) {
                    for (action in pair) {
                        PressChoice(action.role == TripRole.FROM_PLACE, tr(action.label)) { onSport(action) }
                    }
                }
            }
        }
    }
}

@Composable
private fun PressChoice(start: Boolean, label: String, choose: () -> Unit) {
    Row(
        Modifier.clip(RoundedCornerShape(11.dp))
            .clickable(role = Role.Button, onClick = choose)
            .heightIn(min = 48.dp)
            .padding(start = 9.dp, end = 12.dp, top = 4.dp, bottom = 4.dp),
        horizontalArrangement = Arrangement.spacedBy(7.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        PinArtIcon(start, chromePalette(), Modifier.size(14.dp, 18.dp))
        Text(label, fontSize = 14.5.sp, lineHeight = 18.sp, fontWeight = FontWeight.SemiBold)
    }
}
