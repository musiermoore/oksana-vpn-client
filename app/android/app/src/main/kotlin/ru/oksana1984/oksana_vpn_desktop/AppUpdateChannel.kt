package ru.oksana1984.oksana_vpn_desktop

import android.app.Activity
import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.database.Cursor
import android.database.MatrixCursor
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.provider.OpenableColumns
import android.provider.Settings
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileNotFoundException
import java.security.MessageDigest
import java.util.concurrent.Executors

/** Installs only this application's verified, same-signer APK using Android's own UI. */
object AppUpdateChannel {
    private val worker = Executors.newSingleThreadExecutor()
    private const val apkName = "OksanaVPN.apk"
    private const val maxApkBytes = 600L * 1024 * 1024
    private val hashPattern = Regex("^[a-f0-9]{64}$")
    private val folderPattern = Regex("^oksana-update-[A-Za-z0-9._-]+$")

    fun register(activity: Activity, messenger: BinaryMessenger) {
        val handler = Handler(Looper.getMainLooper())
        MethodChannel(messenger, "oksanavpn/app_updates").setMethodCallHandler { call, result ->
            when (call.method) {
                "info" -> {
                    try {
                        val installed = installedPackage(activity)
                        val dir = updateDirectory(activity).apply { mkdirs() }
                        result.success(mapOf(
                            "arch" to (Build.SUPPORTED_ABIS.firstOrNull() ?: "unknown"),
                            "version" to installed.versionName,
                            "build" to versionCode(installed),
                            "directory" to dir.canonicalPath,
                        ))
                    } catch (_: Exception) {
                        result.error("update_info", null, null)
                    }
                }
                "prepareInstall" -> {
                    try {
                        val permitted = activity.packageManager.canRequestPackageInstalls()
                        if (!permitted) activity.startActivity(Intent(
                            Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                            Uri.parse("package:${activity.packageName}"),
                        ))
                        result.success(permitted)
                    } catch (_: Exception) {
                        result.error("installer_unavailable", null, null)
                    }
                }
                "install" -> {
                    val path = call.argument<String>("path")
                    val build = (call.argument<Number>("build"))?.toLong()
                    val version = call.argument<String>("version")
                    val hash = call.argument<String>("sha256")
                    if (path == null || build == null || version == null || hash == null ||
                        !hashPattern.matches(hash)) {
                        result.error("invalid_update", null, null)
                        return@setMethodCallHandler
                    }
                    worker.execute {
                        try {
                            val file = validateFile(activity, File(path))
                            if (digest(file) != hash) throw UpdateFailure("invalid_update")
                            val installed = installedPackage(activity)
                            val archive = activity.packageManager.getPackageArchiveInfo(
                                file.absolutePath, signingFlags(),
                            ) ?: throw UpdateFailure("version_mismatch")
                            if (archive.packageName != activity.packageName ||
                                archive.versionName != version || versionCode(archive) != build ||
                                build <= versionCode(installed)) {
                                throw UpdateFailure("version_mismatch")
                            }
                            val installedSigners = signers(installed)
                            val updateSigners = signers(archive)
                            if (installedSigners.isEmpty() || updateSigners != installedSigners) {
                                throw UpdateFailure("signature_mismatch")
                            }
                            val uri = Uri.Builder().scheme("content")
                                .authority("${activity.packageName}.app_updates")
                                .appendPath(file.parentFile!!.name).appendPath(apkName).build()
                            handler.post {
                                try {
                                    if (activity.isFinishing || activity.isDestroyed) {
                                        result.error("installer_unavailable", null, null)
                                    } else if (OksanaVpnService.snapshot["state"] != "disconnected") {
                                        // A quick action may have connected while the APK was hashing.
                                        result.error("vpn_active", null, null)
                                    } else if (!activity.packageManager.canRequestPackageInstalls()) {
                                        activity.startActivity(Intent(
                                            Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                            Uri.parse("package:${activity.packageName}"),
                                        ))
                                        result.error("install_permission", null, null)
                                    } else {
                                        activity.startActivity(Intent(Intent.ACTION_VIEW).apply {
                                            setDataAndType(uri, "application/vnd.android.package-archive")
                                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                        })
                                        result.success("installer_opened")
                                    }
                                } catch (_: Exception) {
                                    result.error("installer_unavailable", null, null)
                                }
                            }
                        } catch (failure: UpdateFailure) {
                            handler.post { result.error(failure.code, null, null) }
                        } catch (_: Exception) {
                            handler.post { result.error("invalid_update", null, null) }
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private class UpdateFailure(val code: String) : Exception()

    private fun updateDirectory(context: Context) = File(context.cacheDir.canonicalFile, "app_updates")

    /** Exact canonical app-private files only; no path traversal or external file reads. */
    private fun validateFile(context: Context, candidate: File): File {
        val base = updateDirectory(context).canonicalFile
        val file = candidate.canonicalFile
        val folder = file.parentFile ?: throw FileNotFoundException()
        if (file != candidate.absoluteFile || folder.parentFile != base ||
            !folderPattern.matches(folder.name) || file.name != apkName ||
            !file.isFile || file.length() !in 1..maxApkBytes) throw FileNotFoundException()
        return file
    }

    fun providerFile(context: Context, uri: Uri): File {
        val segments = uri.pathSegments
        if (uri.authority != "${context.packageName}.app_updates" ||
            segments.size != 2 || !folderPattern.matches(segments[0]) ||
            segments[1] != apkName) throw FileNotFoundException()
        return validateFile(context, File(File(updateDirectory(context), segments[0]), apkName))
    }

    @Suppress("DEPRECATION")
    private fun signingFlags(): Int = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
        PackageManager.GET_SIGNING_CERTIFICATES
    } else PackageManager.GET_SIGNATURES

    @Suppress("DEPRECATION")
    private fun installedPackage(context: Context): PackageInfo =
        context.packageManager.getPackageInfo(context.packageName, signingFlags())

    @Suppress("DEPRECATION")
    private fun versionCode(info: PackageInfo): Long = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
        info.longVersionCode
    } else info.versionCode.toLong()

    @Suppress("DEPRECATION")
    private fun signers(info: PackageInfo): Set<String> {
        val signatures = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            // Deliberately require the same current signer, not a certificate history match.
            info.signingInfo?.apkContentsSigners
        } else info.signatures
        return signatures?.map {
            MessageDigest.getInstance("SHA-256").digest(it.toByteArray()).toHex()
        }?.toSet() ?: emptySet()
    }

    private fun digest(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buffer = ByteArray(64 * 1024)
            while (true) {
                val count = input.read(buffer)
                if (count < 0) break
                digest.update(buffer, 0, count)
            }
        }
        return digest.digest().toHex()
    }

    private fun ByteArray.toHex() = joinToString("") { "%02x".format(it) }
}

/** Android's package installer gets a temporary read-only content URI grant. */
class AppUpdateFileProvider : ContentProvider() {
    override fun onCreate() = true
    private fun file(uri: Uri): File = AppUpdateChannel.providerFile(requireNotNull(context), uri)
    override fun getType(uri: Uri): String = "application/vnd.android.package-archive"
    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        if (mode != "r") throw FileNotFoundException()
        return ParcelFileDescriptor.open(file(uri), ParcelFileDescriptor.MODE_READ_ONLY)
    }
    override fun query(uri: Uri, projection: Array<out String>?, selection: String?,
        selectionArgs: Array<out String>?, sortOrder: String?): Cursor {
        val source = file(uri)
        val columns = projection?.toList() ?: listOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE)
        return MatrixCursor(columns.toTypedArray()).apply {
            addRow(columns.map { when (it) {
                OpenableColumns.DISPLAY_NAME -> source.name
                OpenableColumns.SIZE -> source.length()
                else -> null
            } })
        }
    }
    override fun insert(uri: Uri, values: ContentValues?): Uri? = throw UnsupportedOperationException()
    override fun update(uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<out String>?): Int =
        throw UnsupportedOperationException()
    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int =
        throw UnsupportedOperationException()
}
