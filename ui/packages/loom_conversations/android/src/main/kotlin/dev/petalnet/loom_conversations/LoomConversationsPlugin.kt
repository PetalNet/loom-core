package dev.petalnet.loom_conversations

import android.app.Notification
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Build
import androidx.core.app.Person
import androidx.core.content.LocusIdCompat
import androidx.core.content.pm.ShortcutInfoCompat
import androidx.core.content.pm.ShortcutManagerCompat
import androidx.core.graphics.drawable.IconCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/** A room in a bubble; Flutter opens the intent's path as its route. */
class BubbleActivity : FlutterActivity()

/**
 * Conversation shortcuts and bubbles for Loom's notifications (#123). Every
 * engine registers it, including UnifiedPush's background one that shows
 * pushes.
 */
class LoomConversationsPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private lateinit var channel: MethodChannel
    private lateinit var context: Context

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "loom/conversations")
        channel.setMethodCallHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val roomId = call.argument<String>("roomId")!!
        when (call.method) {
            "publish" -> publish(
                roomId,
                call.argument<String>("name")!!,
                call.argument<String>("icon"),
                call.argument<Boolean>("group")!!,
            )
            "bubble" -> bubble(call.argument<Int>("id")!!, roomId)
            else -> return result.notImplemented()
        }
        result.success(null)
    }

    /** The app's route for the room, as Flutter reads it from an intent. */
    private fun roomUri(roomId: String) =
        Uri.Builder().scheme("loom").path("/room/$roomId").build()

    private fun publish(roomId: String, name: String, icon: String?, group: Boolean) {
        val launch = context.packageManager.getLaunchIntentForPackage(context.packageName)
            ?: return
        val photo = icon?.let { BitmapFactory.decodeFile(it) }
        val shortcut = ShortcutInfoCompat.Builder(context, roomId)
            .setShortLabel(name)
            .setLongLived(true)
            .setLocusId(LocusIdCompat(roomId))
            .setIcon(
                if (photo != null) IconCompat.createWithBitmap(photo)
                else IconCompat.createWithResource(context, context.applicationInfo.icon),
            )
            .setIntent(launch.setAction(Intent.ACTION_VIEW).setData(roomUri(roomId)))
        if (!group) shortcut.setPerson(Person.Builder().setKey(roomId).setName(name).build())
        ShortcutManagerCompat.pushDynamicShortcut(context, shortcut.build())
    }

    private fun bubble(id: Int, roomId: String) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return
        val notes = context.getSystemService(NotificationManager::class.java)
        val showing = notes.activeNotifications
            .firstOrNull { it.id == id && it.tag == null } ?: return
        val open = PendingIntent.getActivity(
            context,
            id,
            Intent(context, BubbleActivity::class.java)
                .setAction(Intent.ACTION_VIEW)
                .setData(roomUri(roomId)),
            // The system fills in the bubble's launch, so it must be mutable.
            PendingIntent.FLAG_MUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val metadata = Notification.BubbleMetadata.Builder(
            open,
            android.graphics.drawable.Icon.createWithResource(context, context.applicationInfo.icon),
        ).setDesiredHeight(600).build()
        // The plugin that posted the notification can't attach bubble
        // metadata, so it is posted again with it, quietly.
        val notification = Notification.Builder.recoverBuilder(context, showing.notification)
            .setBubbleMetadata(metadata)
            .setOnlyAlertOnce(true)
            .build()
        notes.notify(id, notification)
    }
}
