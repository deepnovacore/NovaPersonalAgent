package com.nova.nova_local_ai

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities

/** The network the device is on right now, for asking before a large download (iOS `NetworkPath`). */
object NetworkPath {
    /**
     * `expensive`: cellular or any metered network (a personal hotspot is metered); `constrained`: Data Saver is on for
     * this app; `satisfied`: there is a network with internet. With no network at all every flag is false.
     */
    fun current(context: Context): Map<String, Boolean> {
        val manager = context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val capabilities = manager.activeNetwork?.let { manager.getNetworkCapabilities(it) }
            ?: return mapOf("expensive" to false, "constrained" to false, "satisfied" to false)
        val expensive = capabilities.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) ||
            !capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED)
        val constrained = manager.restrictBackgroundStatus == ConnectivityManager.RESTRICT_BACKGROUND_STATUS_ENABLED
        val satisfied = capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
        return mapOf("expensive" to expensive, "constrained" to constrained, "satisfied" to satisfied)
    }

    /**
     * The network a download may open its connection on right now, or null to wait: the active network when it has
     * internet and, unless [allowsExpensive], is neither cellular nor metered. The connection is bound to it, so a
     * switch to cellular after this check cannot carry the request.
     */
    fun usable(context: Context, allowsExpensive: Boolean): Network? {
        val manager = context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val network = manager.activeNetwork ?: return null
        return network.takeIf { stillUsable(context, it, allowsExpensive) }
    }

    /** Whether a connection bound to [network] may go on: it is still up and, unless [allowsExpensive], unmetered. */
    fun stillUsable(context: Context, network: Network, allowsExpensive: Boolean): Boolean {
        val manager = context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val capabilities = manager.getNetworkCapabilities(network) ?: return false
        if (!capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)) return false
        return allowsExpensive || (!capabilities.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) &&
            capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED))
    }
}
