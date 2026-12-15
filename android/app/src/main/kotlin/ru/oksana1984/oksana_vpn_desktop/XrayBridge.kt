package ru.oksana1984.oksana_vpn_desktop

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import go.Seq
import libXray.DialerController
import libXray.LibXray
import org.json.JSONObject
import java.net.Inet6Address

internal object XrayBridge {
    fun initialize(context: Context) {
        Seq.setContext(context.applicationContext)
    }

    fun invoke(method: String, payload: JSONObject = JSONObject()): JSONObject {
        val request = JSONObject()
            .put("apiVersion", 3)
            .put("method", method)
            .put("payload", payload)
        val response = JSONObject(LibXray.invoke(request.toString()))
        if (!response.optBoolean("success")) throw VpnFailure("xray")
        return response.getJSONObject("data")
    }

    fun setBootstrapDns(
        manager: ConnectivityManager,
        network: Network?,
        controller: DialerController,
    ) {
        val address = network?.let { manager.getLinkProperties(it)?.dnsServers }
            ?.firstOrNull { !it.isLoopbackAddress && !it.isLinkLocalAddress }
        val host = address?.hostAddress ?: "1.1.1.1"
        val endpoint = if (address is Inet6Address) "[$host]:53" else "$host:53"
        LibXray.setDNS(controller, endpoint)
    }

    fun physicalNetwork(manager: ConnectivityManager): Network? {
        fun isPhysical(network: Network): Boolean {
            val capabilities = manager.getNetworkCapabilities(network) ?: return false
            return capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) &&
                capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
        }
        manager.activeNetwork?.takeIf(::isPhysical)?.let { return it }
        @Suppress("DEPRECATION")
        val networks = manager.allNetworks.filter(::isPhysical)
        return networks.firstOrNull {
            manager.getNetworkCapabilities(it)
                ?.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) == true
        } ?: networks.firstOrNull()
    }
}

internal class VpnFailure(val code: String) : Exception()
