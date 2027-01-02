package app.omniroute.santiago.i18n

import android.content.Context
import app.omniroute.santiago.tracking.Follow
import java.io.IOException
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicLong
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

/** Immutable snapshot observed by Compose (`SantiagoTheme` / `tr`) and non-Compose callers. */
data class TranslationSnapshot(
    val language: String = "en",
    val words: Map<String, String> = emptyMap(),
    val optIn: Boolean = false,
    val loading: Boolean = false,
    val failed: Boolean = false,
)

/**
 * Pure, testable localization engine matching `apps/web/src/translate.ts`:
 * - `"en"`: identity, zero IO/network.
 * - German, French and Italian use the bundled dictionaries and Swiss terminology offline.
 * - Other `languages.json` codes: opt-in limited OkHttp Google Translate fallback strictly for static bundled UI keys,
 *   coalesced into bounded (`<= 100` items, `<= 4500` chars), cancellable batches with on-device caching.
 */
class TranslationEngine(
    private val assets: TranslationAssetSource,
    private val store: TranslationKeyValueStore,
    private val client: GoogleTranslateClient = GoogleTranslateClient(),
    private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.Default),
    private val ioDispatcher: CoroutineDispatcher = Dispatchers.IO,
    private val coalesceDelayMs: Long = 30L,
    private val saveCacheDelayMs: Long = 1500L,
    private val retryDelayMs: Long = 20_000L,
) {
    companion object {
        const val OPT_IN_KEY = "google_translate_opt_in"
        const val MAX_PENDING_QUEUE = 2000
        private const val MAX_CONCURRENT_BATCHES = 2
    }

    private val cache = TranslationCache(store)
    private val lock = Any()
    private val generationCounter = AtomicLong(0L)
    private val batchSemaphore = Semaphore(MAX_CONCURRENT_BATCHES)

    private val offlineMemo = ConcurrentHashMap<String, Map<String, String>>()
    @Volatile private var cachedCatalog: Map<String, String>? = null
    @Volatile private var cachedAllowlist: Set<String>? = null

    private val mutableState =
        MutableStateFlow(
            TranslationSnapshot(
                language = "en",
                words = emptyMap(),
                optIn = store[OPT_IN_KEY] == "true",
            ),
        )
    val state: StateFlow<TranslationSnapshot> = mutableState.asStateFlow()

    // Per-generation mutable state guarded by `lock`
    private var activeGeneration: Long = 0L
    private var activeLanguage: String = "en"
    private val activeWords = LinkedHashMap<String, String>()
    private val pendingQueue = LinkedHashSet<String>()
    private val inFlightKeys = HashSet<String>()
    private val failedKeys = LinkedHashSet<String>()
    private var languageJob: Job? = null
    private var flushJob: Job? = null
    private var saveJob: Job? = null
    private var retryJob: Job? = null
    private var retryDueOnReturn = false
    private var foreground: Boolean = true

    val currentLanguage: String
        get() = mutableState.value.language

    val machineTranslationOptIn: Boolean
        get() = mutableState.value.optIn

    /** Pauses automatic retry wakeups while backgrounded, retrying pending failures on return after cooldown. */
    fun setForeground(active: Boolean) {
        synchronized(lock) {
            if (!active) {
                foreground = false
                return
            }
            if (foreground) return
            foreground = true
            // A failed batch can be waiting for the rest of its flush before the timer even starts.
            if (retryDelayMs <= 0L || retryDueOnReturn) {
                retryDueOnReturn = false
                retryFailedLocked(activeGeneration)
            }
        }
    }

    /** Releases memoized offline dictionaries for languages other than the active one. */
    fun trimInactiveLanguages() {
        val active = currentLanguage
        offlineMemo.keys.removeIf { it != active }
        TranslationAssets.trimInactive(active)
    }

    /** Returns the language catalog (`code -> English name`) from `assets/languages.json`. */
    fun languageCatalog(): Map<String, String> {
        cachedCatalog?.let {
            return it
        }
        val loaded = TranslationAssets.loadLanguages(assets)
        cachedCatalog = loaded
        return loaded
    }

    /** Returns the static allowlist of English UI keys that may be sent when machine translation is opted in. */
    fun staticAllowlist(): Set<String> {
        cachedAllowlist?.let {
            return it
        }
        val loaded = TranslationAssets.loadStaticAllowlist(assets)
        cachedAllowlist = loaded
        return loaded
    }

    /** Grants or revokes user consent for Google machine translation of non-bundled static UI labels. */
    fun setMachineTranslationOptIn(enabled: Boolean) {
        store.put(OPT_IN_KEY, if (enabled) "true" else null)
        val reloadLang: String?
        synchronized(lock) {
            val current = mutableState.value
            if (!enabled) {
                flushJob?.cancel()
                flushJob = null
                retryDueOnReturn = false
                retryJob?.cancel()
                retryJob = null
                saveJob?.cancel()
                saveJob = null
                languageJob?.cancel()
                languageJob = null
                pendingQueue.clear()
                inFlightKeys.clear()
                failedKeys.clear()
                generationCounter.incrementAndGet()
                activeGeneration = generationCounter.get()
                cache.clearAll()
                if (!isBundledLanguage(activeLanguage)) {
                    activeWords.clear()
                }
                mutableState.value =
                    current.copy(
                        optIn = false,
                        words = HashMap(activeWords),
                        loading = false,
                        failed = false,
                    )
                reloadLang = null
            } else {
                mutableState.value = current.copy(optIn = true)
                reloadLang = activeLanguage.takeIf { !isBundledLanguage(it) }
            }
        }
        if (reloadLang != null) {
            setLanguage(reloadLang, force = true)
        }
    }

    /** Switches the active language, cancelling any pending or in-flight requests from the previous language. */
    fun setLanguage(requested: String, force: Boolean = false) {
        val catalog = cachedCatalog ?: DEFAULT_LANGUAGES
        val normalized =
            resolveLanguageCode(requested, catalog.keys) ?: requested.trim().takeIf { it.length in 2..16 } ?: "en"

        val gen: Long
        val needsPrepare: Boolean
        var dirtyCacheToPersist: Pair<String, Map<String, String>>? = null
        synchronized(lock) {
            if (!force && normalized == activeLanguage && mutableState.value.language == normalized) return

            flushJob?.cancel()
            flushJob = null
            retryDueOnReturn = false
            retryJob?.cancel()
            retryJob = null
            if (saveJob?.isActive == true && !isBundledLanguage(activeLanguage) && activeWords.isNotEmpty()) {
                dirtyCacheToPersist = activeLanguage to HashMap(activeWords)
            }
            saveJob?.cancel()
            saveJob = null
            languageJob?.cancel()
            languageJob = null

            pendingQueue.clear()
            inFlightKeys.clear()
            failedKeys.clear()
            activeWords.clear()

            activeLanguage = normalized
            gen = generationCounter.incrementAndGet()
            activeGeneration = gen

            if (normalized == "en") {
                mutableState.value =
                    TranslationSnapshot(
                        language = "en",
                        words = emptyMap(),
                        optIn = store[OPT_IN_KEY] == "true",
                        loading = false,
                        failed = false,
                    )
                needsPrepare = false
            } else {
                // Seed immediate offline dictionary (or memoized full dictionary) synchronously so Follow notifications
                // and initial UI frames have translations without waiting for IO.
                val immediate =
                    if (normalized in OFFLINE_DICTIONARY_LANGUAGES) {
                        offlineMemo[normalized] ?: TranslationAssets.immediateOfflineDictionary(normalized)
                    } else {
                        emptyMap()
                    }
                activeWords.putAll(immediate)
                val alreadyComplete = normalized in OFFLINE_DICTIONARY_LANGUAGES && offlineMemo.containsKey(normalized)
                mutableState.value =
                    TranslationSnapshot(
                        language = normalized,
                        words = HashMap(activeWords),
                        optIn = store[OPT_IN_KEY] == "true",
                        loading = !alreadyComplete,
                        failed = false,
                    )
                needsPrepare = !alreadyComplete
            }
        }

        dirtyCacheToPersist?.let { (langToSave, wordsToSave) ->
            cachedAllowlist?.let { allow ->
                scope.launch(ioDispatcher) { cache.save(langToSave, wordsToSave, allow) }
            }
        }

        if (!needsPrepare) return

        val job = scope.launch {
            prepareLanguage(gen, normalized)
        }
        synchronized(lock) {
            if (activeGeneration == gen) languageJob = job else job.cancel()
        }
    }

    private suspend fun prepareLanguage(gen: Long, language: String) {
        if (language in OFFLINE_DICTIONARY_LANGUAGES) {
            val loaded =
                withContext(ioDispatcher) {
                    offlineMemo.getOrPut(language) {
                        TranslationAssets.loadOfflineDictionary(assets, language)
                    }
                }
            synchronized(lock) {
                if (activeGeneration != gen) return
                activeWords.clear()
                activeWords.putAll(loaded)
                mutableState.value =
                    mutableState.value.copy(
                        language = language,
                        words = HashMap(activeWords),
                        loading = false,
                        failed = false,
                    )
            }
            return
        }

        // Non-bundled language: load catalog, static key allowlist, and on-device cache on IO.
        val (catalog, allowlist, cached) =
            withContext(ioDispatcher) {
                val cat = languageCatalog()
                val allow = staticAllowlist()
                val saved =
                    if (isAllowedLanguageCode(language, cat.keys)) {
                        cache.load(language, allow)
                    } else {
                        emptyMap()
                    }
                Triple(cat, allow, saved)
            }

        val shouldFlush: Boolean
        synchronized(lock) {
            if (activeGeneration != gen) return
            if (!isAllowedLanguageCode(language, catalog.keys)) {
                pendingQueue.clear()
                mutableState.value =
                    mutableState.value.copy(
                        language = language,
                        words = emptyMap(),
                        loading = false,
                        failed = false,
                    )
                return
            }
            for ((k, v) in cached) {
                if (k !in activeWords) activeWords[k] = v
            }
            pendingQueue.removeAll(activeWords.keys)
            pendingQueue.retainAll(allowlist)

            val optedIn = store[OPT_IN_KEY] == "true"
            if (optedIn) {
                // Pre-warm static lock-screen notification words (`FollowText.WORDS`) when opted in.
                for (word in FOLLOW_NOTIFICATION_KEYS) {
                    if (
                        word in allowlist &&
                            word !in activeWords &&
                            word !in inFlightKeys &&
                            pendingQueue.size < MAX_PENDING_QUEUE
                    ) {
                        pendingQueue.add(word)
                    }
                }
            } else {
                pendingQueue.clear()
            }
            shouldFlush = optedIn && pendingQueue.isNotEmpty()
            mutableState.value =
                mutableState.value.copy(
                    language = language,
                    words = HashMap(activeWords),
                    optIn = optedIn,
                    loading = shouldFlush,
                    failed = false,
                )
        }
        if (shouldFlush) scheduleFlush(gen)
    }

    /**
     * Synchronous, thread-safe lookup used by Compose `tr(english)`, `Follow.translate`, and system messages. Never
     * blocks on IO or network; enqueues allowlisted static keys for coalesced background translation if needed.
     */
    fun translate(english: String): String {
        if (english.isEmpty()) return english
        val snapshot = mutableState.value
        val lang = snapshot.language
        if (lang == "en") return english

        TranslateRules.resolveTranslation(english, snapshot.words)?.let {
            return it
        }

        if (!isBundledLanguage(lang) && snapshot.optIn) {
            enqueueIfAllowlisted(lang, english)
        }
        return english
    }

    /** Translates `{1}`, `{2}`, ... static templates and substitutes [args] without sending [args] to any service. */
    fun format(pattern: String, vararg args: Any): String = TranslateRules.formatTemplate(pattern, ::translate, *args)

    /**
     * Asynchronous lookup for non-Compose messages/announcements (`apps/web/src/translate.ts` `APP_LANG.say`). Delivers
     * synchronously when English, offline (`de`/`fr`/`it` loaded), cached, or non-allowlisted.
     */
    suspend fun translateAsync(english: String, timeoutMs: Long = 2500L): String {
        if (english.isEmpty()) return english
        // Wait briefly if the initial offline dictionary asset is still loading.
        val initial = mutableState.value
        if (initial.language == "en") return english
        if (initial.language in OFFLINE_DICTIONARY_LANGUAGES && initial.loading) {
            withTimeoutOrNull(timeoutMs) {
                state.first { snap -> !snap.loading || snap.language != initial.language }
            }
        }
        val current = translate(english)
        if (current != english) return current

        val snap = mutableState.value
        if (isBundledLanguage(snap.language) || !snap.optIn) return english
        val allowlist = cachedAllowlist ?: withContext(ioDispatcher) { staticAllowlist() }
        val key = TranslateRules.allowlistedQueryKey(english, allowlist) ?: return english

        enqueueIfAllowlisted(snap.language, english)
        withTimeoutOrNull(timeoutMs) {
            state.first { next ->
                next.language != snap.language || key in next.words || next.failed
            }
        }
        return TranslateRules.resolveTranslation(english, mutableState.value.words) ?: english
    }

    /** Callback helper matching `APP_LANG.say(text, cb)` in `apps/web/src/translate.ts`. */
    fun say(english: String, callback: (String) -> Unit) {
        val snap = mutableState.value
        if (english.isEmpty() || snap.language == "en") {
            callback(english)
            return
        }
        TranslateRules.resolveTranslation(english, snap.words)?.let {
            callback(it)
            return
        }
        if (isBundledLanguage(snap.language) && !snap.loading) {
            callback(english)
            return
        }
        scope.launch {
            callback(translateAsync(english))
        }
    }

    /** Forces any debounced cache save to complete immediately (useful on lifecycle stop and in tests). */
    fun flushCacheNow() {
        val snapshotToSave: Pair<String, Map<String, String>>?
        synchronized(lock) {
            saveJob?.cancel()
            saveJob = null
            snapshotToSave =
                if (!isBundledLanguage(activeLanguage) && activeWords.isNotEmpty()) {
                    activeLanguage to HashMap(activeWords)
                } else {
                    null
                }
        }
        if (snapshotToSave != null) {
            val allowlist = cachedAllowlist ?: return
            cache.save(snapshotToSave.first, snapshotToSave.second, allowlist)
        }
    }

    private fun enqueueIfAllowlisted(expectedLanguage: String, english: String) {
        val allowlist = cachedAllowlist
        if (allowlist != null) {
            val key = TranslateRules.allowlistedQueryKey(english, allowlist) ?: return
            val genToSchedule: Long?
            synchronized(lock) {
                if (activeLanguage != expectedLanguage || isBundledLanguage(activeLanguage)) return
                if (store[OPT_IN_KEY] != "true") return
                val catalog = cachedCatalog
                if (catalog != null && !isAllowedLanguageCode(activeLanguage, catalog.keys)) return
                if (key in activeWords || key in inFlightKeys || key in pendingQueue || key in failedKeys) return
                if (pendingQueue.size >= MAX_PENDING_QUEUE) return
                pendingQueue.add(key)
                genToSchedule = if (flushJob?.isActive == true) null else activeGeneration
            }
            if (genToSchedule != null) scheduleFlush(genToSchedule)
        } else {
            // `prepareLanguage` is still loading `allowlist` on IO; capture raw candidate ONLY if it passes
            // `isSafeStaticKey`, and `prepareLanguage` intersects `pendingQueue` with `allowlist` before flushing.
            val (_, core, _) = TranslateRules.splitWhitespace(english)
            if (!TranslateRules.isSafeStaticKey(core) || !TranslateRules.isWorthTranslating(core)) return
            val candidate =
                if (!TranslateRules.hasPlaceholders(core)) {
                    val (masked, nums) = TranslateRules.maskNumbers(core)
                    if (nums.isNotEmpty()) masked else core
                } else {
                    core
                }
            if (TranslateRules.isUnitsOrCodeOnly(candidate)) return
            synchronized(lock) {
                if (activeLanguage != expectedLanguage || isBundledLanguage(activeLanguage)) return
                if (store[OPT_IN_KEY] != "true") return
                if (pendingQueue.size < MAX_PENDING_QUEUE) pendingQueue.add(candidate)
            }
        }
    }

    private fun scheduleFlush(gen: Long) {
        synchronized(lock) {
            scheduleFlushLocked(gen)
        }
    }

    private fun scheduleFlushLocked(gen: Long) {
        if (activeGeneration != gen || flushJob?.isActive == true) return
        flushJob = scope.launch {
            if (coalesceDelayMs > 0) delay(coalesceDelayMs)
            flushGeneration(gen)
        }
    }

    private suspend fun flushGeneration(gen: Long) {
        val allowlist = cachedAllowlist ?: withContext(ioDispatcher) { staticAllowlist() }
        val catalog = cachedCatalog ?: withContext(ioDispatcher) { languageCatalog() }

        val language: String
        val drained: List<String>
        val optedIn: Boolean
        synchronized(lock) {
            if (activeGeneration != gen) return
            flushJob = null
            language = activeLanguage
            optedIn = store[OPT_IN_KEY] == "true"
            if (!optedIn || isBundledLanguage(language) || !isAllowedLanguageCode(language, catalog.keys)) {
                pendingQueue.clear()
                return
            }
            drained = pendingQueue.filter { it in allowlist && it !in activeWords && it !in inFlightKeys }
            pendingQueue.clear()
            inFlightKeys.addAll(drained)
            if (drained.isNotEmpty()) {
                mutableState.value = mutableState.value.copy(loading = true)
            }
        }
        if (drained.isEmpty()) return

        val batches = GoogleTranslateClient.partitionBatches(drained)
        var anyFailed = false
        var anyAdded = false

        try {
            for (batch in batches) {
                if (!scope.isActive) break
                val stillCurrent = synchronized(lock) { activeGeneration == gen && store[OPT_IN_KEY] == "true" }
                if (!stillCurrent) break

                val result =
                    try {
                        batchSemaphore.withPermit {
                            withContext(ioDispatcher) {
                                client.translateBatch(
                                    language = language,
                                    queries = batch,
                                    staticKeyAllowlist = allowlist,
                                    allowedLanguages = catalog.keys,
                                    consentGranted = true,
                                )
                            }
                        }
                    } catch (e: CancellationException) {
                        throw e
                    } catch (_: IOException) {
                        anyFailed = true
                        null
                    }

                synchronized(lock) {
                    inFlightKeys.removeAll(batch.toSet())
                    if (activeGeneration != gen) return
                    if (result != null) {
                        for ((k, v) in result) {
                            if (k in allowlist && v.isNotEmpty()) {
                                activeWords[k] = v
                                failedKeys.remove(k)
                                anyAdded = true
                            }
                        }
                    } else {
                        for (k in batch) {
                            if (failedKeys.size < MAX_PENDING_QUEUE) failedKeys.add(k)
                        }
                    }
                }
            }
        } finally {
            synchronized(lock) {
                inFlightKeys.removeAll(drained.toSet())
                if (activeGeneration == gen) {
                    val morePending = pendingQueue.isNotEmpty()
                    mutableState.value =
                        mutableState.value.copy(
                            words = if (anyAdded) HashMap(activeWords) else mutableState.value.words,
                            loading = morePending || inFlightKeys.isNotEmpty(),
                            failed = anyFailed,
                        )
                    if (anyAdded) scheduleCacheSave(gen, language, allowlist)
                    // A failure can arrive just after onStop. Keep the cooldown even for a quick return.
                    if (anyFailed) scheduleRetryLocked(gen)
                    if (morePending) scheduleFlushLocked(gen)
                }
            }
        }
    }

    private fun scheduleCacheSave(gen: Long, language: String, allowlist: Set<String>) {
        if (saveJob?.isActive == true) return
        saveJob =
            scope.launch(ioDispatcher) {
                if (saveCacheDelayMs > 0) delay(saveCacheDelayMs)
                val copy =
                    synchronized(lock) {
                        saveJob = null
                        if (activeGeneration != gen || activeLanguage != language) null else HashMap(activeWords)
                    } ?: return@launch
                cache.save(language, copy, allowlist)
            }
    }

    private fun retryFailedLocked(gen: Long) {
        if (activeGeneration != gen || store[OPT_IN_KEY] != "true" || isBundledLanguage(activeLanguage)) return
        val catalog = cachedCatalog
        if (catalog != null && !isAllowedLanguageCode(activeLanguage, catalog.keys)) return
        val allow = cachedAllowlist
        var movedAny = false
        for (key in failedKeys) {
            if (
                key !in activeWords &&
                    key !in inFlightKeys &&
                    (allow == null || key in allow) &&
                    pendingQueue.size < MAX_PENDING_QUEUE
            ) {
                if (pendingQueue.add(key)) movedAny = true
            }
        }
        failedKeys.clear()
        if (movedAny) scheduleFlushLocked(gen)
    }

    private fun scheduleRetryLocked(gen: Long) {
        if (retryDelayMs <= 0L || retryJob?.isActive == true) return
        retryDueOnReturn = false
        retryJob = scope.launch {
            delay(retryDelayMs)
            synchronized(lock) {
                if (activeGeneration != gen) return@launch
                retryJob = null
                retryDueOnReturn = !foreground
                if (foreground) retryFailedLocked(gen)
            }
        }
    }
}

