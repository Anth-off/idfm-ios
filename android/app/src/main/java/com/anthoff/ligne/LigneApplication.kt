package com.anthoff.ligne

import android.app.Application
import com.anthoff.ligne.guidance.GuidanceNotifications
import com.anthoff.ligne.ui.Texts

/** L'app : la langue d'abord (les textes du cœur en dépendent), puis l'état partagé par tous les écrans. */
class LigneApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        instance = this
        Texts.init(this)
        GuidanceNotifications.createChannels(this)
        model = AppModel(this)
    }

    companion object {
        lateinit var instance: LigneApplication
            private set
        lateinit var model: AppModel
            private set
    }
}
