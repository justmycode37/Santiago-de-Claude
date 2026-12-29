package app.omniroute.santiago.ui

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class GuidanceAccessTest {
    private val allowed = GuidanceAccessState(location = true, notifications = true, live = true, alerts = true)

    @Test
    fun respectsNotificationChoicesAndAndroidOverrides() {
        assertFalse(allowed.blocked(true, true))
        val denied = allowed.copy(notifications = false)
        assertFalse(denied.blocked(false, false))
        assertTrue(denied.blocked(false, true))
        assertTrue(denied.blocked(true, false))
        assertTrue(allowed.copy(alerts = false).blocked(false, true))
        assertTrue(allowed.copy(alerts = false).blocked(true, false))
    }

    @Test
    fun liveChannelAppliesOnlyToAnOngoingLocationNotification() {
        val blockedLive = allowed.copy(live = false)
        assertTrue(blockedLive.blocked(true, true))
        assertFalse(blockedLive.blocked(false, true))
        assertFalse(blockedLive.copy(location = false).blocked(true, true))
    }
}
