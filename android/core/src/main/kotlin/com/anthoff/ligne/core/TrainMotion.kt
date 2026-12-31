package com.anthoff.ligne.core

import kotlin.math.abs
import kotlin.math.acos
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt

// Arrêt ou marche, d'après les capteurs de mouvement (port de TrainMotion.swift).
//
// - une rame qui part pousse : l'accélération horizontale moyenne, dans un repère à verticale fixe, monte franchement
//   en 1 à 3 s. Moyennée sur 2 s (métro) ou 4 s (RER), la main qui bouge le téléphone s'annule presque ;
// - à l'arrêt, le capteur rend d'un coup une partie du freinage : un à-coup, puis une poussée opposée au freinage qui
//   s'éteint lentement. C'est la signature de l'arrêt ;
// - le GPS (positions fraîches, pas figées) confirme : plus de 2 m/s, la rame roule ;
// - en RER, la rame à quai est calme (vibrations, pression stable).

enum class TrainMotionPhase { unknown, stopped, moving }

data class TrainMotionEvent(
    val kind: Kind,
    /** Début réel de l'arrêt ou du départ : la détection arrive quelques secondes après. */
    val at: Date,
    /** Les mesures étaient interrompues depuis cette heure (marche, grands gestes). */
    val gapStart: Date? = null,
    val cause: Cause? = null,
) {
    enum class Kind { stopped, moving }

    /** Ce qui a fait conclure, pour le journal du trajet et les rejeux. */
    enum class Cause(val raw: String) {
        push("poussée"), sustainedPush("poussée tenue"), gps("GPS"), vibration("vibrations"),
        jolt("à-coup"), still("calme"), pressure("baromètre"), gpsStill("GPS immobile");
    }
}

/** Un vecteur à trois dimensions. */
data class Vector3(val x: Double, val y: Double, val z: Double) {
    val norm: Double get() = sqrt(x * x + y * y + z * z)
}

/** Une demi-seconde de mesures à 50 Hz, résumée. */
data class MotionBlock(
    /** Fin du bloc. */
    val time: Date,
    /** Norme moyenne de l'accélération sans la gravité (m/s²). */
    val vibration: Double,
    /** Plus forte secousse (m/s²) et plus forte rotation (rad/s) du bloc. */
    val peak: Double,
    val rotation: Double,
    /** Plus grand basculement du téléphone pendant le bloc (degrés). */
    val tilt: Double,
    /** Poussée : accélération horizontale moyenne en repère fixe (m/s²). */
    val pushX: Double,
    val pushY: Double,
)

object FrozenFix {
    /** La même position qu'avant (au centimètre près), sans vitesse ni cap : le système ressert la dernière. */
    fun isFrozen(previous: Coordinate, current: Coordinate, speed: Double, course: Double): Boolean =
        abs(previous.latitude - current.latitude) < 1e-7 && abs(previous.longitude - current.longitude) < 1e-7 &&
            speed <= 0.05 && course < 0
}

object MotionFrame {
    /** Un vecteur du repère du téléphone dans un repère à verticale fixe : Rz(lacet)·Rx(tangage)·Ry(roulis). */
    fun world(v: Vector3, roll: Double, pitch: Double, yaw: Double): Vector3 {
        val cr = cos(roll); val sr = sin(roll); val cp = cos(pitch); val sp = sin(pitch); val cy = cos(yaw); val sy = sin(yaw)
        val x1 = cr * v.x + sr * v.z; val y1 = v.y; val z1 = -sr * v.x + cr * v.z
        val x2 = x1; val y2 = cp * y1 - sp * z1; val z2 = sp * y1 + cp * z1
        return Vector3(cy * x2 - sy * y2, sy * x2 + cy * y2, z2)
    }

    /** Un vecteur du repère du téléphone dans le repère du monde, par une matrice de rotation 3×3 (Android, par lignes). */
    fun world(v: Vector3, rotation: FloatArray): Vector3 = Vector3(
        rotation[0] * v.x + rotation[1] * v.y + rotation[2] * v.z,
        rotation[3] * v.x + rotation[4] * v.y + rotation[5] * v.z,
        rotation[6] * v.x + rotation[7] * v.y + rotation[8] * v.z,
    )
}

/**
 * Détecte si la rame roule ou est arrêtée (voir l'en-tête du fichier).
 * Une instance n'est pas partagée entre fils d'exécution : l'app la nourrit sur une seule file.
 */
