package technology.tiny.bluetoothmessaging

import java.io.File

/**
 * A peer's address: a 128-bit hash of its public keys. Only the holder of the matching private keys can
 * use it, so comparing IDs (for example with a QR code) verifies a person.
 */
@JvmInline
value class PeerId private constructor(val hex: String) {
    /** The first eight digits: enough to tell peers apart on screen, not enough to verify one. */
    val short: String get() = hex.take(8)
    /** All digits in groups of four, for reading aloud. */
    val grouped: String get() = hex.chunked(4).joinToString(" ")
    internal val bytes: ByteArray get() = ByteArray(16) { hex.substring(2 * it, 2 * it + 2).toInt(16).toByte() }
    override fun toString() = hex

    companion object {
        /** Null unless [text] consists of 32 hexadecimal digits. */
        fun parse(text: String): PeerId? =
            text.lowercase().takeIf { it.length == 32 && it.all { c -> c in '0'..'9' || c in 'a'..'f' } }?.let(::PeerId)
        internal fun of(raw: ByteArray) = PeerId(raw.joinToString("") { "%02x".format(it.toInt() and 0xff) })
    }
}

/** What a message is, so that the other side can show it. The library treats all kinds alike. */
enum class MessageKind(internal val raw: Int) {
    TEXT(1), IMAGE(2), VIDEO(3), AUDIO(4), FILE(5), DATA(6);
    internal companion object { fun of(raw: Int) = entries.firstOrNull { it.raw == raw } ?: DATA }
}

/** What a device tells others about itself. Combine with `+`, ask with `in`: `Capabilities.Relay in peer.capabilities`. */
@JvmInline
value class Capabilities(val raw: Int) {
    operator fun plus(other: Capabilities) = Capabilities(raw or other.raw)
    operator fun contains(other: Capabilities) = raw and other.raw == other.raw
    companion object {
        /** Forwards packets for other peers. */
        val Relay = Capabilities(1)
        /** Accepts large transfers. */
        val Media = Capabilities(2)
        /** An embedded device that mostly publishes. */
        val Sensor = Capabilities(4)
        /** Accepts few incoming connections and prefers to connect itself. */
        val Dials = Capabilities(8)
    }
}

/**
 * Another device in the mesh.
 *
 * @param name chosen by its owner and not checked by anybody: two people can have the same one. The [id] cannot be copied.
 * @param hops devices between us and the peer; 0 means it is in direct Bluetooth range.
 */
data class Peer(val id: PeerId, val name: String, val capabilities: Capabilities, val hops: Int)

/** Where the content of a received message is. Files and media are always stored on disk. */
sealed interface Payload {
    /** Up to 4 MB of text or, unless [MessengerOptions.storeDataAsFiles] is set, binary data. */
    class Data(val bytes: ByteArray) : Payload
    /** A received file. It is yours to move or delete. */
    class Stored(val file: File) : Payload
}

/**
 * A complete message. The sender has been told that it arrived.
 *
 * @param name the sender's name for the file. Do not use it as a path: it can contain anything.
 */
class ReceivedMessage(
    val from: PeerId, val transfer: Int, val kind: MessageKind, val mime: String, val name: String, val size: Long,
    val payload: Payload,
) {
    /** The words of a [MessageKind.TEXT], otherwise null. */
    val text: String? get() = (payload as? Payload.Data)?.takeIf { kind == MessageKind.TEXT }?.bytes?.decodeToString()
}

/**
 * Somebody starts to send us something that needs more than one packet.
 *
 * @param accepted false if it is larger than [MessengerOptions.autoAcceptLimit]: the sender then waits for
 *   [Messenger.accept] or [Messenger.reject].
 */
data class Offer(
    val from: PeerId, val transfer: Int, val kind: MessageKind, val mime: String, val name: String, val size: Long,
    val accepted: Boolean,
)

/** Why a transfer ended without success. */
enum class TransferFailure {
    NONE,
    /** The recipient called [Messenger.reject]. */
    REJECTED,
    /** One of the two called [Messenger.cancel]. */
    CANCELLED,
    /** Nothing came back for [MessengerOptions.transferTimeoutMs], mostly because the peer is out of range. Try again at its next [MeshEvent.PeerUp]. */
    TIMEOUT,
    /** The app on the other side was started anew in the middle. */
    PEER_RESTARTED,
    /** The recipient has too many transfers at the same time. */
    BUSY,
    /** Our file could not be read, or theirs could not be stored, for example because the storage is full. */
    UNREADABLE,
}

