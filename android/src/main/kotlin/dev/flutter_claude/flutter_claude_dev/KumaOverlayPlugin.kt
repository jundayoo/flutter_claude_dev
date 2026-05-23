package dev.flutter_claude.flutter_claude_dev

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.annotation.NonNull
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry

/**
 * `KumaOverlay` の Dart 側 API を受けるエントリポイント。
 * permission 確認/取得は本 plugin が直接処理し、Window 操作は
 * `KumaOverlayService` (FG service) に委譲する。
 */
class KumaOverlayPlugin : FlutterPlugin, MethodChannel.MethodCallHandler,
    ActivityAware, PluginRegistry.ActivityResultListener,
    PluginRegistry.RequestPermissionsResultListener {

    companion object {
        const val CHANNEL = "flutter_claude_dev/overlay"
        const val EVENT_CHANNEL = "flutter_claude_dev/overlay_events"
        const val REQUEST_OVERLAY_PERMISSION = 50871
        const val REQUEST_NOTIFICATION_PERMISSION = 50872

        @Volatile
        var instance: KumaOverlayPlugin? = null
            private set
    }

    private lateinit var channel: MethodChannel
    private var context: Context? = null
    private var activity: Activity? = null
    private var pendingPermissionResult: MethodChannel.Result? = null
    private var pendingNotificationResult: MethodChannel.Result? = null

    override fun onAttachedToEngine(@NonNull binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, CHANNEL)
        channel.setMethodCallHandler(this)
        instance = this
    }

    override fun onDetachedFromEngine(@NonNull binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
        context = null
        if (instance === this) instance = null
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
        binding.addActivityResultListener(this)
        binding.addRequestPermissionsResultListener(this)
    }

    override fun onDetachedFromActivityForConfigChanges() { activity = null }
    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        activity = binding.activity
        binding.addActivityResultListener(this)
        binding.addRequestPermissionsResultListener(this)
    }
    override fun onDetachedFromActivity() { activity = null }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_OVERLAY_PERMISSION) return false
        val granted = hasOverlayPermission()
        pendingPermissionResult?.success(granted)
        pendingPermissionResult = null
        return true
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ): Boolean {
        if (requestCode != REQUEST_NOTIFICATION_PERMISSION) return false
        val granted = grantResults.isNotEmpty() &&
            grantResults[0] == PackageManager.PERMISSION_GRANTED
        pendingNotificationResult?.success(granted)
        pendingNotificationResult = null
        return true
    }

    override fun onMethodCall(@NonNull call: MethodCall, @NonNull result: MethodChannel.Result) {
        val ctx = context
        if (ctx == null) {
            result.error("NO_CONTEXT", "Plugin not attached", null)
            return
        }
        when (call.method) {
            "hasPermission" -> result.success(hasOverlayPermission())

            "requestPermission" -> {
                if (hasOverlayPermission()) {
                    result.success(true); return
                }
                val act = activity
                if (act == null) {
                    result.error("NO_ACTIVITY", "requestPermission requires foreground activity", null)
                    return
                }
                pendingPermissionResult = result
                val intent = Intent(
                    Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                    Uri.parse("package:${ctx.packageName}")
                )
                act.startActivityForResult(intent, REQUEST_OVERLAY_PERMISSION)
            }

            "start" -> {
                if (!hasOverlayPermission()) {
                    result.error("NO_PERMISSION", "SYSTEM_ALERT_WINDOW permission not granted", null)
                    return
                }
                val args = call.arguments as? Map<*, *> ?: emptyMap<String, Any>()
                val intent = Intent(ctx, KumaOverlayService::class.java).apply {
                    action = KumaOverlayService.ACTION_START
                    putExtra("entryPoint", (args["entryPoint"] as? String) ?: "overlayMain")
                    putExtra("width", (args["width"] as? Int) ?: 64)
                    putExtra("height", (args["height"] as? Int) ?: 64)
                    putExtra("x", (args["x"] as? Int) ?: 100)
                    putExtra("y", (args["y"] as? Int) ?: 200)
                    putExtra("draggable", (args["draggable"] as? Boolean) ?: false)
                    putExtra("clickable", (args["clickable"] as? Boolean) ?: true)
                    putExtra("notificationTitle",
                        (args["notificationTitle"] as? String) ?: "Overlay running")
                    putExtra("notificationBody",
                        (args["notificationBody"] as? String) ?: "Tap to return to app")
                    putExtra("focusable", (args["focusable"] as? Boolean) ?: false)
                    putExtra("autoClampOnRotation",
                        (args["autoClampOnRotation"] as? Boolean) ?: true)
                }
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    ctx.startForegroundService(intent)
                } else {
                    ctx.startService(intent)
                }
                result.success(true)
            }

            "stop" -> {
                val intent = Intent(ctx, KumaOverlayService::class.java).apply {
                    action = KumaOverlayService.ACTION_STOP
                }
                ctx.startService(intent)
                result.success(true)
            }

            "resize" -> {
                val args = call.arguments as? Map<*, *> ?: emptyMap<String, Any>()
                KumaOverlayService.activeInstance?.resize(
                    (args["width"] as? Int) ?: -1,
                    (args["height"] as? Int) ?: -1,
                )
                result.success(true)
            }

            "moveTo" -> {
                val args = call.arguments as? Map<*, *> ?: emptyMap<String, Any>()
                KumaOverlayService.activeInstance?.moveTo(
                    (args["x"] as? Int) ?: 0,
                    (args["y"] as? Int) ?: 0,
                )
                result.success(true)
            }

            "isRunning" -> result.success(KumaOverlayService.activeInstance != null)

            "clampToScreen" -> {
                KumaOverlayService.activeInstance?.clampToScreen()
                result.success(true)
            }

            "screenMetrics" -> {
                val active = KumaOverlayService.activeInstance
                if (active != null) {
                    result.success(active.getScreenMetrics())
                } else {
                    // Service 起動前でも metrics は取れる (application context 経由)
                    val metrics = ctx.resources.displayMetrics
                    result.success(mapOf(
                        "widthPx" to metrics.widthPixels,
                        "heightPx" to metrics.heightPixels,
                        "density" to metrics.density,
                        "widthDp" to (metrics.widthPixels / metrics.density).toInt(),
                        "heightDp" to (metrics.heightPixels / metrics.density).toInt(),
                    ))
                }
            }

            "setFocusable" -> {
                val args = call.arguments as? Map<*, *> ?: emptyMap<String, Any>()
                val focusable = (args["focusable"] as? Boolean) ?: false
                KumaOverlayService.activeInstance?.setFocusable(focusable)
                result.success(true)
            }

            "setDraggable" -> {
                val args = call.arguments as? Map<*, *> ?: emptyMap<String, Any>()
                val enabled = (args["enabled"] as? Boolean) ?: false
                KumaOverlayService.activeInstance?.setDraggable(enabled)
                result.success(true)
            }

            "hasNotificationPermission" -> {
                result.success(hasNotificationPermission())
            }

            "requestNotificationPermission" -> {
                if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
                    // API 32 以下では permission 不要、常時付与扱い
                    result.success(true)
                    return
                }
                if (hasNotificationPermission()) {
                    result.success(true)
                    return
                }
                val act = activity
                if (act == null) {
                    result.error(
                        "NO_ACTIVITY",
                        "requestNotificationPermission requires foreground activity",
                        null,
                    )
                    return
                }
                pendingNotificationResult = result
                ActivityCompat.requestPermissions(
                    act,
                    arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                    REQUEST_NOTIFICATION_PERMISSION,
                )
            }

            else -> result.notImplemented()
        }
    }

    private fun hasOverlayPermission(): Boolean {
        val ctx = context ?: return false
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            Settings.canDrawOverlays(ctx)
        } else true
    }

    private fun hasNotificationPermission(): Boolean {
        val ctx = context ?: return false
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return true
        return ContextCompat.checkSelfPermission(
            ctx,
            Manifest.permission.POST_NOTIFICATIONS,
        ) == PackageManager.PERMISSION_GRANTED
    }

    /** Service から「orientation 変わったよ」を Dart 側に通知する */
    fun notifyOrientationChanged(orientation: Int) {
        channel.invokeMethod(
            "onOrientationChanged",
            mapOf("orientation" to orientation),
        )
    }

    /** Service の native drag handler から bubble event を Dart に push */
    fun notifyBubbleEvent(type: String, rawX: Float, rawY: Float) {
        // UI thread でないと MethodChannel が拒否するので post する
        val act = activity
        val runnable = Runnable {
            channel.invokeMethod(
                "onBubbleEvent",
                mapOf(
                    "type" to type,
                    "rawX" to rawX,
                    "rawY" to rawY,
                ),
            )
        }
        if (act != null) {
            act.runOnUiThread(runnable)
        } else {
            android.os.Handler(android.os.Looper.getMainLooper()).post(runnable)
        }
    }
}
