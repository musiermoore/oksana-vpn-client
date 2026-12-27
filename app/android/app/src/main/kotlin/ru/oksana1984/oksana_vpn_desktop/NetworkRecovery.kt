package ru.oksana1984.oksana_vpn_desktop

/** Tracks only the current in-memory VPN session; all calls are serialized on main. */
internal class NetworkRecovery<T>(initial: T?) {
    private var observed = initial
    private var dirty = initial == null
    private var failures = 0
    private var retryAt = 0L

    fun observe(network: T?, now: Long): Decision {
        if (network != observed) {
            observed = network
            dirty = true
            failures = 0
            retryAt = 0
        }

        if (!dirty) return Decision.Stable
        if (network == null) return Decision.WaitForNetwork
        if (now < retryAt) return Decision.RetryAfter(retryAt - now)
        return Decision.Restart
    }

    fun lost(matches: (T) -> Boolean) {
        if (observed?.let(matches) == true) {
            observed = null
            dirty = true
            failures = 0
            retryAt = 0
        }
    }

    fun succeeded(network: T): Boolean {
        // A loss event received while the core was restarting must not be erased.
        dirty = observed != network
        failures = 0
        retryAt = 0
        return !dirty
    }

    fun failed(now: Long) {
        dirty = true
        val delays = longArrayOf(2000, 5000, 10000, 20000, 40000, 60000)
        retryAt = now + delays[failures.coerceAtMost(delays.lastIndex)]
        failures = (failures + 1).coerceAtMost(delays.lastIndex)
    }

    sealed interface Decision {
        data object Stable : Decision
        data object WaitForNetwork : Decision
        data object Restart : Decision
        data class RetryAfter(val milliseconds: Long) : Decision
    }
}
