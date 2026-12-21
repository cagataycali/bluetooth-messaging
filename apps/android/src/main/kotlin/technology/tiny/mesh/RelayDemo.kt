package technology.tiny.mesh

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import technology.tiny.bluetoothmessaging.Identity
import technology.tiny.bluetoothmessaging.LoopbackTransport
import technology.tiny.bluetoothmessaging.MeshEvent
import technology.tiny.bluetoothmessaging.Messenger

/**
 * Try a private conversation before granting Bluetooth access. Only two links
 * exist, so even the reply must go through Sam. All three identities are
 * temporary and none of the events enter the real inbox.
 */
internal object RelayDemo {
    const val QUESTION = "Meet by the stage?"
    const val REPLY = "See you there!"

    suspend fun exchange() = withContext(Dispatchers.IO) {
        withTimeout(8_000) {
            val a = LoopbackTransport()
            val b = LoopbackTransport()
            val c = LoopbackTransport()
            Messenger(Identity.random(), "You", a).use { you ->
                Messenger(Identity.random(), "Sam", b).use { sam ->
                    Messenger(Identity.random(), "Mia", c).use { mia ->
                        you.start()
                        sam.start()
                        mia.start()
                        LoopbackTransport.connect(a, b)
                        LoopbackTransport.connect(b, c)

                        val transfer = you.send(QUESTION, mia.localId)
                        mia.events.first { it is MeshEvent.Message && it.message.from == you.localId && it.message.text == QUESTION }
                        mia.send(REPLY, you.localId)
                        var delivered = false
                        var answered = false
                        you.events.first {
                            if (it is MeshEvent.Delivered && it.to == mia.localId && it.transfer == transfer) delivered = true
                            if (it is MeshEvent.Message && it.message.from == mia.localId && it.message.text == REPLY) answered = true
                            delivered && answered
                        }
                        check(sam.stats.forwarded > 0)
                    }
                }
            }
        }
    }
}
