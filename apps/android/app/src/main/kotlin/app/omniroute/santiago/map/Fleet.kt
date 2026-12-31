package app.omniroute.santiago.map

import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.map.levels.ActiveLevelFilter
import kante.v1.BBox
import kante.v1.Coord
import kante.v1.Mode
import kante.v1.Vehicle
import org.json.JSONArray
import org.json.JSONObject

/** Metres round the screen in which a badge, a label or a long train may still show something. */
private const val VIEW_PAD_M = 160.0

internal fun Vehicle.usableOnMap(): Boolean = (hasPoint() && point.usable()) || (from.usable() && to.usable())

internal val VehicleKey.id: String
    get() = "$tripId|$serviceDate"

/** One answer of the feed. [scope]: what was asked for; another one forgives nobody a missing answer. */
internal class FleetAnswer(val scope: String, vehicles: List<Vehicle>, val time: Int?, val received: Long) {
    /** An unnamed vehicle is another one in every answer. */
    val rows: List<Pair<String, Vehicle>> =
        vehicles
            .filter { it.usableOnMap() }
            .mapIndexed { i, v ->
                (if (v.tripId.isBlank()) "#${System.identityHashCode(this)}:$i" else v.key.id) to v
            }
}

/** What the map wants of an answer beside the nearest to its middle. */
internal class FleetWant(
    val lat: Double,
    val lon: Double,
    val selected: String? = null,
    val journey: Set<String> = emptySet(),
    /** The one somebody sits in: it goes on by their phone, also where an answer leaves it out. */
    val hold: String? = null,
    /** One known from elsewhere, as from the trip that is looked at. */
    val guest: TimedVehicle? = null,
    /** It counts more than what the feed says of the same vehicle. */
    val over: Boolean = false,
    /** Not on the map although the feed has it. */
    val without: String? = null,
    /** As many as this device draws; null: as many as any map has. */
    val limit: Int? = null,
)

/** The camera, the screen and the clocks of one step. */
internal class FleetView(
    val bounds: BBox?,
    val zoom: Double,
    val nowMs: Long,
    val engineNowS: Double,
    val pxPerMetre: Float = 1f,
    val reducedMotion: Boolean = false,
    val highContrast: Boolean = false,
    /** How far beyond the screen one can be seen while the camera rests; -1 while it moves. */
    val edgeMarginM: Double = -1.0,
    /** The part of [bounds] that no sheet lies over. */
    val open: BBox? = null,
    val tunnels: TunnelNetwork? = null,
    val levels: ActiveLevelFilter? = null,
    /** The middle of the view; null: that of [bounds]. */
    val at: Coord? = null,
    val tilted: Boolean = false,
    /** The view tells nothing of where somebody is: files of the map may be loaded for it. */
    val isPublic: Boolean = false,
)

private fun BBox.wire() = JSONArray().put(southWest.lat).put(southWest.lon).put(northEast.lat).put(northEast.lon)

/**
 * The vehicles of a map. Who is on it, where each is, how they lie and when they are worth another step are the shared
 * fleet's (engine/rust/crates/rules, vehicle_map/fleet.rs). This hands it the local feed and the followed vehicle, and
 * adds what only this app has: tunnels, the floors of an open station and platform signs.
 *
 * @param roads brings the map's roads, which buses are laid on; null: they go along their ways as they were sent
 */
internal class Fleet(private val roads: MapRoads? = null, private val rails: RailWays = RailWays.app) {
    /** The vehicle somebody sits in, where their phone has it; null: it goes by its times, as the others do. */
    var own: ((String, VehicleMotion) -> OwnPlaced?)? = null
    /** Whether the last step drew somebody's own vehicle where their phone has it. */
    var hasOwn = false
        private set

    /** Those on the map. */
    @Volatile
    var members: Map<String, VehicleMotion> = emptyMap()
        private set

    var selected: String? = null
        private set

    /** What moves behind a place list goes on; its pins only come before it. */
    var placesInFocus = false

    /** Those of the last step, as the shared fleet has them, with their tunnels, floors and signs. */
    var rows: List<JSONObject> = emptyList()
        private set

    private var scene = JSONObject()
        set(value) {
            field = value
            written = null
        }

    private var written: String? = null

    /** The same for the map's engine. */
    val picture: String
        get() = written ?: scene.toString().also { written = it }

