package com.anthoff.ligne

import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import androidx.compose.runtime.*
import kotlinx.coroutines.launch

/** Une seule observation par fenêtre active. Une déconnexion ne coupe jamais un guidage local. */
@Composable
internal fun MonitorConnectivity(model: AppModel, results: Boolean) {
    val scope = rememberCoroutineScope()
    val onResults by rememberUpdatedState(results)
    DisposableEffect(model) {
        val manager = model.app.getSystemService(ConnectivityManager::class.java)
        fun check() {
            scope.launch {
                val network = manager.activeNetwork
                val caps = manager.getNetworkCapabilities(network)
                val missing = caps?.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) != true
                val restored = !missing && model.offline
                model.offline = missing
                if (restored && !model.isDemo) {
                    if (onResults && model.journeyError == com.anthoff.ligne.core.TransitError.Network &&
                        !model.journeyLoad.isLoading && model.guidance == null) model.search()
                    if (model.account.connected) model.account.refresh()
                    model.refreshTrafficSoon()
                }
            }
        }
        val events = object : ConnectivityManager.NetworkCallback() {
            override fun onLost(network: Network) = check()
            override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) = check()
        }
        val power = model.app.getSystemService(android.os.PowerManager::class.java)
        val saver = object : android.content.BroadcastReceiver() {
            override fun onReceive(context: android.content.Context?, intent: android.content.Intent?) {
                model.batterySaver = power.isPowerSaveMode
            }
        }
        androidx.core.content.ContextCompat.registerReceiver(model.app, saver,
            android.content.IntentFilter(android.os.PowerManager.ACTION_POWER_SAVE_MODE_CHANGED),
            androidx.core.content.ContextCompat.RECEIVER_NOT_EXPORTED)
        model.batterySaver = power.isPowerSaveMode
        manager.registerDefaultNetworkCallback(events)
        check()
        onDispose {
            model.app.unregisterReceiver(saver)
            manager.unregisterNetworkCallback(events)
        }
    }
}