private val FOLLOW_NOTIFICATION_KEYS: List<String> =
    listOf(
        "now",
        "min",
        "Platform",
        "Stand",
        "Pier",
        "Arrived",
        "Off the route",
        "Missed",
        "Get off at the next stop",
        "Get off now",
        "to",
        "get off at",
        "Change at",
        "Walk to",
        "Arrival",
        "Replan from here?",
        "Next",
        "stops",
        "Leaves",
        "A ride is cancelled",
        "Not enough time to change",
        "On another vehicle?",
        "No connection",
        "Last live update",
        "Trip you follow",
        "Where you are on the trip, and what comes next",
        "Trip alerts",
        "Get off, changes, a ride missed, off the route",
        "Stop",
        "Following your trip",
    )

/**
 * Simple non-Compose localization facade for `Follow.translate`, foreground services, and `Planner` / toast messages.
 *
 * Usage from non-Compose code:
 * - `AppLocalization.initialize(context)` (reads saved `"app-language"` and binds `Follow.translate`)
 * - `AppLocalization.setLanguage(context, code)` (switches active language and binds `Follow.translate`)
 * - `Follow.translate = AppLocalization::translate`
 * - `val msg = AppLocalization.message("Journey saved")` or `AppLocalization.format("Reminder set for {1}", time)`
 */
