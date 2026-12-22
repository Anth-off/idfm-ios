package com.anthoff.ligne.voice

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.os.Bundle
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import android.speech.tts.Voice
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.anthoff.ligne.core.Date
import com.anthoff.ligne.core.L10n
import com.anthoff.ligne.ui.t
import java.util.Locale

/**
 * Annonces vocales du guidage, comme un GPS : la consigne dite à voix haute aux moments clés.
 *
 * On prend la voix la plus naturelle installée dans la langue des annonces (qualité « très haute », puis « haute »),
 * de n'importe quelle région de cette langue, ou celle choisie dans Réglages. Les voix se téléchargent dans les
 * réglages Android (Synthèse vocale). La musique ou le podcast en cours baisse le temps de l'annonce, puis reprend.
 * Rien n'est dit pendant un appel téléphonique.
 */
class VoiceGuide(context: Context) : TextToSpeech.OnInitListener {
    private val context = context.applicationContext
    private val prefs = this.context.getSharedPreferences("ligne", Context.MODE_PRIVATE)
    private val audio = this.context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private val tts = TextToSpeech(this.context, this)
    private val online = OnlineVoice()
    var networkVoice by mutableStateOf(prefs.getString("voice.online", null))
        private set
    var onlineReady by mutableStateOf(false)
        private set

    suspend fun checkOnline() { onlineReady = online.available() }

    fun chooseNetwork(id: String?) {
        stop()
        networkVoice = id
        prefs.edit().putString("voice.online", id).apply()
    }

    var isReady by mutableStateOf(false)
        private set

    var isEnabled by mutableStateOf(prefs.getBoolean(ENABLED_KEY, true))
        private set

    /** Les voix installées pour la langue des annonces, la plus naturelle d'abord (relues par `refresh()`). */
    var voices by mutableStateOf<List<Voice>>(emptyList())
        private set

    /** Le nom de la voix choisie dans Réglages ; vide : la plus naturelle, automatiquement. */
    var chosenVoiceName by mutableStateOf("")
        private set

    var isSpeaking by mutableStateOf(false)
        private set

    private var lastSpoken: Pair<String, Date>? = null
    private var focusRequest: AudioFocusRequest? = null

