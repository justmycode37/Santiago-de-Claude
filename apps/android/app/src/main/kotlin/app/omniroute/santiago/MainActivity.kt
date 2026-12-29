package app.omniroute.santiago

import android.Manifest
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.hardware.SensorManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.viewModels
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.snapshotFlow
import androidx.core.view.WindowCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import androidx.lifecycle.viewmodel.initializer
import androidx.lifecycle.viewmodel.viewModelFactory
import app.omniroute.santiago.camera.cameraRotationSensor
import app.omniroute.santiago.i18n.AppLocalization
import app.omniroute.santiago.incoming.SharedFields
import app.omniroute.santiago.incoming.appFragment
import app.omniroute.santiago.incoming.bounded
import app.omniroute.santiago.incoming.embeddedJourney
import app.omniroute.santiago.incoming.isJourney
import app.omniroute.santiago.incoming.panelLink
import app.omniroute.santiago.incoming.sharedInApprovedLink
import app.omniroute.santiago.kante.EngineInFront
import app.omniroute.santiago.live.EngineReady
import app.omniroute.santiago.map.BaseMap
import app.omniroute.santiago.map.MapStyles
import app.omniroute.santiago.map.StyleKey
import app.omniroute.santiago.now.NowCache
import app.omniroute.santiago.sports.Sport
import app.omniroute.santiago.sports.SportsSpeed
import app.omniroute.santiago.sports.toSportsFix
import app.omniroute.santiago.system.Position
import app.omniroute.santiago.system.hasLocation
import app.omniroute.santiago.tracking.Follow
import app.omniroute.santiago.ui.SantiagoTheme
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch

class MainActivity : ComponentActivity() {
    private val model by
        viewModels<Planner> {
            viewModelFactory { initializer { Planner(application) } }
        }
    private val position by lazy { Position(this, model::position, ::rawFix) { angle -> model.heading = angle } }

    private fun rawFix(location: android.location.Location) {
        Follow.onLocation(location)
        if (!model.ready) return
        for (sport in Sport.entries) {
            if (model.settings.addons[sport.folder] != true) continue
            val meter = SportsSpeed.of(this, sport)
            if (meter.tracking) {
                val fix = location.toSportsFix()
                lifecycleScope.launch { meter.take(fix) }
            }
        }
    }

    private fun sheetCoversMap(): Boolean =
        sheetHidesMap(
            model.panel,
            model.explorer.active,
            resources.configuration.screenWidthDp.toFloat(),
            model.sheetFraction,
        )

    private fun positionMode(following: Boolean): PositionMode {
        val fix = model.fix
        return foregroundPositionMode(
            panel = model.panel,
            ready = model.ready,
            following = following,
            locating = model.waitingFor != null,
            measuring =
                model.ready &&
                    Sport.entries.any {
                        model.settings.addons[it.folder] == true && SportsSpeed.of(this, it).tracking
                    },
            pickingPin = model.pinTarget != null,
            showingCategory = model.category != null,
            lockPosition = model.lockPosition,
            hasFix = fix != null,
            fixPoint = fix?.point,
            bounds = model.bounds,
            terrainOpen = model.terrainOpen,
            sheetCoversMap = sheetCoversMap(),
        )
    }

    private val cameraHasSensor by lazy { cameraRotationSensor(getSystemService(SensorManager::class.java)) != null }

    private fun positionDemand(following: Boolean): Pair<PositionMode, Boolean> {
        val mode = positionMode(following)
        val fix = model.fix
        val compass =
            needsForegroundCompass(
                panel = model.panel,
                mode = mode,
                hasFix = fix != null,
                fixPoint = fix?.point,
                bounds = model.bounds,
                lockPosition = model.lockPosition,
                faceForward = model.faceForward,
                terrainOpen = model.terrainOpen,
                sheetCoversMap = sheetCoversMap(),
                cameraHasSensor = cameraHasSensor,
            )
        return mode to compass
    }

