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
        if (!response.optBoolean("success")) {
            // Inspect the native error transiently; return only fixed reason codes.
            val detail = response.opt("error")?.toString()?.lowercase().orEmpty()
            val code = when {
                "address already in use" in detail -> "address_in_use"
                "failed to load config" in detail || "invalid config" in detail ||
                    "failed to build config" in detail || "failed to parse" in detail -> "xray_config"
                "geoip" in detail || "geosite" in detail || "geodata" in detail -> "geodata"
                "dns" in detail -> "xray_dns"
                "transport" in detail -> "xray_transport"
                else -> "xray"
            }
            throw VpnFailure(code)
        }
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
        val active = manager.activeNetwork
        active?.takeIf(::isPhysical)?.let { return it }
        val activeCapabilities = active?.let(manager::getNetworkCapabilities)
        val physicalTransports = listOf(
            NetworkCapabilities.TRANSPORT_ETHERNET,
            NetworkCapabilities.TRANSPORT_WIFI,
            NetworkCapabilities.TRANSPORT_CELLULAR,
        )
        @Suppress("DEPRECATION")
        val networks = manager.allNetworks.filter(::isPhysical)
        // The VPN can itself be activeNetwork. Prefer a validated physical
        // default, then a validated wired/Wi-Fi path over standby cellular.
        return networks.maxWithOrNull(compareBy<Network> {
            val capabilities = manager.getNetworkCapabilities(it)
            capabilities?.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) == true
        }.thenBy {
            val capabilities = manager.getNetworkCapabilities(it)
            // VPN capabilities can carry the transport of its default
            // underlying network, even while both Wi-Fi and cellular exist.
            physicalTransports.any { transport ->
                activeCapabilities?.hasTransport(transport) == true &&
                    capabilities?.hasTransport(transport) == true
            }
        }.thenBy {
            val capabilities = manager.getNetworkCapabilities(it)
            when {
                capabilities?.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) == true -> 3
                capabilities?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true -> 2
                capabilities?.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) == true -> 1
                else -> 0
            }
        }.thenBy { it.networkHandle })
    }
}

internal class VpnFailure(val code: String) : Exception()
