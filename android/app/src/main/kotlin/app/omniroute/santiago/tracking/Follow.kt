package app.omniroute.santiago.tracking

import android.content.Context
import android.content.Intent
import android.location.Location
import android.net.ConnectivityManager
import android.os.SystemClock
import android.util.Base64
import android.util.Log
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.journeys.lineLabel
import app.omniroute.santiago.kante.KanteException
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.OnboardRef
import kante.v1.PlaceRef
import kante.v1.PlanRequest
import kante.v1.Trip
import kante.v1.TripRequest
import kante.v1.VehiclesRequest
import kante.v1.WalkRequest
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/**
 * Following a journey: where you are on it, live. Started by you (start()), it runs a foreground location service while
 * you have given location permission (the trip's notification on the lock screen, GPS while the screen is off), else
 * places you by the live timetable while the app is open. The rides' trips are asked of Kante every 30 s while the trip
 * is on (from 30 min before to 30 min after); a walk you leave for another way is rerouted from where you are. It
 * survives process death: the journey is kept in storage, and restore() (the app opening, or the service restarted by
 * the system) picks it up again, or clears it once the trip is over.
 *
 * Beyond the first pass (docs/android-tracking.md has the detail):
 *  - Coarse fixes are steadied by a GpsFilter before they reach the tracker (the web's gps-filter.ts).
 *  - Another vehicle than planned: the fixes are matched against the planned rides and the vehicles around you (Vehicles +
 *    GetTrip). Two answers in a row naming one trip make a [RideOffer] in the state, with the journey from on board it
 *    already planned: acceptRideOffer() follows it, dismissRideOffer() leaves that vehicle alone.
 *  - "Adjust to how I walk" (preferences(autoSpeed = true)): the walking pace is measured from the fixes and reported
 *    with [onSpeed]; nothing but each stretch's day, seconds and metres is kept.
 *  - preferences() hands over the three settings tracking reads: see [FollowPrefs], [BackgroundMode].
 *
 * Everything runs on the main thread.
 */
object Follow {
    private const val TAG = "Follow"
    private const val PREFS = "santiago.follow"
    private const val PREFS_SETTINGS = "santiago.follow.settings"
    private const val PREFS_PACE = "santiago.follow.pace"

    private val mutable = MutableStateFlow<FollowState?>(null)
    val state: StateFlow<FollowState?> = mutable.asStateFlow()

    /** Translates the notification's words (the app sets it from its dictionary; English otherwise). */
    @Volatile
    var translate: (String) -> String = { it }

    /** The engine client; made when first needed unless the app sets its own. */
    var client: KanteClient? = null
    private fun kante(): KanteClient = client ?: KanteClient().also { client = it }

    /**
     * Your usual walking pace (km/h) as measured, with "Adjust to how I walk" on (preferences(autoSpeed = true)). Called
     * when there is enough walking measured (3 stretches, 8 min), when it changes by more than 0.05 km/h, and once after
     * start()/restore()/turning the setting on. The app picks the slider stop with [presetFor] and sets the speed, as the
     * web does at the next start.
     */
    var onSpeed: (Double) -> Unit = {}