class TrainMotionDetector(var settings: Settings = Settings.metro) {
    data class Settings(
        val blockDuration: TimeInterval = 0.5,
        /** Poussée moyennée sur ce nombre de blocs (4 : 2 s en métro ; 8 : 4 s en RER). */
        val pushBlocks: Int = 4,
        /** Départ : la poussée atteint ce seuil (m/s²)… */
        val departurePush: Double = 0.35,
        /** … en partant d'un creux au plus à ce niveau, atteint depuis l'arrêt. */
        val calmPush: Double = 0.18,
        /** À-coup de fin de freinage : écart (m/s²) entre la poussée de la dernière seconde et celle d'avant. */
        val jolt: Double = 0.40,
        /** L'à-coup est jugé sur ce temps (s). */
        val confirmation: TimeInterval = 4.0,
        /** Plus forte poussée attendue juste après l'arrêt (m/s²). */
        val artefactMin: Double = 0.3,
        /** Freinage assez net pour vérifier que la poussée d'après l'arrêt lui est opposée (m/s²). */
        val brakingMin: Double = 0.06,
        val oppositeAngle: Double = 60.0,
        val stableAngle: Double = 35.0,
        /** Au bout de `confirmation`, la poussée ne vaut plus que cette part de son maximum. */
        val decay: Double = 0.9,
        /** Juste après un départ, la rame accélère : pas d'arrêt avant ce délai (s). */
        val guardAfterDeparture: TimeInterval = 12.0,
        /** RER : à quai, vibrations sous ce niveau et pression stable ; null : pas de condition (métro). */
        val calmVibration: Double? = null,
        val calmPressureRate: Double? = null,
        /** Sans à-coup vu : un long calme de la poussée dit aussi l'arrêt. */
        val stillPush: Double = 0.12,
        val stillDuration: TimeInterval = 25.0,
        /** RER : vibrations doublées par rapport au quai, 4 s durant, avec une poussée, disent aussi le départ. */
        val vibrationDeparture: Boolean = false,
        val vibrationPush: Double = 0.1,
        /** Vitesse GPS (m/s) au-delà de laquelle la rame roule. */
        val gpsMovingSpeed: Double = 2.0,
        /** Grands gestes : au-delà, c'est la main, pas la rame (mesures ignorées 2 s). */
        val handlingPeak: Double = 4.0,
        val handlingRotation: Double = 2.0,
        val handlingTilt: Double = 25.0,
        /** Marche ou gestes plus longtemps que ça : on ne sait plus si la rame roule ou est à quai. */
        val gapDuration: TimeInterval = 6.0,
        /** À quai d'après le voyageur (« Je suis à ») : une poussée tenue est le départ, pas avant ce délai. */
        val assumedStopGuard: TimeInterval = 15.0,
        val sustainedPush: TimeInterval = 2.0,
        /** RER : peu après un freinage, la pression ne bouge plus, vibrations basses, poussée retombée : arrêt. */
        val flatPressureSpan: TimeInterval? = null,
        val flatPressureRange: Double = 0.006,
        val flatVibration: Double = 0.45,
        val flatPush: Double = 0.15,
        val flatDuration: TimeInterval = 5.0,
        val brakingPush: Double = 0.3,
        val flatAfterBraking: TimeInterval = 30.0,
    ) {
        companion object {
            val metro = Settings()
            val rer = Settings(
                pushBlocks = 8, departurePush = 0.15, calmPush = 0.07, jolt = 0.30, artefactMin = 0.25,
                brakingMin = 0.05, calmVibration = 0.64, calmPressureRate = 0.01, stillPush = 0.05,
                stillDuration = 20.0, vibrationDeparture = true, flatPressureSpan = 4.0,
            )

            /** RER et trains accélèrent et freinent plus doucement que le métro, le tram ou le bus. */
            fun forMode(mode: TransitMode?): Settings =
                if (mode == TransitMode.rer || mode == TransitMode.train) rer else metro
        }
    }

    var phase: TrainMotionPhase = TrainMotionPhase.unknown; private set
    var phaseStart: Date? = null; private set
    /** Vibrations des 2 dernières secondes (m/s²), pour le diagnostic. */
    var level: Double = 0.0; private set
    /** Poussée actuelle (m/s²) et seuil de départ, pour le diagnostic. */
    var push: Double = 0.0; private set
    val threshold: Double get() = settings.departurePush
    /** L'utilisateur marche ou fait un grand geste : les mesures sont ignorées. */
    var isUserActive: Boolean = false; private set

