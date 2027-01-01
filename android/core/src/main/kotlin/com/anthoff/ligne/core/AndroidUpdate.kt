package com.anthoff.ligne.core

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import java.io.InputStream
import java.io.OutputStream
import java.security.MessageDigest

/** Métadonnées du canal privé. Le serveur ne choisit jamais l'adresse de téléchargement. */
@Serializable
data class AndroidUpdate(
    val packageName: String,
    val versionCode: Int,
    val versionName: String,
    val size: Long,
    val sha256: String,
) {
    companion object {
        const val MAX_SIZE = 200L * 1024 * 1024

        fun parse(text: String, expectedPackage: String): AndroidUpdate {
            require(text.length <= 2048)
            val update = Json.decodeFromString(serializer(), text)
            require(update.packageName == expectedPackage && update.versionCode > 0)
            require(update.versionName.matches(Regex("[0-9]+[.][0-9]+[.][0-9]+")) && update.versionName.length <= 32)
            require(update.size in 1..MAX_SIZE && update.sha256.matches(Regex("[a-f0-9]{64}")))
            return update
        }
    }

    /** Comparer les signataires actuels du paquet installé et de l'archive, avant de solliciter Android. */
    fun accepts(installedVersion: Int, name: String?, number: Long, label: String?,
                installedSigners: Set<String>, candidateSigners: Set<String>): Boolean =
        versionCode > installedVersion && name == packageName && number == versionCode.toLong() &&
            label == versionName && installedSigners.isNotEmpty() && installedSigners == candidateSigners

    /** Le flux est borné même sans en-tête de taille. Toute interruption laisse le fichier inutilisable. */
    fun copyVerified(input: InputStream, output: OutputStream, progress: (Int) -> Unit = {}) {
        val hash = MessageDigest.getInstance("SHA-256")
        val bytes = ByteArray(64 * 1024)
        var copied = 0L
        var last = -1
        while (true) {
            val count = input.read(bytes)
            if (count < 0) break
            copied += count
            require(copied <= size)
            hash.update(bytes, 0, count)
            output.write(bytes, 0, count)
            val percent = (100 * copied / size).toInt()
            if (percent != last) {
                last = percent
                progress(percent)
            }
        }
        require(copied == size && hash.digest().joinToString("") { "%02x".format(it) } == sha256)
    }
}

object UpdatePolicy {
    fun automaticInstall(enabled: Boolean, authorized: Boolean, unmetered: Boolean, foreground: Boolean,
                         guiding: Boolean, savedRide: Boolean, needsConfirmation: Boolean): Boolean =
        enabled && authorized && unmetered && !foreground && !guiding && !savedRide && !needsConfirmation

    fun checkDue(now: Long, last: Long): Boolean = last <= 0 || now < last || now - last >= 60 * 60 * 1000L
}
