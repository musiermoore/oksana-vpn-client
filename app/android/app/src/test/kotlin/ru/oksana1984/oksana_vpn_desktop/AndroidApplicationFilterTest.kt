package ru.oksana1984.oksana_vpn_desktop

import org.junit.Assert.*
import org.junit.Test

class AndroidApplicationFilterTest {
    @Test
    fun bypassSkipsMissingAppsButKeepsInstalledApps() {
        val added = mutableListOf<String>()
        val configured = configureApplicationFilter(listOf("missing", "installed"), false) { id ->
            if (id == "missing") false
            else {
                added.add(id)
                true
            }
        }

        assertTrue(configured)
        assertEquals(listOf("installed"), added)
        assertTrue(configureApplicationFilter(listOf("missing"), false) { false })
    }

    @Test
    fun allowlistRemainsFailClosed() {
        assertFalse(configureApplicationFilter(emptyList(), true) { true })
        assertFalse(configureApplicationFilter(listOf("missing", "installed"), true) { it == "installed" })
        assertTrue(configureApplicationFilter(listOf("installed"), true) { true })
    }
}