    private val scope by lazy { CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate) }
    private var session: Session? = null
    private var serviceOn = false
    /** The service was refused or went: the app's own location updates take over while it is on screen. */
    private var serviceFailed = false
    private var visible = true
    private var appCtx: Context? = null

    // ---------------------------------------------------------------- the app's settings

    @Volatile
    internal var prefs = FollowPrefs()
    private var prefsLoaded = false
    private var prefsDirty = false

    /**
     * The settings tracking reads (the web's tripNotice, alightBuzz, autoSpeed). Call it whenever they change and once at
     * start (pass `context` the first time at least, so they are kept for the service the system may restart: without it
     * they live in this process only until the next start/restore). Defaults when never called: tripNotice and alightBuzz
     * on, autoSpeed off.
     *
     * With tripNotice off the foreground service is not left running unless the get-off alert needs it (alightBuzz): then
     * with the minimum notification Android requires, nothing of the trip on the lock screen; with both off it is not
     * started at all. See [BackgroundMode]. A running trip follows the change at once.
     */
    fun preferences(tripNotice: Boolean, alightBuzz: Boolean, autoSpeed: Boolean, context: Context? = null) {
        val old = prefs
        prefs = FollowPrefs(tripNotice, alightBuzz, autoSpeed)
        prefsLoaded = true
        context?.let { appCtx = it.applicationContext }
        savePrefs()
        if (old.autoSpeed && !autoSpeed) forgetPace()
        if (!old.autoSpeed && autoSpeed) { reportedKmh = Double.NaN; reportPace() }
        val app = appCtx
        val s = session
        if (s != null && app != null) {
            applyBackground(app)
            s.recompute()
        }
    }

    private fun loadPrefs(app: Context) {
        appCtx = app
        if (prefsLoaded) { if (prefsDirty) savePrefs(); return }
        val p = app.getSharedPreferences(PREFS_SETTINGS, Context.MODE_PRIVATE)
        prefs = FollowPrefs(p.getBoolean("tripNotice", true), p.getBoolean("alightBuzz", true), p.getBoolean("autoSpeed", false))
        prefsLoaded = true
    }

    private fun savePrefs() {
        val app = appCtx ?: run { prefsDirty = true; return }
        prefsDirty = false
        app.getSharedPreferences(PREFS_SETTINGS, Context.MODE_PRIVATE).edit()
            .putBoolean("tripNotice", prefs.tripNotice).putBoolean("alightBuzz", prefs.alightBuzz).putBoolean("autoSpeed", prefs.autoSpeed)
            .apply()
    }

    /** How tracking goes on with the app out of sight now (see [BackgroundMode]). */
    internal fun backgroundMode(app: Context): BackgroundMode {
        if (!prefsLoaded) loadPrefs(app)
        return FollowPolicy.background(prefs, FollowService.hasLocation(app))
    }

    /** Stops or starts the service, or changes its notification, as the settings now ask. */
    private fun applyBackground(app: Context) {
        val s = session ?: return
        when (backgroundMode(app)) {
            BackgroundMode.NONE -> {
                if (serviceOn || FollowService.running != null) runCatching { app.stopService(Intent(app, FollowService::class.java)) }
                syncForeground()
            }
            else -> {
                if (s.tracker.arrivedForGood) return
                if (FollowService.running == null) startService(app) else FollowNotifications.update(app, mutable.value)
            }
        }
    }

    // ---------------------------------------------------------------- walking pace

    private val meter = PaceMeter { commitStretch(it) }
    private var book: PaceBook? = null
    private var bookLoaded = false
    private var forgetPending = false
    private var reportedKmh = Double.NaN

    /** What is measured: the stored stretches (once there is a context to read them with) and those since. */
    private fun paceBook(): PaceBook {
        val app = appCtx
        if (app != null && !bookLoaded) {
            bookLoaded = true
            val store = app.getSharedPreferences(PREFS_PACE, Context.MODE_PRIVATE)
            if (forgetPending) { forgetPending = false; store.edit().clear().apply() }
            else book = PaceBook(PaceBook.decode(store.getString("walks", null)).walks + (book?.walks ?: emptyList()))
        }
        return book ?: PaceBook().also { book = it }
    }

    private fun commitStretch(st: Stretch) {
        if (!prefs.autoSpeed) return
        val b = paceBook()
        b.add(st, System.currentTimeMillis() / 86_400_000L)
        appCtx?.getSharedPreferences(PREFS_PACE, Context.MODE_PRIVATE)?.edit()?.putString("walks", b.encode())?.apply()
        reportPace()
    }

    private fun reportPace() {
        if (!prefs.autoSpeed) return
        val kmh = paceBook().usualKmh() ?: return
        if (!reportedKmh.isNaN() && abs(kmh - reportedKmh) < 0.05) return
        reportedKmh = kmh
        onSpeed(kmh)
    }

    /** "Adjust to how I walk" went off: what was measured is deleted. */
    private fun forgetPace() {
        meter.drop()
        book = PaceBook()
        reportedKmh = Double.NaN
        val app = appCtx
        if (app != null) app.getSharedPreferences(PREFS_PACE, Context.MODE_PRIVATE).edit().clear().apply()
        else forgetPending = true // (no context to delete with yet: what is stored goes when there is)
    }

    /** The walking pace measured so far (km/h), or null while there is too little of it (or the setting is off). */
    fun walkingPaceKmh(): Double? = if (prefs.autoSpeed) paceBook().usualKmh() else null

    /**
     * Which stop of the walking-speed slider a usual pace belongs to, seen from the stop in use (`presets`, `currentKmh`:
     * km/h). It only moves on when the pace is clearly past the halfway point to the next stop, so a pace near a boundary
     * does not flip the speed back and forth. Returns the preset's km/h.
     */
    fun presetFor(usualKmh: Double, currentKmh: Double, presets: List<Double>): Double {
        if (presets.isEmpty()) return currentKmh
        return presets[PaceStops.stopFor(usualKmh, PaceStops.indexOf(currentKmh, presets), presets)]
    }

    // ---------------------------------------------------------------- start, stop, restore

    /** Follow `journey` from `from` to `to` (the names shown). Replaces any trip followed before. Ask for location
     *  (and on Android 13+ notification) permission first: without location it follows by the timetable alone. */
    fun start(context: Context, journey: Journey, from: String, to: String) {
        val app = context.applicationContext
        loadPrefs(app)
        session?.close()
        val s = Session(app, journey, from, to, System.currentTimeMillis(), arrived = false)
        session = s
        save(app, s)
        s.begin()
        serviceFailed = false
        startService(app)
        syncForeground()
        reportedKmh = Double.NaN
        reportPace()
    }

    /** Stop following: the service, its notification and the stored trip go. */
    fun stop(context: Context) {
        val app = context.applicationContext
        session?.close()
        session = null
        mutable.value = null
        meter.stop()
        ForegroundLocation.stop()
        app.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().clear().apply()
        runCatching { app.stopService(Intent(app, FollowService::class.java)) }
        FollowNotifications.cancelAll(app)
    }

    /**
     * Picks up a trip kept from before process death (call from the activity's onCreate; the service calls it when the
     * system restarts it). A trip that is over is cleared, with any notification left of it. With `startService` and
     * location permission, the location service is started again (only from the app in the foreground).
     */
    fun restore(context: Context, startService: Boolean = true) {
        val app = context.applicationContext
        loadPrefs(app)
        if (session == null) {
            val p = app.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val journey = p.getString("journey", null)?.let { b ->
                runCatching { Journey.parseFrom(Base64.decode(b, Base64.NO_WRAP)) }.getOrNull()
            }
            if (journey == null) {
                p.edit().clear().apply()
                if (!serviceOn) FollowNotifications.cancelAll(app)
                return
            }
            val started = p.getLong("startedAt", 0)
            val s = Session(app, journey, p.getString("from", "") ?: "", p.getString("to", "") ?: "", started, arrived = p.getBoolean("arrived", false))
            val now = System.currentTimeMillis()
            // over: 30 min after its end. A journey without times (nothing to say when it ends) is let go 6 h after it began.
            val over = s.model.end?.let { now > it + 30 * 60_000 } ?: (started > 0 && now > started + 6 * 3_600_000L)
            if (over) { stop(app); return }
            session = s
            s.begin()
            reportedKmh = Double.NaN
            reportPace()
        }
        if (startService) startService(app)
        syncForeground()
    }

    /** A location from the service, or from the app's own location updates while the service is not running. */
    fun onLocation(location: Location) {
        val now = System.currentTimeMillis()
        // the fix's own time on the phone's clock (GPS time can be off from it)
        val age = if (location.elapsedRealtimeNanos > 0) (SystemClock.elapsedRealtimeNanos() - location.elapsedRealtimeNanos) / 1_000_000 else 0L
        val fix = Fix(
            ll = LL(location.latitude, location.longitude),
            acc = if (location.hasAccuracy()) location.accuracy.toDouble() else 100.0,
            t = now - max(0L, age),
            bearing = if (location.hasBearing()) location.bearing else null,
            speed = if (location.hasSpeed()) location.speed else null,
        )
        // walking pace is measured from every real fix, trip or not (the fixes as the phone gave them)
        if (prefs.autoSpeed) meter.fix(fix)
        session?.onFix(fix)
    }

    /** Whether the app is on screen: without the service, live times are not asked while it is not. Optional. */
    fun setAppVisible(visible: Boolean) {
        this.visible = visible
        if (visible) session?.wake() else if (!serviceOn) meter.stop()
        syncForeground()
    }

    /**
     * The app's own location updates, while the app is on screen, a trip is followed and no service does it: with no
     * foreground service by the settings (BackgroundMode.NONE) or one that was refused. They stop with the screen, so
     * nothing follows you in the background.
     */
    internal fun syncForeground() {
        val app = appCtx
        val s = session
        if (app != null && s != null && visible && !serviceOn && FollowService.running == null &&
            !s.tracker.arrivedForGood && (backgroundMode(app) == BackgroundMode.NONE || serviceFailed)
        ) ForegroundLocation.request(app, intervalMs()) else ForegroundLocation.stop()
    }

    /** The place the trip leads to, for a plan: the last walk's end, else the last ride's stop. */
    private fun destinationRef(journey: Journey, to: String): PlaceRef? {
        val z = journey.legsList.lastOrNull() ?: return null
        return (if (z.hasWalk()) PlaceRef.newBuilder().setPos(z.walk.to.pos).setName(z.walk.to.name.ifEmpty { to })
        else PlaceRef.newBuilder().setPos(z.ride.to.quay.pos).setId(z.ride.to.quay.stationId).setName(z.ride.to.quay.stationName)).build()
    }

    /** A plan from where you are to the trip's destination: from on board the ride you are on, else from your
     *  position (or where the timetable places you). The app plans it and starts the journey it picks. */
    fun replanRequest(): PlanRequest? {
        val s = session ?: return null
        val st = mutable.value ?: return null
        val legs = s.journey.legsList
        val dest = destinationRef(s.journey, s.to) ?: return null
        val b = PlanRequest.newBuilder().setTo(dest).setTime((System.currentTimeMillis() / 1000).toInt())
        val leg = legs.getOrNull(st.legIndex)
        if (leg != null && leg.hasRide() && st.onBoard && !st.offRoute && st.missedLeg == null)
            b.setOnboard(OnboardRef.newBuilder().setTripId(leg.ride.tripId).setServiceDate(leg.ride.serviceDate))
        else {
            // (no position in the state: the last fix, as far as it still says anything, else where the leg begins)
            val pos = st.position ?: s.lastFixCoord() ?: return null
            b.setFrom(PlaceRef.newBuilder().setPos(pos))
        }
        return b.build()
    }

    // ---------------------------------------------------------------- another vehicle than planned

    /** The vehicle on offer now (also `state.value?.rideOffer`). */
    val rideOffer: RideOffer? get() = mutable.value?.rideOffer

    /** "Update route": follows the journey from on board the vehicle you are on. false: no offer (it went stale). */
    fun acceptRideOffer(context: Context): Boolean {
        val s = session ?: return false
        val o = s.offer ?: return false
        val from = o.journey.legsList.firstOrNull { it.hasRide() }?.ride?.from?.quay?.stationName?.takeIf { it.isNotEmpty() } ?: s.from
        start(context, o.journey, from, s.to)
        return true
    }

    /** "No": that vehicle is left alone for the rest of the trip. */
    fun dismissRideOffer() { session?.dismissOffer() }

    /**
     * What the app can schedule itself (AlarmManager) for the times while no service follows the trip (BackgroundMode
     * NONE): the get-off alerts, by the live times as last heard, only with alightBuzz on. Call it when the app goes out
     * of sight (and again when new live times come, or on each [state] change you care about) and replace the alarms.
     */
    fun timetableAlerts(now: Long = System.currentTimeMillis()): List<TimedAlert> {
        val s = session ?: return emptyList()
        val st = mutable.value ?: return emptyList()
        if (!prefs.alightBuzz) return emptyList()
        return TimetableAlerts.stopAlerts(s.model, st.legIndex, st.arrived, now, translate)
    }

    // ---------------------------------------------------------------- the service

    internal fun intervalMs(): Long {
        val s = session ?: return 0
        val st = mutable.value ?: return 1000
        val now = System.currentTimeMillis()
        return when {
            st.arrived -> 0
            (s.model.first ?: now) - now > 10 * 60_000 -> 30_000
            st.onBoard && !st.getOffNext -> 3000
            else -> 1000
        }
    }

    internal fun serviceStarted() { serviceOn = true; serviceFailed = false; session?.wake(); syncForeground() }

    internal fun serviceStopped(@Suppress("UNUSED_PARAMETER") service: FollowService) {
        serviceOn = false
        serviceFailed = session != null
        syncForeground()
    }

    private fun startService(app: Context) {
        if (backgroundMode(app) == BackgroundMode.NONE) return // timetable and the app's own location, while it is open
        if (session?.tracker?.arrivedForGood == true) return
        try {
            app.startForegroundService(Intent(app, FollowService::class.java))
        } catch (e: Exception) {
            Log.w(TAG, "could not start the location service", e)
            serviceFailed = true
        }
    }

    private fun save(app: Context, s: Session) {
        app.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            .putString("journey", Base64.encodeToString(s.journey.toByteArray(), Base64.NO_WRAP))
            .putString("from", s.from).putString("to", s.to)
            .putLong("startedAt", s.startedAt)
            .putBoolean("arrived", s.tracker.arrivedForGood)
            .apply()
    }

    // ---------------------------------------------------------------- one trip followed

    /** The vehicles around you, as candidates, and when they are asked for next. */
    private class Near {
        var cands: List<RideDetect.Candidate> = emptyList()
        var ok = false
        var crowded = false
        var busy = false
        var next = 0L
        var idle = 0
        var hit = false
    }

    private class Session(
        val app: Context,
        var journey: Journey,
        val from: String,
        val to: String,
        val startedAt: Long,
        arrived: Boolean,
    ) {
        val trips = HashMap<String, LiveTrip>()
        val reroutes = HashMap<Int, Reroute>()
        private val lines = HashMap<String, List<LL>>()
        private val decode: (String) -> List<LL> = { e -> lines.getOrPut(e) { decodeLL(e) } }
        var version = 0
        var model = buildModel(journey, trips, reroutes, version, decode)
        val tracker = Tracker().also { if (arrived) it.markArrived() }
        val rerouter = WalkRerouter()
        private val filter = GpsFilter()
        /** The fixes as the phone gave them (what ride detection reads), and the one the tracker last took. */
        private val rawFixes = ArrayDeque<Fix>()
        private var fix: Fix? = null
        private var liveAt: Long? = null
        private var offline = false
        private var noneSince = 0L
        private var otherVehicle = false
        private var lastDetect = 0L
        private var arrivedAt: Long? = if (arrived) System.currentTimeMillis() else null
        private val jobs = ArrayList<Job>()
        private var liveJob: Job? = null
        private var closed = false

        // another vehicle than planned
        private val detector = OtherVehicleDetector()
        private val near = Near()
        private val tripCache = HashMap<String, Pair<Trip, Long>>()
        private var planning = false
        private var named: Pair<String, Long>? = null
        var offer: RideOffer? = null
            private set

        // what was last said, so each event is said once
        private var prev: FollowState? = null
        private var buzzedTurn = -1 to -1
        private var buzzedGetOff = -1
        private val warned = HashSet<FollowNotice>()
        private var offerSaid = ""
        private var noteKey = ""
        private var interval = -1L

        fun begin() {
            recompute(quiet = true)
            jobs += scope.launch { while (isActive) { delay(tickMs()); recompute() } }
            liveJob = scope.launch { liveLoop() }
        }

        fun close() {
            closed = true
            jobs.forEach { it.cancel() }
            liveJob?.cancel()
        }

        /** Back on screen, or the service started: ask the live times now rather than at the next turn. */
        fun wake() {
            if (closed) return
            liveJob?.cancel()
            liveJob = scope.launch { liveLoop() }
        }

        fun lastFixCoord() = fix?.takeIf { System.currentTimeMillis() - it.t < FIX_STALE_MS }?.ll?.coord()

        private fun tickMs(): Long {
            val now = System.currentTimeMillis()
            val f = fix
            return when {
                (model.first ?: now) - now > 30 * 60_000 -> 60_000
                f != null && now - f.t < 10_000 -> 10_000 // fixes drive it
                else -> 5000
            }
        }

        fun onFix(raw: Fix) {
            if (closed) return
            val now = System.currentTimeMillis()
            // (an older fix than one already seen: a last-known location delivered late)
            if (raw.t < (rawFixes.lastOrNull()?.t ?: Long.MIN_VALUE) - 1000) return
            rawFixes.addLast(raw)
            while (rawFixes.isNotEmpty() && rawFixes.first().t < now - 150_000) rawFixes.removeFirst()
            // the tracker follows the steadied position; a coarse stray the filter leaves out is not counted
            val f = filter.filtered(raw)
            if (f != null) {
                fix = f
                tracker.update(model, f, now) { s, fresh, t, tol ->
                    rerouter.noteFix(model, tracker.track, tracker.arrivedForGood, s, f, fresh, tol, now)
                }
                rerouter.takeAsk()?.let(::reroute)
                // a rerouted walk: when you get to its end, from here at the engine's pace
                tracker.track?.let { t ->
                    val r = reroutes[t.snap.i] ?: return@let
                    val st = model.steps[t.snap.i]
                    val eta = f.t + ((st.lengthKm - t.snap.kmIn) * 1000 * r.sPerM * 1000).toLong()
                    if (abs(eta - r.etaMs) > 20_000) {
                        reroutes[t.snap.i] = r.copy(etaMs = eta)
                        rebuild(geometry = false)
                    }
                }
            }
            if (now - lastDetect >= 5000) { lastDetect = now; detectRide(now) }
            if (tracker.arrivedForGood && arrivedAt == null) { arrivedAt = now; save(app, this) }
            recompute()
        }

        // ------------------------------------------------------------ another vehicle than planned

        /**
         * Moving like a vehicle: on one of the planned rides (nothing to say), on a vehicle around you that is none of them
         * (confirmed twice: an offer with the journey from on board it), or on none that is found (20 s: "On another
         * vehicle?", replan from here). The fixes are the phone's own, not the steadied ones.
         */
        private fun detectRide(now: Long) {
            if (tracker.arrivedForGood) { clearVehicleState(); return }
            val fixes = rawFixes.toList()
            val c = detector.check(fixes, RideDetect.candidates(model), near.cands, near.ok, near.crowded, now)
            near.hit = c.hit
            val d = c.decision
            if (!c.moving) {
                noneSince = 0; otherVehicle = false
                offer?.let { if (now - it.heldAtMs > OFFER_KEEP_MS) offer = null }
                return
            }
            when {
                d is RideDetect.Decision.None -> {
                    if (noneSince == 0L) noneSince = now
                    otherVehicle = now - noneSince >= 20_000
                }
                d is RideDetect.Decision.Unsure -> {}
                else -> { noneSince = 0; otherVehicle = false }
            }
            if (d is RideDetect.Decision.Ride) {
                named = d.cand.key to now
                offer?.let { o -> if (o.key == d.cand.key) offer = o.copy(heldAtMs = now) }
            }
            offer?.let { o ->
                // (on a planned ride after all, on another vehicle, or not seen on it for a while)
                val gone = c.settled || d is RideDetect.Decision.Planned ||
                    (d is RideDetect.Decision.Ride && d.cand.key != o.key) || now - o.heldAtMs > OFFER_KEEP_MS
                if (gone) offer = null
            }
            if (offer == null && !c.settled) lookAround(fixes, now)
            val p = c.proposal
            if (p != null && offer == null && !planning) propose(p, now)
        }

        private fun clearVehicleState() { noneSince = 0; otherVehicle = false; offer = null }

        fun dismissOffer() {
            val o = offer ?: return
            detector.dismiss(o.key)
            offer = null
            recompute()
        }

        /** The vehicles around you and their trips, asked at most every 20 s (less often while none of them fits). */
        private fun lookAround(fixes: List<Fix>, now: Long) {
            if (near.busy || now < near.next || (!serviceOn && !visible) || offline) return
            val win = RideDetect.recentFixes(fixes, now)
            val z = win.lastOrNull() ?: return
            near.idle = if (near.hit) 0 else near.idle + 1
            near.hit = false
            near.busy = true
            val speed = speedOf(win) ?: 0.0
            val heading = NearbyTrips.headingOf(win)
            scope.launch {
                try {
                    val res = kante().vehicles(VehiclesRequest.newBuilder().setBbox(NearbyTrips.boxAround(z.ll, NearbyTrips.halfFor(speed))).build())
                    val picked = NearbyTrips.picks(z.ll, heading, res.vehiclesList, MAX_NEAR)
                    val got = picked.picks.map { p -> async { tripOf(p.tripId, p.serviceDate) } }.awaitAll().filterNotNull()
                    if (closed) return@launch
                    val cands = got.mapNotNull { NearbyTrips.candidateOf(it) }
                    near.cands = cands
                    near.crowded = picked.crowded || got.size != picked.picks.size || cands.size != got.size
                    near.ok = true
                    near.next = System.currentTimeMillis() + 20_000L * (1 + min(2, near.idle))
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    near.ok = false
                    near.next = System.currentTimeMillis() + 30_000
                } finally {
                    near.busy = false
                }
            }
        }

        /** A trip from the engine, from the cache when it was asked for in the last minute. */
        private suspend fun tripOf(id: String, date: String): Trip? {
            val key = tripKey(id, date)
            val now = System.currentTimeMillis()
            tripCache.entries.removeAll { now - it.value.second > 60_000 }
            tripCache[key]?.let { return it.first }
            return try {
                val t = kante().getTrip(TripRequest.newBuilder().setId(id).setDate(date).build())
                tripCache[key] = t to System.currentTimeMillis()
                while (tripCache.size > 30) tripCache.remove(tripCache.keys.first())
                t
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                null
            }
        }

        /** The journey from on board the vehicle named, asked of the engine; offered when it is a sensible way there. */
        private fun propose(p: OtherVehicleDetector.Proposal, now: Long) {
            val key = p.cand.key
            val trip = tripCache[key]?.first ?: return
            val dest = destRef() ?: return
            planning = true
            val req = PlanRequest.newBuilder().setTo(dest).setTime((now / 1000).toInt())
                .setOnboard(OnboardRef.newBuilder().setTripId(trip.tripId).setServiceDate(trip.serviceDate).apply { p.match.nextSeq?.let { setNextSeq(it) } })
                .build()
            scope.launch {
                try {
                    val j = OtherVehicleDetector.best(kante().plan(req))
                    if (closed) return@launch
                    val at = System.currentTimeMillis()
                    val planned = model.rides.map { it.leg.key }.toSet()
                    if (j == null || !OtherVehicleDetector.sensible(j, p.match, key, planned, model.end, at)) {
                        detector.failed(key, at + 120_000)
                        return@launch
                    }
                    // (moved on meanwhile: not seen on it for a while, or you said no)
                    val n = named
                    if (n == null || n.first != key || at - n.second > 20_000 || detector.isDismissed(key)) return@launch
                    val nextName = p.match.nextSeq?.let { sq -> trip.callsList.firstOrNull { it.seq == sq }?.quay?.stationName }
                    offer = RideOffer(
                        key = key, tripId = trip.tripId, serviceDate = trip.serviceDate,
                        line = lineLabel(trip.line).ifEmpty { trip.line.category },
                        headsign = trip.headsign, nextStop = nextName, journey = j, heldAtMs = at,
                    )
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    detector.failed(key, System.currentTimeMillis() + (if (e is KanteException && e.refused) 120_000L else 30_000L))
                } finally {
                    planning = false
                    recompute()
                }
            }
        }

        fun destRef(): PlaceRef? = Follow.destinationRef(journey, to)

        // ------------------------------------------------------------ the model

        private fun rebuild(geometry: Boolean) {
            if (geometry) version++
            journey = applyTrips(journey, trips)
            model = buildModel(journey, trips, reroutes, version, decode)
        }

        private suspend fun liveLoop() {
            while (scope.isActive && !closed) {
                val now = System.currentTimeMillis()
                val first = model.first ?: now
                val end = model.end ?: first
                if (now > end + 30 * 60_000 || (arrivedAt?.let { now - it > 10 * 60_000 } == true)) { Follow.stop(app); return }
                if (!model.live(now)) { delay(min(5 * 60_000L, max(30_000L, first - 30 * 60_000 - now))); continue }
                if (!serviceOn && !visible) { delay(30_000); continue }
                val ok = refresh(now)
                delay(if (ok) 30_000 else 60_000)
            }
        }

        /** Each ride still to come (within the next 90 min) or under way, asked of GetTrip. */
        private suspend fun refresh(now: Long): Boolean {
            offline = runCatching {
                app.getSystemService(ConnectivityManager::class.java)?.activeNetwork == null
            }.getOrDefault(false)
            val ask = model.rides.filter { r ->
                val t1 = r.t1 ?: Long.MAX_VALUE
                val t0 = r.t0 ?: 0
                t1 + 2 * 60_000 >= now && t0 - 90 * 60_000 <= now
            }.distinctBy { it.leg.key }
            if (ask.isEmpty()) { recompute(); return true }
            var anyOk = false
            val answers = ask.map { r ->
                scope.async {
                    try {
                        kante().getTrip(TripRequest.newBuilder().setId(r.leg.tripId).setDate(r.leg.serviceDate).build())
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: KanteException) {
                        if (e.refused) anyOk = true // the engine answered: the trip is not (or no longer) there
                        null
                    } catch (e: Exception) {
                        null
                    }
                }
            }.awaitAll()
            if (closed) return false
            val at = System.currentTimeMillis()
            answers.forEachIndexed { k, trip ->
                if (trip != null) { trips[ask[k].leg.key] = LiveTrip(trip, at); anyOk = true }
            }
            if (anyOk) { liveAt = at; offline = false }
            rebuild(geometry = false)
            recompute()
            return anyOk
        }

        private fun reroute(a: WalkRerouter.Ask) {
            val req = WalkRequest.newBuilder()
                .setFrom(PlaceRef.newBuilder().setPos(a.from.coord()).apply { a.heading?.let { setHeading(it.toFloat()) } })
                .setTo(PlaceRef.newBuilder().apply {
                    a.to?.let { setPos(it.coord()) }
                    a.toQuay?.let { setQuay(it) }
                })
                .setTime((System.currentTimeMillis() / 1000).toInt())
                .apply { a.limitS?.let { setLimitS(it.toFloat()) } }
                .build()
            scope.launch {
                try {
                    val w = kante().planWalk(req)
                    if (closed) return@launch
                    val r = rerouter.answered(a, w, model, tracker.track, fix, System.currentTimeMillis())
                    if (r != null) applyReroute(a.step, w, r)
                } catch (e: CancellationException) {
                    throw e
                } catch (e: KanteException) {
                    rerouter.failed(a, e.refused, System.currentTimeMillis())
                } catch (e: Exception) {
                    rerouter.failed(a, false, System.currentTimeMillis())
                }
                recompute()
            }
        }

        private fun applyReroute(i: Int, w: kante.v1.Walk, r: Reroute) {
            val old = journey.legsList[i].walk
            val leg = Leg.newBuilder().setWalk(w.toBuilder().setKind(old.kind).setDep(old.dep)).build()
            journey = journey.toBuilder().setLegs(i, leg).build()
            reroutes[i] = r
            rebuild(geometry = true)
            val st = model.steps[i] as? FootStep ?: return
            val f = fix ?: return
            val own = st.line.subList(st.walkedPoints, st.line.size)
            val near = Geo.projectOnto(own, Geo.cumKm(own), f.ll) ?: return
            val kmIn = st.cum[st.walkedPoints] + near.km
            tracker.rebase(model, Snap(i, kmIn, model.km0[i] + kmIn, near.d, near.d))
            save(app, this)
        }

        fun recompute(quiet: Boolean = false) {
            if (closed) return
            val now = System.currentTimeMillis()
            val s = describe(model, tracker, fix, now, Extras(
                from = from, to = to, startedAt = startedAt, rerouting = rerouter.asking, liveAt = liveAt,
                offline = offline, otherVehicle = otherVehicle, arrived = tracker.arrivedForGood, rideOffer = offer,
            ))
            mutable.value = s
            if (!quiet) events(s) else seed(s)
            prev = s
            notify(s, now)
            val ms = intervalMs()
            if (ms != interval) { interval = ms; FollowService.running?.request(ms); Follow.syncForeground() }
        }

        private fun seed(s: FollowState) {
            warned += s.notices
            if (s.getOffNext) buzzedGetOff = s.legIndex
            s.walk?.let { buzzedTurn = s.legIndex to it.stepIndex }
            offerSaid = s.rideOffer?.key.orEmpty()
        }

        private fun events(s: FollowState) {
            val p = prev ?: return seed(s)
            val tr = Follow.translate
            val prefs = Follow.prefs
            if (s.arrived && !p.arrived) {
                Haptics.play(app, Buzz.ARRIVED)
                if (FollowPolicy.mayAlert(prefs)) FollowNotifications.alert(app, tr("Arrived"), s.to)
                return
            }
            if (s.legIndex > p.legIndex) Haptics.play(app, Buzz.LEG)
            if (s.getOffNext && buzzedGetOff != s.legIndex) {
                buzzedGetOff = s.legIndex
                // "Vibrate before your stop": the buzz, and the alert for the screen off
                if (FollowPolicy.mayBuzzGetOff(prefs)) {
                    Haptics.play(app, Buzz.GET_OFF)
                    FollowNotifications.alert(app, tr("Get off at the next stop"), s.nextStop ?: "")
                }
            }
            val g = s.walk
            if (s.gps && g != null && g.distanceM <= 15 && g.distanceM < g.leftM && buzzedTurn != (s.legIndex to g.stepIndex)) {
                buzzedTurn = s.legIndex to g.stepIndex
                Haptics.play(app, Buzz.TURN)
            }
            warned.retainAll(s.notices)
            for (n in s.notices - warned) {
                warned += n
                if (n == FollowNotice.OTHER_VEHICLE) continue // only shown: it is a question, not an alarm
                Haptics.play(app, Buzz.WARN)
                if (!FollowPolicy.mayAlert(prefs)) continue
                FollowNotifications.alert(app, FollowText.title(s, tr).takeIf { n == FollowNotice.OFF_ROUTE || n == FollowNotice.MISSED }
                    ?: tr(if (n == FollowNotice.CANCELLED) "A ride is cancelled" else "Not enough time to change"), tr("Replan from here?"))
            }
            // another vehicle found, with its journey: said once per vehicle
            val o = s.rideOffer
            if (o == null) offerSaid = "" else if (o.key != offerSaid) {
                offerSaid = o.key
                Haptics.play(app, Buzz.LEG)
                if (FollowPolicy.mayAlert(prefs)) FollowNotifications.alert(app, tr("On another vehicle?"), "${o.line} ${tr("to")} ${o.headsign}")
            }
        }

        private fun notify(s: FollowState, now: Long) {
            if (!serviceOn) return
            if (!Follow.prefs.tripNotice) return // the quiet notification of the service says nothing of the trip and is never changed
            val tr = Follow.translate
            val key = FollowText.title(s, tr) + "|" + FollowText.body(s, now, tr) + "|" + (s.tripProgress * 50).toInt() + "|" + s.legEndMs + "|" + s.nextDepMs
            if (key == noteKey) return
            noteKey = key
            FollowNotifications.update(app, s)
        }
    }

    /** How long an offer stays without the fixes fitting its vehicle (ms). */
    private const val OFFER_KEEP_MS = 90_000L
    /** At most this many vehicles around you are asked for. */
    private const val MAX_NEAR = 6
}
