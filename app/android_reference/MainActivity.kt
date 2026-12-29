package com.example.desk_console

import android.content.pm.ActivityInfo
import android.os.Build
import android.os.Bundle
import android.view.View
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Android reference MainActivity for Desk Console (M0 + M1).
 *
 * Bridges the `desk_console/device_control` MethodChannel used by
 * `lib/services/device_control_service.dart` so landscape lock, immersive
 * sticky fullscreen, and `FLAG_KEEP_SCREEN_ON` remain reliable on Android 13 /
 * Funtouch OS 13 (e.g. vivo Y27 5G) as well as other Android devices.
 *
 * Note: Update the `package` declaration above to match the applicationId /
 * package name generated when running `flutter create . --platforms=android`.
 */
class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL_NAME = "desk_console/device_control"
    }

    private var immersiveEnabled: Boolean = true

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        applyLandscapeLock()
        applyKeepScreenOn(true)
        applyImmersiveMode(true)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            CHANNEL_NAME
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "enterConsoleMode" -> {
                    runOnUiThread {
                        applyLandscapeLock()
                        applyKeepScreenOn(true)
                        applyImmersiveMode(true)
                    }
                    result.success(null)
                }

                "lockLandscape" -> {
                    runOnUiThread {
                        applyLandscapeLock()
                    }
                    result.success(null)
                }

                "setKeepScreenOn" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: true
                    runOnUiThread {
                        applyKeepScreenOn(enabled)
                    }
                    result.success(null)
                }

                "setImmersiveMode" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: true
                    runOnUiThread {
                        applyImmersiveMode(enabled)
                    }
                    result.success(null)
                }

                else -> result.notImplemented()
            }
        }
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus && immersiveEnabled) {
            applyImmersiveMode(true)
        }
    }

    private fun applyLandscapeLock() {
        requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
    }

    private fun applyKeepScreenOn(enabled: Boolean) {
        if (enabled) {
            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        } else {
            window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        }
    }

    private fun applyImmersiveMode(enabled: Boolean) {
        immersiveEnabled = enabled
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val controller = window.insetsController ?: return
            if (enabled) {
                controller.hide(
                    WindowInsets.Type.statusBars() or WindowInsets.Type.navigationBars()
                )
                controller.systemBarsBehavior =
                    WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            } else {
                controller.show(
                    WindowInsets.Type.statusBars() or WindowInsets.Type.navigationBars()
                )
            }
        } else {
            @Suppress("DEPRECATION")
            window.decorView.systemUiVisibility = if (enabled) {
                (View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY
                    or View.SYSTEM_UI_FLAG_LAYOUT_STABLE
                    or View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION
                    or View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN
                    or View.SYSTEM_UI_FLAG_HIDE_NAVIGATION
                    or View.SYSTEM_UI_FLAG_FULLSCREEN)
            } else {
                View.SYSTEM_UI_FLAG_VISIBLE
            }
        }
    }
}
