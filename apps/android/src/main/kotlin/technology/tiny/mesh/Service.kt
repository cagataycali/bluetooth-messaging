package technology.tiny.mesh

import android.Manifest
import android.app.AlarmManager
import android.app.Application
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.SystemClock
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import technology.tiny.bluetoothmessaging.BleTransport

class MeshApplication : Application() {
    private val created = lazy { createDemo(this) ?: AppModel(this) }
    /** Created on first use. The demo of the debug version replaces it in a process of its own. */
    val model: AppModel by created
    /** Asks without starting anything. */
    val running get() = created.isInitialized() && model.running
}

fun Context.granted(permission: String) = checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED
val Context.bluetoothAllowed get() = BleTransport.permissions.all { granted(it) }

/** Keeps the mesh running, so that messages arrive and are passed on while the app is in the background. */
class MeshService : Service() {
    override fun onBind(i: Intent?) = null

    override fun onStartCommand(i: Intent?, flags: Int, startId: Int): Int {
        val model = (application as MeshApplication).model
        if (i?.action == STOP) {
            model.stop()
            stopSelf()
            return START_NOT_STICKY
        }
        val location = model.sharesLocation && granted(Manifest.permission.ACCESS_FINE_LOCATION)
        // Android allows the location only if the app was on screen when this began, so not after a restart.
        if (!(location && run(true)) && !run(false)) { stopSelf(); return START_NOT_STICKY }
        if (!model.running) model.start() // Android restarted us after it had ended the app to free memory
        return START_STICKY
    }

    private fun run(location: Boolean): Boolean = try {
        ServiceCompat.startForeground(this, 1, notification(location),
            ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE or if (location) ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION else 0)
        true
    } catch (e: RuntimeException) { // refused in some states, e.g. without the Bluetooth permission
        Log.w("Mesh", "cannot run in the background: $e")
        false
    }

    private fun notification(location: Boolean): Notification {
        val model = (application as MeshApplication).model
        val stop = PendingIntent.getService(this, 0, Intent(this, MeshService::class.java).setAction(STOP), PendingIntent.FLAG_IMMUTABLE)
        return NotificationCompat.Builder(this, Notifier.RUNNING)
            .setSmallIcon(R.drawable.ic_notification).setColor(0xFF0F6B73.toInt())
            .setContentTitle("Mesh is on")
            .setContentText(if (model.emergency.state.mine != null) "Your call for help is repeated until you end it" else if (location) "Sharing your location with people you chose" else "Receiving messages and passing them on for others")
            .setContentIntent(Notifier(this).open(null))
            .addAction(0, "Turn off", stop)
            .setOngoing(true).setShowWhen(false).setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_DEFERRED)
            .build()
    }

    companion object {
        private const val STOP = "stop"
        fun update(context: Context, withLocation: Boolean) {
            if (!context.bluetoothAllowed) return
            try {
                ContextCompat.startForegroundService(context, Intent(context, MeshService::class.java).putExtra("location", withLocation))
            } catch (e: IllegalStateException) { Log.w("Mesh", "cannot start in the background: $e") } // from the background
        }
    }
}

/** Brings the mesh back after a restart of the phone or an update of the app, unless the user had turned it off. */
class RestartReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, i: Intent) {
        if (i.action != Intent.ACTION_BOOT_COMPLETED && i.action != Intent.ACTION_MY_PACKAGE_REPLACED) return
        if (AppModel.wasOn(context) && context.bluetoothAllowed) (context.applicationContext as MeshApplication).model.start()
    }
}

/**
 * Says that nobody can reach this phone any more. Usually the service comes back by itself, but not if somebody stopped
 * the app in the list of active apps. A forced stop in the settings also removes this alarm: then nothing can tell.
 */
class ClosedReminder : BroadcastReceiver() {
    override fun onReceive(context: Context, i: Intent) {
        if (!AppModel.wasOn(context) || !context.bluetoothAllowed) return
        // Only once: the next alarm is planned when the app is opened.
        if ((context.applicationContext as MeshApplication).running) plan(context) else Notifier(context).closed()
    }

