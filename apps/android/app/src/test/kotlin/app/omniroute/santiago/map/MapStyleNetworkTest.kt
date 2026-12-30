package app.omniroute.santiago.map

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class MapStyleNetworkTest {
    @Test
    fun aSuccessfulRetryClearsErrorsAfterTheFirstMapWasReady() {
        val recovery = StyleRecovery()
        assertTrue(recovery.loaded())
        assertFalse(recovery.loaded())
        val backoff = List(7) { recovery.failed() }
        assertEquals(listOf(2000L, 4000L, 8000L, 16000L, 32000L, 32000L, 32000L), backoff)
        assertTrue(recovery.retrying)
        assertTrue(recovery.loaded())
        assertFalse(recovery.retrying)
        assertFalse(recovery.loaded())
        assertEquals(2000L, recovery.failed())
    }
}
