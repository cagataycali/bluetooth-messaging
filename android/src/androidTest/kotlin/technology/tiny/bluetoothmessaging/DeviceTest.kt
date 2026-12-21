package technology.tiny.bluetoothmessaging

import androidx.test.platform.app.InstrumentationRegistry
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.mapNotNull
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test
import java.io.File

/** What only a phone can show. The rest is in src/test. */
class DeviceTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext
    private val name = "test.identity"

    @Test fun keystoreKeepsTheIdentity() {
        val file = File(context.noBackupFilesDir, name)
        file.delete()
        try {
            val a = Identity.keystore(context, name)
            assertEquals(a.id, Identity.keystore(context, name).id)
            // The seed must not be in the file in the clear.
            assertFalse(file.readBytes().toList().windowed(8).any { it == a.seed.take(8) })
        } finally { file.delete() }
    }

    @Test fun nativeCodeSendsTextAcrossARelay() = runBlocking {
        val t = List(3) { LoopbackTransport() }
        val m = t.mapIndexed { i, it -> Messenger(Identity.random(), "node $i", it, MessengerOptions(downloads = context.cacheDir)).also { m -> m.start() } }
        LoopbackTransport.connect(t[0], t[1])
        LoopbackTransport.connect(t[1], t[2])
        m[0].send("over 👋", m[2].localId)
        val text = withTimeout(10_000) { m[2].events.mapNotNull { (it as? MeshEvent.Message)?.message?.text }.first() }
        assertEquals("over 👋", text)
        m.forEach { it.close() }
    }
}
