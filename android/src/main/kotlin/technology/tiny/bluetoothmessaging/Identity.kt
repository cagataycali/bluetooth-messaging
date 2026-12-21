package technology.tiny.bluetoothmessaging

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.io.File
import java.security.KeyStore
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** The private identity of this device: 32 random bytes from which all keys are derived. */
class Identity(seed: ByteArray) {
    internal val seed: ByteArray = seed.copyOf()
    val id: PeerId

    init {
        require(seed.size == 32) { "a seed has 32 bytes" }
        id = PeerId.of(Core.idFromSeed(seed))
    }

    companion object {
        private const val KEYSTORE = "AndroidKeyStore"
        private const val CIPHER = "AES/GCM/NoPadding"

        /** A new identity that is not stored anywhere. */
        fun random() = Identity(ByteArray(32).also { SecureRandom().nextBytes(it) })

        /**
         * Load this app's identity, creating it on first use. The Android Keystore cannot hold the key
         * types we need, so the seed is kept in a file encrypted with a key that never leaves the
         * Keystore. Backups do not contain the file, and it would be useless on another phone.
         * Throws if an existing identity cannot be read: replacing it silently would make everybody
         * who knows this device see a stranger.
         */
        fun keystore(context: Context, name: String = "bluetooth-messaging.identity"): Identity {
            val file = File(context.noBackupFilesDir, name)
            val store = KeyStore.getInstance(KEYSTORE).apply { load(null) }
            if (file.exists()) {
                val key = checkNotNull(store.getKey(name, null)) { "the key of this device's identity is gone" } as SecretKey
                val b = file.readBytes()
                val c = Cipher.getInstance(CIPHER)
                c.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, b, 0, 12))
                return Identity(c.doFinal(b, 12, b.size - 12))
            }
            val key = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, KEYSTORE).run {
                init(KeyGenParameterSpec.Builder(name, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                    .setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                    .setKeySize(256).build())
                generateKey()
            }
            val fresh = random()
            val c = Cipher.getInstance(CIPHER).apply { init(Cipher.ENCRYPT_MODE, key) }
            val part = File(file.path + ".new")
            part.writeBytes(c.iv + c.doFinal(fresh.seed))
            check(part.renameTo(file)) { "could not store this device's identity" }
            return fresh
        }
    }
}
