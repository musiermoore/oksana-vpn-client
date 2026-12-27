package ru.oksana1984.oksana_vpn_desktop

import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.UUID

/** Quick settings actions use the currently selected profile in Flutter. No
 * profile data or credentials are kept by the tile or passed in its intents. */
internal object QuickActionsBridge {
    private const val EXTRA_TOKEN = "ru.oksana1984.oksanavpn.QUICK_ACTION_TOKEN"
    private var owner: MainActivity? = null
    private var channel: MethodChannel? = null
    private var ready = false
    private var phase = "disconnected"
    private var canConnect = false
    private data class PendingAction(val token: String, val action: String, val expiresAt: Long)
    private var pending: PendingAction? = null

    fun register(activity: MainActivity, messenger: BinaryMessenger) {
        unregisterCurrent()
        owner = activity
        channel = MethodChannel(messenger, "oksanavpn/quick_actions").also { control ->
            control.setMethodCallHandler { call, result ->
                when (call.method) {
                    "ready" -> { ready = true; result.success(null) }
                    "unready" -> {
                        ready = false; canConnect = false; pending = null
                        result.success(null)
                    }
                    "update" -> {
                        phase = call.argument<String>("phase") ?: "disconnected"
                        canConnect = call.argument<Boolean>("canConnect") == true
                        result.success(null)
                    }
                    else -> { result.notImplemented(); return@setMethodCallHandler }
                }
                QuickActionsTile.refresh()
            }
        }
        QuickActionsTile.refresh()
    }

    fun unregister(activity: MainActivity) {
        if (owner !== activity) return
        unregisterCurrent()
        QuickActionsTile.refresh()
    }

    private fun unregisterCurrent() {
        channel?.setMethodCallHandler(null)
        channel = null
        owner = null
        ready = false
        phase = "disconnected"
        canConnect = false
        pending = null
    }

    fun action(): String? {
        if (!ready) return null
        return when {
            phase == "running" && OksanaVpnService.snapshot["state"] == "running" -> "disconnect"
            (phase == "disconnected" || phase == "error") && canConnect &&
                OksanaVpnService.snapshot["state"] in listOf("disconnected", "error") -> "connect"
            else -> null
        }
    }

    fun activityIntent(context: Context): Intent {
        val intent = Intent(context, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        action()?.let { action ->
            val token = UUID.randomUUID().toString()
            pending = PendingAction(token, action, SystemClock.elapsedRealtime() + 15000)
            intent.putExtra(EXTRA_TOKEN, token)
        }
        return intent
    }

    // MainActivity is exported for the auth deep link. Never accept a raw action
    // from an arbitrary external Intent. Only a short-lived, single-use token
    // generated in this process by the Quick Settings tile can trigger one.
    fun accept(intent: Intent?) {
        val token = intent?.getStringExtra(EXTRA_TOKEN) ?: return
        intent.removeExtra(EXTRA_TOKEN)
        val expected = pending ?: return
        if (token != expected.token) return
        pending = null
        if (SystemClock.elapsedRealtime() > expected.expiresAt || action() != expected.action) return
        channel?.invokeMethod("action", expected.action)
    }
}

class QuickActionsTile : TileService() {
    companion object {
        private val main = Handler(Looper.getMainLooper())
        private var listeningTile: QuickActionsTile? = null
        private val renderPending = Runnable { listeningTile?.renderTile() }

        // Standard-mode tiles are bound while visible. Render the latest native
        // state on the main thread rather than relying on an active-mode rebind.
        fun refresh() {
            main.removeCallbacks(renderPending)
            main.post(renderPending)
        }
    }

    override fun onTileAdded() {
        super.onTileAdded()
        renderTile()
    }

    override fun onStartListening() {
        super.onStartListening()
        listeningTile = this
        // Reopening the shade must recover the latest native state even if
        // changes happened while the service was not bound.
        renderTile()
    }

    override fun onStopListening() {
        clearListener()
        super.onStopListening()
    }

    override fun onTileRemoved() {
        clearListener()
        super.onTileRemoved()
    }

    override fun onDestroy() {
        clearListener()
        super.onDestroy()
    }

    private fun clearListener() {
        if (listeningTile === this) listeningTile = null
    }

    private fun renderTile() {
        val state = OksanaVpnService.snapshot["state"]
        val tile = qsTile ?: return
        tile.state = when (state) {
            "running" -> Tile.STATE_ACTIVE
            "starting" -> if (OksanaVpnService.snapshot["networkRecovering"] == true) Tile.STATE_ACTIVE else Tile.STATE_UNAVAILABLE
            "stopping" -> Tile.STATE_UNAVAILABLE
            else -> Tile.STATE_INACTIVE
        }
        tile.label = "Oksana VPN"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            tile.subtitle = when (state) {
                "starting" -> if (OksanaVpnService.snapshot["networkRecovering"] == true) "Переподключение…" else "Подключение…"
                "stopping" -> "Отключение…"
                "running" -> "Отключить"
                else -> when (if (OksanaVpnService.hasPreparedQuickConnect()) "connect" else QuickActionsBridge.action()) {
                    "connect" -> "Подключить"
                    "disconnect" -> "Отключить"
                    else -> "Открыть VPN"
                }
            }
        }
        tile.updateTile()
    }

    override fun onClick() {
        super.onClick()
        if (OksanaVpnService.snapshot["state"] in listOf("starting", "stopping") &&
            OksanaVpnService.snapshot["networkRecovering"] != true) return
        if (isLocked) unlockAndRun { launchAction() } else launchAction()
    }

    @Suppress("DEPRECATION")
    private fun launchAction() {
        // A live service can stop immediately, even when Flutter is no longer
        // loaded. The service marks this as deliberate so auto-recovery does
        // not undo the user's choice. Starting still uses the selected profile.
        if ((OksanaVpnService.snapshot["state"] == "running" ||
                OksanaVpnService.snapshot["networkRecovering"] == true) &&
            OksanaVpnService.stopFromQuickAction()) return
        if (OksanaVpnService.startFromQuickAction(this)) return
        val intent = QuickActionsBridge.activityIntent(this)
        if (Build.VERSION.SDK_INT >= 34) {
            startActivityAndCollapse(PendingIntent.getActivity(
                this, 802, intent, PendingIntent.FLAG_CANCEL_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            ))
        } else {
            startActivityAndCollapse(intent)
        }
    }
}
