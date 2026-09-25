package com.goyonders.goyo

import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.ComponentName
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// FlutterFragmentActivity, not FlutterActivity: androidx BiometricPrompt (used
// by local_auth for the device-passkey challenge) needs a FragmentActivity host
// and throws at runtime without one.
class MainActivity : FlutterFragmentActivity() {
    private val channelName = "goyo/app_icon"

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        createNotificationChannels()
    }

    /** Create the two push channels the backend posts into. A message naming
     *  a channel that does not exist on the device lands in the manifest
     *  default (`connect`) instead -- a team notice would then arrive as a
     *  heads-up alert -- or in FCM's "Miscellaneous" channel if that is
     *  missing too, so both must exist before the first push.
     *  createNotificationChannels is a no-op for an id that already
     *  exists (apart from name/description updates), so calling this on every
     *  launch is safe; importance belongs to the user once a channel exists. */
    private fun createNotificationChannels() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        // The ids are a contract with backend/push_service.py (CHANNEL_CONNECT,
        // CHANNEL_UPDATES) and must never change once shipped: a renamed id is
        // a brand-new channel, and the user's settings for the old one are lost.
        val connect = NotificationChannel(
            "connect", "Messages and connections",
            NotificationManager.IMPORTANCE_HIGH).apply {
            description = "New connections, chat messages and intros"
        }
        val updates = NotificationChannel(
            "goyo_updates", "News from GoYo",
            NotificationManager.IMPORTANCE_DEFAULT).apply {
            description = "Notices from the GoYo team and updates on places you added"
        }
        getSystemService(NotificationManager::class.java)
            ?.createNotificationChannels(listOf(connect, updates))
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                if (call.method == "setDark") {
                    val dark = call.argument<Boolean>("dark") ?: false
                    setIconVariant(dark)
                    result.success(true)
                } else {
                    result.notImplemented()
                }
            }
    }

    /** Enable the launcher alias for the current system theme, disable the
     *  other. Enable-then-disable keeps one alias live at all times, and
     *  DONT_KILL_APP avoids tearing down the running task. */
    private fun setIconVariant(dark: Boolean) {
        val pm = packageManager
        val light = ComponentName(packageName, "$packageName.MainActivityLight")
        val darkC = ComponentName(packageName, "$packageName.MainActivityDark")
        val enable = if (dark) darkC else light
        val disable = if (dark) light else darkC

        if (pm.getComponentEnabledSetting(enable) ==
            PackageManager.COMPONENT_ENABLED_STATE_ENABLED) {
            return // already on the right icon — avoid a needless launcher refresh
        }
        pm.setComponentEnabledSetting(
            enable, PackageManager.COMPONENT_ENABLED_STATE_ENABLED,
            PackageManager.DONT_KILL_APP)
        pm.setComponentEnabledSetting(
            disable, PackageManager.COMPONENT_ENABLED_STATE_DISABLED,
            PackageManager.DONT_KILL_APP)
    }
}