    private class Block(
        val t: Double, val vibration: Double, val pushX: Double, val pushY: Double, val active: Boolean,
        /** Poussée moyennée sur `pushBlocks` (null : fenêtre incomplète ou troublée par un geste). */
        var push: Double?,
    )

    private val blocks = ArrayList<Block>()

    /** Le guidage tourne moins souvent que les capteurs. Conserver la poussée maximale
     * des derniers blocs complets, sans inclure les gestes du voyageur. */
    fun recentPush(now: Date): Double? {
        var maximum: Double? = null
        for (i in blocks.indices.reversed()) {
            val block = blocks[i]
            if (now.seconds - block.t > 1.4) break
            val value = block.push ?: break
            maximum = max(maximum ?: value, value)
        }
        return maximum
    }

    private var firstIndex = 0
    private var candidate: Pair<Double, Int>? = null
    private var lowest = Double.POSITIVE_INFINITY
    private var calmSince: Double? = null
    private var flatSince: Double? = null
    private var strongPushAt = Double.NEGATIVE_INFINITY
    private val stopVibrations = ArrayList<Double>()
    private val pressures = ArrayList<Pair<Double, Double>>()
    private var gpsMovingAt = Double.NEGATIVE_INFINITY
    private var gpsStillSince: Double? = null
    private var gpsLast = Double.NEGATIVE_INFINITY
    private var userActiveUntil = Double.NEGATIVE_INFINITY
    private var activeSince: Double? = null
    private var gapStart: Double? = null
    private var assumedStopAt: Double? = null
    private var strongSince: Double? = null
    private val events = ArrayList<TrainMotionEvent>()

    private var sampleStart: Date? = null
    private var sampleCount = 0
    private var sampleSum = 0.0
    private var samplePeak = 0.0
    private var sampleRotation = 0.0
    private var samplePushX = 0.0
    private var samplePushY = 0.0
    private var sampleGravity: Vector3? = null
    private var sampleTilt = 0.0

    // Entrées

    /**
     * Une mesure à 50 Hz : accélération sans la gravité dans le repère du téléphone (m/s²), vitesse de rotation (rad/s),
     * gravité vue par le téléphone et attitude (radians) dans le repère à verticale fixe.
     */
    fun add(acceleration: Vector3, rotation: Double, gravity: Vector3, roll: Double, pitch: Double, yaw: Double, at: Date) {
        val w = MotionFrame.world(acceleration, roll, pitch, yaw)
        addSample(acceleration.norm, w, rotation, gravity, at)
    }

    /** Android : l'accélération dans le repère du téléphone et la même dans le repère du monde (vecteur de rotation). */
    fun addWorld(acceleration: Vector3, world: Vector3, rotation: Double, gravity: Vector3, at: Date) =
        addSample(acceleration.norm, world, rotation, gravity, at)

    private fun addSample(norm: Double, w: Vector3, rotation: Double, gravity: Vector3, time: Date) {
        if (sampleStart == null) sampleStart = time
        if (sampleGravity == null) sampleGravity = gravity
        sampleGravity?.let { sampleTilt = max(sampleTilt, angle(it, gravity)) }
        sampleCount += 1
        sampleSum += norm
        samplePeak = max(samplePeak, norm)
        sampleRotation = max(sampleRotation, rotation)
        samplePushX += w.x
        samplePushY += w.y
        val start = sampleStart
        if (start != null && time.timeIntervalSince(start) >= settings.blockDuration) {
            val n = sampleCount.toDouble()
            val block = MotionBlock(time, sampleSum / n, samplePeak, sampleRotation, sampleTilt, samplePushX / n, samplePushY / n)
            sampleStart = time
            sampleCount = 0
            sampleSum = 0.0
            samplePeak = 0.0
            sampleRotation = 0.0
            samplePushX = 0.0
            samplePushY = 0.0
            sampleGravity = null
            sampleTilt = 0.0
            addBlock(block)
        }
    }

    /** Le podomètre a compté des pas : on marche, les mesures ne disent rien de la rame. */
    fun userIsWalking(at: Date, duration: TimeInterval = 4.0) {
        userActiveUntil = max(userActiveUntil, at.seconds + duration)
    }