object AppLocalization {
    private const val I18N_PREFS = "santiago.i18n"
    private const val SHARED_PREFS = "santiago.shared"
    private const val SHARED_LANG_KEY = "app-language"

    private val lock = Any()
    // Default false so cold background starts (DepartureReminder / FollowService) never loop retries.
    private var foreground: Boolean = false

    private data class AppEngine(val context: Context, val engine: TranslationEngine)

    @Volatile private var activeApp: AppEngine? = null
    private val engineInstance
        get() = activeApp?.engine

    /** Updates foreground state without instantiating the engine so retries pause in the background. */
    fun setForeground(active: Boolean) {
        synchronized(lock) {
            foreground = active
            engineInstance?.setForeground(active)
        }
    }

    /** Returns or creates the process-wide [TranslationEngine], binding [Follow.translate] automatically. */
    fun engine(context: Context): TranslationEngine {
        val app = context.applicationContext
        activeApp
            ?.takeIf { it.context === app }
            ?.let {
                return it.engine
            }
        return synchronized(lock) {
            activeApp?.takeIf { it.context === app }?.engine
                ?: run {
                    val created =
                        TranslationEngine(
                            assets = AndroidAssetSource(app),
                            store =
                                SharedPrefsTranslationStore(app.getSharedPreferences(I18N_PREFS, Context.MODE_PRIVATE)),
                        )
                    val savedLang =
                        app.getSharedPreferences(SHARED_PREFS, Context.MODE_PRIVATE)
                            .getString(SHARED_LANG_KEY, null)
                            ?.takeIf { it.length in 2..16 } ?: "en"
                    created.setForeground(foreground)
                    created.setLanguage(savedLang)
                    activeApp = AppEngine(app, created)
                    Follow.translate = ::translate
                    created
                }
        }
    }

