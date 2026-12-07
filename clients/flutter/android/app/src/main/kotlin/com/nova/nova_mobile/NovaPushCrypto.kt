package com.nova.nova_mobile

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import org.json.JSONObject

internal object NovaPushCrypto {
    private const val alias = "nova.space.push.wrapping.v1"
    private fun decode(text: String): ByteArray = Base64.decode(text, Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING)
    private fun encode(bytes: ByteArray): String = Base64.encodeToString(bytes, Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING)
    @Synchronized private fun wrappingKey(): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getKey(alias, null) as? SecretKey)?.let { return it }
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").apply {
            init(KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setRandomizedEncryptionRequired(true).build())
        }.generateKey()
    }
    fun save(context: Context, handle: String, key: String) {
        require(handle.length in 1..128)
        val bytes = decode(key); require(bytes.size == 32)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, wrappingKey())
        cipher.updateAAD(handle.toByteArray(Charsets.UTF_8))
        val wrapped = encode(cipher.iv) + "." + encode(cipher.doFinal(bytes))
        check(context.getSharedPreferences("nova_push_keys", Context.MODE_PRIVATE).edit().putString(handle, wrapped).commit())
    }
    fun remove(context: Context, handle: String) {
        context.getSharedPreferences("nova_push_keys", Context.MODE_PRIVATE).edit().remove(handle).commit()
    }
    /** The opened notice; [tag], [conversation] and [message] only when the sender sealed them (the routing copy
     * beside the ciphertext is not trusted). */
    data class Opened(val kind: String, val title: String, val body: String, val tag: String?, val conversation: String?, val message: String?)
    /** A conversation or message id: 1–128 printable ASCII characters other than `"` and `\`. */
    private val id = Regex("^[\\x21\\x23-\\x5B\\x5D-\\x7E]{1,128}$")
    /** A notice for [handle] (12-hub-spec §2.7.1); throws for anything else. */
    fun decrypt(context: Context, handle: String, compact: String): Opened {
        val wrapped = context.getSharedPreferences("nova_push_keys", Context.MODE_PRIVATE).getString(handle, null)!!.split('.')
        val unwrap = Cipher.getInstance("AES/GCM/NoPadding")
        unwrap.init(Cipher.DECRYPT_MODE, wrappingKey(), GCMParameterSpec(128, decode(wrapped[0])))
        unwrap.updateAAD(handle.toByteArray(Charsets.UTF_8))
        val key = unwrap.doFinal(decode(wrapped[1]))
        val plain = JSONObject(String(NovaPushJwe.open(key, compact), Charsets.UTF_8))
        // Strings only: getString would turn a number or null into its text.
        fun text(name: String): String = plain.opt(name) as? String ?: throw IllegalArgumentException(name)
        val kind = text("kind"); val title = text("title"); val body = text("body")
        require(kind in setOf("result", "approval", "reminder", "message") && title.length <= 120 && body.length <= 1024)
        fun optional(name: String, pattern: Regex): String? = if (plain.has(name)) text(name).also { require(pattern.matches(it)) } else null
        return Opened(kind, title, body, optional("tag", Regex("^[A-Za-z0-9_-]{1,64}$")), optional("conversation", id), optional("message", id))
    }
}