    /** Pression du baromètre (hPa). */
    fun addPressure(hPa: Double, at: Date) {
        val t = at.seconds
        pressures.add(t to hPa)
        if (t - pressures.first().first > 20) pressures.removeAll { t - it.first > 12 }
    }

    /**
     * Une position GPS assez précise : sa vitesse (m/s). `frozen` : la même position qu'avant, sans vitesse ni cap.
     * `speedAccuracy` : précision de la vitesse (m/s).
     */
    fun addGpsSpeed(speed: Double, frozen: Boolean, at: Date, speedAccuracy: Double? = null) {
        if (frozen || speed < 0) return
        val t = at.seconds
        val noisy = speedAccuracy?.let { it >= 0 && speed - it < 0.5 } ?: false
        if (speed >= settings.gpsMovingSpeed && !noisy) gpsMovingAt = t
        if (speed < 0.3) {
            if (gpsStillSince == null || t - gpsLast > 3) gpsStillSince = t
        } else {
            gpsStillSince = null
        }
        gpsLast = t
    }

    /** On sait par ailleurs ce que fait la rame (bouton « Je suis à », tests, reprise). */
    fun assume(phase: TrainMotionPhase, since: Date) {
        this.phase = phase
        phaseStart = since
        candidate = null
        calmSince = null
        flatSince = null
        lowest = Double.POSITIVE_INFINITY
        stopVibrations.clear()
        gapStart = null
        strongSince = null
        assumedStopAt = if (phase == TrainMotionPhase.stopped) since.seconds else null
    }

    /** Arrêts et départs détectés depuis le dernier appel. */
    fun drainEvents(): List<TrainMotionEvent> {
        val out = events.toList()
        events.clear()
        return out
    }

    companion object {
        /** Angle (degrés) entre deux directions. */
        fun angle(a: Vector3, b: Vector3): Double {
            val na = a.norm
            val nb = b.norm
            if (na <= 0 || nb <= 0) return 0.0
            val cosine = max(-1.0, min(1.0, (a.x * b.x + a.y * b.y + a.z * b.z) / (na * nb)))
            return acos(cosine) * 180 / Math.PI
        }

        /** Écart (degrés, 0 à 180) entre deux directions du plan. */
        fun planeAngle(ax: Double, ay: Double, bx: Double, by: Double): Double {
            val d = (atan2(ay, ax) - atan2(by, bx)) * 180 / Math.PI
            val wrapped = (d + 180) % 360
            return abs((if (wrapped < 0) wrapped + 360 else wrapped) - 180)
        }
    }

    // Décision, une demi-seconde à la fois