    /** When the next of them goes for want of news (ms). */
    var expiresAt = Long.MAX_VALUE
        private set

    val keys: Set<VehicleKey>
        get() = members.values.mapNotNullTo(HashSet()) { m -> m.vehicle.takeIf { it.tripId.isNotBlank() }?.key }

    private var number: Int? = null
    private var steppedAt = 0L

    @Synchronized
    private fun ask(what: Any): Any? {
        fun question(id: Int, what: Any) =
            Rules.ask(RuleName.VEHICLE_MAP, JSONObject().put("fleet", JSONArray().put(id).put(what)))
        val id = number ?: (question(0, "open") as? Number)?.toInt()?.also { number = it } ?: return null
        return question(id, what)
    }

    @Synchronized
    fun clear() {
        if (number != null) ask("close")
        number = null
        show(emptyMap(), null)
        nothing()
        hasOwn = false
    }

    /**
     * The parts of some in space, in metres round [zero] (engine/rust/crates/coach): one answer for each of [rows],
     * which say how high the land is under them. [scale]: points a metre. Also for the thread that draws.
     */
    @Synchronized
    fun coaches(zero: Coord, zoom: Double, scale: Double, rows: JSONArray): JSONArray? {
        if (number == null) return null
        val stage = JSONObject().put("zero", zero.mapPoint()).put("zoom", zoom).put("scale", scale).put("rows", rows)
        return ask(JSONObject().put("coaches", stage)) as? JSONArray
    }

    private fun nothing() {
        rows = emptyList()
        scene = JSONObject()
    }

    /**
     * Who is on the map by [answer], and how they go. [again]: it was here before, and is asked for another view. Null
     * for one that was overtaken by a later one. For a worker: paths are decoded and measured here.
     */
    suspend fun take(
        answer: FleetAnswer,
        again: Boolean,
        want: FleetWant,
        details: suspend () -> PlatformDetails?,
    ): Map<String, VehicleMotion>? {
        val rows = answer.rows.filter { it.first != want.without }
        val list = JSONArray()
        for ((id, v) in rows) {
            val at = v.point.takeIf { v.hasPoint() && it.usable() } ?: v.from
            val tier = if (id == want.selected) 0 else if (id in want.journey) 1 else 2
            list.put(JSONObject().put("id", id).put("at", at.mapPoint()).put("tier", tier))
        }
        val guest = want.guest
        val guestId = guest?.let { if (it.vehicle.tripId.isBlank()) "#guest" else it.vehicle.key.id }
        val question =
            JSONObject()
                .put("scope", answer.scope)
                .put("time", answer.time?.toUInt()?.toLong())
                .put("clock", answer.received / 1000.0)
                .put("at", JSONArray().put(want.lat).put(want.lon))
                .put("rows", list)
                .put("hold", JSONArray(listOfNotNull(want.hold)))
                .put("again", again)
                .put("guest", guestId?.let { JSONObject().put("id", it).put("over", want.over) })
                .put("limit", want.limit)
        val got = ask(JSONObject().put("answer", question)) as? JSONObject ?: return null
        val shown = got.getJSONArray("show").let { show -> List(show.length()) { rows[show.getInt(it)] } }
        val unknown = got.getJSONArray("new").let { new -> List(new.length(), new::getString) }.toHashSet()
        val marks =
            if (guest != null || shown.any { (id, v) -> id == want.selected || v.line.mode == Mode.MODE_TRAM })
                details()
            else null
        val had = members
        val next = LinkedHashMap<String, VehicleMotion>(shown.size * 2)
        class New(val id: String, val motion: VehicleMotion)
        fun add(id: String, v: Vehicle, time: Int?, received: Long, new: MutableList<New>, from: TimedVehicle? = null) {
            // (all that is said of the journey under way goes by the times as they were told, and so do its trains)
            val isLikely = from == null && id != want.hold && id !in want.journey
            val old =
                had[id]?.takeIf {
                    it.vehicle == v &&
                        it.engineTime == time &&
                        it.receivedAt == received &&
                        it.details === marks &&
                        it.isLikely == isLikely &&
                        it.sourceTrip == from?.trip
                }
            val motion = old ?: VehicleMotion(v, time, from?.trip, received, marks, VehicleBodies.of(v), isLikely)
            next[id] = motion
            if (old == null || id in unknown) new.add(New(id, motion))
        }
        // What runs on rails is on its own track from the first moment it is seen.
        fun records(new: List<New>): JSONArray {
            val sent = new.mapNotNull { n -> n.motion.sent(n.id)?.let { n to it } }
            val placed = rails.place(sent.map { it.second })
            for ((i, one) in sent.withIndex()) one.first.motion.placed = placed?.optJSONObject(i)
            return JSONArray(new.map { it.motion.record(it.id) })
        }
        val new = ArrayList<New>()
        for ((id, v) in shown) add(id, v, answer.time, answer.received, new)
        val keep = got.getJSONArray("keep")
        for (i in 0 until keep.length()) had[keep.getString(i)]?.let { next[keep.getString(i)] = it }
        if (new.isNotEmpty()) put(records(new), answer.received)
        if (guest != null && guestId != null && got.getBoolean("guest")) {
            val one = ArrayList<New>()
            add(guestId, guest.vehicle, guest.time, guest.received, one, guest)
            if (one.isNotEmpty()) put(records(one), guest.received, guest.time?.takeIf { it != 0 }?.toUInt()?.toLong())
        }
        return next
    }