    private fun listenForLocation(following: Boolean = Follow.state.value != null) {
        if (!lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)) return
        val (mode, compass) = positionDemand(following)
        if (mode != PositionMode.OFF) {
            Follow.setActivityLocationActive(position.configure(mode, compass))
        }
    }

    private var pending: Effect?
        get() = model.pendingPermission
        set(value) {
            model.pendingPermission = value
        }

    private var queuedIntent: Intent? = null
    private var restoringKey: String? = null
    private var backgroundTrimJob: kotlinx.coroutines.Job? = null
    private val permissions =
        registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
            if (hasLocation()) listenForLocation()
            val next = pending
            pending = null
            if (next == Effect.AskLocation) {
                if (hasLocation()) {
                    model.waitingFor?.let { model.locate(it) }
                } else model.locationDenied()
            } else if (next != null) deliver(next)
        }

    override fun onCreate(savedInstanceState: Bundle?) {
        // Kick off Android's background SharedPreferences XML loads before super.onCreate so they
        // overlap with activity setup and edge-to-edge configuration.
        applicationContext.getSharedPreferences("santiago.shared", Context.MODE_PRIVATE)
        applicationContext.getSharedPreferences("santiago.follow", Context.MODE_PRIVATE)
        applicationContext.getSharedPreferences("santiago.follow.settings", Context.MODE_PRIVATE)
        applicationContext.getSharedPreferences("santiago.i18n", Context.MODE_PRIVATE)
        super.onCreate(savedInstanceState)
        restoringKey = savedInstanceState?.getString(TASK_KEY)
        enableEdgeToEdge()
        Follow.client = model.client
        Follow.restore(this, startService = false)
        lifecycleScope.launch { observePositionDemand() }
        model.client.sides?.let { sides -> lifecycleScope.launch { EngineReady(model, sides).run(this@MainActivity) } }
        // Run initialization before setContent so cold starts finish synchronously (no spinner frame)
        // and the first composition already sees the saved theme, language, and any incoming link.
        lifecycleScope.launch {
            val first = !model.ready
            if (first) model.initialize(this@MainActivity, restoringKey)
            val incoming = queuedIntent ?: intent.takeIf { savedInstanceState == null }
            queuedIntent = null
            if (incoming != null && incoming.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY == 0) {
                handleLink(incoming)
            }
            if (first && model.panel == null && Follow.state.value != null) model.openGuidance()
            if (first && model.settings.onboarded && model.panel == null) {
                val styleKey = activeStyleKey()
                val app = applicationContext
                launch(Dispatchers.IO) { MapStyles.prewarm(app, styleKey) }
            }
            repeatOnLifecycle(Lifecycle.State.RESUMED) {
                model.effects.collect { action ->
                    val required = buildList {
                        if ((action is Effect.Follow || action == Effect.AskLocation) && !hasLocation()) {
                            add(Manifest.permission.ACCESS_COARSE_LOCATION)
                            add(Manifest.permission.ACCESS_FINE_LOCATION)
                        }
                        if (
                            Build.VERSION.SDK_INT >= 33 &&
                                (action is Effect.Reminder ||
                                    (action is Effect.Follow &&
                                        (model.settings.prefs.tripNotice || model.settings.prefs.alightBuzz))) &&
                                !canNotify()
                        ) {
                            add(Manifest.permission.POST_NOTIFICATIONS)
                        }
                    }
                    if (required.isEmpty()) deliver(action)
                    else if (pending == null) {
                        pending = action
                        permissions.launch(required.toTypedArray())
                    }
                }
            }
        }
        setContent {
            val user = model.settings
            val dark =
                when (user.theme) {
                    "dark" -> true
                    "light" -> false
                    else -> isSystemInDarkTheme()
                }
            LaunchedEffect(dark) {
                WindowCompat.getInsetsController(window, window.decorView).apply {
                    isAppearanceLightStatusBars = !dark
                    isAppearanceLightNavigationBars = !dark
                }
            }
            SantiagoTheme(user.language, dark) {
                Santiago(model, dark)
            }
        }
        window.decorView.post { EngineInFront.existing()?.firstFrameDrawn() }
    }

    private fun activeStyleKey(): StyleKey {
        val dark =
            when (model.settings.theme) {
                "dark" -> true
                "light" -> false
                else ->
                    (resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) ==
                        Configuration.UI_MODE_NIGHT_YES
            }
        val base = if (model.satellite) BaseMap.AERIAL else if (dark) BaseMap.NIGHT else BaseMap.DAY
        return StyleKey.of(base, dark)
    }

    override fun onStart() {
        super.onStart()
        backgroundTrimJob?.cancel()
        backgroundTrimJob = null
        Follow.setAppVisible(true)
        EngineInFront.of(this)?.started()
        if (Follow.state.value != null) Follow.restore(this)
        if (model.ready) model.library.refreshTrips()
        // Kept with a position: gone after 12 hours or without the permission, also when Now is never opened again.
        if (hasLocation()) NowCache.of(this).dropExpired((System.currentTimeMillis() / 1000).toInt())
        else NowCache.clear(this)
    }

    private suspend fun observePositionDemand() {
        repeatOnLifecycle(Lifecycle.State.RESUMED) {
            if (!hasLocation()) {
                model.fix = null
                model.heading = null
            }
            combine(
                    Follow.state.map { it != null }.distinctUntilChanged(),
                    snapshotFlow {
                        listOf(
                            positionMode(false),
                            model.panel,
                            model.fix?.point,
                            model.bounds,
                            model.lockPosition,
                            model.faceForward,
                            model.terrainOpen,
                            model.sheetFraction >= 0.90f,
                            model.explorer.active,
                        )
                    },
                ) { following, _ ->
                    positionDemand(following)
                }
                .distinctUntilChanged()
                .collect { (mode, compass) ->
                    if (mode != PositionMode.OFF) {
                        Follow.setActivityLocationActive(position.configure(mode, compass))
                    } else {
                        Follow.setActivityLocationActive(false)
                        position.stop()
                    }
                }
        }
    }

    override fun onPause() {
        model.saveTask()
        Follow.setActivityLocationActive(false)
        position.stop()
        SportsSpeed.flush()
        super.onPause()
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putString(TASK_KEY, if (model.ready) model.taskKey else restoringKey)
    }

    override fun onDestroy() {
        backgroundTrimJob?.cancel()
        backgroundTrimJob = null
        if (isFinishing) model.discardTask()
        super.onDestroy()
    }

    override fun onStop() {
        Follow.setAppVisible(false)
        if (!isChangingConfigurations) {
            EngineInFront.existing()?.stopped()
            val styleKey = if (model.ready) activeStyleKey() else null
            MemoryTrim.onUiHidden(styleKey)
            backgroundTrimJob?.cancel()
            // After 15 s in the background, release larger reloadable indexes (platforms, place tiles)
            // without penalizing quick task switches back to the map.
            backgroundTrimJob = lifecycleScope.launch {
                delay(15_000)
                MemoryTrim.onBackgroundPressure()
            }
        }
        super.onStop()
    }

    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        MemoryTrim.onTrimMemory(level, if (model.ready) activeStyleKey() else null)
        EngineInFront.existing()?.onTrimMemory(level)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        if (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return
        if (model.ready) handleLink(intent) else queuedIntent = intent
    }

    private fun handleLink(source: Intent) {
        model.cancelPendingLink()
        if (source.action == "app.omniroute.santiago.FOLLOW") {
            if (Follow.state.value != null) model.openGuidance()
            return
        }
        if (JourneyAlarm.handles(source)) {
            departureForTap(source)?.let(model::openShared)
            return
        }
        val text = source.dataString.orEmpty()
        val sent =
            when {
                source.action == Intent.ACTION_SEND -> {
                    val title = source.getCharSequenceExtra(Intent.EXTRA_SUBJECT)?.toString()?.bounded(500)
                    val body = source.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()?.bounded(4000)
                    if (title == null && body == null) return
                    SharedFields(title, body)
                }
                source.action != Intent.ACTION_VIEW -> return
                source.data?.scheme.equals("geo", ignoreCase = true) -> SharedFields(text = text.bounded(4000))
                else -> null
            }
        val hash =
            if (sent == null) appFragment(text) ?: return
            else sent.text?.let(::embeddedJourney) ?: sent.title?.let(::embeddedJourney).orEmpty()
        val uri = Uri.parse("https://localhost/?$hash")
        val go = uri.getQueryParameter("go")
        val screen = panelLink(hash)
        val place = sent ?: sharedInApprovedLink(text)
        // A shared journey bypasses the intro for this launch. Opening a link is
        // not an answer to the first-visit questions.
        if (model.panel == Panel.Intro && hash.isNotBlank()) model.stack.removeAt(model.stack.lastIndex)
        when {
            screen != null -> model.openPanelLink(screen)
            isJourney(hash) -> model.openLink(hash)
            go == "home" || go == "work" || go == "recent" -> model.launchShortcut(go, uri.getQueryParameter("id"))
            go == "board" -> uri.getQueryParameter("id")?.let(model::station)
            go == "departures" -> model.launchDepartures()
            place != null -> model.openPlace(place, source.action == Intent.ACTION_SEND)
            go == "share" -> model.tell("No place found in what was shared.")
            hash.isNotEmpty() -> model.tell("This link is unavailable")
        }
    }

    private fun deliver(effect: Effect) {
        when (effect) {
            is Effect.Message -> {
                val text = AppLocalization.message(effect.text)
                // (two seconds are enough for one line)
                val shown = if (text.length > 40) Toast.LENGTH_LONG else Toast.LENGTH_SHORT
                Toast.makeText(this, text, shown).show()
            }
            Effect.AskLocation -> model.waitingFor?.let(model::locate)
            is Effect.Browse -> {
                val uri = Uri.parse(effect.url)
                if (uri.scheme !in setOf("https", "http", "tel", "mailto", "geo")) return
                val intent = Intent(if (uri.scheme == "tel") Intent.ACTION_DIAL else Intent.ACTION_VIEW, uri)
                runCatching { startActivity(intent) }.onFailure { model.tell("No app can open this link") }
            }
            is Effect.Share -> {
                val send =
                    Intent(Intent.ACTION_SEND)
                        .setType("text/plain")
                        .putExtra(
                            Intent.EXTRA_TEXT,
                            listOf(effect.description, effect.url).filter(String::isNotBlank).joinToString("\n"),
                        )
                val chooser =
                    Intent.createChooser(send, null)
                        .putExtra(
                            Intent.EXTRA_EXCLUDE_COMPONENTS,
                            arrayOf(ComponentName(this, MainActivity::class.java)),
                        )
                runCatching { startActivity(chooser) }.onFailure { model.tell("Sharing is unavailable") }
            }
            is Effect.Follow -> {
                val preview = model.joinPreview?.takeIf { it.journey === effect.journey }
                if (preview == null && forgetDeparture()) model.reminderRevision++
                Follow.start(
                    this,
                    effect.journey,
                    effect.from.name,
                    effect.to.name,
                    model.travelOptions?.takeIf { preview == null } ?: model.settings.prefs.options(),
                    publicRequest = model.publicFollow(effect),
                )
                preview?.startedAtMs = Follow.state.value?.startedAtMs
                model.openGuidance()
            }
            is Effect.Reminder -> {
                // A permission dialog may have outlived the journey it was opened on.
                val current = model.shareRecord() ?: return
                val active = model.active ?: return
                if (!effect.matches(current, active) || model.panel != Panel.Details) return
                model.tell(toggleReminder(Effect.Reminder(current, active, model.publicReminder)))
                model.reminderRevision++
            }
        }
    }

    private companion object {
        const val TASK_KEY = "santiago.task"
    }
}