    fun addBlock(block: MotionBlock) {
        val s = settings
        val t = block.time.seconds
        if (block.peak > s.handlingPeak || block.rotation > s.handlingRotation || block.tilt > s.handlingTilt) {
            userActiveUntil = max(userActiveUntil, t + 2)
        }
        val active = userActiveUntil > t
        isUserActive = active
        blocks.add(Block(t, block.vibration, block.pushX, block.pushY, active, null))
        if (blocks.size > 120) {
            blocks.removeAt(0)
            firstIndex += 1
        }
        val recent = blocks.takeLast(4)
        level = recent.sumOf { it.vibration } / recent.size
        if (active) {
            flatSince = null
            if (activeSince == null) activeSince = t
            // Plusieurs secondes sans mesure : la rame a pu partir ou s'arrêter. L'état d'avant n'est plus sûr.
            val since = activeSince
            if (since != null && t - since >= s.gapDuration && phase != TrainMotionPhase.unknown) {
                gapStart = since
                phase = TrainMotionPhase.unknown
                phaseStart = null
                candidate = null
                calmSince = null
            }
            return
        }
        activeSince = null

        val window = blocks.takeLast(s.pushBlocks)
        var currentPush: Double? = null
        if (window.size == s.pushBlocks && window.none { it.active }) {
            val n = s.pushBlocks.toDouble()
            currentPush = hypot(window.sumOf { it.pushX } / n, window.sumOf { it.pushY } / n)
        }
        blocks.last().push = currentPush
        push = currentPush ?: 0.0
        if (currentPush != null && currentPush >= s.departurePush) {
            if (strongSince == null) strongSince = t
        } else {
            strongSince = null
        }
        if (currentPush != null && currentPush >= s.brakingPush) strongPushAt = t
        val pressureRate = pressureRate()
        val gpsMoving = t - gpsMovingAt < 6

        if (phase == TrainMotionPhase.stopped || phase == TrainMotionPhase.unknown) {
            if (phase == TrainMotionPhase.stopped) stopVibrations.add(block.vibration)
            if (currentPush != null && currentPush < lowest) lowest = currentPush
            // Départ : la poussée monte franchement depuis un creux atteint depuis l'arrêt.
            if (currentPush != null && currentPush >= s.departurePush && lowest <= s.calmPush &&
                (phase == TrainMotionPhase.stopped || candidate == null)
            ) {
                var onset = t - s.blockDuration * s.pushBlocks
                for (i in blocks.size - 2 downTo 0) {
                    val q = blocks[i].push
                    if (q != null && q <= s.calmPush) {
                        onset = blocks[i].t - s.blockDuration * s.pushBlocks * 0.5
                        break
                    }
                }
                emit(TrainMotionEvent.Kind.moving, max(onset, t - s.blockDuration * s.pushBlocks - 2), TrainMotionEvent.Cause.push)
                return
            }
            // « Je suis à » touché téléphone en main : une poussée tenue, une fois éteinte celle d'après l'arrêt.
            val assumed = assumedStopAt
            val strong = strongSince
            if (phase == TrainMotionPhase.stopped && assumed != null && lowest > s.calmPush && strong != null &&
                t - assumed >= s.assumedStopGuard && t - strong >= s.sustainedPush
            ) {
                emit(TrainMotionEvent.Kind.moving, max(assumed, strong - s.blockDuration * s.pushBlocks / 2), TrainMotionEvent.Cause.sustainedPush)
                return
            }
            if (gpsMoving) {
                emit(TrainMotionEvent.Kind.moving, t - 2, TrainMotionEvent.Cause.gps)
                return
            }
            if (s.vibrationDeparture && phase == TrainMotionPhase.stopped && stopVibrations.size >= 12) {
                val sorted = stopVibrations.sorted()
                val quay = sorted[sorted.size / 2]
                val last = blocks.takeLast(8)
                if (last.size == 8 && last.none { it.active } && last.all { it.vibration >= max(2 * quay, 0.12) } &&
                    last.any { (it.push ?: 0.0) >= s.vibrationPush }
                ) {
                    emit(TrainMotionEvent.Kind.moving, t - 4, TrainMotionEvent.Cause.vibration)
                    return
                }
            }
        }
        if (phase != TrainMotionPhase.moving && phase != TrainMotionPhase.unknown) return

        // À-coup de fin de freinage : la poussée de la dernière seconde s'écarte de celle d'avant.
        if (blocks.size >= 4 && blocks.takeLast(4).none { it.active }) {
            val n = blocks.size
            val jx = (blocks[n - 1].pushX + blocks[n - 2].pushX - blocks[n - 3].pushX - blocks[n - 4].pushX) / 2
            val jy = (blocks[n - 1].pushY + blocks[n - 2].pushY - blocks[n - 3].pushY - blocks[n - 4].pushY) / 2
            val start = phaseStart
            val afterDeparture = phase == TrainMotionPhase.moving && start != null && t - start.seconds < s.guardAfterDeparture
            val c = candidate
            if (hypot(jx, jy) >= s.jolt && !afterDeparture && (c == null || t - c.first > 3)) {
                candidate = (t - s.blockDuration) to (firstIndex + n - 1)
            }
        }
        var calm = !gpsMoving
        val rateLimit = s.calmPressureRate
        if (rateLimit != null && pressureRate != null) calm = calm && pressureRate <= rateLimit
        val vibrationLimit = s.calmVibration
        if (vibrationLimit != null) calm = calm && level <= vibrationLimit
        val c = candidate
        if (c != null && t - c.first >= s.confirmation + s.blockDuration) {
            candidate = null
            if (calm && hasStopSignature(c.second)) {
                emit(TrainMotionEvent.Kind.stopped, c.first, TrainMotionEvent.Cause.jolt)
                return
            }
        }
        // Sans à-coup vu : un long calme.
        if (calm && currentPush != null && currentPush <= s.stillPush) {
            val since = calmSince ?: t
            calmSince = since
            if (t - since >= s.stillDuration) {
                emit(TrainMotionEvent.Kind.stopped, since, TrainMotionEvent.Cause.still)
                return
            }
        } else {
            calmSince = null
        }
        // Peu après un freinage, la pression ne bouge plus, les vibrations sont basses et la poussée est retombée.
        val span = s.flatPressureSpan
        val range = if (span != null) pressureRange(span, t) else null
        if (span != null && calm && level <= s.flatVibration && currentPush != null && currentPush <= s.flatPush &&
            t - strongPushAt <= s.flatAfterBraking && range != null && range <= s.flatPressureRange
        ) {
            val since = flatSince ?: t
            flatSince = since
            if (t - since >= s.flatDuration) {
                // La pression était déjà plate `span` secondes avant : la rame s'est arrêtée là, après le freinage.
                emit(TrainMotionEvent.Kind.stopped, max(strongPushAt, since - span), TrainMotionEvent.Cause.pressure)
                return
            }
        } else {
            flatSince = null
        }
        // Le GPS (positions fraîches) voit la rame immobile depuis 6 s, depuis le dernier départ.
        val still = gpsStillSince
        val start = phaseStart
        if (still != null && t - gpsLast <= 3 && t - still >= 6 && calm && (start == null || still > start.seconds)) {
            emit(TrainMotionEvent.Kind.stopped, still, TrainMotionEvent.Cause.gpsStill)
        }
    }

