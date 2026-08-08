package com.goyonders.goyo

import android.content.ComponentName
import android.content.pm.PackageManager
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// FlutterFragmentActivity, not FlutterActivity: androidx BiometricPrompt (used
// by local_auth for the device-passkey challenge) needs a FragmentActivity host
// and throws at runtime without one.
class MainActivity : FlutterFragmentActivity() {
    private val channelName = "goyo/app_icon"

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
