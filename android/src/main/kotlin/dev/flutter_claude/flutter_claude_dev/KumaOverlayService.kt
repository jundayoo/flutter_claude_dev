package dev.flutter_claude.flutter_claude_dev

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.graphics.PixelFormat
import android.os.Build
import android.os.IBinder
import android.view.Gravity
import android.view.WindowManager
import io.flutter.FlutterInjector
import io.flutter.embedding.android.FlutterView
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.dart.DartExecutor

/**
 * オーバーレイ用 Foreground Service。
 * - 別 FlutterEngine を生成して overlay 専用の Dart entrypoint を実行
 * - WindowManager に FlutterView を addView
 * - resize / move / orientation listener / stop を提供
 */
class KumaOverlayService : Service() {

    companion object {
        const val ACTION_START = "dev.flutter_claude.overlay.START"
        const val ACTION_STOP = "dev.flutter_claude.overlay.STOP"
        const val NOTIFICATION_CHANNEL_ID = "flutter_claude_dev_overlay"
        const val NOTIFICATION_ID = 50871
        const val OVERLAY_ENGINE_CACHE_KEY = "flutter_claude_dev.overlay_engine"

        @Volatile
        var activeInstance: KumaOverlayService? = null
            private set
    }

    private var windowManager: WindowManager? = null
    private var flutterView: FlutterView? = null
    private var flutterEngine: FlutterEngine? = null
    private var layoutParams: WindowManager.LayoutParams? = null
    private var autoClampOnRotation = true
    private var dragHandler: OverlayDragHandler? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        ensureNotificationChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_START -> handleStart(intent)
            ACTION_STOP -> {
                stopOverlay()
                stopForeground(STOP_FOREGROUND_REMOVE)
                stopSelf()
                return START_NOT_STICKY
            }
        }
        return START_STICKY
    }

    private fun handleStart(intent: Intent) {
        val title = intent.getStringExtra("notificationTitle") ?: "Overlay running"
        val body = intent.getStringExtra("notificationBody") ?: "Tap to return"
        startForeground(NOTIFICATION_ID, buildNotification(title, body))

        if (flutterView != null) {
            // 既に起動中 → リサイズ・移動のみ受ける (論理 → 物理 pixel 変換あり)
            resize(
                intent.getIntExtra("width", -1),
                intent.getIntExtra("height", -1),
            )
            moveTo(
                intent.getIntExtra("x", -99999),
                intent.getIntExtra("y", -99999),
            )
            return
        }

        val entryPoint = intent.getStringExtra("entryPoint") ?: "overlayMain"
        // v1.8.3: Dart から渡る値は論理 dp として解釈、内部で物理 pixel 化
        // v1.8.4: -2 = MATCH_PARENT (フルスクリーン、Size.infinite から変換)
        val widthDp = intent.getIntExtra("width", 64)
        val heightDp = intent.getIntExtra("height", 64)
        val xDp = intent.getIntExtra("x", 100)
        val yDp = intent.getIntExtra("y", 200)
        val width = if (widthDp == -2) WindowManager.LayoutParams.MATCH_PARENT
                    else dpToPx(widthDp.coerceAtLeast(1))
        val height = if (heightDp == -2) WindowManager.LayoutParams.MATCH_PARENT
                     else dpToPx(heightDp.coerceAtLeast(1))
        val x = dpToPx(xDp)
        val y = dpToPx(yDp)
        val draggable = intent.getBooleanExtra("draggable", false)
        val clickable = intent.getBooleanExtra("clickable", true)
        val focusable = intent.getBooleanExtra("focusable", false)
        autoClampOnRotation = intent.getBooleanExtra("autoClampOnRotation", true)

        // 1) FlutterEngine 生成して指定 entrypoint で起動
        val engine = FlutterEngine(this)

        // 1a) **GeneratedPluginRegistrant を reflection で呼ぶ**
        // (v1.8.6 重要修正)
        // 新規 FlutterEngine には Flutter plugin が自動 attach されない。
        // MainActivity (FlutterActivity) の場合は内部で自動的に
        // GeneratedPluginRegistrant.registerWith(engine) が呼ばれるが、
        // overlay engine ではこれを我々が明示しないと
        // MethodChannel ベースの全 plugin (KumaOverlay 含む) が
        // overlay 側から呼べない (no-op で黙殺)。
        // package 名はアプリのビルド設定で生成されるため、plugin 側からは
        // reflection でしかアクセスできない。
        try {
            val registrantClass = Class.forName(
                "io.flutter.plugins.GeneratedPluginRegistrant"
            )
            val registerMethod = registrantClass.getMethod(
                "registerWith", FlutterEngine::class.java
            )
            registerMethod.invoke(null, engine)
            android.util.Log.i(
                "KumaOverlay",
                "GeneratedPluginRegistrant.registerWith(overlayEngine) OK"
            )
        } catch (e: Exception) {
            android.util.Log.w(
                "KumaOverlay",
                "GeneratedPluginRegistrant unavailable: $e. " +
                    "MethodChannel-based plugins (including KumaOverlay) " +
                    "will be no-op on overlay engine.",
                e
            )
        }

        val bundlePath = FlutterInjector.instance().flutterLoader().findAppBundlePath()
        engine.dartExecutor.executeDartEntrypoint(
            DartExecutor.DartEntrypoint(bundlePath, entryPoint)
        )
        // engine を cache に登録しておくと、デバッガ attach や別 plugin がアクセス可能
        FlutterEngineCache.getInstance().put(OVERLAY_ENGINE_CACHE_KEY, engine)
        flutterEngine = engine

        // 2) FlutterView を作って engine を attach
        val view = FlutterView(this)
        view.attachToFlutterEngine(engine)
        flutterView = view

        // 3) WindowManager に追加
        // focusable=true なら FLAG_NOT_FOCUSABLE を外し、FLAG_ALT_FOCUSABLE_IM
        // を立てる (IME 入力 + テキスト選択 + コピペが可能になる代わりに、
        // 下のアプリへの透過操作はできなくなる。バブル時は false、パネル
        // 展開時に true にするのが典型運用)。
        val flags =
            WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
                WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS or
                (if (!clickable) WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE else 0) or
                (if (focusable) WindowManager.LayoutParams.FLAG_ALT_FOCUSABLE_IM
                 else WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE)
        val type =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O)
                WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
            else @Suppress("DEPRECATION") WindowManager.LayoutParams.TYPE_PHONE
        val params = WindowManager.LayoutParams(width, height, type, flags, PixelFormat.TRANSLUCENT)
        params.gravity = Gravity.TOP or Gravity.START
        params.x = x
        params.y = y
        layoutParams = params

        val wm = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        windowManager = wm
        wm.addView(view, params)

        // (v1.8.8) draggable=true なら native 側で drag + tap + longPress を
        // 全部完結させる。MotionEvent.rawX/Y は OS screen 絶対座標なので、
        // Window 移動と pointer 検出が独立 → フィードバックループが起きない。
        // tap/longPress は Dart 側に `bubbleEvents` Stream で通知。
        if (draggable) {
            setDraggable(true)
        }

        activeInstance = this
    }

    /**
     * (v1.8.9) draggable を動的切替。
     * - true: native drag handler が view の touch を全部吸う (バブル時用)
     * - false: handler を外して Flutter 側に touch event が届く
     *   (パネル展開時、内部の ScrollView や TextField がタップで動くため必須)
     *
     * `KumaOverlayPanel.autoDraggable` (default true) が state 切替時に
     * これを自動呼出するので、典型運用ではユーザーが直接触らなくていい。
     */
    fun setDraggable(enabled: Boolean) {
        val view = flutterView ?: return
        val wm = windowManager ?: return
        val params = layoutParams ?: return
        if (enabled) {
            if (dragHandler != null) return // 既に attached
            val handler = OverlayDragHandler(
                wm = wm,
                params = params,
                view = view,
                densityFactor = resources.displayMetrics.density,
                onClamp = { clampToScreen() },
                notify = { type, dx, dy ->
                    KumaOverlayPlugin.instance?.notifyBubbleEvent(type, dx, dy)
                },
            )
            view.setOnTouchListener(handler)
            dragHandler = handler
        } else {
            view.setOnTouchListener(null)
            dragHandler = null
        }
    }

    /**
     * 論理 dp で受けて物理 pixel に変換、WindowManager に反映。
     * [widthDp] / [heightDp] に **-2** を渡すと `MATCH_PARENT` (= 画面全体)
     * として扱う (Size.infinite → -2 で Dart 側から渡す)。
     * 0 以下 (-1 含む) は「変更しない」のセンチネル。
     */
    fun resize(widthDp: Int, heightDp: Int) {
        val params = layoutParams ?: return
        val wm = windowManager ?: return
        val view = flutterView ?: return
        when {
            widthDp == -2 -> params.width = WindowManager.LayoutParams.MATCH_PARENT
            widthDp > 0 -> params.width = dpToPx(widthDp)
        }
        when {
            heightDp == -2 -> params.height = WindowManager.LayoutParams.MATCH_PARENT
            heightDp > 0 -> params.height = dpToPx(heightDp)
        }
        try {
            wm.updateViewLayout(view, params)
        } catch (_: Exception) {}
    }

    /** 論理 dp で受けて物理 pixel に変換、画面内に clamp して反映。 */
    fun moveTo(xDp: Int, yDp: Int) {
        val params = layoutParams ?: return
        val wm = windowManager ?: return
        val view = flutterView ?: return
        // -99999 はセンチネル: 「変更しない」
        if (xDp != -99999) params.x = dpToPx(xDp)
        if (yDp != -99999) params.y = dpToPx(yDp)
        clampParamsInPlace(params)
        try {
            wm.updateViewLayout(view, params)
        } catch (_: Exception) {}
    }

    /** バブルを画面内に強制 clamp (画面外行きで取り戻せない事故防止)。 */
    fun clampToScreen() {
        val params = layoutParams ?: return
        val wm = windowManager ?: return
        val view = flutterView ?: return
        clampParamsInPlace(params)
        try {
            wm.updateViewLayout(view, params)
        } catch (_: Exception) {}
    }

    /** 物理 pixel での画面サイズと density を取得。 */
    fun getScreenMetrics(): Map<String, Any> {
        val metrics = resources.displayMetrics
        return mapOf(
            "widthPx" to metrics.widthPixels,
            "heightPx" to metrics.heightPixels,
            "density" to metrics.density,
            "widthDp" to (metrics.widthPixels / metrics.density).toInt(),
            "heightDp" to (metrics.heightPixels / metrics.density).toInt(),
        )
    }

    private fun dpToPx(dp: Int): Int =
        (dp * resources.displayMetrics.density).toInt()

    private fun clampParamsInPlace(params: WindowManager.LayoutParams) {
        // MATCH_PARENT (-1) は画面全体なので clamp 不要 (x/y も無視される)
        if (params.width <= 0 || params.height <= 0) return
        val metrics = resources.displayMetrics
        val screenW = metrics.widthPixels
        val screenH = metrics.heightPixels
        val maxX = (screenW - params.width).coerceAtLeast(0)
        val maxY = (screenH - params.height).coerceAtLeast(0)
        params.x = params.x.coerceIn(0, maxX)
        params.y = params.y.coerceIn(0, maxY)
    }

    /**
     * フォーカス可否を動的切替。focusable=true で IME 入力 / テキスト選択 /
     * コピー&ペーストが可能になる。false で下のアプリへ透過操作可能に戻る。
     */
    fun setFocusable(focusable: Boolean) {
        val params = layoutParams ?: return
        val wm = windowManager ?: return
        val view = flutterView ?: return
        if (focusable) {
            params.flags = params.flags and
                WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE.inv()
            params.flags = params.flags or
                WindowManager.LayoutParams.FLAG_ALT_FOCUSABLE_IM
        } else {
            params.flags = params.flags or
                WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE
            params.flags = params.flags and
                WindowManager.LayoutParams.FLAG_ALT_FOCUSABLE_IM.inv()
        }
        try {
            wm.updateViewLayout(view, params)
        } catch (_: Exception) {}
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        // 画面回転を Dart 側に通知 (Plugin 経由で MethodChannel.invokeMethod)
        KumaOverlayPlugin.instance?.notifyOrientationChanged(newConfig.orientation)
        // (v1.8.7) MATCH_PARENT が回転後に自動追従しない問題への対処。
        // FLAG_LAYOUT_NO_LIMITS と組み合わせると WindowManager の sizing が
        // 回転で更新されないケースがあるため、明示的に updateViewLayout を
        // 再投して Window を新しい画面サイズに reflow させる。
        flutterView?.post {
            val params = layoutParams ?: return@post
            val wm = windowManager ?: return@post
            val view = flutterView ?: return@post
            try {
                wm.updateViewLayout(view, params)
            } catch (_: Exception) {}
            if (autoClampOnRotation) clampToScreen()
        }
    }

    private fun stopOverlay() {
        try {
            val view = flutterView
            val wm = windowManager
            if (view != null && wm != null) {
                wm.removeView(view)
            }
        } catch (_: Exception) {}
        try {
            flutterView?.detachFromFlutterEngine()
        } catch (_: Exception) {}
        try {
            flutterEngine?.destroy()
        } catch (_: Exception) {}
        FlutterEngineCache.getInstance().remove(OVERLAY_ENGINE_CACHE_KEY)
        flutterView = null
        flutterEngine = null
        windowManager = null
        layoutParams = null
        if (activeInstance === this) activeInstance = null
    }

    override fun onDestroy() {
        stopOverlay()
        super.onDestroy()
    }

    private fun ensureNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (nm.getNotificationChannel(NOTIFICATION_CHANNEL_ID) != null) return
        nm.createNotificationChannel(
            NotificationChannel(
                NOTIFICATION_CHANNEL_ID,
                "Floating overlay",
                NotificationManager.IMPORTANCE_MIN,
            ).apply {
                description = "Required by Android to keep overlay UI running"
                setShowBadge(false)
            }
        )
    }

    private fun buildNotification(title: String, body: String): Notification {
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, NOTIFICATION_CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        return builder
            .setContentTitle(title)
            .setContentText(body)
            .setSmallIcon(android.R.drawable.ic_menu_view)
            .setOngoing(true)
            .build()
    }
}

