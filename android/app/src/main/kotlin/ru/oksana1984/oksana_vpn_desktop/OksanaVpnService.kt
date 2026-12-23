package ru.oksana1984.oksana_vpn_desktop

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.net.TrafficStats
import android.net.VpnService
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import io.flutter.plugin.common.MethodChannel
import libXray.DialerController
import libXray.LibXray
import libXray.ProcessFinder
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.net.InetSocketAddress
import java.net.Socket
import java.util.concurrent.Executors

internal data class VpnRequest(
    val config: String,
    val profileName: String,
    val tun: Boolean,
    val ports: List<Int>,
    val apps: List<String>,
    val allowApps: Boolean,
    val processRules: Boolean,
    val geoIp: ByteArray?,
    val geoSite: ByteArray?,
)

class OksanaVpnService : VpnService() {
    companion object {
        private const val START = "ru.oksana1984.oksanavpn.START"
        private const val STOP = "ru.oksana1984.oksanavpn.STOP"
        private const val NOTIFICATION_ID = 101
        private const val CHANNEL_ID = "vpn_connection"
        private const val TUN_DNS = "172.19.0.2"
        private val main = Handler(Looper.getMainLooper())
        private val worker = Executors.newSingleThreadExecutor()
        private var pending: Pair<VpnRequest, MethodChannel.Result>? = null
        private var active: OksanaVpnService? = null
        private var registeredDialer = false
        @Volatile private var socketProtector: DialerController? = null

        internal var snapshot: Map<String, Any> = mapOf("state" to "disconnected")
            private set
        internal var onStateChanged: ((Map<String, Any>) -> Unit)? = null

        internal fun protectProbeSocket(fd: Int): Boolean =
            socketProtector?.protectFd(fd.toLong()) ?: true

        private fun publish(state: String, ports: List<Int> = emptyList(), error: String? = null, stage: String? = null) {
            snapshot = buildMap {
                put("state", state)
                put("ports", ports)
                error?.let { put("error", it) }
                stage?.let { put("stage", it) }
            }
            onStateChanged?.invoke(snapshot)
        }

        internal fun start(context: Context, request: VpnRequest, result: MethodChannel.Result) {
            if (pending != null || active != null) {
                result.error("busy", null, null)
                return
            }
            pending = request to result
            publish("starting")
            try {
                context.startForegroundService(
                    Intent(context, OksanaVpnService::class.java).setAction(START),
                )
            } catch (_: RuntimeException) {
                pending = null
                publish("error", error = "xray")
                result.error("xray", null, null)
            }
        }

        internal fun stop(result: MethodChannel.Result) {
            val service = active
            if (service != null) {
                service.stopSession(result = result)
                return
            }
            val waiting = pending
            pending = null
            publish("disconnected")
            waiting?.second?.error("cancelled", null, null)
            result.success(snapshot)
        }
    }

    private var startResult: MethodChannel.Result? = null
    private val stopResults = mutableListOf<MethodChannel.Result>()
    private var stopping = false
    private var destroyed = false
    private var notificationProfile: Pair<String, Boolean>? = null
    private var lastRx = TrafficStats.UNSUPPORTED.toLong()
    private var lastTx = TrafficStats.UNSUPPORTED.toLong()
    private var lastTrafficTime = 0L
    private val trafficUpdate = object : Runnable {
        override fun run() {
            val profile = notificationProfile ?: return
            val now = SystemClock.elapsedRealtime()
            val rx = TrafficStats.getUidRxBytes(android.os.Process.myUid())
            val tx = TrafficStats.getUidTxBytes(android.os.Process.myUid())
            val elapsed = now - lastTrafficTime
            val speed = if (lastTrafficTime > 0 && elapsed > 0 &&
                rx >= lastRx && tx >= lastTx && lastRx >= 0 && lastTx >= 0) {
                "Трафик приложения: ↓ ${formatSpeed((rx - lastRx) * 1000 / elapsed)} · ↑ ${formatSpeed((tx - lastTx) * 1000 / elapsed)}"
            } else null
            lastRx = rx
            lastTx = tx
            lastTrafficTime = now
            getSystemService(NotificationManager::class.java)
                .notify(NOTIFICATION_ID, buildNotification(profile.first, profile.second, speed))
            main.postDelayed(this, 2000)
        }
    }