    private fun put(rows: JSONArray, received: Long, since: Long? = null) {
        val put = JSONObject().put("rows", rows).put("clock", received / 1000.0).put("since", since)
        ask(JSONObject().put("put", put))
    }

    /** What [take] found is on the map from now on. */
    fun show(next: Map<String, VehicleMotion>, selected: String?) {
        members = next
        this.selected = selected
        expiresAt = next.values.minOfOrNull { it.receivedAt + VEHICLE_EXPIRE_MS } ?: Long.MAX_VALUE
    }

    /** Moves them on: the next [rows] and [picture]. How long it is good for (ms); -1: until something else changes. */
    fun step(view: FleetView): Long {
        steppedAt = view.nowMs
        hasOwn = false
        if (members.isEmpty()) {
            nothing()
            return -1L
        }
        val clock = view.nowMs / 1000.0
        roads?.look(view)
        val bounds = view.bounds?.takeIf { it.southWest.usable() && it.northEast.usable() }
        val ridden = own?.let { own -> members.firstNotNullOfOrNull { (id, motion) -> own(id, motion) } }
        val step =
            JSONObject()
                .put("now", view.engineNowS.takeIf { it.isFinite() })
                .put("clock", clock)
                .put("view", bounds?.wire())
                .put("focus", selected)
                .put("reduced", view.reducedMotion)
                .put(
                    "own",
                    ridden?.let {
                        JSONObject()
                            .put("record", it.record)
                            .put("f", it.share)
                            .put("speed", it.shown.speed)
                            .put("jumped", it.shown.jumped)
                            .put("entry", it.shown.isEntering)
                    },
                )
        val pace =
            JSONObject()
                .put("running", true)
                .put("scale", view.pxPerMetre.toDouble())
                .put("edge", view.edgeMarginM.takeIf { it >= 0.0 && bounds != null })
                .put("open", view.open?.takeIf { it.southWest.usable() && it.northEast.usable() }?.wire())
        val place =
            JSONObject()
                .put("clock", clock)
                .put("zoom", view.zoom)
                .put("view", bounds?.wire())
                .put("pad", VIEW_PAD_M)
                .put("check", view.tunnels != null)
                .put("ahead", true)
                .put("roads", roads != null)
                .put("focus", selected)
                .put("reduced", view.reducedMotion)
                .put("pace", pace)
        var got = ask(JSONObject().put("frame", JSONArray().put(step).put(place))) as? JSONObject ?: return -1L
        hasOwn = ridden != null
        val gone = got.getJSONArray("gone")
        if (gone.length() > 0) show(members - List(gone.length(), gone::getString).toSet(), selected)
        got.optJSONArray("checks")?.let { checks ->
            place.put("levels", levels(checks, view.tunnels))
            got = ask(JSONObject().put("place", place)) as? JSONObject ?: return -1L
        }
        if (got.optBoolean("lay")) roads?.lay()
        val placed = got.getJSONArray("rows").let { rows -> List(rows.length(), rows::getJSONObject) }
        rows = placed.filter { row -> members[row.getString("id")]?.let { stand(row, it, view) } == true }
        val focus = selected?.takeIf { it in members }
        scene =
            JSONObject()
                .put("rows", JSONArray(rows))
                .put("anyZoom", true)
                .put("focus", focus)
                .put("carried", ridden?.shown?.id)
                .put("aside", placesInFocus || focus != null)
                .put("reduced", view.reducedMotion)
                .put("strong", view.highContrast)
                .put("art", VehicleBodies.ART)
        return got.optLong("wait", -1L)
    }