    /**
     * Initializes localization (reading saved `"app-language"` when [language] is null) and binds [Follow.translate].
     */
    fun initialize(context: Context, language: String? = null): TranslationEngine {
        val eng = engine(context)
        if (language != null) {
            eng.setLanguage(language)
        }
        Follow.translate = ::translate
        return eng
    }

    /** Switches the active app language and keeps [Follow.translate] synchronized. */
    fun setLanguage(context: Context, language: String) {
        val eng = engine(context)
        eng.setLanguage(language)
        Follow.translate = ::translate
    }

    /** The phone's language list in preference order (`"de-CH"`, `"en-US"`), read on-device only. */
    fun deviceLanguageTags(): List<String> {
        val tags = runCatching {
            val locales = android.content.res.Resources.getSystem().configuration.locales
            (0 until locales.size()).map { locales.get(it).toLanguageTag() }
        }
            .getOrNull()
            .orEmpty()
        return tags.ifEmpty { listOf(java.util.Locale.getDefault().toLanguageTag()) }
    }

    /**
     * Language to offer from the phone's settings, or `null`. Never changes the active language or the Google Translate
     * consent: callers show it as a suggestion; non-[DeviceLanguageSuggestion.offline] codes still need explicit
     * opt-in.
     */
    fun suggestedLanguage(context: Context, preferOffline: Boolean = false): DeviceLanguageSuggestion? =
        suggestDeviceLanguage(deviceLanguageTags(), engine(context).languageCatalog(), preferOffline)

