package com.example.desk_console

import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ActivityInfo
import android.os.BatteryManager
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
 * Android MainActivity for Desk Console (M0–M3 / Protocol v0.4).
 *
 * Bridges the `desk_console/device_control` MethodChannel used by
 * `lib/services/device_control_service.dart`:
 * - Sensor landscape orientation lock
 * - Immersive sticky fullscreen (with Android 13 / Funtouch OS focus recovery)
 * - Foreground `FLAG_KEEP_SCREEN_ON`
 * - `getBatteryStatus` via sticky `ACTION_BATTERY_CHANGED` intent
 * - `setNightDim` window screen brightness override (`0.08f` / system default)
 */
class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL_NAME = "desk_console/device_control"
        private const val NIGHT_DIM_BRIGHTNESS = 0.08f
    }

    private var immersiveEnabled: Boolean = true
    private var nightDimEnabled: Boolean = false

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
                        if (nightDimEnabled) {
                            applyNightDim(true)
                        }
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

                "setNightDim" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: false
                    runOnUiThread {
                        applyNightDim(enabled)
                    }
                    result.success(null)
                }

                "getBatteryStatus" -> {
                    result.success(readBatteryStatus())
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

    private fun applyNightDim(enabled: Boolean) {
        nightDimEnabled = enabled
        val params = window.attributes
        params.screenBrightness = if (enabled) {
            NIGHT_DIM_BRIGHTNESS
        } else {
            WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
        }
        window.attributes = params
    }

    private fun readBatteryStatus(): Map<String, Any> {
        val batteryIntent = registerReceiver(
            null,
            IntentFilter(Intent.ACTION_BATTERY_CHANGED)
        ) ?: return mapOf(
            "level" to -1,
            "isCharging" to false,
            "status" to "unknown"
        )

        val rawLevel = batteryIntent.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
        val rawScale = batteryIntent.getIntExtra(BatteryManager.EXTRA_SCALE, -1)
        val level = if (rawLevel >= 0 && rawScale > 0) {
            ((rawLevel * 100) / rawScale).coerceIn(0, 100)
        } else {
            -1
        }

        val statusInt = batteryIntent.getIntExtra(BatteryManager.EXTRA_STATUS, -1)
        val plugged = batteryIntent.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0)

        val (status, isCharging) = when (statusInt) {
            BatteryManager.BATTERY_STATUS_CHARGING -> "charging" to true
            BatteryManager.BATTERY_STATUS_FULL -> "full" to (plugged != 0)
            BatteryManager.BATTERY_STATUS_DISCHARGING,
            BatteryManager.BATTERY_STATUS_NOT_CHARGING -> "discharging" to false
            else -> "unknown" to (plugged != 0)
        }

        return mapOf(
            "level" to level,
            "isCharging" to isCharging,
            "status" to status
        )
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