    /** Après l'à-coup (bloc numéro `index`) : la poussée part à l'opposé du freinage, garde sa direction et décroît. */
    private fun hasStopSignature(index: Int): Boolean {
        val s = settings
        val k = index - firstIndex
        if (k < 0 || k >= blocks.size) return false
        val pre = blocks.subList(max(0, k - 12), max(0, k - 3))
        if (pre.size < 4 || (k until blocks.size).any { blocks[it].active }) return false
        val preX = pre.sumOf { it.pushX } / pre.size
        val preY = pre.sumOf { it.pushY } / pre.size
        // Poussée sur 2 s, bloc par bloc depuis l'à-coup.
        val post = (k until blocks.size).map { i ->
            val w = blocks.subList(max(0, i - 3), i + 1)
            Pair(w.sumOf { it.pushX } / w.size, w.sumOf { it.pushY } / w.size)
        }
        val magnitudes = post.map { hypot(it.first, it.second) }
        val top = (0 until min(post.size, 6)).maxByOrNull { magnitudes[it] } ?: return false
        val peak = magnitudes[top]
        val direction = post[top]
        if (peak < s.artefactMin) return false
        if (hypot(preX, preY) >= s.brakingMin &&
            planeAngle(direction.first, direction.second, -preX, -preY) > s.oppositeAngle
        ) return false
        for (i in top until post.size) {
            if (magnitudes[i] >= 0.1 && planeAngle(post[i].first, post[i].second, direction.first, direction.second) > s.stableAngle) return false
            if (magnitudes[i] > peak + 0.06) return false
        }
        return (magnitudes.lastOrNull() ?: peak) <= s.decay * peak
    }

    /** Variation de la pression sur 4 s (hPa/s) ; null s'il manque des mesures. */
    private fun pressureRate(span: TimeInterval = 4.0): Double? {
        if (pressures.size < 2) return null
        val last = pressures.last()
        var i = pressures.size - 1
        while (i > 0 && last.first - pressures[i].first < span) i -= 1
        val dt = last.first - pressures[i].first
        if (dt < span * 0.6) return null
        return abs(last.second - pressures[i].second) / dt
    }

    /** Écart entre la plus haute et la plus basse pression des `span` dernières secondes (hPa) ; null avec moins de 3 mesures. */
    private fun pressureRange(span: TimeInterval, t: Double): Double? {
        var high = Double.NEGATIVE_INFINITY
        var low = Double.POSITIVE_INFINITY
        var count = 0
        for (p in pressures.asReversed()) {
            if (p.first > t) continue
            if (t - p.first > span) break
            high = max(high, p.second)
            low = min(low, p.second)
            count += 1
        }
        return if (count >= 3) high - low else null
    }

    private fun emit(kind: TrainMotionEvent.Kind, at: Double, cause: TrainMotionEvent.Cause) {
        phase = if (kind == TrainMotionEvent.Kind.stopped) TrainMotionPhase.stopped else TrainMotionPhase.moving
        val date = Date(at)
        phaseStart = date
        events.add(TrainMotionEvent(kind, date, gapStart?.let { Date(it) }, cause))
        gapStart = null
        assumedStopAt = null
        if (kind == TrainMotionEvent.Kind.stopped) stopVibrations.clear()
        candidate = null
        calmSince = null
        flatSince = null
        lowest = Double.POSITIVE_INFINITY
    }
}
