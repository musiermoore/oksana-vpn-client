package ru.oksana1984.oksana_vpn_desktop

import java.io.IOException
import java.nio.file.Files
import org.junit.Assert.*
import org.junit.Test

class XrayGeodataTest {
    @Test
    fun bundledAndMixedPairsStayIsolated() {
        val root = Files.createTempDirectory("geodata").toFile()
        try {
            var reads = 0
            fun database(build: Long) = XrayGeodata(root, build) { name ->
                reads++
                name.byteInputStream()
            }
            val files = database(1)
            val builtIn = files.prepare(null, null)
            assertEquals(2, reads)
            assertEquals(builtIn, files.prepare(null, null))
            assertEquals(2, reads)
            val data = byteArrayOf(1, 2, 3)
            for ((ip, site) in listOf(data to null, null to data, data to data)) {
                val session = files.prepare(ip, site)
                assertNotEquals(builtIn, session)
                assertArrayEquals(ip ?: "geoip.dat".toByteArray(), session.resolve("geoip.dat").readBytes())
                assertArrayEquals(site ?: "geosite.dat".toByteArray(), session.resolve("geosite.dat").readBytes())
                files.clearSession()
                assertFalse(session.exists())
                assertEquals(builtIn, files.prepare(null, null))
                assertEquals("geoip.dat", builtIn.resolve("geoip.dat").readText())
                assertEquals("geosite.dat", builtIn.resolve("geosite.dat").readText())
            }
            assertEquals(4, reads)
            builtIn.resolve("geoip.dat").writeBytes(byteArrayOf(7))
            files.prepare(null, null)
            assertEquals(6, reads)
            builtIn.resolve("geosite.dat").delete()
            files.prepare(null, null)
            assertEquals(8, reads)
            val updated = database(2).prepare(null, null)
            assertNotEquals(builtIn, updated)
            assertFalse(builtIn.exists())
            assertEquals(10, reads)
            val broken = XrayGeodata(root, 3) { name ->
                if (name == "geosite.dat") throw IOException()
                name.byteInputStream()
            }
            assertThrows(IOException::class.java) { broken.prepare(null, null) }
            assertFalse(root.resolve("xray-bundled/pending").exists())
            assertThrows(IOException::class.java) { broken.prepare(data, null) }
            assertFalse(root.resolve("xray-geodata").exists())
            assertTrue(database(3).prepare(null, null).resolve("complete").isFile)
        } finally {
            root.deleteRecursively()
        }
    }
}
