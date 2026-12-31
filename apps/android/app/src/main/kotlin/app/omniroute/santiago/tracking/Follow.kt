package app.omniroute.santiago.tracking

import android.content.Context
import android.content.Intent
import android.location.Location
import android.os.SystemClock
import android.util.Base64
import android.util.Log
import app.omniroute.santiago.i18n.AppLocalization
import app.omniroute.santiago.journeys.held
import app.omniroute.santiago.journeys.lineLabel
import app.omniroute.santiago.journeys.on
import app.omniroute.santiago.journeys.rideKey
import app.omniroute.santiago.journeys.saying
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.kante.KanteException
import app.omniroute.santiago.kante.LiveWire
import app.omniroute.santiago.kante.OwnEngine
import app.omniroute.santiago.live.askRefresh
import app.omniroute.santiago.live.delayMs
import app.omniroute.santiago.live.livePoll
import app.omniroute.santiago.live.lowPower
import app.omniroute.santiago.live.networkAvailability
import app.omniroute.santiago.live.withFirstWalkMoved
import app.omniroute.santiago.map.RailWays
import app.omniroute.santiago.map.platformIndex
import app.omniroute.santiago.transfers.directionsUnavailable
import app.omniroute.santiago.transfers.refineTransfers
import java.util.UUID
import kante.v1.Journey
import kante.v1.Leg
import kante.v1.PlaceRef
import kante.v1.PlanOptions
import kante.v1.PlanRequest
import kante.v1.Trip
import kante.v1.TripRequest
import kante.v1.VehiclesRequest
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.cancel
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import org.json.JSONObject

