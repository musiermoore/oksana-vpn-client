package ru.oksana1984.oksana_vpn_desktop

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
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
    val quickConnectId: String? = null,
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
        private var instance: OksanaVpnService? = null
        private var registeredDialer = false
        @Volatile private var socketProtector: DialerController? = null

        internal var snapshot: Map<String, Any> = mapOf("state" to "disconnected")
            private set
        internal var onStateChanged: ((Map<String, Any>) -> Unit)? = null

        internal fun protectProbeSocket(fd: Int): Boolean =
            socketProtector?.protectFd(fd.toLong()) ?: true

        internal fun killSwitchStatus(): Map<String, Any> = buildMap {
            // VpnService's public Android 10+ APIs are meaningful only on a live
            // service. Never infer lockdown from a Flutter preference or a VPN icon.
            put("statusSupported", Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q)
            instance?.let { service ->
                service.androidAlwaysOn()?.let { put("alwaysOn", it) }
                service.androidLockdown()?.let { put("lockdownEnabled", it) }
                put("awaitingProfile", service.waitingForProfile)
            }
        }

        private fun publish(
            state: String,
            ports: List<Int> = emptyList(),
            error: String? = null,
            stage: String? = null,
            userInitiated: Boolean = false,
            quickConnectId: String? = null,
            networkRecovering: Boolean = false,
        ) {
            snapshot = buildMap {
                put("state", state)
                if (state == "starting" || state == "running") quickConnectId?.let { put("quickConnectId", it) }
                put("ports", ports)
                if (networkRecovering) put("networkRecovering", true)
                error?.let { put("error", it) }
                stage?.let { put("stage", it) }
                if (userInitiated) put("userInitiated", true)
            }
            onStateChanged?.invoke(snapshot)
            instance?.let { runCatching { QuickActionsTile.refresh(it) } }
        }

        internal fun start(context: Context, request: VpnRequest, result: MethodChannel.Result) {
            if (!request.tun && instance?.expectsTun() == true) {
                result.error("lockdown_requires_tun", null, null)
                return
            }
            if (pending != null || active != null) {
                result.error("busy", null, null)
                return
            }
            pending = request to result
            publish("starting", quickConnectId = request.quickConnectId)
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

        // A single, short-lived, process-memory-only prepared connection. Never
        // place this payload in an Intent, persist it, or use it for automatic start.
        private data class Prepared(val request: VpnRequest, val wallExpiry: Long, val elapsedExpiry: Long)
        private var prepared: Prepared? = null
        private var preparedContext: Context? = null
        private val expirePrepared = Runnable { invalidateQuickConnect() }

        internal fun prepareQuickConnect(context: Context, request: VpnRequest, expiresAt: Long) {
            invalidateQuickConnect()
            val now = System.currentTimeMillis()
            val ttl = (expiresAt - now).coerceIn(0L, 12 * 60 * 60 * 1000L)
            if (ttl == 0L || request.config.length > 1024 * 1024 ||
                request.allowApps && request.apps.isEmpty() ||
                (request.geoIp?.size ?: 0) > 32 * 1024 * 1024 ||
                (request.geoSite?.size ?: 0) > 32 * 1024 * 1024) return
            prepared = Prepared(request, expiresAt, SystemClock.elapsedRealtime() + ttl)
            preparedContext = context.applicationContext
            main.postDelayed(expirePrepared, ttl)
            QuickActionsTile.refresh(context)
        }

        internal fun invalidateQuickConnect() {
            main.removeCallbacks(expirePrepared)
            prepared = null
            val context = preparedContext
            preparedContext = null
            context?.let { QuickActionsTile.refresh(it) }
        }

        internal fun hasPreparedQuickConnect(): Boolean {
            val item = prepared ?: return false
            if (item.wallExpiry <= System.currentTimeMillis() ||
                item.elapsedExpiry <= SystemClock.elapsedRealtime()) {
                invalidateQuickConnect()
                return false
            }
            return true
        }

        internal fun startFromQuickAction(context: Context): Boolean {
            if (!hasPreparedQuickConnect()) return false
            val request = prepared?.request ?: return false
            if (pending != null || active != null || snapshot["state"] !in listOf("disconnected", "error")) return false
            // The tile may not ask Android for VPN permission in the background.
            // A missing grant falls back to the existing permission UI.
            if (request.tun && runCatching { VpnService.prepare(context) == null }.getOrDefault(false) == false) {
                invalidateQuickConnect()
                return false
            }
            if (!request.tun && instance?.expectsTun() == true) return false
            var accepted = true
            start(context, request, object : MethodChannel.Result {
                override fun success(result: Any?) {}
                override fun error(code: String, message: String?, details: Any?) { accepted = false }
                override fun notImplemented() { accepted = false }
            })
            return accepted
        }

        internal fun stopFromQuickAction(): Boolean {
            val service = active ?: return false
            service.stopSession(userInitiated = true)
            return true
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
    private var systemStarted = false
    private var waitingForProfile = false
    private var deliberateStop = false
    private var notificationProfile: Pair<String, Boolean>? = null
    // Keep only the current explicit session request, never persist credentials.
    private var sessionRequest: VpnRequest? = null
    private var networkRecovery: NetworkRecovery<PhysicalNetwork>? = null
    private var networkCallback: ConnectivityManager.NetworkCallback? = null
    private var defaultNetworkCallback: ConnectivityManager.NetworkCallback? = null
    private var recoveryInFlight = false
    private var waitingForNetwork: Boolean? = null
    private val networkCheck = Runnable { checkPhysicalNetwork() }

    private data class PhysicalNetwork(
        val network: Network,
        val interfaceName: String?,
        val addresses: List<String>,
        val dnsServers: List<String>,
        val routes: List<String>,
    )

    private fun physicalNetwork(): PhysicalNetwork? {
        val manager = getSystemService(ConnectivityManager::class.java)
        val network = XrayBridge.physicalNetwork(manager) ?: return null
        val links = manager.getLinkProperties(network) ?: return null
        return PhysicalNetwork(
            network,
            links.interfaceName,
            links.linkAddresses.map { it.toString() }.sorted(),
            links.dnsServers.mapNotNull { it.hostAddress }.sorted(),
            links.routes.map { it.toString() }.sorted(),
        )
    }

    private fun scheduleNetworkCheck(delay: Long = 750) {
        if (sessionRequest == null || stopping || destroyed) return
        main.removeCallbacks(networkCheck)
        main.postDelayed(networkCheck, delay)
    }

    private fun observeNetworks(request: VpnRequest, initial: PhysicalNetwork?) {
        sessionRequest = request
        networkRecovery = NetworkRecovery(initial)
        val manager = getSystemService(ConnectivityManager::class.java)
        fun callback() = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) = changed()
            override fun onLost(network: Network) {
                main.post {
                    networkRecovery?.lost { it.network == network }
                    scheduleNetworkCheck()
                }
            }
            override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) = changed()
            override fun onLinkPropertiesChanged(network: Network, linkProperties: LinkProperties) = changed()
            private fun changed() {
                main.post { scheduleNetworkCheck() }
            }
        }

        val physical = callback()
        val defaults = callback()
        val networkRequest = NetworkRequest.Builder()
            .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            .addCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
            .build()
        runCatching { manager.registerNetworkCallback(networkRequest, physical) }
            .onSuccess { networkCallback = physical }
        runCatching { manager.registerDefaultNetworkCallback(defaults) }
            .onSuccess { defaultNetworkCallback = defaults }
        scheduleNetworkCheck()
    }

    private fun stopObservingNetworks() {
        sessionRequest = null
        networkRecovery = null
        main.removeCallbacks(networkCheck)
        val manager = getSystemService(ConnectivityManager::class.java)
        networkCallback?.let { runCatching { manager.unregisterNetworkCallback(it) } }
        defaultNetworkCallback?.let { runCatching { manager.unregisterNetworkCallback(it) } }
        networkCallback = null
        defaultNetworkCallback = null
        recoveryInFlight = false
        waitingForNetwork = null
    }

    private fun showNetworkRecovery(request: VpnRequest, waiting: Boolean) {
        if (waitingForNetwork == waiting) return
        waitingForNetwork = waiting
        notificationProfile = null
        main.removeCallbacks(trafficUpdate)
        publish("starting", quickConnectId = request.quickConnectId, networkRecovering = true)
        val message = if (waiting) "Ожидание сети…" else "Переподключение VPN…"
        getSystemService(NotificationManager::class.java)
            .notify(NOTIFICATION_ID, buildNotification(request.profileName, request.tun, message))
    }

    private fun checkPhysicalNetwork() {
        val request = sessionRequest ?: return
        val state = networkRecovery ?: return
        if (stopping || destroyed || recoveryInFlight || active !== this) return
        val network = runCatching { physicalNetwork() }.getOrNull()
        when (val decision = state.observe(network, SystemClock.elapsedRealtime())) {
            NetworkRecovery.Decision.Stable -> {
                if (networkCallback == null) {
                    scheduleNetworkCheck(5000)
                }
            }
            NetworkRecovery.Decision.WaitForNetwork -> {
                showNetworkRecovery(request, waiting = true)
                // Also poll gently if callbacks are missed by the OS.
                scheduleNetworkCheck(5000)
            }
            is NetworkRecovery.Decision.RetryAfter -> scheduleNetworkCheck(decision.milliseconds)
            NetworkRecovery.Decision.Restart -> {
                val target = network ?: return
                recoveryInFlight = true
                showNetworkRecovery(request, waiting = false)
                worker.execute { startSession(request, target) }
            }
        }
    }

    // v26.11.9 duplicates the Android TUN fd; stopXray closes its duplicate,
    // not the service's descriptor. Keep the existing OS tunnel and app filter
    // throughout recovery, including retry backoff.
    private fun stopCoreForRecovery() {
        if (coreRunning || XrayBridge.invoke("getXrayState").optBoolean("running")) {
            XrayBridge.invoke("stopXray")
        }
        if (XrayBridge.invoke("getXrayState").optBoolean("running")) {
            throw VpnFailure("xray_state")
        }
        coreRunning = false
        if (dnsInstalled) LibXray.resetDNS()
        dnsInstalled = false
    }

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
    private val geodataHolder = lazy {
        @Suppress("DEPRECATION")
        val revision = packageManager.getPackageInfo(packageName, 0).lastUpdateTime
        XrayGeodata(cacheDir, revision) { name -> assets.open("xray/$name") }
    }
    private val geodata by geodataHolder
    private var coreRunning = false
    private var dnsInstalled = false
    private var processFinderInstalled = false

    override fun onCreate() {
        super.onCreate()
        instance = this
    }

    private fun androidAlwaysOn(): Boolean? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) runCatching { isAlwaysOn }.getOrNull()
        else null

    private fun androidLockdown(): Boolean? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) runCatching { isLockdownEnabled }.getOrNull()
        else null

    private fun expectsTun(): Boolean = androidLockdown() == true || (androidAlwaysOn() ?: systemStarted)

    // Android may start this service after a reboot, upgrade or process death.
    // Runtime credentials remain memory-only. Do not silently substitute a
    // different profile or open traffic when no user request is available.
    private fun awaitProfile() {
        waitingForProfile = true
        val open = openAppIntent()
        val item = Notification.Builder(this, CHANNEL_ID)
            .setContentTitle("Oksana VPN: требуется подключение")
            .setContentText("Откройте приложение и подключите VPN. Возможно, интернет заблокирован Android.")
            .setSmallIcon(R.drawable.ic_vpn_status)
            .setOngoing(true)
            .setContentIntent(open)
            .build()
        try {
            enterForeground(item)
        } catch (_: RuntimeException) {
            waitingForProfile = false
            stopSelf()
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            STOP -> stopSession(userInitiated = true)
            START -> {
                val waiting = pending
                pending = null
                if (waiting == null || active != null) {
                    if (active == null && !waitingForProfile) stopSelf(startId)
                    return START_NOT_STICKY
                }
                if (!waiting.first.tun && expectsTun()) {
                    waiting.second.error("lockdown_requires_tun", null, null)
                    awaitProfile()
                    publish("disconnected")
                    return START_NOT_STICKY
                }
                active = this
                waitingForProfile = false
                deliberateStop = false
                startResult = waiting.second
                try {
                    enterForeground(buildNotification(waiting.first.profileName, waiting.first.tun, null))
                    worker.execute { startSession(waiting.first) }
                } catch (_: RuntimeException) {
                    finish("xray", "foreground")
                }
            }
            VpnService.SERVICE_INTERFACE, null -> {
                systemStarted = true
                if (active == null && pending == null) {
                    awaitProfile()
                    publish("disconnected")
                }
            }
            else -> if (active == null && !waitingForProfile) stopSelf(startId)
        }
        return START_NOT_STICKY
    }

    private fun startSession(request: VpnRequest, recoveryTarget: PhysicalNetwork? = null) {
        var error: String? = null
        var stage = "initialize"
        val initialNetwork = recoveryTarget ?: runCatching { physicalNetwork() }.getOrNull()
        try {
            XrayBridge.initialize(this)
            if (recoveryTarget != null) {
                stage = "network_recovery"
                stopCoreForRecovery()
            }
            stage = "prepare_config"
            val config = JSONObject(request.config)
            stage = "geodata"
            val assets = prepareGeodata(request)
            val environment = JSONObject().put("xray.location.asset", assets.absolutePath)
            if (request.tun) {
                stage = "dns"
                val manager = getSystemService(ConnectivityManager::class.java)
                val network = initialNetwork?.network ?: XrayBridge.physicalNetwork(manager)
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
                val tunnel = descriptor ?: createTunnel(request)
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
        if (error != null) {
            if (recoveryTarget == null) closeSession()
            else runCatching { stopCoreForRecovery() }
        }
        main.post {
            if (stopping || destroyed) return@post
            if (recoveryTarget != null) {
                recoveryInFlight = false
                val recovery = networkRecovery ?: return@post
                if (error != null) {
                    recovery.failed(SystemClock.elapsedRealtime())
                    scheduleNetworkCheck()
                    return@post
                }
                val recovered = recovery.succeeded(recoveryTarget)
                val currentNetwork = runCatching { physicalNetwork() }.getOrNull()
                if (!recovered || currentNetwork != recoveryTarget) {
                    recovery.observe(currentNetwork, SystemClock.elapsedRealtime())
                    showNetworkRecovery(request, waiting = currentNetwork == null)
                    scheduleNetworkCheck()
                    return@post
                }
                waitingForNetwork = null
            }
            if (error != null) {
                finish(error, stage)
            } else {
                publish("running", ports = request.ports, quickConnectId = request.quickConnectId)
                notificationProfile = request.profileName to request.tun
                lastTrafficTime = 0
                trafficUpdate.run()
                startResult?.success(snapshot)
                startResult = null
                if (recoveryTarget == null) observeNetworks(request, initialNetwork)
                else scheduleNetworkCheck()
            }
        }
    }

    private fun prepareGeodata(request: VpnRequest): File {
        try {
            return geodata.prepare(request.geoIp, request.geoSite)
        } catch (_: IOException) {
            throw VpnFailure("geodata")
        }
    }

    private fun createTunnel(request: VpnRequest): ParcelFileDescriptor {
        val builder = Builder()
            .setSession("Oksana VPN")
            .setConfigureIntent(openAppIntent())
            .setMtu(1500)
            .addAddress("172.19.0.1", 30)
            .addAddress("fdfe:dcba:9876::1", 126)
            .addRoute("0.0.0.0", 0)
            .addRoute("::", 0)
            .addDnsServer(TUN_DNS)
        try {
            val configured = configureApplicationFilter(request.apps, request.allowApps) { packageId ->
                try {
                    if (request.allowApps) builder.addAllowedApplication(packageId)
                    else builder.addDisallowedApplication(packageId)
                    true
                } catch (_: PackageManager.NameNotFoundException) {
                    false
                }
            }

            if (!configured) throw VpnFailure("app_rules")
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

    private fun enterForeground(item: Notification) {
        val manager = getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(
            NotificationChannel(CHANNEL_ID, "Подключение Oksana VPN", NotificationManager.IMPORTANCE_LOW),
        )
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(NOTIFICATION_ID, item, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        } else {
            startForeground(NOTIFICATION_ID, item)
        }
    }

    // The foreground service outlives the Flutter task. Opening from a system
    // notification or Android VPN settings restores the UI, not the connection.
    private fun openAppIntent(): PendingIntent {
        val open = Intent(this, MainActivity::class.java)
            .setAction(Intent.ACTION_MAIN)
            .addCategory(Intent.CATEGORY_LAUNCHER)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        return PendingIntent.getActivity(
            this, 0, open, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
    }

    private fun buildNotification(profileName: String, tun: Boolean, speed: String?): Notification {
        val flags = PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        val open = openAppIntent()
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

    private fun stopSession(
        error: String? = null,
        result: MethodChannel.Result? = null,
        userInitiated: Boolean = false,
    ) {
        if (active !== this) {
            if (userInitiated) publish("disconnected", userInitiated = true)
            result?.success(snapshot)
            if (!waitingForProfile || !expectsTun()) stopSelf()
            return
        }
        result?.let(stopResults::add)
        deliberateStop = deliberateStop || userInitiated
        if (stopping) {
            if (userInitiated) publish("stopping", userInitiated = true)
            return
        }
        stopping = true
        stopObservingNetworks()
        notificationProfile = null
        main.removeCallbacks(trafficUpdate)
        publish("stopping", userInitiated = deliberateStop)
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
        if (geodataHolder.isInitialized()) geodata.clearSession()
    }

    private fun finish(error: String?, stage: String? = null) {
        stopObservingNetworks()
        notificationProfile = null
        main.removeCallbacks(trafficUpdate)
        val start = startResult
        startResult = null
        active = null
        stopping = false
        if (!destroyed && error != "revoked" && expectsTun()) {
            awaitProfile()
        } else {
            waitingForProfile = false
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
        }
        publish(
            if (error == null) "disconnected" else "error",
            error = error,
            stage = stage,
            userInitiated = deliberateStop || error == "revoked",
        )
        deliberateStop = false
        start?.error(error ?: "cancelled", null, stage?.let { mapOf("stage" to it) })
        stopResults.forEach { it.success(snapshot) }
        stopResults.clear()
    }

    override fun onRevoke() {
        main.post {
            invalidateQuickConnect()
            if (active === this) {
                stopSession(error = "revoked", userInitiated = true)
            } else {
                waitingForProfile = false
                systemStarted = false
                stopForeground(STOP_FOREGROUND_REMOVE)
                publish("disconnected", userInitiated = true)
                stopSelf()
            }
        }
    }

    override fun onDestroy() {
        destroyed = true
        stopObservingNetworks()
        waitingForProfile = false
        if (instance === this) instance = null
        notificationProfile = null
        main.removeCallbacks(trafficUpdate)
        if (active === this) {
            stopping = true
            worker.execute {
                closeSession()
                main.post { if (active === this) finish("service_destroyed") }
            }
        }
        super.onDestroy()
    }
}
