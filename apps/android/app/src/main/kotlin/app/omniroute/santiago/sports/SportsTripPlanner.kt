package app.omniroute.santiago.sports

import android.content.Context
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Surface
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp

/**
 * The journey list's side of Ski down / Ride down and Ski there / Ride there, with the app's own area files and the
 * speed you picked ("Mine" when you picked it). Lift status is not read here (that asks LiftRadar): lifts count their
 * usual wait.
 *
 * Wiring, per list of journeys (origin → dest, leaving at `askedMs`):
 * - Down: `down(...)` with the journeys' parts; if it gives one, plan journeys from `valley.at` leaving
 *   `SportsTrips.downAt(askedMs, now, it.s)`, and show a row "Ski down to {valley}" with the first that arrives
 *   (SportsTripRow). Tapped: show those journeys, and open the sheet with `request(...)`.
 * - There (no Down row for that list, and the trip is not "arrive by"): `there(...)` with the walk at the end of the
 *   first direct journey; plan journeys to each top's `at`; `SportsTrips.bestThere(...)`; a row "Ski there from {stop}"
 *   when it wins.
 * - Ski rows only in ski season and bike rows only outside it when both add-ons are on (`SportsTrips.skiSeason`).
 */
object SportsTripPlanner {
    private fun speedOf(context: Context, sport: Sport): Pair<Double, Double> {
        val store = SportsStore.of(context)
        val sp = SportsSpeed.of(context, sport)
        val mine = if (store.useMine(sport)) sp.kmh else null
        return if (sport == Sport.SKI) (mine ?: store.skiKmh()) to 0.0
        else if (mine != null) mine to (sp.climb ?: (mine * MtbRouter.CLIMB_PER_KMH))
        else MtbRouter.PRESETS[store.bikePreset()].let { it.kmh to it.climb }
    }

    suspend fun down(
        context: Context,
        bike: Boolean,
        origin: LngLat,
        dest: LngLat,
        journeys: List<List<SportsTrips.Part>>,
    ): SportsTrips.Down? {
        val sport = if (bike) Sport.BIKE else Sport.SKI
        val repo = SportsRepository.of(context)
        val list = repo.index(sport) ?: return null
        val (kmh, climb) = speedOf(context, sport)
        return SportsTrips.down(sport, list, { repo.area(sport, it.id) }, origin, dest, journeys, kmh, climb)
    }

    suspend fun there(
        context: Context,
        bike: Boolean,
        origin: LngLat,
        dest: LngLat,
        lastWalkS: Double?,
    ): List<SportsTrips.Top> {
        val sport = if (bike) Sport.BIKE else Sport.SKI
        val repo = SportsRepository.of(context)
        val list = repo.index(sport) ?: return emptyList()
        val (kmh, climb) = speedOf(context, sport)
        return SportsTrips.there(sport, list, { repo.area(sport, it.id) }, origin, dest, lastWalkS, kmh, climb)
    }

    /**
     * The way on from a stop a journey to `top` gets off at (a platform can be 100 m from the lift's top: another way),
     * timed as the sheet starts it, s as shown; null: none with a run or trail in it. A graph search: call it off the
     * main thread.
     */
    suspend fun onFrom(context: Context, bike: Boolean, top: SportsTrips.Top, from: LngLat, dest: LngLat): Double? {
        val sport = if (bike) Sport.BIKE else Sport.SKI
        val area = SportsRepository.of(context).area(sport, top.area.id) ?: return null
        val (kmh, climb) = speedOf(context, sport)
        val r =
            (if (bike) MtbRouter.options(area, from, dest, kmh, climb) else SkiRouter.options(area, from, dest, kmh))
                .lastOrNull()
        return r?.takeIf { x -> x.legs.any { it.kind == LegKind.TRACK } }?.s
    }

    /** The sheet's request for a Ski down / Ride down way: from where you leave to the valley stop. */
    fun request(id: Long, bike: Boolean, d: SportsTrips.Down, from: LngLat, fromTitle: String) =
        SportsTripRequest(id, bike, d.area.id, from, fromTitle, d.valley.at, d.valley.name, downOnly = true)

    /** The sheet's request for a Ski there / Ride there way: from the top station's stop to the place. */
    fun request(
        id: Long,
        bike: Boolean,
        top: SportsTrips.Top,
        stopAt: LngLat,
        stopName: String,
        to: LngLat,
        toTitle: String,
    ) = SportsTripRequest(id, bike, top.area.id, stopAt, stopName, to, toTitle, downOnly = false)
}

/** A row above the journeys: "Ski down to Saas-Fee" / "Ride there from …", matching web `.kj .obcard`. */
@Composable
fun SportsTripRow(bike: Boolean, title: String, detail: String, onClick: () -> Unit, modifier: Modifier = Modifier) {
    val palette = rememberSportsPalette()
    Surface(
        modifier = modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 4.dp),
        shape = RoundedCornerShape(16.dp),
        color = palette.cardBg,
    ) {
        Row(
            modifier =
                Modifier.fillMaxWidth()
                    .defaultMinSize(minHeight = 56.dp)
                    .clickable(role = Role.Button, onClick = onClick)
                    .padding(horizontal = 16.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Box(
                modifier = Modifier.size(36.dp).background(palette.tonal, CircleShape),
                contentAlignment = Alignment.Center,
            ) {
                SportsGlyphIcon(
                    path = if (bike) SportsGlyphs.BikeMark else SportsGlyphs.SkiMark,
                    tint = palette.barText,
                    modifier = Modifier.size(20.dp),
                    stroke = 2f,
                )
            }
            TwoLines(title, detail, Modifier.weight(1f), titleMaxLines = 2)
            SportsGlyphIcon(
                path = SportsGlyphs.Right,
                tint = palette.barSecondary,
                modifier = Modifier.size(16.dp),
                stroke = 2.1f,
                mirrorInRtl = true,
            )
        }
    }
}

/** The row's words, as the web has them: "Ski down to X" / "About 12 min on skis, then …". */
object SportsTripText {
    fun downTitle(bike: Boolean, valley: String) = (if (bike) "Ride down to " else "Ski down to ") + valley

    fun thereTitle(bike: Boolean, stop: String) = (if (bike) "Ride there from " else "Ski there from ") + stop

    fun onWay(bike: Boolean, seconds: Double) =
        "About " + SportsText.duration(seconds) + if (bike) " by bike" else " on skis"
}
