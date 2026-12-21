package com.anthoff.ligne.account

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import com.anthoff.ligne.core.Http
import kotlinx.serialization.Serializable
import java.security.KeyStore
import java.security.MessageDigest
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

@Serializable
class AccountSession(val user: User, val token: String) {
    @Serializable
    class User(val id: String, val name: String? = null)
    val suffix: String get() = "-" + MessageDigest.getInstance("SHA-256")
        .digest(user.id.toByteArray()).joinToString("") { "%02x".format(it) }
}

/** La clé de session reste chiffrée avec une clé propre à cette installation. */
object SessionVault {
    private const val ALIAS = "ligne.jumelage.v1"
    private const val MODE = "AES/GCM/NoPadding"
    private fun prefs(context: Context) = context.getSharedPreferences("jumelage", Context.MODE_PRIVATE)

    private fun key(): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getKey(ALIAS, null) as? SecretKey)?.let { return it }
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").run {
            init(KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256).build())
            generateKey()
        }
    }

    fun read(context: Context): AccountSession? {
        val text = prefs(context).getString("compte", null) ?: return null
        return runCatching {
            val bytes = Base64.decode(text, Base64.NO_WRAP)
            val cipher = Cipher.getInstance(MODE)
            cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, bytes, 0, 12))
            Http.json.decodeFromString(AccountSession.serializer(), cipher.doFinal(bytes, 12, bytes.size - 12).decodeToString())
        }.getOrNull()
    }

    fun save(context: Context, session: AccountSession?) {
        val encoded = session?.let {
            val cipher = Cipher.getInstance(MODE)
            cipher.init(Cipher.ENCRYPT_MODE, key())
            val data = Http.json.encodeToString(AccountSession.serializer(), it).encodeToByteArray()
            check(cipher.iv.size == 12)
            Base64.encodeToString(cipher.iv + cipher.doFinal(data), Base64.NO_WRAP)
        }
        check(prefs(context).edit().putString("compte", encoded).commit())
    }
}
