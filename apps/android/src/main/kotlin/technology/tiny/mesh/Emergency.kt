package technology.tiny.mesh

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.BatteryManager
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.AtomicFile
import java.util.Base64
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import technology.tiny.bluetoothmessaging.HelpAnswer
import technology.tiny.bluetoothmessaging.HelpCall
import technology.tiny.bluetoothmessaging.MeshEvent
import technology.tiny.bluetoothmessaging.MeshException
import technology.tiny.bluetoothmessaging.PeerId
import technology.tiny.bluetoothmessaging.Position
import technology.tiny.bluetoothmessaging.SafeNotice
import java.io.File
import java.io.IOException
import java.util.Locale

/**
 * Calls for help and "I am safe": our own and those of others. Nothing here is sent unless a person pressed
 * something; a call is then repeated until that person ends it. Only for the main thread.
 */
class Emergency(private val context: Context, private val model: AppModel, private val notifier: Notifier, file: File) {
    /** Our call. It is kept in a file, because it must go on after the app was ended. Times are Unix milliseconds. */
    @Serializable
    data class Mine(
        val practice: Boolean, val began: Long, val needs: Set<HelpCall.Need> = emptySet(), val people: Int? = null, val floor: Int? = null, val text: String = "",
        /** Phones in direct contact that took it the last time somebody was there. */
        val passedTo: Int = 0, val passedAt: Long = 0,
        val alone: Boolean = true, val saidBatteryEmpty: Boolean = false,
        val firstCounter: Int? = null,
    )
    /** The newest call of another person. */
    @Serializable
    data class Call(val from: String, val name: String, val packet: String, val at: Long, val firstCounter: Int? = null) {
        val call: HelpCall? by lazy { HelpCall.decode(bytes(packet)) }
        val isOn get() = call.let { it != null && it.kind != HelpCall.Kind.OVER } && now() - at < KEEP
        val practice get() = call?.kind == HelpCall.Kind.PRACTICE
        fun accepts(counter: Int): Boolean {
            val latest = call?.counter ?: return false
            return isOn && includes(counter, firstCounter ?: latest, latest)
        }
        /** It should have been repeated by now. Some delay is normal, because phones sleep. */
        val silent get() = call.let { it != null && it.next > 0 && now() - at > it.next * 1000L + maxOf(60_000L, it.next * 1000L) }
    }
    @Serializable
    data class Answer(val name: String, val kind: HelpAnswer.Kind, val minutes: Int? = null, val at: Long)
    @Serializable
    data class Safe(val name: String, val packet: String) { val notice: SafeNotice? by lazy { SafeNotice.decode(bytes(packet)) } }
    /** Said once, then given again to everybody who comes near for a day. */
    @Serializable
    data class Carried(val packet: String, val at: Long, val passedTo: Int = 0)
    @Serializable
    data class State(
        val counter: Int = 0, val mine: Mine? = null, val calls: Map<String, Call> = emptyMap(),
        /** By the ID of the caller, then of the person who answered. */
        val answers: Map<String, Map<String, Answer>> = emptyMap(),
        val safe: Map<String, Safe> = emptyMap(), val hidden: Set<String> = emptySet(), val carried: Map<String, Carried> = emptyMap(),
    ) {
        fun acceptsOwnAnswer(value: Int) = mine != null && includes(value, mine.firstCounter ?: counter, counter)
    }

    private val store = AtomicFile(file)
    var state by mutableStateOf(load()); private set
    private val main = Handler(Looper.getMainLooper())
    private val alarms = context.getSystemService(AlarmManager::class.java)
    private val battery = context.getSystemService(BatteryManager::class.java)
    private var againAt = 0L
    private val strangers = ArrayDeque<Long>()

    /** Calls of others, the newest first. */
    val calls get() = state.calls.values.filter { it.isOn && it.from !in state.hidden }.sortedByDescending { it.at }
    val answers get() = model.id?.let { state.answers[it.hex] }.orEmpty()
    val mySafe get() = state.carried[SafeNotice.TOPIC]?.let { c -> SafeNotice.decode(bytes(c.packet))?.let { it to c } }
    /** Only for people we know: what strangers say about themselves is not our business. */
    fun safe(id: String): SafeNotice? = state.safe[id]?.notice?.takeIf { (it.time ?: 0) > now() / 1000 - KEEP / 1000 }

    // ---- Our own call ----