    /** Active Google Translate code (`"en"`, `"de"`, `"fr"`, `"it"`, `"es"`, `"zh-CN"`, ...). */
    val language: String
        get() = engineInstance?.currentLanguage ?: "en"

    /** Releases offline dictionaries for inactive languages without instantiating the engine. */
    fun trimInactiveLanguages() {
        engineInstance?.trimInactiveLanguages() ?: TranslationAssets.trimInactive("en")
    }

    /** Whether the user has explicitly opted in to Google machine translation for non-bundled static UI labels. */
    fun isMachineTranslationOptedIn(context: Context): Boolean = engine(context).machineTranslationOptIn

    /** Sets Google machine translation opt-in consent for non-bundled static UI labels. */
    fun setMachineTranslationOptIn(context: Context, enabled: Boolean) {
        engine(context).setMachineTranslationOptIn(enabled)
    }

    /** Non-Compose synchronous translator suitable directly for `Follow.translate` and UI messages/toasts. */
    fun translate(english: String): String = engineInstance?.translate(english) ?: english

    /**
     * Translates a static status/toast message (including number-masked static messages like `"Reminder set for
     * 14:30"`).
     */
    fun message(english: String): String = translate(english)

    /** Non-Compose numbered template formatter (`"{1} min"`, `"Reminder set for {1}"`). */
    fun format(pattern: String, vararg args: Any): String = TranslateRules.formatTemplate(pattern, ::translate, *args)

    /**
     * Suspending message translation that awaits an in-flight batch (with safe English fallback on timeout/offline).
     */
    suspend fun messageAsync(context: Context, english: String, timeoutMs: Long = 2500L): String =
        engine(context).translateAsync(english, timeoutMs)

    /** Callback translator matching `APP_LANG.say(text, cb)` in `apps/web/src/translate.ts`. */
    fun say(context: Context, english: String, callback: (String) -> Unit) {
        engine(context).say(english, callback)
    }

    /** Picks the best language offered by a backend service (`apps/web/src/translate.ts` `APP_LANG.pick`). */
    fun pick(offered: Collection<String>, fallback: String = "en"): String =
        pickServiceLanguage(language, offered, fallback)
}