    /** Which of two that meet is under the ground. */
    private fun levels(checks: JSONArray, tunnels: TunnelNetwork?): JSONArray {
        fun level(probe: JSONObject): JSONObject {
            val rail = members[probe.getString("id")]?.rail == true
            val (a, b) = probe.getJSONArray("at") to probe.getJSONArray("toward")
            return JSONObject().put("under", rail && tunnels != null && tunnels.onTunnel(axis(a, b), 0))
        }
        return JSONArray(
            List(checks.length()) { i ->
                checks.getJSONArray(i).let {
                    JSONArray().put(level(it.getJSONObject(0))).put(level(it.getJSONObject(1)))
                }
            },
        )
    }

    private fun axis(a: JSONArray, b: JSONArray) =
        doubleArrayOf(a.getDouble(0), a.getDouble(1), b.getDouble(0), b.getDouble(1))

    /** What [row] stands on and in: tunnels, an open station's floor, a platform. Whether it is seen on that floor. */
    private fun stand(row: JSONObject, motion: VehicleMotion, view: FleetView): Boolean {
        val cars = row.optJSONArray("cars")
        val under =
            if (cars == null || !motion.rail || view.tunnels == null) emptyList()
            else
                List(cars.length()) { i ->
                    cars.getJSONArray(i).let { view.tunnels.onTunnel(axis(it.getJSONArray(1), it.getJSONArray(0)), 0) }
                }
        val level = view.levels
        val look = level?.let {
            fun place(p: JSONArray) = coord(p.getDouble(0), p.getDouble(1))
            val ends =
                if (cars == null) listOf(place(row.getJSONArray("at")).let { it to it })
                else
                    List(cars.length()) { i ->
                        cars.getJSONArray(i).let { place(it.getJSONArray(0)) to place(it.getJSONArray(1)) }
                    }
            level.look(ends, under, marked = row.getString("id") == selected)
        }
        if (level != null && look != null) {
            if (look.badge <= 0.0) return false
            if (look.standsHere) row.put("z", level.height)
            if (cars != null) row.put("hidden", JSONArray(look.hidden))
            row.put("strength", row.optDouble("strength", 1.0) * look.badge)
        }
        row.put("tunnel", JSONArray(under.mapIndexed { i, isUnder -> isUnder && look?.clear?.get(i) != true }))
        if (row.getString("id") == selected) {
            val to = row.getJSONArray("to")
            motion.approachAt(coord(to.getDouble(0), to.getDouble(1)))?.let {
                val sectors = JSONArray()
                for ((i, sign) in it.labels.withIndex()) {
                    val at = JSONArray().put(it.coordinates[i * 2]).put(it.coordinates[i * 2 + 1])
                    sectors.put(JSONArray().put(sign.name).put(at))
                }
                row.put("platform", JSONObject().put("to", to).put("sectors", sectors))
            }
        }
        return true
    }

    /** Where a camera that goes along with [key] looks, [ahead] seconds from [nowMs]. */
    fun followPoint(key: VehicleKey, ahead: Double, nowMs: Long, reducedMotion: Boolean): Coord? {
        if (key.id != selected || key.id !in members) return null
        val seconds = if (reducedMotion) 0.0 else ahead + (nowMs - steppedAt).coerceAtLeast(0L) / 1000.0
        val seat = ask(JSONObject().put("seat", JSONObject().put("id", key.id).put("ahead", seconds)))
        val at = (seat as? JSONObject)?.getJSONArray("at") ?: return null
        return coord(at.getDouble(0), at.getDouble(1))
    }

    /** How far along the way to which stop each vehicle is drawn. */
    fun shownHops(): Map<String, Pair<Int, Double>> {
        if (members.isEmpty()) return emptyMap()
        val shown = ask(JSONObject().put("shown", JSONObject.NULL)) as? JSONObject ?: return emptyMap()
        return shown.keys().asSequence().associateWith { id ->
            val mark = shown.getJSONObject(id)
            mark.getInt("seq") to if (mark.getBoolean("stands")) 1.0 else mark.getDouble("f")
        }
    }
}
