package app.omniroute.santiago.storage

import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test

class ClassicStartupTest {
    @Test
    fun onlyOneProviderIsStartedForTwoConcurrentUsers() = runBlocking {
        val gate = ClassicStartup()
        lateinit var finish: (Boolean) -> Unit
        val first = async(start = CoroutineStart.UNDISPATCHED) { gate.await { finish = it } }
        val other = async(start = CoroutineStart.UNDISPATCHED) { gate.await { fail("duplicate startup") } }
        assertFalse(first.isCompleted)
        assertFalse(other.isCompleted)
        finish(true)
        assertTrue(first.await() && other.await())
        assertTrue(gate.ready)
    }

    @Test
    fun noProviderOrFailedProviderCanBeRetried() = runBlocking {
        val gate = ClassicStartup()
        assertFalse(gate.await { throw IllegalStateException() })
        assertFalse(gate.await { it(false) })
        assertFalse(gate.ready)
        assertTrue(gate.await { it(true) })
    }

    @Test
    fun aCancelledOrTimedOutCallCannotOpenClassicLater() = runBlocking {
        val gate = ClassicStartup(25)
        lateinit var finish: (Boolean) -> Unit
        val waiting = async(start = CoroutineStart.UNDISPATCHED) { gate.await { finish = it } }
        waiting.cancelAndJoin()
        finish(true)
        assertFalse(gate.ready)
        assertFalse(gate.await { finish = it })
        finish(true)
        assertFalse(gate.ready)
        assertTrue(gate.await { it(true) })
    }
}