    fun call(practice: Boolean) {
        if (state.mine != null) return
        if (!model.running) model.start() // the mesh was turned off
        change(state.copy(mine = Mine(practice, now(), firstCounter = next()), answers = state.answers - model.id?.hex.orEmpty(), carried = state.carried - HelpCall.TOPIC))
        model.emergencyChanged()
        send()
    }
    /** What is wrong, how many, where exactly. Sent as an update. */
    fun edit(f: (Mine) -> Mine) {
        val m = state.mine ?: return
        val new = f(m)
        if (new == m) return
        change(state.copy(mine = new))
        // Somebody who taps three pictures sends one update, not three.
        main.removeCallbacks(sending)
        main.postDelayed(sending, 1500)
    }
    fun end() {
        val m = state.mine ?: return
        main.removeCallbacks(sending)
        alarms.cancel(wakeUp)
        val over = packet(m, HelpCall.Kind.OVER, 0).encode()
        change(state.copy(counter = next(), mine = null))
        carry(over, HelpCall.TOPIC, urgent = !m.practice)
        model.emergencyChanged()
    }
    private val sending = Runnable { send() }
    private fun next() = (state.counter + 1) and 0xffff
    private fun percent() = battery.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY).takeIf { it in 0..100 }

    private fun packet(m: Mine, kind: HelpCall.Kind, pause: Long) = HelpCall(
        kind, next(), m.needs, people = m.people, since = m.began / 1000, battery = percent(), next = pause.toInt(),
        place = model.finder.last, floor = m.floor, language = Locale.getDefault().language, text = m.text,
    )
    /** Says it again and plans the next time. */
    fun send() {
        main.removeCallbacks(sending)
        val m = state.mine ?: return
        val level = percent()
        val pause = HelpCall.pause((now() - m.began) / 1000, level)
        val last = level != null && level <= 5 && !m.saidBatteryEmpty
        val kind = when {
            m.practice -> HelpCall.Kind.PRACTICE
            last -> HelpCall.Kind.BATTERY_EMPTY
            m.passedTo == 0 -> HelpCall.Kind.CALL
            else -> HelpCall.Kind.UPDATE
        }
        val call = packet(m, kind, pause).encode()
        change(state.copy(counter = next(), mine = m.copy(alone = true, firstCounter = m.firstCounter ?: state.counter)))
        publish(call, HelpCall.TOPIC, urgent = !m.practice) { phones -> // practice must not overtake real calls
            state.mine?.takeIf { it.began == m.began }?.let {
                change(state.copy(mine = it.copy(passedTo = phones, passedAt = now(), alone = false, saidBatteryEmpty = it.saidBatteryEmpty || last)))
            }
        }
        model.finder.refreshOnce() // for the next time
        planned = true
        // The first minutes matter most, and alarms that work in Doze come at most every nine minutes.
        main.postDelayed(sending, pause * 1000)
        alarms.setAndAllowWhileIdle(AlarmManager.ELAPSED_REALTIME_WAKEUP, SystemClock.elapsedRealtime() + pause * 1000, wakeUp)
    }
    private val wakeUp by lazy {
        PendingIntent.getBroadcast(context, 1, Intent(context, EmergencyAlarm::class.java), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
    }
    /** After the app was started again: what was planned before is lost. */
    fun resume() { if (!planned) send() }
    private var planned = false

    // ---- "I am safe" ----

    fun sayIAmSafe(practice: Boolean, withPlace: Boolean) {
        if (!model.running) model.start()
        val n = SafeNotice(battery = percent(), practice = practice, place = if (withPlace) model.finder.last else null, language = Locale.getDefault().language).encode()
        carry(n, SafeNotice.TOPIC)
    }

    // ---- Answers to others ----

    fun answer(c: Call, kind: HelpAnswer.Kind, minutes: Int? = null) {
        val caller = PeerId.parse(c.from) ?: return
        val me = model.id ?: return
        val counter = c.call?.counter ?: return
        fun current() = state.calls[c.from]?.accepts(counter) == true
        if (!current()) return
        var passed = false
        publish(HelpAnswer(kind, caller, counter, minutes).encode(), HelpAnswer.TOPIC) {
            if (!passed && current()) remember(c.from, me.hex, Answer("You", kind, minutes, now()))
            passed = true
        }
        // A neighbour that has only just connected gets it a moment later.
        val late = Runnable { if (!passed && current()) model.alert = "Nobody is in range, so ${c.name} can't get this now. Try again when somebody is near." }
        if (!passed) main.postDelayed(late, if (model.mesh?.stats?.links ?: 0 == 0) 0 else 5000)
    }
    /** Forgets the calls and answers of somebody who was blocked. */
    fun drop(id: String) {
        change(state.copy(calls = state.calls - id, safe = state.safe - id, answers = state.answers.mapValues { it.value - id }))
        notifier.clearCall(id)
    }
    fun hide(c: Call) { change(state.copy(hidden = state.hidden + c.from)); notifier.clearCall(c.from) }
    private fun remember(caller: String, from: String, a: Answer) =
        change(state.copy(answers = state.answers + (caller to state.answers[caller].orEmpty() + (from to a))))

    // ---- The mesh ----

    /** What to do when a publication has reached one more phone next to us. Of the newest ones only, the library keeps no more. */
    private val waiting = object : LinkedHashMap<Int, (Int) -> Unit>() {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<Int, (Int) -> Unit>?) = size > 8
    }
    /** [passed] gets the number of phones next to us that have it, now and whenever another one comes within a minute. */
    private fun publish(data: ByteArray, topic: String, urgent: Boolean = false, tries: Int = 10, passed: (Int) -> Unit) {
        if (topic == HelpAnswer.TOPIC) {
            val a = HelpAnswer.decode(data) ?: return
            if (state.calls[a.caller.hex]?.accepts(a.counter) != true) return
        }
        val p = try { model.mesh?.publish(data, topic, urgent = urgent) } catch (e: MeshException) {
            if (e.code == MeshException.FULL && tries > 1) main.postDelayed({ publish(data, topic, urgent, tries - 1, passed) }, 2000)
            null
        } ?: return
        waiting[p.number] = passed
        if (p.passedTo > 0) passed(p.passedTo)
    }
    fun passedOn(e: MeshEvent.PassedOn) { waiting[e.publication]?.invoke(e.neighbors) }
    /** Says it now, and again to whoever comes near for a day. */
    private fun carry(data: ByteArray, topic: String, urgent: Boolean = false) {
        change(state.copy(carried = state.carried + (topic to Carried(text(data), now()))))
        publish(data, topic, urgent) { carriedTo(topic, it) }
    }
    private fun carriedTo(topic: String, phones: Int) {
        val c = state.carried[topic] ?: return
        if (phones > c.passedTo) change(state.copy(carried = state.carried + (topic to c.copy(passedTo = phones))))
    }
    /** A phone came into direct contact. What we have to say goes out again, at most every 30 seconds. */
    fun someoneCame() {
        val t = SystemClock.elapsedRealtime()
        main.removeCallbacks(again)
        main.postDelayed(again, maxOf(0, againAt + 30_000 - t))
    }
    private val again = Runnable {
        againAt = SystemClock.elapsedRealtime()
        send()
        for ((topic, c) in state.carried) {
            if (now() - c.at > DAY) { change(state.copy(carried = state.carried - topic)); continue }
            publish(bytes(c.packet), topic) { carriedTo(topic, it) }
        }
    }

    fun received(e: MeshEvent.Published) {
        val from = e.from.hex
        if (from == model.id?.hex) return
        val name = model.conversation(from)?.name ?: e.name.ifEmpty { e.from.short }
        when (e.topic) {
            HelpCall.TOPIC -> {
                val call = HelpCall.decode(e.data) ?: return
                val known = state.calls[from]?.takeIf { now() - it.at < KEEP }
                if (!call.replaces(known?.call)) return
                val practice = call.kind == HelpCall.Kind.PRACTICE
                val first = known == null || !known.isOn || known.practice != practice || known.call?.since != call.since
                val firstCounter = if (first) call.counter else known?.firstCounter ?: known?.call?.counter
                val c = Call(from, name, text(e.data), now(), firstCounter)
                change(state.copy(calls = state.calls + (from to c), answers = if (first) state.answers - from else state.answers))
                if (from in state.hidden) return
                if (!c.isOn) notifier.clearCall(from) else alarm(c, loud = first)
            }
            HelpAnswer.TOPIC -> {
                val a = HelpAnswer.decode(e.data) ?: return
                val mine = a.caller == model.id
                if (mine) {
                    if (!state.acceptsOwnAnswer(a.counter)) return
                } else if (state.calls[a.caller.hex]?.accepts(a.counter) != true) return
                val old = state.answers[a.caller.hex]?.get(from)
                if (old != null && old.kind.ordinal > a.kind.ordinal) return // "read" after "on my way" says nothing new
                remember(a.caller.hex, from, Answer(name, a.kind, a.minutes, now()))
                if (mine && old?.kind != a.kind) notifier.answer(name, words(a.kind, name, a.minutes), state.mine?.practice == true, model.active)
            }
            SafeNotice.TOPIC -> {
                val n = SafeNotice.decode(e.data) ?: return
                val known = state.safe[from]?.notice
                if (known != null && (if (known.practice != n.practice) n.practice else (n.time ?: 0) <= (known.time ?: 0))) return
                change(state.copy(safe = state.safe + (from to Safe(name, text(e.data)))))
                if (model.conversation(from) != null && from !in state.hidden) model.notify(name, (if (n.practice) "Practice: " else "") + words(n, name), from)
            }
        }
    }
    /** One caller makes one loud notification, and many strangers together make one. */
    private fun alarm(c: Call, loud: Boolean) {
        val where = describe(c)
        if (loud && model.conversation(c.from) == null) {
            while (strangers.isNotEmpty() && now() - strangers.first() > 10 * 60_000) strangers.removeFirst()
            strangers += now()
        }
        val together = strangers.size > 3 && model.conversation(c.from) == null
        if (together) notifier.calls(calls.size) else notifier.call(c.from, c.name, where, c.practice, loud)
    }
    fun describe(c: Call): String {
        val call = c.call ?: return ""
        val distance = call.place?.let { model.finder.directionTo(it) }?.let { if (it.tooClose) "very near you" else "${metres(it.distance)} ${compassPoint(it.bearing)} of you" }
        return listOfNotNull(
            call.needs.joinToString(", ") { words(it) }.lowercase().replaceFirstChar { it.uppercase() }.ifEmpty { null }, call.people?.let { if (it == 1) "1 person" else "$it people" },
            call.floor?.let { if (it < 0) "Basement $it" else "Floor $it" }, distance, call.text.ifEmpty { null },
        ).joinToString(". ").ifEmpty { "Needs help" }
    }

    // ---- Storage ----

    private fun change(s: State) {
        state = s
        // At once: the battery may die in the next second. It is a few kilobytes.
        var out: java.io.FileOutputStream? = null
        try { out = store.startWrite(); out.write(json.encodeToString(s).encodeToByteArray()); store.finishWrite(out) } catch (_: IOException) { store.failWrite(out) }
    }
    private fun load(): State = try {
        val s = json.decodeFromString<State>(store.readFully().decodeToString())
        s.copy(calls = s.calls.filterValues { now() - it.at < KEEP }, answers = s.answers.filterKeys { it in s.calls || s.mine != null })
    } catch (_: Exception) { State() } // first start

    companion object {
        const val KEEP = 72 * 3_600_000L
        private const val DAY = 24 * 3_600_000L
        private val json = Json { ignoreUnknownKeys = true }
        private fun now() = System.currentTimeMillis()
        private fun text(b: ByteArray) = Base64.getEncoder().encodeToString(b)
        private fun bytes(s: String) = try { Base64.getDecoder().decode(s) } catch (_: IllegalArgumentException) { ByteArray(0) }
        private fun includes(value: Int, first: Int, last: Int) =
            (value - first).toShort() >= 0 && (last - value).toShort() >= 0

        fun words(n: HelpCall.Need) = when (n) {
            HelpCall.Need.HURT -> "Hurt"
            HelpCall.Need.TRAPPED -> "Trapped"
            HelpCall.Need.FIRE -> "Fire or danger"
            HelpCall.Need.WATER_OR_FOOD -> "Water or food"
            HelpCall.Need.MEDICINE -> "Medicine"
            HelpCall.Need.CANNOT_WALK -> "Can't walk"
            HelpCall.Need.CHILD_ALONE -> "Child alone"
            HelpCall.Need.OTHER -> "Other"
        }
        fun words(k: HelpAnswer.Kind, name: String, minutes: Int?): String {
            val you = name == "You"
            return when (k) {
                HelpAnswer.Kind.READ -> if (you) "You have read it" else "$name has read it"
                HelpAnswer.Kind.ON_THE_WAY -> (if (you) "You are on the way" else "$name is on the way") + (minutes?.let { ", about $it minutes" } ?: "")
                HelpAnswer.Kind.ARRIVED -> if (you) "You are there" else "$name is there"
                HelpAnswer.Kind.TOLD_EMERGENCY_SERVICES -> if (you) "You told the emergency services" else "$name told the emergency services"
            }
        }
        fun words(n: SafeNotice, name: String) = when (n.kind) {
            SafeNotice.Kind.SAFE -> "$name is safe"
            SafeNotice.Kind.NEEDS_SOMETHING -> "$name is safe but needs something"
            SafeNotice.Kind.AT_SHELTER -> "$name is at a shelter"
        }
    }
}

/** Wakes the phone for the next repetition of our call, also in Doze. */
class EmergencyAlarm : BroadcastReceiver() {
    override fun onReceive(context: Context, i: Intent) {
        val model = (context.applicationContext as MeshApplication).model // starting it already sends if the app was ended
        if (!model.running) model.start() else model.emergency.send()
    }
}
