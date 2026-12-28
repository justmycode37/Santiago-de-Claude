package app.omniroute.santiago.storage

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withTimeoutOrNull

/**
 * WebView is process-wide. Never keep a Context or block a tap while loading the provider. A cancelled caller cannot
 * mark an abandoned attempt ready or open a screen later.
 */
internal class ClassicStartup(private val timeoutMs: Long = 20_000L) {
    private val gate = Mutex()
    @Volatile
    var ready = false
        private set

    suspend fun await(start: ((Boolean) -> Unit) -> Unit): Boolean = gate.withLock {
        if (ready) return@withLock true
        val answer = CompletableDeferred<Boolean>()
        try {
            start { answer.complete(it) }
            ready = withTimeoutOrNull(timeoutMs) { answer.await() } == true
            ready
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            // Even a device with no usable WebView can keep running the native planner.
            false
        }
    }
}
