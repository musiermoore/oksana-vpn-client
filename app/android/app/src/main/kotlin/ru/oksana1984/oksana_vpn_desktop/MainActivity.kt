package ru.oksana1984.oksana_vpn_desktop

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.net.VpnService
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    companion object {
        private const val REQUEST_VPN = 401
        private const val REQUEST_ROUTING_FILE = 402
        private const val REQUEST_NOTIFICATIONS = 403
        private const val MAX_TEMPLATE_BYTES = 2 * 1024 * 1024
    }

    private var deepLinkChannel: MethodChannel? = null
    private var vpnChannel: MethodChannel? = null
    private var eventChannel: EventChannel? = null
    private var flutterReady = false
    private var pendingLink: Uri? = null
    private var pendingPermission: Pair<VpnRequest, MethodChannel.Result>? = null
    private var fileResult: MethodChannel.Result? = null
    private val fileWorker = Executors.newSingleThreadExecutor()
    private val handler = Handler(Looper.getMainLooper())
    private var stateListener: ((Map<String, Any>) -> Unit)? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        AppUpdateChannel.register(this, messenger)
        QuickActionsBridge.register(this, messenger)
        deepLinkChannel = MethodChannel(messenger, "oksanavpn/deep_links").also {
            it.setMethodCallHandler(::handleLinks)
        }
        vpnChannel = MethodChannel(messenger, "oksanavpn/android_vpn").also {
            it.setMethodCallHandler(::handleVpn)
        }
        eventChannel = EventChannel(messenger, "oksanavpn/android_vpn_events").also {
            it.setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                    val listener: (Map<String, Any>) -> Unit = { events.success(it) }
                    stateListener = listener
                    OksanaVpnService.onStateChanged = listener
                    listener(OksanaVpnService.snapshot)
                }

                override fun onCancel(arguments: Any?) = clearStateListener()
            })
        }
        acceptLink(intent)
        QuickActionsBridge.accept(intent)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        // Removing the UI task detaches Flutter, not the started VPN service.
        QuickActionsBridge.unregister(this)
        deepLinkChannel?.setMethodCallHandler(null)
        vpnChannel?.setMethodCallHandler(null)
        eventChannel?.setStreamHandler(null)
        clearStateListener()
        pendingPermission?.second?.error("cancelled", null, null)
        pendingPermission = null
        fileResult?.success(null)
        fileResult = null
        flutterReady = false
        super.cleanUpFlutterEngine(flutterEngine)
    }

    private fun clearStateListener() {
        if (OksanaVpnService.onStateChanged === stateListener) {
            OksanaVpnService.onStateChanged = null
        }
        stateListener = null
    }

    override fun popSystemNavigator(): Boolean {
        // Flutter calls this after its own navigation stack declines Back.
        // Keep the root task in the background for a live or changing session;
        // Android still controls task removal and the service survives that.
        return when (OksanaVpnService.snapshot["state"]) {
            "starting", "running", "stopping" -> moveTaskToBack(false)
            else -> super.popSystemNavigator()
        }
    }

    override fun onDestroy() {
        fileWorker.shutdown()
        super.onDestroy()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        acceptLink(intent)
        QuickActionsBridge.accept(intent)
    }

    private fun acceptLink(source: Intent?) {
        val uri = source?.data ?: return
        if (source.action != Intent.ACTION_VIEW || uri.scheme != "oksanavpn" || uri.host != "auth") {
            return
        }
        source.data = null
        pendingLink = uri
        deliverLink()
    }

    private fun deliverLink() {
        if (!flutterReady) return
        val uri = pendingLink ?: return
        pendingLink = null
        deepLinkChannel?.invokeMethod("onDeepLink", uri.toString())
    }

    private fun handleLinks(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "ready" -> {
                flutterReady = true
                result.success(null)
                deliverLink()
            }
            "openExternalUrl", "openTelegramLogin" -> {
                val url = call.arguments as? String
                val uri = url?.let(Uri::parse)
                if (uri == null || uri.scheme !in listOf("https", "http") ||
                    uri.host.isNullOrEmpty() || uri.userInfo != null) {
                    result.success(false)
                    return
                }
                try {
                    startActivity(Intent(Intent.ACTION_VIEW, uri))
                    result.success(true)
                } catch (_: ActivityNotFoundException) {
                    result.success(false)
                } catch (_: SecurityException) {
                    result.success(false)
                }
            }
            "readRoutingTemplateFile" -> {
                if (fileResult != null) {
                    result.success(null)
                    return
                }
                fileResult = result
                try {
                    startActivityForResult(
                        Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = "*/*"
                        },
                        REQUEST_ROUTING_FILE,
                    )
                } catch (_: ActivityNotFoundException) {
                    fileResult = null
                    result.error("file_picker", null, null)
                }
            }
            else -> result.notImplemented()
        }
    }

    private fun handleVpn(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "xrayVersion" -> {
                fileWorker.execute {
                    val version = runCatching {
                        XrayBridge.invoke("xrayVersion").getString("version")
                    }.getOrNull()
                    handler.post { result.success(version) }
                }
            }
            "killSwitchStatus" -> result.success(OksanaVpnService.killSwitchStatus())
            "openVpnSettings" -> {
                val opened = runCatching {
                    startActivity(Intent(android.provider.Settings.ACTION_VPN_SETTINGS))
                    true
                }.getOrDefault(false)
                result.success(opened)
            }
            "prepareQuickConnect" -> {
                val request = readVpnRequest(call)
                val expiresAt = call.argument<Number>("expiresAt")?.toLong()
                if (request != null && expiresAt != null) {
                    val quickConnectId = call.argument<String>("quickConnectId")
                        ?.takeIf { it.length in 1..128 && it.all { c -> c.isLetterOrDigit() || c == '-' || c == '_' } }
                    OksanaVpnService.prepareQuickConnect(this, request.copy(quickConnectId = quickConnectId), expiresAt)
                    result.success(null)
                } else {
                    OksanaVpnService.invalidateQuickConnect()
                    result.error("xray", null, null)
                }
            }
            "invalidateQuickConnect" -> {
                OksanaVpnService.invalidateQuickConnect()
                QuickActionsTile.refresh(this)
                result.success(null)
            }
            "start" -> requestVpn(call, result)
            "stop" -> {
                pendingPermission?.second?.error("cancelled", null, null)
                pendingPermission = null
                OksanaVpnService.stop(result)
            }
            "probe" -> {
                val config = call.argument<String>("config")
                val url = call.argument<String>("url")
                if (config == null || url == null) result.success(-1)
                else XrayProbeService.probe(this, config, url) { result.success(it) }
            }
            "applicationIcon" -> {
                val packageId = call.arguments as? String
                if (packageId == null || packageId.length > 255 ||
                    packageId != "android" && !Regex("[A-Za-z][A-Za-z0-9_]*(\\.[A-Za-z0-9_]+)+").matches(packageId)) {
                    result.success(null)
                    return
                }
                fileWorker.execute {
                    val bytes = runCatching {
                        val icon = packageManager.getApplicationIcon(packageId)
                        val bitmap = android.graphics.Bitmap.createBitmap(64, 64, android.graphics.Bitmap.Config.ARGB_8888)
                        try {
                            icon.setBounds(0, 0, 64, 64)
                            icon.draw(android.graphics.Canvas(bitmap))
                            ByteArrayOutputStream().use { output ->
                                if (bitmap.compress(android.graphics.Bitmap.CompressFormat.PNG, 100, output) &&
                                    output.size() <= 65536) output.toByteArray() else null
                            }
                        } finally {
                            bitmap.recycle()
                        }
                    }.getOrNull()
                    handler.post { result.success(bytes) }
                }
            }
            "installedApps" -> {
                fileWorker.execute {
                    val apps = runCatching {
                        val query = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
                        @Suppress("DEPRECATION")
                        packageManager.queryIntentActivities(query, 0)
                            .distinctBy { it.activityInfo.packageName }
                            .map { mapOf("id" to it.activityInfo.packageName, "name" to it.loadLabel(packageManager).toString()) }
                            .sortedBy { it["name"]?.lowercase() }
                    }
                    handler.post {
                        apps.fold({ result.success(it) }, { result.error("apps", null, null) })
                    }
                }
            }
            else -> result.notImplemented()
        }
    }

    private fun readVpnRequest(call: MethodCall): VpnRequest? {
        val config = call.argument<String>("config")
        if (config.isNullOrEmpty()) return null
        return VpnRequest(
            config = config,
            profileName = call.argument<String>("profileName")?.take(100).orEmpty(),
            tun = call.argument<Boolean>("tun") == true,
            ports = call.argument<List<Int>>("ports").orEmpty(),
            apps = call.argument<List<String>>("apps").orEmpty(),
            allowApps = call.argument<Boolean>("allowApps") == true,
            processRules = call.argument<Boolean>("processRules") == true,
            geoIp = call.argument<ByteArray>("geoipData"),
            geoSite = call.argument<ByteArray>("geositeData"),
        )
    }

    private fun requestVpn(call: MethodCall, result: MethodChannel.Result) {
        if (pendingPermission != null) {
            result.error("busy", null, null)
            return
        }
        val request = readVpnRequest(call)
        if (request == null) {
            result.error("xray", null, null)
            return
        }
        try {
            val permission = if (request.tun) VpnService.prepare(this) else null
            if (permission == null) {
                startVpn(request, result)
            } else {
                pendingPermission = request to result
                startActivityForResult(permission, REQUEST_VPN)
            }
        } catch (_: RuntimeException) {
            pendingPermission = null
            result.error("permission", null, null)
        }
    }

    private fun startVpn(request: VpnRequest, result: MethodChannel.Result) {
        OksanaVpnService.start(this, request, object : MethodChannel.Result by result {
            override fun success(value: Any?) {
                result.success(value)
                if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU || isFinishing || isDestroyed) return
                val permission = android.Manifest.permission.POST_NOTIFICATIONS
                val settings = getPreferences(MODE_PRIVATE)
                if (checkSelfPermission(permission) != android.content.pm.PackageManager.PERMISSION_GRANTED &&
                    !settings.getBoolean("asked_vpn_notifications", false)
                ) {
                    settings.edit().putBoolean("asked_vpn_notifications", true).apply()
                    requestPermissions(arrayOf(permission), REQUEST_NOTIFICATIONS)
                }
            }
        })
    }

    @Deprecated("Android delivers these results through FlutterActivity")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        when (requestCode) {
            REQUEST_VPN -> {
                val pending = pendingPermission ?: return
                pendingPermission = null
                if (resultCode == Activity.RESULT_OK) {
                    startVpn(pending.first, pending.second)
                } else {
                    pending.second.error("permission", null, null)
                }
            }
            REQUEST_ROUTING_FILE -> {
                val result = fileResult ?: return
                fileResult = null
                val uri = data?.data
                if (resultCode != Activity.RESULT_OK || uri?.scheme != "content") {
                    result.success(null)
                    return
                }
                fileWorker.execute {
                    val text = runCatching {
                        contentResolver.openInputStream(uri)?.use { input ->
                            val output = ByteArrayOutputStream()
                            val buffer = ByteArray(8192)
                            while (true) {
                                val count = input.read(buffer)
                                if (count < 0) break
                                if (output.size() + count > MAX_TEMPLATE_BYTES) error("File too large")
                                output.write(buffer, 0, count)
                            }
                            output.toString(Charsets.UTF_8.name()).removePrefix("\uFEFF")
                        }
                    }.getOrNull()
                    handler.post {
                        if (text == null) result.error("file_read", null, null)
                        else result.success(text)
                    }
                }
            }
        }
    }
}