/**
 * Following a journey: where you are on it, live. Started by you (start()), it runs a foreground location service while
 * you have given location permission (the trip's notification on the lock screen, GPS while the screen is off), else
 * places you by the live timetable while the app is open. The rides' trips are asked of Kante every 30 s while the trip
 * is on (from 30 min before to 30 min after); a walk you leave for another way is rerouted from where you are. It
 * survives process death: the journey is kept in storage, and restore() (the app opening, or the service restarted by
 * the system) picks it up again, or clears it once the trip is over.
 *
 * Beyond the first pass (docs/android-tracking.md has the detail):
 * - Coarse fixes are steadied by a GpsFilter before they reach the tracker (the web's gps-filter.ts).
 * - Another vehicle than planned: the fixes are matched against the planned rides and the vehicles around you
 *   (CachedVehicles + GetTrip). Two answers in a row naming one trip make a [RideOffer] in the state, with the journey
 *   from on board it already planned: acceptRideOffer() follows it, dismissRideOffer() leaves that vehicle alone.
 * - "Adjust to how I walk" (preferences(autoSpeed = true)): the walking pace is measured from the fixes and reported
 *   with [onSpeed]; nothing but each stretch's day, seconds and metres is kept.
 * - preferences() supplies alert settings and the routing options for all replans, including walks.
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
    @Volatile var translate: (String) -> String = { it }

    /** The engine client; made when first needed unless the app sets its own. */
    var client: KanteClient? = null

    private fun kante(): KanteClient = client ?: KanteClient(local = appCtx?.let(OwnEngine::of)).also { client = it }

    /**
     * Your usual walking pace (km/h) as measured, with "Adjust to how I walk" on (preferences(autoSpeed = true)).
     * Called when there is enough walking measured (3 stretches, 8 min), when it changes by more than 0.05 km/h, and
     * once after start()/restore()/turning the setting on. The app picks the slider stop with [presetFor] and sets the
     * speed, as the web does at the next start.
     */
    var onSpeed: (Double) -> Unit = {}

    /** Said once on screen: the followed ride goes by the times of the vehicle they are on now. */
    var onRide: (String) -> Unit = {}

    /**
     * The vehicle you sit in, by this phone's own movement (docs/own-vehicle.md). The map tells it of the vehicles
     * around and draws it where it is; the followed trip goes by its times.
     */
    internal val own = OwnVehicle(details = { appCtx?.let { platformIndex(it) }?.details })

    /** They go in a vehicle: which one it is shows only in good fixes. */
    internal val wantsGps = MutableStateFlow(false)

    private var session: Session? = null
    /** Told of the trip that is followed, now and whenever its ways are others. Null: none is followed any more. */
    internal var onWays: (TripModel?) -> Unit = {}
        set(value) {
            field = value
            session?.let { value(it.model) }
        }

    internal val currentKey: String?
        get() = session?.alarmKey

    private var serviceOn = false
    /** The service was refused or went: the app's own location updates take over while it is on screen. */
    private var serviceFailed = false
    private var visible = false
    private var activityLocationActive = false
    private var appCtx: Context? = null

    // ---------------------------------------------------------------- the app's settings

    @Volatile internal var prefs = FollowPrefs()
    private var routingDefaults: PlanOptions? = null
    private var prefsLoaded = false
    private var prefsDirty = false
    private var prefsPersisted = false

    /**
     * The settings tracking reads (the web's tripNotice, alightBuzz, autoSpeed). Call it whenever they change and once
     * at start (pass `context` the first time at least, so they are kept for the service the system may restart:
     * without it they live in this process only until the next start/restore). Defaults when never called: tripNotice
     * and alightBuzz on, autoSpeed off.
     *
     * With tripNotice off the foreground service is not left running unless the get-off alert needs it (alightBuzz):
     * then with the minimum notification Android requires, nothing of the trip on the lock screen; with both off it is
     * not started at all. See [BackgroundMode]. A running trip follows the change at once.
     */
    fun preferences(
        tripNotice: Boolean,
        alightBuzz: Boolean,
        autoSpeed: Boolean,
        context: Context? = null,
        options: PlanOptions? = null,
    ) {
        context?.let { loadPrefs(it.applicationContext) }
        val hadOptions = routingDefaults != null
        val old = prefs
        val changedRouting = options != null && options != routingDefaults
        val next = FollowPrefs(tripNotice, alightBuzz, autoSpeed)
        val changedPrefs = next != old
        prefs = next
        if (options != null) routingDefaults = options
        prefsLoaded = true
        // Skip rewriting santiago.follow.settings on launches where preferences did not change.
        if (changedPrefs || changedRouting || prefsDirty || !prefsPersisted || (options != null && !hadOptions)) {
            savePrefs()
        }
        if (old.autoSpeed && !autoSpeed) forgetPace()
        if (!old.autoSpeed && autoSpeed) {
            reportedKmh = Double.NaN
            reportPace()
        }
        val app = appCtx
        val s = session
        if (s != null && app != null) {
            if (old.tripNotice && !prefs.tripNotice) FollowNotifications.cancelTripAlerts(app)
            // A shared journey may have its own preferences. Keep them on process restore and when
            // only notification switches change, until the user changes actual routing settings.
            if (changedRouting) s.updateRouting(options)
            applyBackground(app)
            s.recompute()
        }
    }

    private fun loadPrefs(app: Context) {
        appCtx = app
        RailWays.app.learn(app.assets::open)
        if (prefsLoaded && !prefsDirty) return
        val p = app.getSharedPreferences(PREFS_SETTINGS, Context.MODE_PRIVATE)
        if (routingDefaults == null) routingDefaults = FollowRouting.decode(p.getString("options", null))
        if (prefsDirty) {
            savePrefs()
            return
        }
        prefs =
            FollowPrefs(
                p.getBoolean("tripNotice", true),
                p.getBoolean("alightBuzz", true),
                p.getBoolean("autoSpeed", false),
            )
        prefsPersisted = p.contains("tripNotice")
        prefsLoaded = true
    }

    private fun savePrefs() {
        val app =
            appCtx
                ?: run {
                    prefsDirty = true
                    return
                }
        prefsDirty = false
        prefsPersisted = true
        app.getSharedPreferences(PREFS_SETTINGS, Context.MODE_PRIVATE)
            .edit()
            .putBoolean("tripNotice", prefs.tripNotice)
            .putBoolean("alightBuzz", prefs.alightBuzz)
            .putBoolean("autoSpeed", prefs.autoSpeed)
            .also { editor -> routingDefaults?.let { editor.putString("options", FollowRouting(it).encode()) } }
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
                if (serviceOn || FollowService.running != null)
                    runCatching { app.stopService(Intent(app, FollowService::class.java)) }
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
    private var lastPaceFix: Fix? = null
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
            if (forgetPending) {
                forgetPending = false
                store.edit().clear().apply()
            } else book = PaceBook(PaceBook.decode(store.getString("walks", null)).walks + (book?.walks ?: emptyList()))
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
        lastPaceFix = null
        book = PaceBook()
        reportedKmh = Double.NaN
        val app = appCtx
        if (app != null) app.getSharedPreferences(PREFS_PACE, Context.MODE_PRIVATE).edit().clear().apply()
        else forgetPending = true // (no context to delete with yet: what is stored goes when there is)
    }

    /** The walking pace measured so far (km/h), or null while there is too little of it (or the setting is off). */
    fun walkingPaceKmh(): Double? = if (prefs.autoSpeed) paceBook().usualKmh() else null

    /**
     * Which stop of the walking-speed slider a usual pace belongs to, seen from the stop in use (`presets`,
     * `currentKmh`: km/h). It only moves on when the pace is clearly past the halfway point to the next stop, so a pace
     * near a boundary does not flip the speed back and forth. Returns the preset's km/h.
     */
    fun presetFor(usualKmh: Double, currentKmh: Double, presets: List<Double>): Double {
        if (presets.isEmpty()) return currentKmh
        return presets[PaceStops.stopFor(usualKmh, PaceStops.indexOf(currentKmh, presets), presets)]
    }

    // ---------------------------------------------------------------- start, stop, restore

    /**
     * Follow `journey` from `from` to `to` (the names shown). Replaces any trip followed before. Ask for location (and
     * on Android 13+ notification) permission first: without location it follows by the timetable alone.
     */
    fun start(
        context: Context,
        journey: Journey,
        from: String,
        to: String,
        options: PlanOptions? = null,
        publicRequest: Boolean = false,
        startsElsewhere: Boolean = true,
    ) {
        val app = context.applicationContext
        loadPrefs(app)
        val before = session
        before?.close()
        own.follow(null)
        FollowNotifications.cancelAlerts(app)
        val s =
            Session(
                app,
                journey,
                from,
                to,
                System.currentTimeMillis(),
                options = options,
                publicRequest = publicRequest,
                startsElsewhere = startsElsewhere,
            )
        if (before?.leadsWhere(s) == true) s.goesOnFrom(before)
        session = s
        serviceFailed = false
        save(app, s)
        s.begin()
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
        onWays(null)
        own.follow(null)
        meter.stop()
        lastPaceFix = null
        ForegroundLocation.stop()
        app.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().clear().apply()
        FollowAlarm.clear(app)
        runCatching { app.stopService(Intent(app, FollowService::class.java)) }
        FollowNotifications.cancelAll(app)
    }

    /** A Stop action belonging to an earlier journey must never end the new one. */
    internal fun stopIfCurrent(context: Context, key: String) {
        if (key.isBlank()) return
        val active = currentKey ?: context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString("alarmKey", null)
        if (active == key) stop(context)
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
            val journey =
                p.getString("journey", null)?.let { b ->
                    runCatching { Journey.parseFrom(Base64.decode(b, Base64.NO_WRAP)) }.getOrNull()
                }
            if (journey == null || journey.legsCount == 0) {
                if (p.all.isNotEmpty()) {
                    p.edit().clear().apply()
                    FollowAlarm.clear(app)
                    if (!serviceOn) FollowNotifications.cancelAll(app)
                } else {
                    // Normal cold start with no saved trip: avoid rewriting empty prefs and
                    // skip 5 NotificationManager Binder IPCs when nothing was active.
                    FollowAlarm.clear(app)
                }
                return
            }
            val started = p.getLong("startedAt", 0)
            val s =
                Session(
                    app,
                    journey,
                    p.getString("from", "") ?: "",
                    p.getString("to", "") ?: "",
                    started,
                    known =
                        Tracker.Known.parse(p.getString("known", null)).let {
                            it.copy(arrived = it.arrived || p.getBoolean("arrived", false))
                        },
                    options = FollowRouting.decode(p.getString("options", null)),
                    publicRequest = p.getBoolean("publicRequest", false),
                    startsElsewhere = p.getBoolean("startsElsewhere", true),
                    alarmKey = p.getString("alarmKey", null) ?: UUID.randomUUID().toString(),
                )
            s.getOff.state = p.getString("getOff", null)
            // over: 30 min after its end. A journey without times (nothing to say when it ends) is let go 6 h after it
            // began.
            val over =
                s.model.end?.let { EngineClock.nowMs() > it + 30 * 60_000 }
                    ?: (started > 0 && System.currentTimeMillis() > started + 6 * 3_600_000L)
            if (over) {
                s.close()
                stop(app)
                return
            }
            session = s
            if (!p.contains("alarmKey")) save(app, s)
            s.begin()
            reportedKmh = Double.NaN
            reportPace()
        }
        if (startService) startService(app)
        syncForeground()
    }

    /** A location from the service, or from the app's own location updates while the service is not running. */
    fun onLocation(location: Location) {
        if (!visible && !serviceOn) return
        val now = System.currentTimeMillis()
        val fix = location.validFix(now, SystemClock.elapsedRealtimeNanos()) ?: return
        own.fix(fix)
        wantsGps.value = own.status.wantsGps
        if (session == null && !prefs.autoSpeed) return
        // walking pace is measured from every real fix, trip or not (the fixes as the phone gave them)
        if (prefs.autoSpeed && FixPolicy.accept(lastPaceFix, fix, now)) {
            lastPaceFix = fix
            meter.fix(fix)
        }
        session?.onFix(fix)
    }

    /** Whether the app is on screen: without the service, live times are not asked while it is not. Optional. */
    fun setAppVisible(visible: Boolean) {
        this.visible = visible
        if (!visible) activityLocationActive = false
        if (!visible && !serviceOn) {
            meter.stop()
            lastPaceFix = null
        }
        session?.wake()
        syncForeground()
    }

    /**
     * While the visible activity already subscribes to fixes and passes them to [onLocation], let that subscription
     * serve the trip too. Release this before pausing it so the service can take over.
     */
    fun setActivityLocationActive(active: Boolean) {
        if (activityLocationActive == active) return
        activityLocationActive = active
        FollowService.running?.request(intervalMs())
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
        if (
            app != null &&
                s != null &&
                visible &&
                !activityLocationActive &&
                !serviceOn &&
                FollowService.running == null &&
                !s.tracker.arrivedForGood &&
                (backgroundMode(app) == BackgroundMode.NONE || serviceFailed)
        )
            ForegroundLocation.request(app, intervalMs())
        else ForegroundLocation.stop()
    }

    /**
     * A plan from where you are to the trip's destination: from on board the ride you are on, else from your position,
     * the last stop you can have been at ([startOnward]) or where the timetable places you. The app plans it and starts
     * the journey it picks. [been]: at how many of the places on the way they say they have been; null: as it looks.
     */
    fun replanRequest(been: Int? = null): PlanRequest? {
        val s = session ?: return null
        val st = mutable.value ?: return null
        s.supersedeProposal()
        return s.routing.replan(st, s.planStart(st), EngineClock.nowMs(), been)
    }

    // ---------------------------------------------------------------- another vehicle than planned

    /** The vehicle on offer now (also `state.value?.rideOffer`). */
    val rideOffer: RideOffer?
        get() = mutable.value?.rideOffer

    /**
     * "Update route": follows the journey from on board the vehicle of [offer], the one they tapped, and of no other.
     * [been]: at how many of the places on the way they have been; the offer is planned again on this phone where it
     * was made for others. null: nobody could ask, it is taken as offered.
     */
    suspend fun acceptRideOffer(context: Context, offer: RideOffer, been: Int?): RideTaken {
        val s = session ?: return RideTaken.ENDED
        val (taken, journey) = s.take(offer, been)
        if (taken != RideTaken.TAKEN) return taken
        val from =
            journey.legsList.firstOrNull { it.hasRide() }?.ride?.from?.quay?.stationName?.takeIf { it.isNotEmpty() }
                ?: s.from
        start(context, journey, from, s.to, s.routing.options, startsElsewhere = false)
        return RideTaken.TAKEN
    }

    /** "No": that vehicle is left alone for the rest of the trip. */
    fun dismissRideOffer() {
        session?.dismissOffer()
    }

    /** Future get-off alerts by the most recent live timetable. [FollowAlarm] books them automatically. */
    fun timetableAlerts(now: Long = EngineClock.nowMs()): List<TimedAlert> {
        val s = session ?: return emptyList()
        val st = mutable.value ?: return emptyList()
        if (!prefs.alightBuzz || st.offRoute || st.missedLeg != null) return emptyList()
        return TimetableAlerts.stopAlerts(s.model, st.legIndex, st.arrived, now, translate).map {
            it.onPhone(EngineClock.offsetMs.value)
        }
    }

    /**
     * A cold alarm receiver validates the saved session without opening the trip or starting a service. A session that
     * is live in this process answers through [wakeForAlarm] first, so this is only the timetable-only path.
     */
    internal fun mayDeliverAlarm(context: Context, key: String): Boolean {
        val app = context.applicationContext
        loadPrefs(app)
        if (key.isEmpty() || !prefs.alightBuzz) return false
        val p = app.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        return p.getString("alarmKey", null) == key && p.contains("journey") && !p.getBoolean("arrived", false)
    }

    /**
     * A stop alarm fired for [key] while its session runs live in this process (on screen or with the service). The
     * main-thread tick may have slept with the CPU, so the session re-evaluates now: the live rules (current leg, off
     * route, missed, arrived, setting) decide, and the live alert shares the booking's claim, so at most one alert per
     * exit. false: no live session for [key]; the receiver delivers from the booking. [evenUnseen]: "Get off now",
     * which the session also says when it is neither on screen nor served.
     */
    internal fun wakeForAlarm(key: String, evenUnseen: Boolean = false): Boolean {
        val s = session ?: return false
        if (key.isEmpty() || s.alarmKey != key || (!visible && !serviceOn && !evenUnseen)) return false
        s.wake()
        return true
    }

    /** A trip that still wants the location service: one is followed and it is not over. */
    internal fun followsUnfinishedTrip(): Boolean = session?.tracker?.arrivedForGood == false

    // ---------------------------------------------------------------- the service

    /** Since when they have been going (elapsed ms), stop by stop. */
    private var goingSince: Long? = null

    internal fun intervalMs(): Long {
        goingSince = if (own.status.isGoing) goingSince ?: EngineClock.elapsedMs() else null
        if (visible && activityLocationActive) return 0
        val s = session ?: return 0
        val st = mutable.value ?: return 1000
        val ms = FixPolicy.intervalMs(st, s.model.first, EngineClock.nowMs(), visible)
        return when {
            ms <= 1_000 -> ms
            own.status.isNearExit -> 1_000
            // (it is not clear yet which one: a few close fixes, and it is; else they were in vain)
            own.key == null && goingSince?.let { EngineClock.elapsedMs() - it < QUICK_MS } == true -> min(ms, 2_000)
            else -> ms
        }
    }

    internal fun serviceStarted() {
        serviceOn = true
        serviceFailed = false
        appCtx?.let(FollowNotifications::cancelTimetable)
        session?.wake()
        syncForeground()
    }

    internal fun serviceStopped(service: FollowService) {
        if (FollowService.running != null && FollowService.running !== service) return
        serviceOn = false
        serviceFailed = session != null
        session?.wake()
        if (!visible) {
            meter.stop()
            lastPaceFix = null
        }
        syncForeground()
    }

    private fun startService(app: Context) {
        if (backgroundMode(app) == BackgroundMode.NONE) return // timetable and the app's own location, while it is open
        if (session?.tracker?.arrivedForGood == true) return
        if (serviceOn && FollowService.running != null) return
        try {
            app.startForegroundService(Intent(app, FollowService::class.java))
        } catch (e: Exception) {
            Log.w(TAG, "could not start the location service", e)
            serviceFailed = true
            session?.wake()
        }
    }

    private fun save(app: Context, s: Session) {
        app.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit()
            .putString("journey", Base64.encodeToString(s.journey.toByteArray(), Base64.NO_WRAP))
            .putBoolean("publicRequest", s.publicRequest)
            .putBoolean("startsElsewhere", s.startsElsewhere)
            .putString("from", s.from)
            .putString("to", s.to)
            .putLong("startedAt", s.startedAt)
            .putString("options", s.routing.encode())
            .putString("alarmKey", s.alarmKey)
            .putBoolean("arrived", s.tracker.arrivedForGood)
            .putString("known", s.tracker.known.json().toString())
            .putString("getOff", s.getOff.state)
            .apply()
    }

    // ---------------------------------------------------------------- one trip followed

    /** The vehicles around you, as candidates, and when they are asked for next. */
    private class Near {
        /** The trips [cands] are of, by key, and when each came (ms, timetable clock). */
        var trips: Map<String, LiveTrip> = emptyMap()
        var cands: List<JSONObject> = emptyList()
        var ok = false
        var crowded = false
    }

    private class Session(
        val app: Context,
        var journey: Journey,
        val from: String,
        val to: String,
        val startedAt: Long,
        options: PlanOptions?,
        var publicRequest: Boolean,
        val startsElsewhere: Boolean = true,
        val alarmKey: String = UUID.randomUUID().toString(),
        known: Tracker.Known = Tracker.Known(),
    ) {
        var routing = FollowRouting(options ?: routingDefaults ?: PlanOptions.getDefaultInstance())
            private set

        private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
        // A session changes time base on the main thread, alongside all cached timestamps.
        private var clockOffset = EngineClock.offsetMs.value

        private fun timetableNow() = System.currentTimeMillis() + clockOffset

        val trips = HashMap<String, LiveTrip>()
        private val seen = HashMap<String, Long>()
        val reroutes = HashMap<Int, Reroute>()
        private val lines = HashMap<String, List<LL>>()
        private val decode: (String) -> List<LL> = { e -> lines.getOrPut(e) { decodeLL(e) } }
        var version = 0
        var model = buildModel(journey, trips, reroutes, version, decode)
        val tracker = Tracker(startsElsewhere, known)
        /** What is kept of it for when the app is closed. */
        private var kept = known
        val rerouter = WalkRerouter()
        private val filter = GpsFilter()
        /** The fixes as the phone gave them (what ride detection reads), and the one the tracker last took. */
        private val rawFixes = ArrayDeque<Fix>()
        private var rawTaken: Fix? = null
        private var fix: Fix? = null
        private var liveAt: Long? = null
        private var offline = false
        private var arrivedAt: Long? = if (known.arrived) EngineClock.elapsedMs() else null
        private var liveJob: Job? = null
        private var tickJob: Job? = null
        private var nearbyJob: Job? = null
        private var walkJob: Job? = null
        private var transferJob: Job? = null
        private var transfersDue = false
        // Only in memory, for the path finder. Persist and show the safe journey while it works.
        private val movedWalks = mutableMapOf<Int, Leg>()
        private val walked = mutableSetOf<Int>()
        private var offerJob: Job? = null
        private var closed = false

        // another vehicle than planned
        private var detector = OtherVehicleDetector()
        /** The rides whose end they have reached. */
        private val reached = mutableSetOf<Int>()
        private val near = Near()
        private val tripCache = HashMap<String, Pair<Trip, Long>>()
        var offer: RideOffer? = null
            private set

        /** The vehicle of the [offer], and where they are on it. */
        private var offeredRide: Pair<Trip, RideDetect.Match>? = null

        // what was last said, so each event is said once
        private var prev: FollowState? = null
        private var buzzedTurn = -1 to -1
        private val warned = HashSet<FollowNotice>()
        private val changes = RideChanges()
        private var previousNews: RideNews? = null
        private var newsModel: TripModel? = null
        private var watchChanges = false
        private var newsAt = 0L
        private var offerSaid = ""
        private var noteKey = ""
        private var interval = -1L

        // the vehicle they sit in
        val getOff = GetOffNow()
        /** The ride of which "Get off now" has been said. */
        private var getOffLeg = -1
        /** The step they have got off from, and those they have been seen on. */
        private var gotOff = tracker.passed

        /** Since when the phone stands still, by the fixes' speed. */
        /** The trip as the engine answered it, and as the place of its vehicle has it. */
        private var ownTrip: Triple<String, Trip, LiveTrip>? = null
        private var ownTimesAt = Long.MIN_VALUE
        private var ownPlanFor: List<Any?> = emptyList()
        private var ownJob: Job? = null
        private var ownAskedAt = Long.MIN_VALUE / 2
        private val steps = OwnSteps(app, own::motion)

        fun begin() {
            onWays(model)
            recompute(quiet = true, forceAlarms = true)
            scope.launch { EngineClock.offsetMs.collect { if (it != clockOffset) clockChanged(it) } }
            syncJobs()
        }

        /** Whether [next] is this trip still, by another journey. */
        fun leadsWhere(next: Session): Boolean {
            val a = model.destination ?: return false
            val b = next.model.destination ?: return false
            return to == next.to && Geo.distKm(a, b) < 0.1
        }

        fun goesOnFrom(before: Session) {
            detector = before.detector.also { it.replanned() }
        }

        /** Another way is being planned. A vehicle offered already may still be taken. */
        fun supersedeProposal() {
            offerJob?.cancel()
            offerJob = null
            detector.superseded()
        }

        fun close() {
            closed = true
            steps.stop()
            scope.cancel()
        }

        fun updateRouting(options: PlanOptions) {
            val next = routing.updated(options)
            if (routing === next) return
            invalidatePlans(next)
            refreshTransfers()
            save(app, this)
        }

        private fun invalidatePlans(next: FollowRouting) {
            routing = next
            // Invalidate first. Cancellation can resume a coroutine immediately on the main thread.
            offerJob?.cancel()
            offerJob = null
            offer = null
            detector.routingChanged()
            walkJob?.cancel()
            walkJob = null
            transferJob?.cancel()
            rerouter.reset()
        }

        /**
         * Rebase measurements together. No sample from the old time base can imply a sudden jump in speed, an old
         * vehicle proposal, or an alarm for a departure that just moved.
         */
        private fun clockChanged(offset: Long) {
            if (closed) return
            val oldNow = timetableNow()
            val shift = offset - clockOffset
            clockOffset = offset
            invalidatePlans(FollowRouting(routing.options))
            nearbyJob?.cancel()
            detector.clockChanged()
            near.ok = false
            rawFixes.clear()
            rawTaken = null
            filter.reset()
            tracker.clockChanged()
            liveAt = liveAt?.plus(shift)
            trips.replaceAll { _, live -> live.copy(at = live.at + shift) }
            reroutes.replaceAll { _, r -> r.copy(etaMs = r.etaMs + shift) }
            rebuild(geometry = false)
            val now = timetableNow()
            fix = fix?.let { it.copy(t = it.t + shift) }?.takeIf { now - it.t in 0L until FIX_STALE_MS }
            noteKey = ""
            newsModel = null
            if (model.live(now) != model.live(oldNow)) liveJob?.cancel()
            recompute(quiet = true, forceAlarms = true)
            syncJobs()
        }

        /** Reconcile the service and timetable fallback before pausing or resuming live work. */
        fun wake() {
            if (closed) return
            recompute()
            syncJobs()
        }

        private fun syncJobs() {
            if (!visible && !serviceOn) {
                tickJob?.cancel()
                liveJob?.cancel()
                detector.pause()
                nearbyJob?.cancel()
                offerJob?.cancel()
                walkJob?.cancel()
                transferJob?.cancel()
                ownJob?.cancel()
                steps.stop()
                rerouter.reset()
                return
            }
            if (tickJob?.isActive != true) {
                tickJob = scope.launch {
                    while (isActive) {
                        delay(tickMs())
                        recompute()
                    }
                }
            }
            if (liveJob?.isActive != true) liveJob = scope.launch { liveLoop() }
            if (transfersDue && transferJob?.isActive != true) refreshTransfers()
        }

        fun planStart(st: FollowState): PlanStart? {
            val here = st.position?.takeIf { st.gps }?.ll()
            return tracker.view?.let { model.startOnward(it, here, timetableNow()) }
                ?: lastFixCoord()?.let { PlanStart.At(PlaceRef.newBuilder().setPos(it).build()) }
        }

        private fun lastFixCoord() = fix?.takeIf { timetableNow() - it.t in 0L until FIX_STALE_MS }?.ll?.coord()

        private fun tickMs(): Long {
            val now = timetableNow()
            val f = fix
            return when {
                (model.first ?: now) - now > 30 * 60_000 -> 60_000
                own.status.isNearExit || own.status.standsAt != null -> 1000
                f != null && now - f.t < 10_000 -> 10_000 // fixes drive it
                else -> 5000
            }
        }

        fun onFix(sample: Fix) {
            if (closed) return
            val now = timetableNow()
            val raw = if (clockOffset == 0L) sample else sample.copy(t = sample.t + clockOffset)
            if (!FixPolicy.accept(rawFixes.lastOrNull(), raw, now)) return
            if (rawFixes.lastOrNull()?.t == raw.t) rawFixes.removeLast()
            rawFixes.addLast(raw)
            while (rawFixes.isNotEmpty() && rawFixes.first().t < now - 150_000) rawFixes.removeFirst()
            // the tracker follows the steadied position; a coarse stray the filter leaves out is not counted
            val f = filter.filtered(raw)
            if (f != null) {
                fix = f
                rawTaken = raw
            }
            tellOfVehicles(raw)
            recompute(observed = true)
        }

        // ------------------------------------------------------------ another vehicle than planned

        /** True: a ride goes by another vehicle from here on. */
        private fun detectRide(now: Long): Boolean {
            val planned = RideDetect.candidates(model, reached)
            val effects =
                detector.check(
                    rawFixes.toList(),
                    planned,
                    near.cands,
                    near.ok,
                    near.crowded,
                    now,
                    tracker.watches,
                    (serviceOn || visible) && !offline,
                )
            effects.look?.let(::lookAround)
            val replaced =
                effects.replace?.let { n ->
                    val found = (effects.decision as? RideDetect.Decision.Ride)?.let { near.trips[it.match.key] }
                    found != null && ride(model.rides[n].index, found)
                } == true
            // (from the vehicle they are on now, where that one took the place of the planned one)
            effects.proposal?.let { propose(it, now) }
            return replaced
        }

        /**
         * They are on [found] in place of the vehicle planned for the ride at [leg]. It goes by that one's times,
         * platforms and way, and that one is asked for from here on, only on this phone: it was found by a position.
         */
        private fun ride(leg: Int, found: LiveTrip): Boolean {
            val next = journey.on(leg, found.trip) ?: return false
            val was = model.steps[leg] as RideStep
            publicRequest = false
            trips[next.getLegs(leg).ride.key] = found
            journey = next
            rebuild(geometry = true)
            // What was said of their stop was by the times of the other one.
            unsayGetOff(leg)
            FollowAlarm.again(app, alarmKey, leg)
            FollowAlarm.again(app, alarmKey, leg, TimetableAlerts.STOP_ID)
            save(app, this)
            liveJob?.cancel()
            syncJobs()
            refreshTransfers()
            if (visible) onRide(sayRide(was, model.steps[leg] as RideStep))
            return true
        }

        private fun sayRide(was: RideStep, now: RideStep): String {
            val by = (now.t0 ?: 0L) - (was.t0 ?: 0L)
            val text =
                when {
                    now.t0 == null || was.t0 == null || abs(by) < 30_000 -> "Looks like you are on another {1}"
                    by > 0 -> "Looks like you are on a later {1}"
                    else -> "Looks like you are on an earlier {1}"
                }
            return translate(text).replace("{1}", lineLabel(now.leg.line).ifEmpty { now.leg.line.category })
        }

        /** Takes the offer [o], through the places on the way after the first [been], and the journey to follow. */
        suspend fun take(o: RideOffer, been: Int?): Pair<RideTaken, Journey> {
            fun gone() =
                when {
                    closed || o.id == declined -> RideTaken.ENDED
                    offer?.id != o.id -> RideTaken.GONE
                    else -> null
                }
            gone()?.let {
                return it to o.journey
            }
            val ride = offeredRide
            if (been == null || o.journey.viaCount == journey.viaCount - been || ride == null)
                return detector.take(o.id, timetableNow()) to o.journey
            val (trip, match) = ride
            val snapshot = routing
            var down = false
            val again =
                try {
                    snapshot.alternative(kante(), journey, trip, match, timetableNow(), mutable.value, been)?.let {
                        OnboardJourney.pick(refineTransfers(app, it, snapshot.options), trip, match.lastSeq)
                    }
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    down = e !is KanteException || !e.refused
                    null
                }
            val taken =
                gone()
                    ?: when {
                        again != null -> detector.take(o.id, timetableNow(), again, model.end)
                        down -> RideTaken.FAILED
                        else -> RideTaken.TOO_LATE
                    }
            return taken to (again ?: o.journey)
        }

        private var declined: Long? = null

        fun dismissOffer() {
            val o = offer ?: return
            declined = o.id
            detector.dismiss(o.key)
            recompute()
        }

        private fun lookAround(look: OtherVehicleDetector.Look) {
            nearbyJob = scope.launch {
                try {
                    val picked = routing.nearby(kante(), look.center, look.half, look.heading, MAX_NEAR)
                    val got =
                        picked.picks.map { p -> async { tripOf(p.tripId, p.serviceDate) } }.awaitAll().filterNotNull()
                    val at = timetableNow()
                    if (closed || !detector.looked(look.id, true, at)) return@launch
                    near.trips = got.associate { tripKey(it.tripId, it.serviceDate) to LiveTrip(it, at) }
                    near.cands = got.map(NearbyTrips::candidateOf)
                    near.crowded = picked.crowded || got.size != picked.picks.size
                    near.ok = true
                } catch (e: CancellationException) {
                    throw e
                } catch (_: Exception) {
                    if (detector.looked(look.id, false, timetableNow())) near.ok = false
                }
            }
        }

        /** A trip from the engine, from the cache when it was asked for in the last minute. */
        private suspend fun tripOf(id: String, date: String): Trip? {
            val key = tripKey(id, date)
            val now = EngineClock.elapsedMs()
            tripCache.entries.removeAll { now - it.value.second > 60_000 }
            tripCache[key]?.let {
                return it.first
            }
            return try {
                val t = kante().cachedTrip(TripRequest.newBuilder().setId(id).setDate(date).build())
                tripCache[key] = t to EngineClock.elapsedMs()
                while (tripCache.size > 30) tripCache.remove(tripCache.keys.first())
                t
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                null
            }
        }

        /**
         * The journey from on board the vehicle named, asked of the engine; offered when it is a sensible way there.
         */
        private fun propose(p: OtherVehicleDetector.Proposal, now: Long) {
            val key = p.match.key
            val trip = near.trips[key]?.trip
            val snapshot = routing
            offerJob = scope.launch {
                var down = false
                val j =
                    try {
                        trip
                            ?.let { snapshot.alternative(kante(), journey, it, p.match, now, prev) }
                            ?.let {
                                OnboardJourney.pick(refineTransfers(app, it, snapshot.options), trip, p.match.lastSeq)
                            }
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        down = e !is KanteException || !e.refused
                        null
                    }
                if (closed || routing !== snapshot) return@launch
                val at = timetableNow()
                if (detector.planned(p.id, j, model.end, at, tracker.watches, down) && j != null && trip != null) {
                    val nextName =
                        p.match.nextSeq?.let { sq -> trip.callsList.firstOrNull { it.seq == sq }?.quay?.stationName }
                    offeredRide = trip to p.match
                    offer =
                        RideOffer(
                            key = key,
                            tripId = trip.tripId,
                            serviceDate = trip.serviceDate,
                            line = lineLabel(trip.line).ifEmpty { trip.line.category },
                            headsign = trip.headsign,
                            nextStop = nextName,
                            journey = j,
                            heldAtMs = at,
                            id = p.id,
                        )
                }
                recompute()
            }
        }

        // ------------------------------------------------------------ the model

        private fun rebuild(geometry: Boolean) {
            if (geometry) version++
            journey = applyTrips(journey, trips)
            // (the journey itself keeps the engine's times: it is what is asked about and kept)
            val mine = ownTrip
            model =
                if (mine == null) buildModel(journey, trips, reroutes, version, decode)
                else
                    (trips + (mine.first to mine.third)).let {
                        buildModel(applyTrips(journey, it), it, reroutes, version, decode)
                    }
            if (geometry) onWays(model)
        }

        // ------------------------------------------------------------ the vehicle they sit in

        /** With the map out of sight nobody else tells of the vehicles around: the phone's own copy does. */
        private fun tellOfVehicles(raw: Fix) {
            val s = own.status
            if (!OwnSwitch.works || !s.isLooking || !s.isGoing || ownJob?.isActive == true) return
            if (EngineClock.elapsedMs() - max(ownAskedAt, own.toldAtMs) < 25_000) return
            ownAskedAt = EngineClock.elapsedMs()
            ownJob = scope.launch {
                try {
                    val box = NearbyTrips.boxAround(raw.ll, NearbyTrips.halfFor(raw.speed?.toDouble() ?: 0.0))
                    own.know(kante().cachedVehicles(VehiclesRequest.newBuilder().setBbox(box).build()).vehiclesList)
                } catch (e: CancellationException) {
                    throw e
                } catch (_: Exception) {
                    // (the followed ride is known without them)
                }
            }
        }

        private fun ownVehicle(now: Long) {
            if (!OwnSwitch.works) return
            own.look()
            val here = tracker.track?.takeIf { !it.off }?.snap?.i ?: 0
            val r = if (model.live(now) && !tracker.arrivedForGood) model.ownRide(own.key, here, gotOff, now) else null
            val leg = r?.let { journey.getLegs(it.index).ride }
            val trip = leg?.let { trips[it.key]?.trip }
            // (which vehicle runs is known only once the lists are read)
            val planFor = listOf(r?.index, leg, trip, leg?.length)
            if (own.plan == null || planFor != ownPlanFor) {
                ownPlanFor = planFor
                own.follow(if (r == null || leg == null) null else model.ownPlan(r, leg, trip, decode))
            }
            val answered = ownTrip?.let { trips[it.first]?.trip !== it.second } == true
            if (answered || ownTrip == null || now - ownTimesAt !in 0L until 5_000L) {
                ownTimesAt = now
                correctTimes()
            }
        }

        /** The followed ride goes by the place of its vehicle; once they are off it the engine's times hold again. */
        private fun correctTimes() {
            val got = own.times()
            val live = got?.let { trips[it.id] }
            val had = ownTrip
            if (
                got == null ||
                    live == null ||
                    model.rides.none { it.leg.key == got.id } ||
                    !isNews(live.trip, got.times)
            ) {
                if (had == null) return
                ownTrip = null
            } else {
                val shown = had?.takeIf { it.first == got.id && it.second === live.trip }?.third?.trip
                if (shown != null && !isNews(shown, got.times)) return
                ownTrip = Triple(got.id, live.trip, LiveTrip(corrected(live.trip, got), live.at))
            }
            rebuild(geometry = false)
        }

        /** "Get off now": as the vehicle comes into their stop, else by the time it is expected there. */
        private fun getOffAlerts(now: Long): List<TimedAlert> {
            if (!OwnSwitch.works || !prefs.alightBuzz) {
                // (switched off as it is being said: the page and the notification say it no longer)
                if (getOffLeg >= 0) unsayGetOff(getOffLeg)
                return emptyList()
            }
            val looks = model.getOffLooks(tracker.view ?: return emptyList())
            val before = getOff.state
            // (off the route, or left behind)
            for (l in looks) if (!l.isAhead && !l.wasOn) unsayGetOff(l.leg)
            for (l in getOff.come(looks, now / 1000.0)) sayGetOffNow(l.leg)
            for (o in getOff.sync(looks, now / 1000.0)) {
                val leg = looks.firstOrNull { it.key == o.key }?.leg ?: continue
                FollowAlarm.again(app, alarmKey, leg)
                // (called off or booked for later: what was said was too early)
                if (o.cancel || o.atS != null) unsayGetOff(leg) else sayGetOffNow(leg)
            }
            if (getOff.state != before) {
                app.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putString("getOff", getOff.state).apply()
            }
            return looks.mapNotNull { l ->
                if (!l.isAhead && !l.wasOn) return@mapNotNull null
                val at = ceil((getOff.booked[l.key] ?: return@mapNotNull null) * 1000).toLong()
                val until = at + TimetableAlerts.NOW_LATE_MS
                if (now >= until) return@mapNotNull null
                val name = (model.steps[l.leg] as RideStep).leg.to.quay.stationName
                TimedAlert(TimetableAlerts.NOW_ID + l.leg, at, translate("Get off now"), name, until)
            }
        }

        private fun unsayGetOff(leg: Int) {
            if (getOffLeg != leg) return
            getOffLeg = -1
            FollowNotifications.cancelGetOff(app)
        }

        private fun sayGetOffNow(leg: Int) {
            // (the word before it has nothing to say any more)
            FollowAlarm.claimLive(app, alarmKey, leg, show = false)
            if (!FollowAlarm.claimLive(app, alarmKey, leg, show = !visible, base = TimetableAlerts.NOW_ID)) return
            getOffLeg = leg
            val name = (model.steps[leg] as RideStep).leg.to.quay.stationName
            if (
                visible || !FollowNotifications.alert(app, translate("Get off now"), name, TimetableAlerts.NOW_LATE_MS)
            ) {
                Haptics.play(app, Buzz.GET_OFF)
            }
        }

        // A lost route cancels the current request. Reconnection bypasses the
        // failure backoff. The trip still expires on time while disconnected.
        private suspend fun liveLoop() =
            networkAvailability(app).collectLatest { connected ->
                val unavailable = !connected
                if (offline != unavailable && !closed) {
                    offline = unavailable
                    recompute()
                }
                while (currentCoroutineContext().isActive && !closed) {
                    val now = timetableNow()
                    val first = model.first ?: now
                    val end = model.end ?: first
                    val poll =
                        journey
                            .livePoll(now, seen, startMs = first, endMs = end)
                            .copy(
                                followed = true,
                                arrived = arrivedAt != null,
                                offline = unavailable,
                                lowPower = app.lowPower(),
                            )
                    val next = LiveWire.poll(poll) ?: return@collectLatest
                    if (
                        (!next.active && now >= end) ||
                            (arrivedAt?.let { EngineClock.elapsedMs() - it > 10 * 60_000 } == true)
                    ) {
                        Follow.stop(app)
                        return@collectLatest
                    }
                    if (!connected || !serviceOn && !visible || next.due.isEmpty()) {
                        delay(next.delayMs())
                        continue
                    }
                    val after =
                        if (refresh(now)) next else LiveWire.poll(poll.copy(failed = true)) ?: return@collectLatest
                    delay(after.delayMs())
                }
            }

        /** Refresh returns an assessment for the full journey, including changes between its rides. */
        private suspend fun refresh(now: Long): Boolean {
            val answer =
                try {
                    val client = kante()
                    askRefresh(
                        listOf(journey),
                        seen,
                        now,
                        if (publicRequest) client::refresh else client::cachedRefresh,
                    )
                } catch (e: CancellationException) {
                    throw e
                } catch (_: Exception) {
                    null
                }
            if (closed) return false
            val at = timetableNow()
            if (answer != null) {
                answer.trips.forEach { (key, t) -> trips[key] = LiveTrip(t.trip, at) }
                if (answer.freshFor(journey, now)) liveAt = at
                offline = false
            }
            val previous = journey
            // Who has not set out yet is told to leave later for a late train, as in the trip itself.
            val said = answer?.said?.get(previous.rideKey())
            val source =
                applyTrips(previous, trips)
                    .let { if (said != null) it.saying(said) else it }
                    .let {
                        if ((prev?.legIndex ?: 0) == 0 && at < secs(previous.dep) && 0 !in walked)
                            it.withFirstWalkMoved()
                        else it
                    }
            if (previous !== source) {
                val first = prev?.legIndex ?: 0
                val safe = FollowTransfers.hideMoved(source, first, routing.options)
                if (safe !== source)
                    for (i in first until source.legsCount) {
                        if (source.getLegs(i) != safe.getLegs(i)) movedWalks.putIfAbsent(i, source.getLegs(i))
                    }
                publishJourney(safe)
            } else rebuild(geometry = false)
            recompute()
            if (previous !== source || (answer != null && transfersDue && transferJob?.isActive != true))
                refreshTransfers()
            return answer != null
        }

        /**
         * Live platform changes can affect a walk before or after a ride. Route from the original endpoints, including
         * the current preferences. Never insert a leg or replace a walked path. If tracking advances while waiting for
         * the answer, discard it and retry for later walks.
         */
        private fun refreshTransfers() {
            transferJob?.cancel()
            val expected = journey
            val active = prev?.legIndex ?: 0
            val first = if (active in walked) active + 1 else active
            movedWalks.keys.removeAll { it < first || it in walked }
            transfersDue = !closed && prev?.arrived != true && expected.legsList.drop(first).any { it.hasWalk() }
            if (!transfersDue || (!visible && !serviceOn)) return
            val source =
                if (movedWalks.isEmpty()) expected
                else
                    expected
                        .toBuilder()
                        .apply {
                            movedWalks.forEach { (i, original) -> setLegs(i, original) }
                        }
                        .build()
            val snapshot = routing
            transferJob = scope.launch {
                val result =
                    try {
                        refineTransfers(
                            app,
                            source,
                            snapshot.options,
                            kante(),
                            allowInsert = false,
                            firstLeg = first,
                            localOnly = !publicRequest,
                        )
                    } catch (e: CancellationException) {
                        throw e
                    } catch (_: Exception) {
                        return@launch // No known path. Keep the explicit warning until the next refresh.
                    }
                if (closed || !isActive || routing !== snapshot || journey !== expected || prev?.arrived == true)
                    return@launch
                if (!FollowTransfers.canApply(expected, result, prev?.legIndex ?: 0, walked)) return@launch
                transfersDue = false
                movedWalks.keys.removeAll { !result.getLegs(it).walk.directionsUnavailable }
                if (result != expected) {
                    publishJourney(result)
                    recompute()
                }
            }
        }

        private fun publishJourney(next: Journey) {
            val changed = FollowTransfers.firstPathChange(journey, next)
            val active = prev?.legIndex ?: 0
            if (journey.getLegs(active).hasWalk() && journey.getLegs(active) != next.getLegs(active)) {
                walkJob?.cancel()
                walkJob = null
                rerouter.reset()
            }
            journey = next
            rebuild(geometry = changed != null)
            if (changed != null) tracker.lineChanged(model, changed, fix, timetableNow())
            save(app, this)
        }

        private fun reroute(a: WalkRerouter.Ask) {
            val snapshot = routing
            walkJob?.cancel()
            walkJob = scope.launch {
                var refused = false
                val w =
                    try {
                        snapshot.detour(kante(), a, timetableNow())
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: KanteException) {
                        refused = e.refused
                        null
                    } catch (_: Exception) {
                        null
                    }
                if (closed || routing !== snapshot) return@launch
                val r = rerouter.answered(a, w, model, tracker.track, fix, timetableNow(), refused)
                if (w != null && r != null) applyReroute(a.step, w, r)
                recompute()
            }
        }

        private fun applyReroute(i: Int, w: kante.v1.Walk, r: Reroute) {
            val old = journey.legsList[i].walk
            val leg = Leg.newBuilder().setWalk(w.toBuilder().setKind(old.kind).setDep(old.dep)).build()
            // The replacement walk starts at a GPS fix, even on a previously public trip.
            publicRequest = false
            // Refresh must keep the scheduled walk metrics even on a journey assembled on this phone.
            journey = journey.held().toBuilder().setLegs(i, leg).build()
            walked += i
            movedWalks.remove(i)
            reroutes[i] = r
            rebuild(geometry = true)
            save(app, this)
            if (transfersDue) refreshTransfers()
        }

        fun recompute(quiet: Boolean = false, forceAlarms: Boolean = false, observed: Boolean = false) {
            if (closed) return
            val now = timetableNow()
            ownVehicle(now)
            tracker.update(
                model,
                fix,
                now,
                rawTaken ?: fix,
                rawFixes,
                own.status,
                rerouter,
                reroutes,
                marginS = routing.options.transferMarginS,
                pace = routing.options.walkSpeed.takeIf { it > 0 }?.toDouble(),
                watched = own.plan != null,
            )
            val view = tracker.view ?: return
            if (observed) {
                if (detectRide(now)) return recompute(quiet, forceAlarms = true)
            } else if (offer != null) detector.tick(now)
            offer = detector.held?.let { offer?.copy(heldAtMs = it) }
            gotOff = tracker.passed
            rerouter.takeAsk()?.let(::reroute)
            tracker.effects?.let { effects ->
                if (!effects.isNull("walked")) walked += effects.getInt("walked")
                effects.getJSONArray("reached").let { ends ->
                    for (k in 0 until ends.length()) reached += ends.getJSONArray(k).getInt(0)
                }
                effects
                    .optJSONObject("eta")
                    ?.takeIf { it.getBoolean("changed") }
                    ?.let { eta ->
                        val i = eta.getInt("step")
                        reroutes[i]?.let { r ->
                            reroutes[i] = r.copy(etaMs = eta.getLong("at"))
                            rebuild(geometry = false)
                        }
                    }
            }
            if (tracker.known != kept) {
                kept = tracker.known
                save(app, this)
            }
            val described =
                describe(
                    model,
                    tracker,
                    fix,
                    now,
                    Extras(
                        from = from,
                        to = to,
                        startedAt = startedAt,
                        rerouting = rerouter.asking,
                        liveAt = liveAt,
                        offline = offline,
                        otherVehicle = detector.other,
                        arrived = tracker.arrivedForGood,
                        rideOffer = offer,
                    ),
                    view,
                )
            val getOffAlerts = getOffAlerts(now)
            val s =
                described.copy(
                    engineJourney = journey,
                    getOffNow = described.onBoard && described.legIndex == getOffLeg,
                )
            if (s.arrived && arrivedAt == null) arrivedAt = EngineClock.elapsedMs()
            if (!s.arrived && !tracker.arrivedForGood) arrivedAt = null
            mutable.value = s
            val canAlert = prefs.alightBuzz && view.getBoolean("canAlert")
            // Booked even while the service runs: its main-thread tick can sleep with the CPU, and an RTC_WAKEUP alarm
            // wakes the session (FollowAlarm -> wakeForAlarm). The live alert and the alarm share one claim per exit.
            FollowAlarm.sync(app, alarmKey, schedule = canAlert || getOffAlerts.isNotEmpty(), force = forceAlarms) {
                val before =
                    if (canAlert) TimetableAlerts.notices(model, view, s.legIndex, false, translate) else emptyList()
                (before + getOffAlerts).map { it.onPhone(clockOffset) }
            }
            updateRideNews(s, now)
            if (visible || serviceOn) {
                if (!quiet) events(s) else seed(s)
                alertAtStop(s, now)
            } else seed(s)
            prev = s
            notify(s, now)
            val ms = intervalMs()
            if (ms != interval) {
                interval = ms
                FollowService.running?.request(ms)
                Follow.syncForeground()
            }
            if (own.status.isNearExit && !s.arrived && (visible || serviceOn)) steps.start() else steps.stop()
        }

        private fun seed(s: FollowState) {
            warned += s.notices
            s.walk?.let { buzzedTurn = s.legIndex to it.stepIndex }
            offerSaid = s.rideOffer?.key.orEmpty()
        }

        private fun updateRideNews(s: FollowState, now: Long) {
            val enabled = !visible && serviceOn && !s.arrived && prefs.tripNotice
            if (
                newsModel === model &&
                    enabled == watchChanges &&
                    prev?.legIndex == s.legIndex &&
                    prev?.riding == s.riding &&
                    (previousNews == null || now - newsAt < 5_000L)
            )
                return
            val first = newsModel == null
            newsModel = model
            watchChanges = enabled
            newsAt = now
            val news = changes.observe(model, s.legIndex, now, enabled, s.riding, translate)
            if (previousNews != news || (first && visible)) {
                FollowNotifications.changes(app, news, now, silent = previousNews?.revision == news?.revision)
                previousNews = news
            }
        }

        private fun alertAtStop(s: FollowState, now: Long) {
            if (!FollowPolicy.mayBuzzGetOff(prefs) || tracker.view?.getBoolean("due") != true) return
            if (!FollowAlarm.claimLive(app, alarmKey, s.legIndex, show = !visible)) return
            val timeout = (s.legEndMs?.minus(now) ?: 5 * 60_000L).coerceAtMost(5 * 60_000L)
            // In the foreground the in-app instruction is already visible. In the background the
            // notification channel plays the vibration. Avoid playing both waveforms at once.
            if (
                visible ||
                    !FollowNotifications.alert(
                        app,
                        translate("Get off at the next stop"),
                        s.nextStop.orEmpty(),
                        timeout,
                    )
            ) {
                Haptics.play(app, Buzz.GET_OFF)
            }
        }

        private fun events(s: FollowState) {
            val p = prev ?: return seed(s)
            val tr = Follow.translate
            val prefs = Follow.prefs
            if (s.arrived && !p.arrived) {
                Haptics.play(app, Buzz.ARRIVED)
                if (FollowPolicy.mayAlert(prefs)) FollowNotifications.alert(app, tr("Arrived"), shownName(s.to, tr))
                return
            }
            if (s.legIndex > p.legIndex) Haptics.play(app, Buzz.LEG)
            val g = s.walk
            if (
                s.gps &&
                    g != null &&
                    g.distanceM <= 15 &&
                    g.distanceM < g.leftM &&
                    buzzedTurn != (s.legIndex to g.stepIndex)
            ) {
                buzzedTurn = s.legIndex to g.stepIndex
                Haptics.play(app, Buzz.TURN)
            }
            warned.retainAll(s.notices)
            for (n in s.notices - warned) {
                warned += n
                if (n == FollowNotice.OTHER_VEHICLE) continue // only shown: it is a question, not an alarm
                if (n == FollowNotice.CANCELLED || n == FollowNotice.STOP_SKIPPED) {
                    // The background notification names all affected rides and follows corrections.
                    if (visible && prefs.tripNotice) Haptics.play(app, Buzz.WARN)
                    continue
                }
                if (!visible && !FollowPolicy.mayAlert(prefs)) continue
                Haptics.play(app, Buzz.WARN)
                if (!FollowPolicy.mayAlert(prefs)) continue
                val title =
                    if (n == FollowNotice.CHANGE_TOO_TIGHT) tr("Not enough time to change") else FollowText.title(s, tr)
                FollowNotifications.alert(app, title, tr("Replan from here?"))
            }
            // another vehicle found, with its journey: said once per vehicle
            val o = s.rideOffer
            if (o == null) offerSaid = ""
            else if (o.key != offerSaid) {
                offerSaid = o.key
                Haptics.play(app, Buzz.LEG)
                if (FollowPolicy.mayAlert(prefs))
                    FollowNotifications.alert(app, tr("On another vehicle?"), "${o.line} ${tr("to")} ${o.headsign}")
            }
        }

        private fun notify(s: FollowState, now: Long) {
            if (!prefs.tripNotice) {
                noteKey = ""
                return
            }
            val standalone = !serviceOn
            if (standalone) {
                // On the normal service path avoid briefly posting both notifications during startup.
                if (!serviceFailed && backgroundMode(app) != BackgroundMode.NONE) return
                if (FollowText.standaloneLifetime(s, now) == null) {
                    if (noteKey.isNotEmpty()) FollowNotifications.cancelTimetable(app)
                    noteKey = ""
                    return
                }
            }
            val tr = Follow.translate
            val key =
                FollowText.title(s, tr) +
                    "|" +
                    FollowText.body(s, now, tr, standalone, AppLocalization.language) +
                    "|" +
                    (s.tripProgress * 50).toInt() +
                    "|" +
                    FollowText.target(s, now) +
                    "|" +
                    (if (!standalone) FollowText.chip(s, now, tr) else "") +
                    "|" +
                    s.upcoming +
                    "|" +
                    standalone
            if (key == noteKey) return
            noteKey = key
            if (standalone) FollowNotifications.timetable(app, s, now) else FollowNotifications.update(app, s)
        }
    }

    /** So long after each departure the fixes come closer together. */
    private const val QUICK_MS = 120_000L
    /** At most this many vehicles around you are asked for. */
    private const val MAX_NEAR = 6
}
