package app.omniroute.santiago

import android.content.Context
import androidx.emoji2.text.DefaultEmojiCompatConfig
import androidx.emoji2.text.EmojiCompat
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.asExecutor
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch

/**
 * Initializes [EmojiCompat] off the main thread after the first map frame so Android 8-12 devices still render newer
 * emoji in event and place names without paying EmojiCompatInitializer's startup font-provider query or
 * ProcessLifecycleInitializer cost during cold start.
 */
internal object DeferredEmojiCompat {
    private val started = AtomicBoolean(false)
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val _ready = MutableStateFlow(false)

    /** Flips to `true` once [EmojiCompat] finishes loading its compat font metadata. */
    val ready: StateFlow<Boolean> = _ready.asStateFlow()

    fun ensureInitialized(
        context: Context,
        dispatcher: CoroutineDispatcher = Dispatchers.IO,
    ) {
        if (EmojiCompat.isConfigured()) {
            observeLoaded(EmojiCompat.get())
            return
        }
        if (!started.compareAndSet(false, true)) return
        val app = context.applicationContext
        scope.launch(dispatcher) {
            val config = runCatching { DefaultEmojiCompatConfig.create(app) }.getOrNull() ?: return@launch
            config.setLoadingExecutor(dispatcher.asExecutor())
            initializeWith(config)
        }
    }

    internal fun initializeWith(config: EmojiCompat.Config): EmojiCompat {
        val compat = EmojiCompat.init(config)
        observeLoaded(compat)
        return compat
    }

    private fun observeLoaded(compat: EmojiCompat) {
        if (compat.loadState == EmojiCompat.LOAD_STATE_SUCCEEDED) {
            _ready.value = true
            return
        }
        compat.registerInitCallback(
            object : EmojiCompat.InitCallback() {
                override fun onInitialized() {
                    _ready.value = true
                }
            },
        )
    }

    internal fun resetForTest() {
        started.set(false)
        _ready.value = false
    }
}
