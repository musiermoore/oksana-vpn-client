package ru.oksana1984.oksana_vpn_desktop

import java.io.File
import java.io.IOException
import java.io.InputStream

/** Called exclusively by the service worker after the previous core has stopped. */
internal class XrayGeodata(
    private val cacheDir: File,
    private val revision: Long,
    private val openAsset: (String) -> InputStream,
) {
    // Only the immutable bundled pair can outlive a session. A cache eviction
    // may remove either file individually, so check both lengths on reuse.
    private fun bundledGeodata(): File {
        val root = File(cacheDir, "xray-bundled")
        if (!root.isDirectory && !root.mkdir()) throw IOException()
        val target = File(root, revision.toString())
        val names = listOf("geoip.dat", "geosite.dat")
        fun lengths(folder: File) = names.map { File(folder, it).length() }
        val sizes = lengths(target)
        val marker = File(target, "complete")
        if (sizes.all { it > 0 } && marker.isFile &&
            marker.length() <= 48 && marker.readText() == sizes.joinToString(",")) {
            return target
        }
        // The service serializes sessions on its worker. Publish by renaming
        // within one directory only after both streams have been closed.
        root.listFiles()?.forEach { it.deleteRecursively() }
        val staging = File(root, "pending")
        if (!staging.mkdir()) throw IOException()
        try {
            for (name in names) {
                openAsset(name).use { input ->
                    File(staging, name).outputStream().use { output -> input.copyTo(output) }
                }
            }
            val copied = lengths(staging)
            if (copied.any { it <= 0 }) throw IOException()
            File(staging, "complete").writeText(copied.joinToString(","))
            if (!staging.renameTo(target)) throw IOException()
            return target
        } finally {
            staging.deleteRecursively()
        }
    }

    fun prepare(geoIp: ByteArray?, geoSite: ByteArray?): File {
        clearSession()
        if (geoIp == null && geoSite == null) return bundledGeodata()
        val folder = File(cacheDir, "xray-geodata")
        if (!folder.isDirectory && !folder.mkdir()) throw IOException()
        try {
            for ((name, data) in mapOf("geoip.dat" to geoIp, "geosite.dat" to geoSite)) {
                val destination = File(folder, name)
                if (data != null) {
                    destination.writeBytes(data)
                } else {
                    openAsset(name).use { input ->
                        destination.outputStream().use { output -> input.copyTo(output) }
                    }
                }
            }
            return folder
        } catch (error: IOException) {
            clearSession()
            throw error
        }
    }

    fun clearSession() {
        File(cacheDir, "xray-geodata").deleteRecursively()
    }
}
