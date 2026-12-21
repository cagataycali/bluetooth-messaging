package technology.tiny.bluetoothmessaging

import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.ScheduledExecutorService

/** Connects messengers inside one process: for tests, previews and demos without Bluetooth. */
class LoopbackTransport(private val mtu: Int = 185) : LinkTransport {
    private class End(val owner: LoopbackTransport) { @Volatile var link = -1; lateinit var far: End }

    private var host: LinkHost? = null
    private var executor: ScheduledExecutorService? = null
    private val ends = mutableListOf<End>()

    override fun start(host: LinkHost, executor: ScheduledExecutorService) {
        if (this.host != null) return
        this.host = host
        this.executor = executor
        host.bluetooth(BluetoothState.ON)
    }
    override fun stop() {
        ends.toList().forEach { close(it.link) }
        host = null
    }
    override fun flush(link: Int) {
        val far = ends.firstOrNull { it.link == link }?.far ?: return
        if (far.link < 0) return // not there yet: the frames wait in our messenger
        while (true) {
            val f = host?.nextFrame(link) ?: return
            try {
                far.owner.executor?.execute { if (far.link >= 0) far.owner.host?.received(f, far.link) }
            } catch (_: RejectedExecutionException) {} // the other messenger was closed
        }
    }
    override fun close(link: Int) {
        val e = ends.firstOrNull { it.link == link } ?: return
        detach(e)
        try { e.far.owner.executor?.execute { e.far.owner.detach(e.far) } } catch (_: RejectedExecutionException) {}
    }
    private fun detach(e: End) {
        if (!ends.remove(e)) return
        host?.linkDown(e.link)
        e.link = -1
    }
    override fun identified(link: Int, peer: PeerId) {}

    private fun attach(e: End, initiator: Boolean): Boolean {
        val worker = executor ?: return false
        return try {
            worker.submit<Boolean> {
                e.link = host?.linkUp(initiator, mtu) ?: return@submit false
                ends += e
                true
            }.get()
        } catch (_: RejectedExecutionException) { false }
    }

    companion object {
        /** Join two started transports, as if their devices came into range. */
        fun connect(a: LoopbackTransport, b: LoopbackTransport) {
            val ea = End(a)
            val eb = End(b)
            ea.far = eb
            eb.far = ea
            if (!a.attach(ea, true)) return
            val joined = b.attach(eb, false)
            try {
                a.executor!!.submit {
                    if (!joined) a.detach(ea)
                    else if (ea.link >= 0) a.flush(ea.link)
                }.get()
            } catch (_: RejectedExecutionException) { /* stopped while connecting */ }
            if (joined && ea.link < 0) {
                try { b.executor?.execute { b.detach(eb) } } catch (_: RejectedExecutionException) {}
            }
        }
    }
}
