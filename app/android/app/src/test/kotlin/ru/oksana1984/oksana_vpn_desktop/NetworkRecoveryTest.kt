package ru.oksana1984.oksana_vpn_desktop

import org.junit.Assert.assertEquals
import org.junit.Test

class NetworkRecoveryTest {
    @Test fun networkSwitchAndLossRecoverSameSession() {
        val recovery = NetworkRecovery("wifi:dns1")
        assertEquals(NetworkRecovery.Decision.Stable, recovery.observe("wifi:dns1", 0))
        assertEquals(NetworkRecovery.Decision.WaitForNetwork, recovery.observe(null, 1))
        assertEquals(NetworkRecovery.Decision.Restart, recovery.observe("mobile:dns2", 2))
        recovery.succeeded("mobile:dns2")
        assertEquals(NetworkRecovery.Decision.Stable, recovery.observe("mobile:dns2", 3))
        assertEquals(NetworkRecovery.Decision.Restart, recovery.observe("mobile:dns3", 4))
        recovery.succeeded("mobile:dns3")
        recovery.lost { it == "mobile:dns3" }
        assertEquals(NetworkRecovery.Decision.Restart, recovery.observe("mobile:dns3", 5))
    }

    @Test fun retryBackoffAndNewNetwork() {
        val recovery = NetworkRecovery("wifi")
        assertEquals(NetworkRecovery.Decision.Restart, recovery.observe("cell", 0))
        recovery.failed(0)
        assertEquals(NetworkRecovery.Decision.RetryAfter(2000), recovery.observe("cell", 0))
        assertEquals(NetworkRecovery.Decision.Restart, recovery.observe("cell", 2000))
        recovery.failed(2000)
        assertEquals(NetworkRecovery.Decision.RetryAfter(5000), recovery.observe("cell", 2000))
        assertEquals(NetworkRecovery.Decision.Restart, recovery.observe("wifi", 2001))
        recovery.succeeded("wifi")
        assertEquals(NetworkRecovery.Decision.Stable, recovery.observe("wifi", 2002))
    }

    @Test fun lossDuringRestartStillRequiresRecovery() {
        val recovery = NetworkRecovery("wifi")
        assertEquals(NetworkRecovery.Decision.Restart, recovery.observe("mobile", 0))
        recovery.lost { it == "mobile" }
        assertEquals(false, recovery.succeeded("mobile"))
        assertEquals(NetworkRecovery.Decision.Restart, recovery.observe("mobile", 1))
        assertEquals(true, recovery.succeeded("mobile"))
        assertEquals(NetworkRecovery.Decision.Stable, recovery.observe("mobile", 2))
    }

    @Test fun unavailableAtStartupWaitsWithoutRestartLoop() {
        val recovery = NetworkRecovery<String>(null)
        assertEquals(NetworkRecovery.Decision.WaitForNetwork, recovery.observe(null, 0))
        assertEquals(NetworkRecovery.Decision.Restart, recovery.observe("wifi", 1000))
    }
}