/**
 * (v1.8.8) native 側で **drag + tap + longPress を完結**させる handler。
 *
 * `MotionEvent.rawX/rawY` は OS screen 絶対座標で、Window が動いても変動
 * しない (= Flutter で起きてた「view が動くと pointer 座標が逆シフト」の
 * フィードバックループが構造的に発生しない)。
 *
 * tap / longPress 判定:
 * - tap: 移動 < threshold かつ longPress じゃない up → tap event
 * - longPress: 移動 < threshold で longPressDuration 経過 → longPress event
 * - drag: 移動 > threshold で開始 → 各 ACTION_MOVE で Window 更新 + event
 *
 * 各 event は Plugin → Dart の MethodChannel で push (`KumaOverlay.bubbleEvents`)。
 */
private class OverlayDragHandler(
    private val wm: WindowManager,
    private val params: WindowManager.LayoutParams,
    private val view: FlutterView,
    private val densityFactor: Float,
    private val onClamp: () -> Unit,
    private val notify: (type: String, dx: Float, dy: Float) -> Unit,
    private val tapThresholdPx: Float = 16f,
    private val longPressMs: Long = 400L,
) : android.view.View.OnTouchListener {
    private var initialX = 0
    private var initialY = 0
    private var initialTouchX = 0f
    private var initialTouchY = 0f
    private var moved = false
    private var longPressFired = false
    private val handler = android.os.Handler(android.os.Looper.getMainLooper())
    private val longPressRunnable = Runnable {
        if (!moved) {
            longPressFired = true
            notify("longPress", 0f, 0f)
        }
    }

    override fun onTouch(v: android.view.View, e: android.view.MotionEvent): Boolean {
        when (e.action) {
            android.view.MotionEvent.ACTION_DOWN -> {
                initialX = params.x
                initialY = params.y
                initialTouchX = e.rawX
                initialTouchY = e.rawY
                moved = false
                longPressFired = false
                handler.postDelayed(longPressRunnable, longPressMs)
            }
            android.view.MotionEvent.ACTION_MOVE -> {
                val dx = e.rawX - initialTouchX
                val dy = e.rawY - initialTouchY
                if (!moved &&
                    (kotlin.math.abs(dx) + kotlin.math.abs(dy) > tapThresholdPx)) {
                    moved = true
                    handler.removeCallbacks(longPressRunnable)
                    notify("dragStart", e.rawX, e.rawY)
                }
                if (moved) {
                    params.x = initialX + dx.toInt()
                    params.y = initialY + dy.toInt()
                    try {
                        wm.updateViewLayout(view, params)
                    } catch (_: Exception) {}
                    notify("dragMove", e.rawX, e.rawY)
                }
            }
            android.view.MotionEvent.ACTION_UP -> {
                handler.removeCallbacks(longPressRunnable)
                if (moved) {
                    onClamp()
                    notify("dragEnd", e.rawX, e.rawY)
                } else if (!longPressFired) {
                    notify("tap", e.rawX, e.rawY)
                }
            }
            android.view.MotionEvent.ACTION_CANCEL -> {
                handler.removeCallbacks(longPressRunnable)
                if (moved) {
                    onClamp()
                    notify("dragEnd", e.rawX, e.rawY)
                }
            }
        }
        // (v1.8.8) drag 中は Flutter に event を伝えない (Flutter 側 widget の
        // GestureDetector が誤反応すると競合する)。tap/longPress も native で
        // 完結したので Flutter には流さない。
        // ただし Flutter widget の通常の表示と HitTest は影響なし
        // (OnTouchListener は View 全体に被せるが Flutter の TextField 等の
        // フォーカス処理は別ルートで動作する)。
        return true
    }
}