    // These are accessed only on the native worker.
    private var descriptor: ParcelFileDescriptor? = null
    private var geodata: File? = null
    private var coreRunning = false
    private var dnsInstalled = false
    private var processFinderInstalled = false

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            STOP -> stopSession()
            START -> {
                val waiting = pending
                pending = null
                if (waiting == null || active != null) {
                    if (active == null) stopSelf(startId)
                    return START_NOT_STICKY
                }
                active = this
                startResult = waiting.second
                try {
                    enterForeground(waiting.first)
                    worker.execute { startSession(waiting.first) }
                } catch (_: RuntimeException) {
                    finish("xray", "foreground")
                }
            }
            else -> if (active == null) stopSelf(startId)
        }
        return START_NOT_STICKY
    }

    private fun startSession(request: VpnRequest) {
        var error: String? = null
        var stage = "initialize"
        try {
            XrayBridge.initialize(this)
            stage = "prepare_config"
            val config = JSONObject(request.config)
            stage = "geodata"
            val assets = prepareGeodata(request)
            val environment = JSONObject().put("xray.location.asset", assets.absolutePath)
            if (request.tun) {
                stage = "dns"
                val manager = getSystemService(ConnectivityManager::class.java)
                val network = XrayBridge.physicalNetwork(manager)
                val protector = DialerController { fd -> protect(fd.toInt()) }
                if (!registeredDialer) {
                    LibXray.registerDialerController { fd ->
                        socketProtector?.protectFd(fd) ?: true
                    }
                    registeredDialer = true
                }
                socketProtector = protector
                XrayBridge.setBootstrapDns(manager, network, protector)
                dnsInstalled = true

                stage = "app_rules"
                if (request.processRules) installProcessRules(manager, config)
                stage = "tun_interface"
                val tunnel = createTunnel(request)
                descriptor = tunnel
                environment.put("xray.tun.fd", tunnel.fd.toString())
            }
            config.put("env", environment)
            stage = "xray_start"
            XrayBridge.invoke("runXray", JSONObject().put("xrayJson", config.toString()))
            coreRunning = true
            stage = "proxy_ready"
            if (!request.tun) verifyProxy(request.ports)
            stage = "xray_state"
            if (!XrayBridge.invoke("getXrayState").optBoolean("running")) {
                throw VpnFailure("xray_state")
            }
        } catch (failure: VpnFailure) {
            error = failure.code
        } catch (_: Exception) {
            error = "xray"
        } catch (_: LinkageError) {
            error = "xray_library"
        }
        if (error != null) closeSession()
        main.post {
            if (stopping || destroyed) return@post
            if (error != null) {
                finish(error, stage)
            } else {
                publish("running", ports = request.ports)
                notificationProfile = request.profileName to request.tun
                lastTrafficTime = 0
                trafficUpdate.run()
                startResult?.success(snapshot)
                startResult = null
            }
        }
    }

    private fun prepareGeodata(request: VpnRequest): File {
        try {
            val folder = File(cacheDir, "xray-geodata")
            if (!folder.isDirectory && !folder.mkdir()) throw IOException()
            geodata = folder
            mapOf("geoip.dat" to request.geoIp, "geosite.dat" to request.geoSite)
                .forEach { (name, data) ->
                    val destination = File(folder, name)
                    if (data != null) {
                        destination.writeBytes(data)
                    } else {
                        assets.open("xray/$name").use { input ->
                            destination.outputStream().use { output -> input.copyTo(output) }
                        }
                    }
                }
            return folder
        } catch (_: IOException) {
            throw VpnFailure("geodata")
        }
    }

    private fun createTunnel(request: VpnRequest): ParcelFileDescriptor {
        val intent = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val builder = Builder()
            .setSession("Oksana VPN")
            .setConfigureIntent(intent)
            .setMtu(1500)
            .addAddress("172.19.0.1", 30)
            .addAddress("fdfe:dcba:9876::1", 126)
            .addRoute("0.0.0.0", 0)
            .addRoute("::", 0)
            .addDnsServer(TUN_DNS)
        try {
            request.apps.forEach {
                if (request.allowApps) builder.addAllowedApplication(it)
                else builder.addDisallowedApplication(it)
            }
        } catch (_: Exception) {
            throw VpnFailure("app_rules")
        }
        return builder.establish() ?: throw VpnFailure("permission")
    }

    private fun installProcessRules(manager: ConnectivityManager, config: JSONObject) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) throw VpnFailure("unsupported")
        val rules = config.optJSONObject("routing")?.optJSONArray("rules") ?: return
        for (index in 0 until rules.length()) {
            val rule = rules.optJSONObject(index) ?: continue
            val processes = rule.optJSONArray("process") ?: continue
            val uids = JSONArray()
            for (position in 0 until processes.length()) {
                val name = processes.getString(position)
                val uid = name.toIntOrNull()?.takeIf { it >= 0 } ?: try {
                    packageManager.getApplicationInfo(name, 0).uid
                } catch (_: android.content.pm.PackageManager.NameNotFoundException) {
                    throw VpnFailure("app_rules")
                }
                uids.put(uid.toString())
            }
            rule.put("process", uids)
        }
        LibXray.registerProcessFinder(ProcessFinder { network, src, srcPort, dst, dstPort ->
            val protocol = when (network) {
                "tcp" -> android.system.OsConstants.IPPROTO_TCP
                "udp" -> android.system.OsConstants.IPPROTO_UDP
                else -> return@ProcessFinder -1L
            }
            try {
                val source = InetSocketAddress(android.net.InetAddresses.parseNumericAddress(src), srcPort.toInt())
                val destination = InetSocketAddress(android.net.InetAddresses.parseNumericAddress(dst), dstPort.toInt())
                manager.getConnectionOwnerUid(protocol, source, destination).toLong()
            } catch (_: RuntimeException) {
                -1L
            }
        }, Build.VERSION.SDK_INT.toLong())
        processFinderInstalled = true
    }

    private fun verifyProxy(ports: List<Int>) {
        for (port in ports) {
            try {
                Socket().use { it.connect(InetSocketAddress("127.0.0.1", port), 1000) }
            } catch (_: IOException) {
                throw VpnFailure("proxy_port")
            }
        }
    }

    private fun enterForeground(request: VpnRequest) {
        val manager = getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(
            NotificationChannel(CHANNEL_ID, "Подключение Oksana VPN", NotificationManager.IMPORTANCE_LOW),
        )
        val item = buildNotification(request.profileName, request.tun, null)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(NOTIFICATION_ID, item, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        } else {
            startForeground(NOTIFICATION_ID, item)
        }
    }

    private fun buildNotification(profileName: String, tun: Boolean, speed: String?): Notification {
        val flags = PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), flags)
        val stop = PendingIntent.getService(
            this, 1, Intent(this, OksanaVpnService::class.java).setAction(STOP), flags,
        )
        return Notification.Builder(this, CHANNEL_ID)
            .setContentTitle(profileName.ifBlank { "Oksana VPN" })
            .setContentText(speed ?: if (tun) "VPN-туннель" else "Локальный SOCKS/HTTP-прокси")
            .setSmallIcon(R.drawable.ic_vpn_status)
            .setOngoing(true)
            .setContentIntent(open)
            .addAction(Notification.Action.Builder(null, "Отключить", stop).build())
            .build()
    }

    private fun formatSpeed(bytesPerSecond: Long): String = when {
        bytesPerSecond >= 1024 * 1024 -> String.format(java.util.Locale.US, "%.1f МБ/с", bytesPerSecond / 1048576.0)
        bytesPerSecond >= 1024 -> String.format(java.util.Locale.US, "%.1f КБ/с", bytesPerSecond / 1024.0)
        else -> "$bytesPerSecond Б/с"
    }

    private fun stopSession(error: String? = null, result: MethodChannel.Result? = null) {
        if (active !== this) {
            result?.success(snapshot)
            stopSelf()
            return
        }
        result?.let(stopResults::add)
        if (stopping) return
        stopping = true
        notificationProfile = null
        main.removeCallbacks(trafficUpdate)
        publish("stopping")
        worker.execute {
            closeSession()
            main.post { if (!destroyed) finish(error) }
        }
    }

    private fun closeSession() {
        if (coreRunning) runCatching { XrayBridge.invoke("stopXray") }
        coreRunning = false
        if (processFinderInstalled) runCatching { LibXray.registerProcessFinder(null, 0) }
        processFinderInstalled = false
        if (dnsInstalled) runCatching { LibXray.resetDNS() }
        dnsInstalled = false
        socketProtector = null
        runCatching { descriptor?.close() }
        descriptor = null
        geodata?.deleteRecursively()
        geodata = null
    }

    private fun finish(error: String?, stage: String? = null) {
        notificationProfile = null
        main.removeCallbacks(trafficUpdate)
        val start = startResult
        startResult = null
        active = null
        stopping = false
        publish(if (error == null) "disconnected" else "error", error = error, stage = stage)
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
        start?.error(error ?: "cancelled", null, stage?.let { mapOf("stage" to it) })
        stopResults.forEach { it.success(snapshot) }
        stopResults.clear()
    }

    override fun onRevoke() {
        main.post { if (active === this) stopSession(error = "revoked") }
    }

    override fun onDestroy() {
        destroyed = true
        notificationProfile = null
        main.removeCallbacks(trafficUpdate)
        if (active === this) {
            stopping = true
            worker.execute {
                closeSession()
                main.post { if (active === this) finish("revoked") }
            }
        }
        super.onDestroy()
    }
}
