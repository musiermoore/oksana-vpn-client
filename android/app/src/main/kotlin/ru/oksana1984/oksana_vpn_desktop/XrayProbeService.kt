package ru.oksana1984.oksana_vpn_desktop

import android.app.Service
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.net.ConnectivityManager
import android.os.Binder
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.Message
import android.os.Messenger
import android.os.Parcel
import android.os.ParcelFileDescriptor
import android.os.Process
import libXray.DialerController
import libXray.LibXray
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.Executors

// libXray's probe cannot run in the same process as a managed Xray instance.
class XrayProbeService : Service() {
    private val worker = Executors.newSingleThreadExecutor()
    @Volatile private var bindSocket: DialerController? = null
    private var initialized = false
    private val messenger = Messenger(Handler(Looper.getMainLooper()) { message ->
        val reply = message.replyTo
        val config = message.data.getString("config")
        val url = message.data.getString("url")
        val protector = message.data.getBinder("protector")
        if (reply != null && config != null && url != null && protector != null) {
            worker.execute {
                val delay = measure(config, url, protector)
                runCatching { reply.send(Message.obtain().apply { arg1 = delay }) }
            }
        }
        true
    })

    override fun onBind(intent: Intent?): IBinder = messenger.binder

    override fun onDestroy() {
        worker.shutdownNow()
        super.onDestroy()
    }

    private fun measure(config: String, url: String, protector: IBinder): Int {
        return try {
            XrayBridge.initialize(this)
            val manager = getSystemService(ConnectivityManager::class.java)
            val network = XrayBridge.physicalNetwork(manager)
            if (!initialized) {
                LibXray.registerDialerController { fd -> bindSocket?.protectFd(fd) == true }
                initialized = true
            }
            val controller = DialerController { fd ->
                protectSocket(protector, fd.toInt())
            }
            bindSocket = controller
            XrayBridge.setBootstrapDns(manager, network, controller)
            val payload = JSONObject()
                .put("configs", JSONArray().put(JSONObject().put("xrayJson", config)))
                .put("url", url)
                .put("timeout", 5)
            val item = XrayBridge.invoke("pingBatch", payload)
                .getJSONArray("results").getJSONObject(0)
            if (item.optBoolean("success")) item.optInt("delay", -1) else -1
        } catch (_: Exception) {
            -1
        } catch (_: LinkageError) {
            -1
        } finally {
            runCatching { if (initialized) LibXray.resetDNS() }
            bindSocket = null
        }
    }

    companion object {
        private const val PROTECT_SOCKET = IBinder.FIRST_CALL_TRANSACTION

        private val socketProtector = object : Binder() {
            override fun onTransact(code: Int, data: Parcel, reply: Parcel?, flags: Int): Boolean {
                if (code != PROTECT_SOCKET) return super.onTransact(code, data, reply, flags)
                if (Binder.getCallingUid() != Process.myUid() || reply == null) return false
                val protected = ParcelFileDescriptor.CREATOR.createFromParcel(data).use {
                    OksanaVpnService.protectProbeSocket(it.fd)
                }
                reply.writeNoException()
                reply.writeInt(if (protected) 1 else 0)
                return true
            }
        }

        private fun protectSocket(protector: IBinder, fd: Int): Boolean {
            val request = Parcel.obtain()
            val reply = Parcel.obtain()
            return try {
                ParcelFileDescriptor.fromFd(fd).use {
                    it.writeToParcel(request, 0)
                    if (!protector.transact(PROTECT_SOCKET, request, reply, 0)) return false
                    reply.readException()
                    reply.readInt() == 1
                }
            } catch (_: Exception) {
                false
            } finally {
                request.recycle()
                reply.recycle()
            }
        }

        internal fun probe(context: Context, config: String, url: String, complete: (Int) -> Unit) {
            if (config.length > 200_000) {
                complete(-1)
                return
            }
            val application = context.applicationContext
            val handler = Handler(Looper.getMainLooper())
            var bound = false
            var finished = false
            lateinit var timeout: Runnable
            val connection = object : ServiceConnection {
                fun finish(value: Int) {
                    if (finished) return
                    finished = true
                    handler.removeCallbacks(timeout)
                    if (bound) application.unbindService(this)
                    complete(value)
                }

                override fun onServiceConnected(name: ComponentName, binder: IBinder) {
                    if (finished) return
                    val request = Message.obtain().apply {
                        replyTo = Messenger(Handler(Looper.getMainLooper()) {
                            finish(it.arg1)
                            true
                        })
                        data = Bundle().apply {
                            putString("config", config)
                            putString("url", url)
                            putBinder("protector", socketProtector)
                        }
                    }
                    try {
                        Messenger(binder).send(request)
                    } catch (_: Exception) {
                        finish(-1)
                    }
                }

                override fun onServiceDisconnected(name: ComponentName) = finish(-1)
                override fun onNullBinding(name: ComponentName) = finish(-1)
                override fun onBindingDied(name: ComponentName) = finish(-1)
            }
            timeout = Runnable { connection.finish(-1) }
            try {
                bound = application.bindService(
                    Intent(application, XrayProbeService::class.java), connection, BIND_AUTO_CREATE,
                )
            } catch (_: RuntimeException) {
                connection.finish(-1)
            }
            if (bound) handler.postDelayed(timeout, 25_000) else connection.finish(-1)
        }
    }
}