/** Whether the mesh can use Bluetooth right now. */
enum class BluetoothState {
    STARTING, ON,
    /** Switched off by the user. The mesh goes on by itself when it is switched on again. */
    OFF,
    /** A permission of [BleTransport.permissions] is missing. Ask for it, then call [Messenger.start] again. */
    UNAUTHORIZED,
    /** This device has no Bluetooth LE. */
    UNSUPPORTED,
}

/**
 * What became of a [Messenger.publish].
 *
 * @param number comes back in [MeshEvent.PassedOn]
 * @param passedTo how many devices next to us got it at once. It does not say that anybody read it. A connection that has
 *   only just begun gets it a moment later, and then [MeshEvent.PassedOn] brings the new count. Nothing is kept for
 *   devices that come near afterwards: for them, publish it again at their [MeshEvent.PeerUp].
 */
data class Publication(val number: Int, val passedTo: Int)

/** What [Messenger.events] delivers. Handle the ones you need and leave the rest to an `else` branch. */
sealed interface MeshEvent {
    data class Bluetooth(val state: BluetoothState) : MeshEvent
    /** Somebody is in range now, directly or through others. */
    data class PeerUp(val peer: Peer) : MeshEvent
    /** Its name, capabilities, distance or neighbours changed. */
    data class PeerUpdated(val peer: Peer) : MeshEvent
    /** Out of range. For somebody reached through others this takes up to about two minutes. */
    data class PeerDown(val id: PeerId) : MeshEvent
    /** The encryption with this peer is set up. It happens by itself with the first message. */
    data class Secured(val id: PeerId) : MeshEvent
    /** A complete message or file. */
    class Message(val message: ReceivedMessage) : MeshEvent
    data class Offered(val offer: Offer) : MeshEvent
    /** Progress of something that comes in: [bytes] of [size] are here. */
    data class Receiving(val from: PeerId, val transfer: Int, val bytes: Long, val size: Long) : MeshEvent
    /** Progress of something that goes out: [bytes] of [size] have been confirmed. */
    data class Sending(val to: PeerId, val transfer: Int, val bytes: Long, val size: Long) : MeshEvent
    /** The recipient's device confirmed the complete message. */
    data class Delivered(val to: PeerId, val transfer: Int) : MeshEvent
    /** A transfer ended without success. [outgoing] tells whether we were the sender. */
    data class Failed(val peer: PeerId, val transfer: Int, val outgoing: Boolean, val reason: TransferFailure) : MeshEvent
    /**
     * Something for everybody, from a topic that we have subscribed to. The signature was checked, so [from] is certain.
     * [name] is empty if we have not heard of the author before. [urgent] marks a call for help.
     */
    class Published(
        val from: PeerId, val name: String, val topic: String, val data: ByteArray, val encrypted: Boolean, val urgent: Boolean,
    ) : MeshEvent
    /** One more device next to us got a publication of ours that had to wait for it. [neighbors] have it now, see [Publication]. */
    data class PassedOn(val publication: Int, val neighbors: Int, val to: PeerId) : MeshEvent
    /** From [Messenger.datagram]. Some get lost, and nobody is told. */
    class Datagram(val from: PeerId, val data: ByteArray) : MeshEvent
    /** Where a peer is, and how well it hears us. */
    data class Located(val from: PeerId, val position: Position) : MeshEvent
    /** One packet of live voice, video or text from [Messenger.send]. */
    class Stream(val from: PeerId, val packet: StreamPacket) : MeshEvent
    /** A device next to us speaks another version of the protocol. One of the two needs an update before they can talk. */
    data class OtherVersion(val newer: Boolean) : MeshEvent
    /** How well we hear a directly connected peer, in dBm. Only while [Messenger.measuresSignal] is on. */
    data class Signal(val from: PeerId, val rssi: Int) : MeshEvent
}

/** A call that could not be carried out. [code] is one of the constants below. */
class MeshException(val code: Int) : Exception(
    when (code) {
        INVALID -> "invalid argument"
        FULL -> "too many transfers in progress"
        TOO_BIG -> "too big"
        NOT_FOUND -> "not found"
        NO_SESSION -> "encryption is being set up, try again shortly"
        else -> "error $code"
    },
) {
    companion object {
        const val INVALID = -1
        /** Too much is waiting already. Try again a moment later, or send less. */
        const val FULL = -2
        const val TOO_BIG = -3
        const val NOT_FOUND = -4
        /** The handshake was started just now: the same call works a moment later. */
        const val NO_SESSION = -5
        internal fun check(r: Int) { if (r < 0) throw MeshException(r) }
    }
}