    init {
        tts.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
            override fun onStart(utteranceId: String?) {}
            override fun onDone(utteranceId: String?) = finished()
            @Deprecated("Deprecated in Java")
            override fun onError(utteranceId: String?) = finished()
            override fun onStop(utteranceId: String?, interrupted: Boolean) = finished()
        })
    }

    override fun onInit(status: Int) {
        if (status != TextToSpeech.SUCCESS) return
        isReady = true
        refresh()
    }

    fun setVoiceEnabled(on: Boolean) {
        isEnabled = on
        prefs.edit().putBoolean(ENABLED_KEY, on).apply()
        if (!on) stop()
    }

    fun choose(voiceName: String) {
        chooseNetwork(null)
        chosenVoiceName = voiceName
        val key = chosenKey(L10n.language)
        prefs.edit().apply { if (voiceName.isEmpty()) remove(key) else putString(key, voiceName) }.apply()
        applyVoice()
    }

    /** La langue des annonces : celle de l'app, avec sa région (« fr-FR », « en-GB »…). */
    val language: Locale get() = Locale.forLanguageTag(L10n.regionalIdentifier)

    /** Relit les voix installées (ouverture des Réglages, changement de langue de l'app). */
    fun refresh() {
        if (!isReady) return
        voices = installedVoices(language)
        chosenVoiceName = prefs.getString(chosenKey(L10n.language), "") ?: ""
        applyVoice()
    }

    /** La voix des annonces : celle choisie si elle est encore installée, sinon la plus naturelle. */
    val voice: Voice?
        get() = voices.firstOrNull { it.name == chosenVoiceName && chosenVoiceName.isNotEmpty() } ?: voices.firstOrNull()

    /** Une voix naturelle (qualité haute ou très haute) est-elle installée pour la langue des annonces ? */
    val hasNaturalVoice: Boolean get() = voices.any { it.quality >= Voice.QUALITY_HIGH }

    private fun applyVoice() {
        if (!isReady) return
        val chosen = voice
        if (chosen != null) runCatching { tts.voice = chosen } else runCatching { tts.language = language }
    }

    private fun installedVoices(language: Locale): List<Voice> {
        val all = runCatching { tts.voices?.toList() }.getOrNull() ?: emptyList()
        return all
            .filter { it.locale.language == language.language }
            .filter { !it.features.contains(TextToSpeech.Engine.KEY_FEATURE_NOT_INSTALLED) }
            .sortedWith(
                compareByDescending<Voice> { it.quality }
                    // Une voix du téléphone passe avant la même en ligne : dans le métro, pas de réseau.
                    .thenBy { it.isNetworkConnectionRequired }
                    .thenByDescending { it.locale.country == language.country }
                    .thenBy { it.name },
            )
    }

    /** « FRB · premium », et la région quand ce n'est pas celle des annonces (« IOB · standard · Canada »). */
    fun describe(voice: Voice, withRegion: Boolean = false): String {
        val name = voice.name.substringAfter("-x-", voice.name).substringBefore("-").uppercase(Locale.ROOT)
            .ifEmpty { voice.name }
        val quality = when {
            voice.quality >= Voice.QUALITY_VERY_HIGH -> t("%@ · premium", name)
            voice.quality >= Voice.QUALITY_HIGH -> t("%@ · améliorée", name)
            else -> t("%@ · standard", name)
        }
        val region = voice.locale.country
        if (!withRegion || region.isEmpty() || region == language.country) return quality
        val regionName = Locale("", region).getDisplayCountry(L10n.locale)
        return t("%@ · %@", quality, regionName)
    }

    private val isOnCall: Boolean
        get() = runCatching { audio.mode == AudioManager.MODE_IN_CALL || audio.mode == AudioManager.MODE_IN_COMMUNICATION }
            .getOrDefault(false)

    /**
     * Dit une phrase. `interrupt` : coupe l'annonce en cours (consigne urgente). Une phrase en plusieurs variantes
     * (français fun, séparées par « ‖ ») : l'une d'elles, au hasard.
     */
    fun prepare(route: com.anthoff.ligne.core.Journey) {
        val voice = networkVoice ?: return
        if (!isEnabled) return
        val phrases = route.transitLegs.flatMap { leg ->
            listOfNotNull(com.anthoff.ligne.core.VoiceScript.trainArriving(leg),
                leg.alightingStop?.let { com.anthoff.ligne.core.VoiceScript.nextIsAlighting(it) })
        }
        online.prepare(phrases.map { L10n.spokenVariant(com.anthoff.ligne.core.VoiceScript.spoken(it)) }, voice)
    }

    fun say(text: String, interrupt: Boolean = false, force: Boolean = false) {
        if ((!isEnabled && !force) || text.isEmpty() || isOnCall || (!isReady && networkVoice == null)) return
        val now = Date.now()
        // Pas deux fois la même phrase à moins de 20 s d'écart.
        if (!force) lastSpoken?.let { (last, at) -> if (last == text && now - at < 20) return }
        lastSpoken = text to now
        requestFocus()
        val spoken = L10n.spokenVariant(text)
        val voice = networkVoice
        if (voice != null) {
            isSpeaking = true
            online.speak(spoken, voice, { !isOnCall }, { local(spoken, interrupt, now) }, ::finished)
        } else local(spoken, interrupt, now)
    }

    private fun local(text: String, interrupt: Boolean, now: Date) {
        if (!isReady || isOnCall) return finished()
        // Le flux vient des attributs audio (guidage) : la musique baisse le temps de l'annonce.
        val params = Bundle()
        tts.setSpeechRate(1.02f)
        tts.speak(
            text, if (interrupt) TextToSpeech.QUEUE_FLUSH else TextToSpeech.QUEUE_ADD, params,
            "ligne-${now.seconds}",
        )
        isSpeaking = true
    }

    fun close() {
        stop()
        tts.shutdown()
    }

    fun stop() {
        online.reset()
        runCatching { tts.stop() }
        finished()
    }

    private fun requestFocus() {
        val attributes = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_ASSISTANCE_NAVIGATION_GUIDANCE)
            .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
            .build()
        tts.setAudioAttributes(attributes)
        val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK)
            .setAudioAttributes(attributes)
            .build()
        focusRequest = request
        runCatching { audio.requestAudioFocus(request) }
    }

    private fun finished() {
        if (runCatching { tts.isSpeaking }.getOrDefault(false)) return
        isSpeaking = false
        focusRequest?.let { runCatching { audio.abandonAudioFocusRequest(it) } }
        focusRequest = null
    }

    companion object {
        const val ENABLED_KEY = "voice.enabled"

        /** La voix choisie pour une langue (« voice.identifier.fr ») ; absente : la plus naturelle. */
        fun chosenKey(language: String) = "voice.identifier.$language"
    }
}
