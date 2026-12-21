package technology.tiny.mesh

import android.Manifest
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.ContentCopy
import androidx.compose.material.icons.outlined.Explore
import androidx.compose.material.icons.outlined.Map
import androidx.compose.material.icons.rounded.LocationOn
import androidx.compose.material.icons.rounded.MyLocation
import androidx.compose.material3.Button
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.SmallFloatingActionButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.unit.dp
import technology.tiny.bluetoothmessaging.Place

/** "1.2 km north-east of you", or null while our own position is unknown. */
fun Finder.describe(p: Place): String? = directionTo(p.fix)?.let { if (it.tooClose) "Within ${metres(maxOf(it.uncertainty, 5.0))} of you" else "${metres(it.distance)} ${compassPoint(it.bearing)} of you" }

/** A shared place inside a chat. */
@Composable
fun PlaceBubble(place: Place) {
    val finder = LocalModel.current.finder
    LaunchedEffect(Unit) { finder.lookUp() }
    val where = finder.describe(place)
    Column(Modifier.width(260.dp).clearAndSetSemantics { contentDescription = listOfNotNull("Location", place.label.ifEmpty { null }, where ?: place.coordinates).joinToString(", ") }) {
        MapView(MapPart.around(place.fix, finder.fix, 1.3), place, finder.fix, Modifier.size(260.dp, 160.dp))
        Column(Modifier.padding(14.dp, 8.dp)) {
            Text(place.label.ifEmpty { "Location" }, fontWeight = FontWeight.SemiBold)
            Text(where ?: place.coordinates, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun PlaceScreen(place: Place) {
    val model = LocalModel.current
    val context = LocalContext.current
    val finder = model.finder
    DisposableEffect(Unit) { finder.map(true); onDispose { finder.map(false) } }
    var part by remember { mutableStateOf(MapPart.around(place.fix, finder.fix, 1.2)) }
    Page(place.label.ifEmpty { "Location" }) { pad ->
        Column(Modifier.fillMaxSize().padding(top = pad.calculateTopPadding())) {
            MapView(part, place, finder.fix, Modifier.weight(1f).fillMaxWidth().semantics { contentDescription = "Map" }) { part = it }
            Surface(color = MaterialTheme.colorScheme.surfaceContainerLow) {
                Column(Modifier.fillMaxWidth().navigationBarsPadding().padding(16.dp, 12.dp)) {
                    finder.describe(place)?.let { Text(it, style = MaterialTheme.typography.titleMedium) }
                    Text(place.coordinates + (place.accuracy?.let { ", accurate to about ${metres(it)}" } ?: ""), color = MaterialTheme.colorScheme.onSurfaceVariant)
                    Button({ model.go(Screen.Find(place = place)) }, Modifier.fillMaxWidth().padding(top = 12.dp).heightIn(min = 48.dp)) { Labelled(Icons.Outlined.Explore, "Show on compass") }
                    FlowRow(Modifier.fillMaxWidth(), Arrangement.SpaceEvenly) {
                        TextButton({ context.openMaps(place) }) { Labelled(Icons.Outlined.Map, "Open in Maps") }
                        TextButton({ context.copy(place.coordinates) }) { Labelled(Icons.Outlined.ContentCopy, "Copy coordinates") }
                    }
                }
            }
        }
    }
}
@Composable private fun Labelled(icon: ImageVector, text: String) { Icon(icon, null, Modifier.padding(end = 8.dp).size(18.dp)); Text(text) }

private fun android.content.Context.openMaps(p: Place) {
    val at = p.coordinates.replace(" ", "")
    val name = Uri.encode(p.label.ifEmpty { "Shared place" })
    try { startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("geo:$at?q=$at($name)"))) } catch (_: ActivityNotFoundException) { copy(p.coordinates) }
}

/** Choose what to send: where we are, or any other place by moving the map under the pin. */
@Composable
fun PickPlaceScreen(conversation: String) {
    val model = LocalModel.current
    val focus = LocalFocusManager.current
    val finder = model.finder
    val location = rememberPermission(Manifest.permission.ACCESS_FINE_LOCATION, "Allow location for Mesh in Settings to send where you are. You can still choose a place on the map.")
    DisposableEffect(Unit) { finder.map(true); onDispose { finder.map(false) } }
    var asked by rememberSaveable { mutableStateOf(false) }
    LaunchedEffect(Unit) { if (!asked && !finder.allowed) { asked = true; location { finder.refresh() } } }
    var part by remember { mutableStateOf(finder.fix?.let { MapPart(it.latitude, it.longitude, 16.0) } ?: MapPart(25.0, 10.0, 2.0)) }
    var moved by remember { mutableStateOf(false) }
    var label by rememberSaveable { mutableStateOf("") }
    val me = finder.fix
    LaunchedEffect(me != null) { if (me != null && !moved) part = MapPart(me.latitude, me.longitude, 16.0) }
    fun send(p: Place) { model.send(p.uri, conversation); model.back() }
    Page("Location") { pad ->
        Column(Modifier.fillMaxSize().padding(top = pad.calculateTopPadding()).imePadding()) {
            if (conversation == Conversation.PUBLIC) Text("Everyone in the mesh will see this place.", Modifier.fillMaxWidth().padding(16.dp, 8.dp), color = Warning, fontWeight = FontWeight.SemiBold)
            Box(Modifier.weight(1f).fillMaxWidth()) {
                MapView(part, null, me, Modifier.fillMaxSize().semantics { contentDescription = "Map. Move it to choose a place." }) { part = it; moved = true }
                Icon(Icons.Rounded.LocationOn, null, Modifier.align(Alignment.Center).offset(y = (-17).dp).size(40.dp), Color(0xFFB3261E)) // the map is light in the dark theme too
                if (me != null) SmallFloatingActionButton({ moved = false; part = MapPart(me.latitude, me.longitude, 16.0) }, Modifier.align(Alignment.TopEnd).padding(12.dp)) { Icon(Icons.Rounded.MyLocation, "Go to my location") }
            }
            Surface(color = MaterialTheme.colorScheme.surfaceContainerLow) {
                Column(Modifier.fillMaxWidth().navigationBarsPadding().padding(16.dp, 12.dp), Arrangement.spacedBy(8.dp)) {
                    OutlinedTextField(label, { label = Place.shorten(it.replace("\n", "")) }, Modifier.fillMaxWidth(), label = { Text("Label (optional)") }, placeholder = { Text("Meeting point") }, singleLine = true,
                        keyboardOptions = KeyboardOptions(KeyboardCapitalization.Sentences, imeAction = ImeAction.Done), keyboardActions = KeyboardActions { focus.clearFocus() })
                    Button({ me?.let { send(Place(it.latitude, it.longitude, it.accuracy, label)) } }, Modifier.fillMaxWidth().heightIn(min = 48.dp), enabled = me != null) {
                        Text(if (me == null) "Send my location" else "Send my location (within ${metres(me.accuracy)})")
                    }
                    FilledTonalButton({ send(Place(part.latitude, part.longitude, null, label)) }, Modifier.fillMaxWidth().heightIn(min = 48.dp), enabled = moved || me != null) { Text("Send this place") }
                }
            }
        }
    }
}