    companion object {
        private const val AFTER = 2 * 3600_000L
        private fun alarm(context: Context) = PendingIntent.getBroadcast(context, 0, Intent(context, ClosedReminder::class.java), PendingIntent.FLAG_IMMUTABLE)
        /** It does not wake the phone: whoever reads it has to pick it up anyway. */
        fun plan(context: Context) {
            context.getSystemService(AlarmManager::class.java).set(AlarmManager.ELAPSED_REALTIME, SystemClock.elapsedRealtime() + AFTER, alarm(context))
            Notifier(context).clearClosed()
        }
        fun cancel(context: Context) {
            context.getSystemService(AlarmManager::class.java).cancel(alarm(context))
            Notifier(context).clearClosed()
        }
    }
}

class Notifier(private val context: Context) {
    private val manager = context.getSystemService(NotificationManager::class.java)

    init {
        manager.createNotificationChannel(NotificationChannel(MESSAGES, "Messages", NotificationManager.IMPORTANCE_HIGH))
        manager.createNotificationChannel(NotificationChannel(RUNNING, "Mesh is on", NotificationManager.IMPORTANCE_LOW).apply {
            description = "Shown while this phone receives messages and passes them on for others"
            setShowBadge(false)
        })
        manager.createNotificationChannel(NotificationChannel(CALLS, "Calls for help", NotificationManager.IMPORTANCE_HIGH).apply {
            description = "Somebody near you needs help"
            vibrationPattern = longArrayOf(0, 600, 200, 600, 200, 600)
            lockscreenVisibility = Notification.VISIBILITY_PUBLIC
        })
    }
    private val allowed get() = Build.VERSION.SDK_INT < 33 || context.granted(Manifest.permission.POST_NOTIFICATIONS)
    private fun emergency(tag: String, title: String, body: String, loud: Boolean) {
        if (allowed) manager.notify(tag, 3, NotificationCompat.Builder(context, CALLS)
            .setSmallIcon(R.drawable.ic_notification).setColor(0xFFB3261E.toInt())
            .setContentTitle(title).setContentText(body).setStyle(NotificationCompat.BigTextStyle().bigText(body))
            .setCategory(NotificationCompat.CATEGORY_ALARM).setPriority(NotificationCompat.PRIORITY_HIGH).setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setContentIntent(open(MainActivity.EMERGENCY)).setAutoCancel(true).setSilent(!loud).build())
    }
    fun call(from: String, name: String, body: String, practice: Boolean, loud: Boolean) =
        emergency(from, if (practice) "Practice: $name calls for help" else "$name needs help", body, loud)
    fun calls(number: Int) = emergency(MANY, "$number calls for help near you", "Open to see them", loud = false)
    fun clearCall(from: String) = manager.cancel(from, 3)
    fun answer(name: String, words: String, practice: Boolean, quiet: Boolean) = emergency("answer $name", if (practice) "Practice: $words" else words, "Answer to your call for help", loud = !quiet)
    fun open(conversation: String?): PendingIntent = PendingIntent.getActivity(
        context, conversation.hashCode(), Intent(context, MainActivity::class.java).putExtra(MainActivity.CHAT, conversation),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
    )
    /** One notification per conversation, showing the newest message. */
    fun message(title: String, body: String, conversation: String) {
        if (!allowed) return
        manager.notify(conversation, 2, NotificationCompat.Builder(context, MESSAGES)
            .setSmallIcon(R.drawable.ic_notification).setColor(0xFF0F6B73.toInt())
            .setContentTitle(title).setContentText(body).setStyle(NotificationCompat.BigTextStyle().bigText(body))
            .setCategory(NotificationCompat.CATEGORY_MESSAGE).setPriority(NotificationCompat.PRIORITY_HIGH)
            .setContentIntent(open(conversation)).setAutoCancel(true).build())
    }
    fun clear(conversation: String) = manager.cancel(conversation, 2)
    fun closed() {
        if (allowed) manager.notify(4, NotificationCompat.Builder(context, MESSAGES)
            .setSmallIcon(R.drawable.ic_notification).setColor(0xFF0F6B73.toInt())
            .setContentTitle("Mesh may be closed").setContentText("Open it so that others can reach you.")
            .setContentIntent(open(null)).setAutoCancel(true).build())
    }
    fun clearClosed() = manager.cancel(4)

    companion object {
        const val MESSAGES = "messages"
        const val RUNNING = "running"
        const val CALLS = "calls"
        private const val MANY = "many"
    }
}
