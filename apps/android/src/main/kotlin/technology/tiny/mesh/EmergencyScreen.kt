package technology.tiny.mesh

import android.Manifest
import android.text.format.DateFormat
import android.text.format.DateUtils
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.Accessible
import androidx.compose.material.icons.rounded.ChildCare
import androidx.compose.material.icons.rounded.Healing
import androidx.compose.material.icons.rounded.Layers
import androidx.compose.material.icons.rounded.LocalFireDepartment
import androidx.compose.material.icons.rounded.Medication
import androidx.compose.material.icons.rounded.MoreHoriz
import androidx.compose.material.icons.rounded.Sos
import androidx.compose.material.icons.rounded.VerifiedUser
import androidx.compose.material.icons.rounded.WaterDrop
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.Checkbox
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameMillis
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import java.util.Date
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import technology.tiny.bluetoothmessaging.HelpAnswer
import technology.tiny.bluetoothmessaging.HelpCall
import technology.tiny.bluetoothmessaging.PeerId
import technology.tiny.bluetoothmessaging.Place

/** White on this red is readable in both themes and in the sun. */
private val Red = Color(0xFFB3261E)
internal val Practice = Color(0xFF955600)
private val Green = Color(0xFF1B6E3C)

@Composable
fun EmergencyScreen(incoming: Screen.Incoming? = null) {
    val model = LocalModel.current
    val emergency = model.emergency
    val mine = emergency.state.mine
    var practice by rememberSaveable { mutableStateOf(false) }
    val location = rememberPermission(Manifest.permission.ACCESS_FINE_LOCATION, "Without your location others still get your call, but not where you are. Allow it for Mesh in Settings.")
    DisposableEffect(Unit) { model.finder.map(true); onDispose { model.finder.map(false) } }
    Page("Emergency") { pad ->
        Column(Modifier.padding(pad).imePadding().verticalScroll(rememberScrollState()).padding(16.dp), Arrangement.spacedBy(16.dp)) {
            // A banner opens the selected caller first. The Emergency button
            // always opens our own controls, even with many incoming calls.
            val (first, rest) = emergency.calls.partition { incoming != null && (incoming.from == null || it.from == incoming.from) }
            for (c in first) key(c.from) { HelpCard(c) }
            if (mine != null) MyCall(mine) else {
                // The call goes first. Asking for the location must never delay it.
                HoldToCall(practice) { emergency.call(practice); location { model.finder.refresh(); model.emergencyChanged() } }
                Text("This reaches phones nearby that use Mesh. Call the emergency number too if your phone has service.", fontWeight = FontWeight.SemiBold)
            }
            IAmSafe(if (mine != null) mine.practice else practice)
            if (mine == null) Row(
                Modifier.fillMaxWidth().clip(RoundedCornerShape(16.dp)).toggleable(practice, role = Role.Switch) { practice = it }.background(MaterialTheme.colorScheme.surfaceContainer).padding(16.dp, 12.dp),
                Arrangement.spacedBy(12.dp), Alignment.CenterVertically,
            ) {
                Column(Modifier.weight(1f)) {
                    Text("Practice", fontWeight = FontWeight.SemiBold)
                    Text("Try it out. Everyone who gets it sees that it is practice.", style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                Switch(practice, null)
            }
            for (c in rest) key(c.from) { HelpCard(c) }
        }
    }
}

/** Nobody calls for help by touching something in a pocket: it takes three seconds, and the button fills up meanwhile. */
@Composable
internal fun HoldToCall(practice: Boolean, call: () -> Unit) {
    val haptic = LocalHapticFeedback.current
    val scope = rememberCoroutineScope()
    val filled = remember { Animatable(0f) }
    val start by rememberUpdatedState(call)
    var sure by remember { mutableStateOf(false) }
    Box(
        Modifier.fillMaxWidth().heightIn(min = 168.dp).clip(RoundedCornerShape(28.dp)).background(if (practice) Practice else Red)
            .drawBehind { drawRect(Color.Black.copy(alpha = .28f), size = Size(size.width * filled.value, size.height)) }
            .pointerInput(Unit) {
                awaitEachGesture {
                    awaitFirstDown().consume()
                    val hold = scope.launch {
                        haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                        // By the clock, not as an animation: "Remove animations" in the settings ends those at once.
                        val began = withFrameMillis { it }
                        do { val passed = withFrameMillis { it } - began; filled.snapTo((passed / 3000f).coerceAtMost(1f)) } while (passed < 3000)
                        haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                        start()
                    }
                    do { val e = awaitPointerEvent(); e.changes.forEach { it.consume() } } while (e.changes.any { it.pressed })
                    if (!hold.isCompleted) { hold.cancel(); scope.launch { filled.animateTo(0f, tween(200)) } }
                }
            }
            // With a screen reader nobody can hold a button: ask instead.
            .clearAndSetSemantics { role = Role.Button; contentDescription = if (practice) "Practice: I need help" else "I need help"; onClick(if (practice) "Practice a call for help" else "Call for help") { sure = true; true } }
            .padding(20.dp),
        Alignment.Center,
    ) {
        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Icon(Icons.Rounded.Sos, null, Modifier.size(56.dp), Color.White)
            Text("I need help", style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.Bold, color = Color.White)
            Text(if (practice) "Practice. Hold for 3 seconds." else "Hold for 3 seconds. Everyone nearby will see where you are.", color = Color.White, textAlign = TextAlign.Center)
        }
    }
    if (sure) AlertDialog({ sure = false }, title = { Text(if (practice) "Practice a call for help?" else "Call for help?") }, text = { Text(if (practice) "This is practice. Everyone who gets it sees that." else "Everyone nearby will see where you are.") },
        confirmButton = { TextButton({ sure = false; call() }) { Text(if (practice) "Practice" else "Call for help") } }, dismissButton = { TextButton({ sure = false }) { Text("Cancel") } })
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun MyCall(m: Emergency.Mine) {
    val model = LocalModel.current
    val emergency = model.emergency
    var ending by remember { mutableStateOf(false) }
    Card(colors = CardDefaults.cardColors(if (m.practice) Practice else Red, Color.White), shape = RoundedCornerShape(28.dp)) {
        Column(Modifier.fillMaxWidth().padding(20.dp), Arrangement.spacedBy(8.dp)) {
            Row(Modifier.semantics { heading() }, Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
                Icon(Icons.Rounded.Sos, null, Modifier.size(40.dp))
                Text(if (m.practice) "Practice: your call for help" else "You are calling for help", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)
            }
            val passed = if (m.passedTo == 1) "Passed to 1 phone" else "Passed to ${m.passedTo} phones"
            Column(Modifier.semantics(mergeDescendants = true) { liveRegion = LiveRegionMode.Polite }) {
                Text(when {
                    m.passedTo == 0 -> "Nobody in range yet. Keeps trying."
                    m.alone -> "$passed at ${time(m.passedAt)}. Nobody in range now. Keeps trying."
                    else -> "$passed at ${time(m.passedAt)}."
                }, style = MaterialTheme.typography.titleMedium)
                for (a in emergency.answers.values.sortedBy { it.at }) Text("${Emergency.words(a.kind, a.name, a.minutes)}, ${time(a.at)}", fontWeight = FontWeight.SemiBold)
            }
            if (model.finder.last == null) Text("Your place is not known yet, so the call goes out without it.")
            Button({ ending = true }, Modifier.fillMaxWidth().heightIn(min = 56.dp), colors = ButtonDefaults.buttonColors(Color.White, Red)) { Text("End the call", fontWeight = FontWeight.Bold) }
        }
    }
    Text("Nothing more is required. If you can, say what is wrong:", style = MaterialTheme.typography.titleMedium)
    FlowRow(Modifier.fillMaxWidth(), Arrangement.spacedBy(8.dp), Arrangement.spacedBy(8.dp)) {
        for (n in HelpCall.Need.entries) FilterChip(
            n in m.needs, { emergency.edit { it.copy(needs = if (n in it.needs) it.needs - n else it.needs + n) } }, { Text(Emergency.words(n)) },
            Modifier.heightIn(min = 56.dp), leadingIcon = { Icon(picture(n), null) },
        )
    }
    Counter("People", m.people?.toString() ?: "?", { emergency.edit { it.copy(people = (it.people ?: 2).minus(1).coerceAtLeast(1)) } }) { emergency.edit { it.copy(people = (it.people ?: 0).plus(1).coerceAtMost(254)) } }
    Counter("Floor, basement is -1", m.floor?.toString() ?: "?", { emergency.edit { it.copy(floor = (it.floor ?: 0).minus(1).coerceAtLeast(-20)) } }) { emergency.edit { it.copy(floor = (it.floor ?: -1).plus(1).coerceAtMost(127)) } }
    var text by rememberSaveable { mutableStateOf(m.text) }
    LaunchedEffect(text) { delay(1500); emergency.edit { it.copy(text = text.trim()) } }
    OutlinedTextField(text, { text = it.take(HelpCall.TEXT_MAX) }, Modifier.fillMaxWidth(), label = { Text("Anything else") }, placeholder = { Text("Behind the stairs. We are knocking.") })
    if (ending) AlertDialog({ ending = false }, title = { Text("End the call?") }, text = { Text("People nearby will see that you no longer need help.") },
        confirmButton = { TextButton({ ending = false; emergency.end() }) { Text("I no longer need help") } }, dismissButton = { TextButton({ ending = false }) { Text("Keep calling") } })
}

/** With large text the buttons go below the label. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun Counter(label: String, value: String, less: () -> Unit, more: () -> Unit) = FlowRow(Modifier.fillMaxWidth(), Arrangement.SpaceBetween) {
    Text(label, Modifier.align(Alignment.CenterVertically).padding(end = 12.dp))
    Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
        OutlinedButton(less, Modifier.size(64.dp, 56.dp).semantics { contentDescription = "$label: less" }) { Text("−", style = MaterialTheme.typography.titleLarge) }
        Text(value, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)
        OutlinedButton(more, Modifier.size(64.dp, 56.dp).semantics { contentDescription = "$label: more" }) { Text("+", style = MaterialTheme.typography.titleLarge) }
    }
}

@Composable
private fun IAmSafe(practice: Boolean) {
    val emergency = LocalModel.current.emergency
    var withPlace by rememberSaveable { mutableStateOf(false) }
    Card(shape = RoundedCornerShape(28.dp), colors = CardDefaults.cardColors(MaterialTheme.colorScheme.surfaceContainer)) {
        Column(Modifier.padding(16.dp), Arrangement.spacedBy(8.dp)) {
            Button({ emergency.sayIAmSafe(practice, withPlace) }, Modifier.fillMaxWidth().heightIn(min = 96.dp), shape = RoundedCornerShape(20.dp), colors = ButtonDefaults.buttonColors(Green, Color.White)) {
                Icon(Icons.Rounded.VerifiedUser, null, Modifier.padding(end = 12.dp).size(36.dp))
                Text(if (practice) "Practice: I am safe" else "I am safe", style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold)
            }
            Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).toggleable(withPlace, role = Role.Checkbox) { withPlace = it }, verticalAlignment = Alignment.CenterVertically) {
                Checkbox(withPlace, null, Modifier.padding(end = 12.dp))
                Text("Also say where I am")
            }
            val sent = emergency.mySafe
            Text(when {
                sent == null -> "People who have a chat with you see it."
                sent.second.passedTo == 0 -> "Nobody in range yet. Goes out when somebody comes."
                else -> "${if (sent.first.practice) "Practice, sent" else "Sent"} at ${time(sent.second.at)}, passed to ${sent.second.passedTo} ${if (sent.second.passedTo == 1) "phone" else "phones"}. Whoever comes near today gets it too."
            }, Modifier.semantics { liveRegion = LiveRegionMode.Polite }, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

/** Somebody else's call, with everything a helper needs and the answers of the others. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun HelpCard(c: Emergency.Call) {
    val model = LocalModel.current
    val emergency = model.emergency
    val call = c.call ?: return
    var minutes by remember { mutableStateOf(false) }
    var hiding by remember { mutableStateOf(false) }
    Card(colors = CardDefaults.cardColors(MaterialTheme.colorScheme.surfaceContainerHigh), shape = RoundedCornerShape(24.dp)) {
        HelpBanner(c, null)
        Column(Modifier.padding(16.dp, 12.dp), Arrangement.spacedBy(8.dp)) {
            Text(emergency.describe(c), style = MaterialTheme.typography.bodyLarge)
            val place = call.place
            Text(listOfNotNull(
                if (place == null) "Place unknown" else if (place.age > 120) "Place ${(place.age / 60).toInt()} minutes old" else null,
                call.battery?.let { "Battery $it%" }, call.since?.let { "Since ${time(it * 1000)}" }, model.peers[PeerId.parse(c.from)]?.let(::reach),
            ).joinToString(" · "), color = MaterialTheme.colorScheme.onSurfaceVariant)
            for (a in emergency.state.answers[c.from].orEmpty().values.sortedBy { it.at }) Text("${Emergency.words(a.kind, a.name, a.minutes)}, ${time(a.at)}", fontWeight = FontWeight.SemiBold)
            FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                FilledTonalButton({ emergency.answer(c, HelpAnswer.Kind.READ) }, Modifier.heightIn(min = 56.dp)) { Text("I have read it") }
                Button({ minutes = true }, Modifier.heightIn(min = 56.dp)) { Text("On my way") }
                FilledTonalButton({ emergency.answer(c, HelpAnswer.Kind.TOLD_EMERGENCY_SERVICES) }, Modifier.heightIn(min = 56.dp)) { Text("I told the emergency services") }
                if (place != null) TextButton({ model.go(Screen.Find(place = Place(place.latitude, place.longitude, place.accuracy, c.name))) }, Modifier.heightIn(min = 56.dp)) { Text("Show on compass") }
                TextButton({ hiding = true }, Modifier.heightIn(min = 56.dp)) { Text("Hide this person") }
            }
        }
    }
    if (minutes) AlertDialog({ minutes = false }, title = { Text("How long will it take?") }, text = {
        Column { for ((m, t) in listOf(5 to "About 5 minutes", 15 to "About 15 minutes", 30 to "About 30 minutes", null to "I don't know"))
            TextButton({ minutes = false; emergency.answer(c, HelpAnswer.Kind.ON_THE_WAY, m) }, Modifier.fillMaxWidth().heightIn(min = 56.dp)) { Text(t) } }
    }, confirmButton = {}, dismissButton = { TextButton({ minutes = false }) { Text("Cancel") } })
    if (hiding) AlertDialog({ hiding = false }, title = { Text("Hide ${c.name}?") }, text = { Text("You won't see calls for help from this person any more, only on this phone.") },
        confirmButton = { TextButton({ hiding = false; emergency.hide(c) }) { Text("Hide") } }, dismissButton = { TextButton({ hiding = false }) { Text("Cancel") } })
}

/** One line about a call, above the chats and on top of its card. */
@Composable
fun HelpBanner(c: Emergency.Call, open: (() -> Unit)?) {
    val model = LocalModel.current
    Surface(if (open != null) Modifier.fillMaxWidth().clickable(onClickLabel = "Open", onClick = open) else Modifier.fillMaxWidth().semantics(mergeDescendants = true) {}, color = if (c.practice) Practice else Red, contentColor = Color.White) {
        Row(Modifier.padding(16.dp, 12.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
            Icon(Icons.Rounded.Sos, null, Modifier.size(32.dp))
            Column(Modifier.weight(1f)) {
                Text(if (c.practice) "Practice: ${c.name} calls for help" else "${c.name} needs help", fontWeight = FontWeight.Bold, style = MaterialTheme.typography.titleMedium)
                Text((if (c.silent) "Silent since ${time(c.at)}. " else if (System.currentTimeMillis() - c.at < 60_000) "Just now. " else "${DateUtils.getRelativeTimeSpanString(c.at, System.currentTimeMillis(), DateUtils.MINUTE_IN_MILLIS)}. ") + if (open != null) model.emergency.describe(c) else "", maxLines = 2, overflow = TextOverflow.Ellipsis)
            }
        }
    }
}

private fun picture(n: HelpCall.Need): ImageVector = when (n) {
    HelpCall.Need.HURT -> Icons.Rounded.Healing
    HelpCall.Need.TRAPPED -> Icons.Rounded.Layers
    HelpCall.Need.FIRE -> Icons.Rounded.LocalFireDepartment
    HelpCall.Need.WATER_OR_FOOD -> Icons.Rounded.WaterDrop
    HelpCall.Need.MEDICINE -> Icons.Rounded.Medication
    HelpCall.Need.CANNOT_WALK -> Icons.AutoMirrored.Rounded.Accessible
    HelpCall.Need.CHILD_ALONE -> Icons.Rounded.ChildCare
    HelpCall.Need.OTHER -> Icons.Rounded.MoreHoriz
}
@Composable
private fun time(ms: Long) = DateFormat.getTimeFormat(LocalContext.current).format(Date(ms))
