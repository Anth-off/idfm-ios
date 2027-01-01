package com.anthoff.ligne

import android.app.Application
import androidx.compose.runtime.getValue
import androidx.compose.runtime.setValue
import androidx.compose.runtime.mutableStateOf
import com.anthoff.ligne.guidance.GuidanceNotifications
import com.anthoff.ligne.ui.Texts
import com.mapbox.common.MapboxOptions

/** L'app : la langue d'abord (les textes du cœur en dépendent), puis l'état partagé par tous les écrans. */
class LigneApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        instance = this
        Texts.init(this)
        com.anthoff.ligne.pass.loadAccent(this)
        AppConfig.load().mapboxToken?.let { MapboxOptions.accessToken = it }
        GuidanceNotifications.createChannels(this)
        model = AppModel(this)
        model.updates?.configure()
    }

    companion object {
        lateinit var instance: LigneApplication
            private set
        private var current by mutableStateOf<AppModel?>(null)
        var model: AppModel
            get() = checkNotNull(current)
            private set(value) { current = value }

        fun changeSession() {
            val old = model
            old.close()
            model = AppModel(instance)
            model.updates?.configure()
            model.location.refreshPermission()
            if (model.location.isAuthorized) model.location.start(precise = false)
        }
    }
}
