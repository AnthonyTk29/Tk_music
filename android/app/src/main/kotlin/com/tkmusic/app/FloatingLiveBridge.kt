package com.tkmusic.app

import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.drawable.GradientDrawable
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioPlaybackCaptureConfiguration
import android.media.AudioRecord
import android.media.AudioTrack
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.Process
import android.provider.Settings
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.WindowManager
import android.widget.LinearLayout
import android.widget.SeekBar
import android.widget.Switch
import android.widget.TextView
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlin.concurrent.thread
import kotlin.math.abs

/// Burbuja, captura de lo que suena (nunca el micrófono) y reproducción
/// del audio en vivo. Canal tk_music/floating_live.
class FloatingLiveBridge(private val activity: Activity) : OverlayActionSink {
    companion object {
        const val CAPTURE_REQUEST = 4301
        const val OVERLAY_REQUEST = 4302
    }

    private val main = Handler(Looper.getMainLooper())
    private val bubblePrefs = "tk_music_bubble"
    private val bubbleXKey = "x"
    private val bubbleYKey = "y"
    private var eventSink: EventChannel.EventSink? = null
    private var pendingCapture: MethodChannel.Result? = null
    private var projection: MediaProjection? = null
    private var recorder: AudioRecord? = null
    private var capturing = false
    private val pendingPcm = ArrayList<Byte>()
    private var track: AudioTrack? = null
    private var framesWritten = 0L
    private var volume = 1f

    private var bubble: View?
        get() = BubbleOverlayStore.bubble
        set(value) { BubbleOverlayStore.bubble = value }
    private var lastNotice: String? = null
    private var panel: View?
        get() = BubbleOverlayStore.panel
        set(value) { BubbleOverlayStore.panel = value }
    private var closeTarget: View?
        get() = BubbleOverlayStore.closeTarget
        set(value) { BubbleOverlayStore.closeTarget = value }
    private var bubbleParams: WindowManager.LayoutParams?
        get() = BubbleOverlayStore.bubbleParams
        set(value) { BubbleOverlayStore.bubbleParams = value }

    private val attachToken: Int

    init {
        val app = activity.applicationContext
        BubbleOverlayStore.openApp = {
            val intent = Intent(app, MainActivity::class.java)
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            app.startActivity(intent)
        }
        BubbleOverlayStore.hideAndDisable = {
            BubbleOverlayStore.hideAll(app)
            BubbleForegroundService.stop(app)
            app.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
                .edit()
                .putBoolean("flutter.settings.floatingMode", false)
                .apply()
        }
        BubbleOverlayStore.onHideRequested = {
            BubbleOverlayStore.dispatcher.dispatch("hide")
        }
        attachToken = BubbleOverlayStore.dispatcher.attach(this)
    }

    fun setEventSink(sink: EventChannel.EventSink?) {
        eventSink = sink
    }

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "captureStart" -> startCapture(result)
            "capturePoll" -> {
                val chunk: ByteArray
                synchronized(pendingPcm) {
                    chunk = pendingPcm.toByteArray()
                    pendingPcm.clear()
                }
                result.success(chunk)
            }
            "captureStop" -> {
                stopCapture()
                result.success(null)
            }
            "playStart" -> {
                val rate = call.argument<Number>("sampleRate")?.toInt() ?: 48000
                val channels = call.argument<Number>("channels")?.toInt() ?: 2
                startPlayer(rate, channels)
                result.success(null)
            }
            "playWrite" -> {
                val pcm = call.argument<ByteArray>("pcm")
                if (pcm != null) writePlayer(pcm)
                result.success(null)
            }
            "playVolume" -> {
                volume = (call.argument<Number>("volume")?.toFloat() ?: 1f).coerceIn(0f, 1f)
                track?.setVolume(volume)
                result.success(null)
            }
            "playStop" -> {
                stopPlayer()
                result.success(null)
            }
            "playTiming" -> result.success(playTiming())
            "overlayPermission" -> result.success(overlayPermission())
            "overlayRequest" -> {
                requestOverlay()
                result.success(null)
            }
            "overlayShow" -> {
                showOverlay(call)
                result.success(null)
            }
            "overlayHide" -> {
                hideOverlay()
                BubbleForegroundService.stop(activity)
                result.success(null)
            }
            "overlayKeepAlive" -> {
                requestNotificationPermission()
                BubbleForegroundService.start(activity)
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    fun onCaptureResult(resultCode: Int, data: Intent?) {
        val pending = pendingCapture
        pendingCapture = null
        if (pending == null) return
        if (resultCode != Activity.RESULT_OK || data == null) {
            pending.error("denied", "Hace falta aceptar compartir la pantalla para capturar el sonido. No se usa el micrófono.", null)
            return
        }
        // Android 14: primero el consentimiento, después el servicio en
        // primer plano, y recién ahí getMediaProjection.
        LiveCaptureService.start(activity)
        main.postDelayed({
            try {
                val manager = activity.getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
                val mediaProjection = manager.getMediaProjection(resultCode, data)
                if (mediaProjection == null) {
                    pending.error("capture_failed", "Android no entregó la captura de pantalla.", null)
                    return@postDelayed
                }
                projection = mediaProjection
                val started = beginRecorder(mediaProjection)
                if (started != null) {
                    pending.error("capture_failed", started, null)
                } else {
                    pending.success(mapOf("sampleRate" to 48000, "channels" to 2))
                }
            } catch (e: Exception) {
                pending.error("capture_failed", e.message ?: "No se pudo capturar el sonido.", null)
            }
        }, 250)
    }

    private fun startCapture(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            result.error(
                "unavailable",
                "Capturar el sonido del teléfono necesita Android 10 o superior. En este equipo no está disponible.",
                null,
            )
            return
        }
        if (pendingCapture != null) {
            result.error("busy", "Ya hay un pedido de captura en curso.", null)
            return
        }
        if (activity.checkSelfPermission(android.Manifest.permission.RECORD_AUDIO) !=
            android.content.pm.PackageManager.PERMISSION_GRANTED
        ) {
            activity.requestPermissions(arrayOf(android.Manifest.permission.RECORD_AUDIO), 4303)
        }
        pendingCapture = result
        val manager = activity.getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
        activity.startActivityForResult(manager.createScreenCaptureIntent(), CAPTURE_REQUEST)
    }

    private fun beginRecorder(mediaProjection: MediaProjection): String? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            return "Capturar el sonido del teléfono necesita Android 10 o superior."
        }
        val capture = AudioPlaybackCaptureConfiguration.Builder(mediaProjection)
            .addMatchingUsage(AudioAttributes.USAGE_MEDIA)
            .addMatchingUsage(AudioAttributes.USAGE_GAME)
            .addMatchingUsage(AudioAttributes.USAGE_UNKNOWN)
            .excludeUid(Process.myUid())
            .build()
        val format = AudioFormat.Builder()
            .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
            .setSampleRate(48000)
            .setChannelMask(AudioFormat.CHANNEL_IN_STEREO)
            .build()
        val min = AudioRecord.getMinBufferSize(48000, AudioFormat.CHANNEL_IN_STEREO, AudioFormat.ENCODING_PCM_16BIT)
        val record = AudioRecord.Builder()
            .setAudioFormat(format)
            .setBufferSizeInBytes(min * 2)
            .setAudioPlaybackCaptureConfig(capture)
            .build()
        if (record.state != AudioRecord.STATE_INITIALIZED) {
            record.release()
            return "No se pudo abrir la captura del sonido. Revisa el permiso de micrófono: Android lo pide para esta captura, pero TK Music no graba el micrófono."
        }
        recorder = record
        capturing = true
        record.startRecording()
        thread {
            val buffer = ByteArray(48000 * 2 * 2 * 20 / 1000)
            while (capturing) {
                val read = record.read(buffer, 0, buffer.size)
                if (read > 0) {
                    synchronized(pendingPcm) {
                        for (i in 0 until read) pendingPcm.add(buffer[i])
                        // No acumular más de ~200 ms.
                        val max = 48000 * 4 / 5
                        if (pendingPcm.size > max) {
                            pendingPcm.subList(0, pendingPcm.size - max).clear()
                        }
                    }
                }
            }
        }
        return null
    }

    private fun stopCapture() {
        capturing = false
        try { recorder?.stop() } catch (_: Exception) {}
        recorder?.release()
        recorder = null
        projection?.stop()
        projection = null
        LiveCaptureService.stop(activity)
        synchronized(pendingPcm) { pendingPcm.clear() }
    }

    private fun startPlayer(rate: Int, channels: Int) {
        stopPlayer()
        val mask = if (channels == 1) AudioFormat.CHANNEL_OUT_MONO else AudioFormat.CHANNEL_OUT_STEREO
        val min = AudioTrack.getMinBufferSize(rate, mask, AudioFormat.ENCODING_PCM_16BIT)
        track = AudioTrack.Builder()
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                    .build(),
            )
            .setAudioFormat(
                AudioFormat.Builder()
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .setSampleRate(rate)
                    .setChannelMask(mask)
                    .build(),
            )
            .setBufferSizeInBytes(min.coerceAtLeast(rate * channels * 2 / 10))
            .setTransferMode(AudioTrack.MODE_STREAM)
            .build()
        track?.setVolume(volume)
        track?.play()
        framesWritten = 0
    }

    private fun writePlayer(pcm: ByteArray) {
        val current = track ?: return
        current.write(pcm, 0, pcm.size)
        val channels = if (current.channelCount <= 0) 1 else current.channelCount
        framesWritten += (pcm.size / (2 * channels)).toLong()
    }

    /// Latencia y posición reales del parlante. Si AudioTrack todavía no
    /// tiene marca de tiempo, no se inventa un número.
    private fun playTiming(): Map<String, Any?>? {
        val current = track ?: return null
        val stamp = android.media.AudioTimestamp()
        val confident = current.getTimestamp(stamp)
        val presented = if (confident) {
            stamp.framePosition
        } else {
            current.playbackHeadPosition.toLong()
        }
        if (presented <= 0L && framesWritten <= 0L) return null
        val rate = current.sampleRate
        if (rate <= 0) return null
        val buffered = (framesWritten - presented).coerceAtLeast(0L)
        val monoNs = System.nanoTime()
        return mapOf(
            "outputLatencyMs" to (buffered * 1000 / rate).toInt(),
            "presentedFrames" to presented,
            "sampleRate" to rate,
            "confident" to confident,
            "stampNs" to if (confident) stamp.nanoTime else monoNs,
            "monoNs" to monoNs,
            "wallMs" to System.currentTimeMillis(),
        )
    }

    private fun stopPlayer() {
        try { track?.stop() } catch (_: Exception) {}
        track?.release()
        track = null
        framesWritten = 0
    }

    private fun overlayPermission(): String {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return "granted"
        return if (Settings.canDrawOverlays(activity)) "granted" else "denied"
    }

    private fun requestOverlay() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return
        val intent = Intent(
            Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
            Uri.parse("package:${activity.packageName}"),
        )
        activity.startActivityForResult(intent, OVERLAY_REQUEST)
    }

    override fun emit(type: String, payload: Map<String, Any?>) {
        main.post {
            if (!BubbleOverlayStore.dispatcher.isActive(this, attachToken)) return@post
            val sink = eventSink
            if (sink != null) {
                sink.success(payload + ("type" to type))
                // Con YouTube delante, Flutter recibe el toque pero la
                // actividad sigue atrás. Conectar dispositivos la trae.
                if (type == "connect") BubbleOverlayStore.openApp?.invoke()
                return@post
            }
            // El bridge está activo pero Flutter todavía no escucha.
            when (type) {
                "tap", "connect" -> BubbleOverlayStore.openApp?.invoke()
                "dismiss", "hide" -> BubbleOverlayStore.hideAndDisable?.invoke()
            }
        }
    }

    private fun requestNotificationPermission() {
        if (Build.VERSION.SDK_INT < 33) return
        if (activity.checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) !=
            android.content.pm.PackageManager.PERMISSION_GRANTED
        ) {
            activity.requestPermissions(arrayOf(android.Manifest.permission.POST_NOTIFICATIONS), 4304)
        }
    }

    private fun showOverlay(call: MethodCall) {
        if (overlayPermission() != "granted") return
        BubbleForegroundService.start(activity)
        val transmitting = call.argument<Boolean>("transmitting") ?: false
        val panelOpen = call.argument<Boolean>("panelOpen") ?: false
        val count = call.argument<Number>("receivingCount")?.toInt() ?: 0
        val listening = call.argument<Boolean>("listening") ?: false
        val listenText = call.argument<String>("listenText") ?: ""
        val notice = if (listenText.isNotEmpty()) {
            listenText
        } else {
            "La burbuja está visible. Toca para abrir la app."
        }
        if (notice != lastNotice) {
            lastNotice = notice
            BubbleForegroundService.updateText(activity, notice)
        }
        main.post {
            ensureBubble(transmitting, count, listening)
            if (panelOpen) showPanel(call) else hidePanel()
        }
    }

    private fun ensureBubble(transmitting: Boolean, count: Int, listening: Boolean = false) {
        val host = activity.applicationContext
        val wm = host.getSystemService(Context.WINDOW_SERVICE) as WindowManager
        if (bubble == null) {
            // Más grande que el círculo: el anillo orbital queda alrededor.
            val size = bubbleSizePx(host)
            val view = OrbitalBubbleView(host)
            val params = WindowManager.LayoutParams(
                size, size,
                overlayType(),
                WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE,
                PixelFormat.TRANSLUCENT,
            )
            params.gravity = Gravity.TOP or Gravity.START
            restoreBubblePosition(host, params, size)
            wm.addView(view, params)
            bubble = view
            bubbleParams = params
        } else {
            resizeBubble(host, wm)
        }
        // La vista puede haber sobrevivido a la Activity anterior. El toque
        // se vuelve a enlazar al despachador, sin crear otra burbuja.
        bubble?.let { bindBubbleTouches(it, wm) }
        (bubble as? OrbitalBubbleView)?.bind(transmitting, count, listening)
    }

    private fun bindBubbleTouches(view: View, wm: WindowManager) {
        var downX = 0f
        var downY = 0f
        var startX = 0
        var startY = 0
        var moved = false
        view.setOnTouchListener { _, event ->
            val params = bubbleParams ?: return@setOnTouchListener false
            when (event.action) {
                MotionEvent.ACTION_DOWN -> {
                    downX = event.rawX
                    downY = event.rawY
                    startX = params.x
                    startY = params.y
                    moved = false
                    true
                }
                MotionEvent.ACTION_MOVE -> {
                    val dx = (event.rawX - downX).toInt()
                    val dy = (event.rawY - downY).toInt()
                    if (abs(dx) + abs(dy) > 12) moved = true
                    params.x = startX + dx
                    params.y = startY + dy
                    wm.updateViewLayout(view, params)
                    if (moved) showCloseTarget()
                    true
                }
                MotionEvent.ACTION_UP -> {
                    hideCloseTarget()
                    if (!moved) {
                        BubbleOverlayStore.dispatcher.dispatch("tap")
                    } else if (nearClose(params)) {
                        BubbleOverlayStore.dispatcher.dispatch("dismiss")
                    } else {
                        snapAndRemember(view, wm, params)
                    }
                    true
                }
                else -> false
            }
        }
    }

    private fun showPanel(call: MethodCall) {
        hidePanel()
        val host = activity.applicationContext
        val wm = host.getSystemService(Context.WINDOW_SERVICE) as WindowManager
        val transmitting = call.argument<Boolean>("transmitting") ?: false
        val count = call.argument<Number>("receivingCount")?.toInt() ?: 0
        val source = call.argument<String>("sourceLabel") ?: "Sonido del teléfono"
        val status = call.argument<String>("status") ?: ""
        val canTransmit = call.argument<Boolean>("canTransmit") ?: false
        val showConnect = call.argument<Boolean>("showConnect") ?: false
        val transportLabel = call.argument<String>("transportLabel") ?: ""
        val receivingFrom = call.argument<String>("receivingFrom")
        val receiveLevel = call.argument<Number>("receiveLevel")?.toInt() ?: 0
        @Suppress("UNCHECKED_CAST")
        val devices = call.argument<List<Map<String, Any?>>>("devices") ?: emptyList()
        val column = LivePanelView(
            host,
            onToggle = { id, enabled ->
                BubbleOverlayStore.dispatcher.dispatch("toggle", mapOf("id" to id, "enabled" to enabled))
            },
            onVolume = { id, volume ->
                BubbleOverlayStore.dispatcher.dispatch("volume", mapOf("id" to id, "volume" to volume))
            },
            onTransmit = { BubbleOverlayStore.dispatcher.dispatch("transmit") },
            onClose = { BubbleOverlayStore.dispatcher.dispatch("closePanel") },
            onConnect = { BubbleOverlayStore.dispatcher.dispatch("connect") },
            onDelay = { id, delay ->
                BubbleOverlayStore.dispatcher.dispatch("delay", mapOf("id" to id, "delayMs" to delay))
            },
            onAutoSync = { enabled ->
                BubbleOverlayStore.dispatcher.dispatch("autosync", mapOf("enabled" to enabled))
            },
            onResync = { BubbleOverlayStore.dispatcher.dispatch("resync") },
            onChannels = { id, channels ->
                BubbleOverlayStore.dispatcher.dispatch(
                    "channels",
                    mapOf("id" to id, "channels" to channels),
                )
            },
        )
        val showSync = call.argument<Boolean>("showSync") ?: false
        val autoSync = call.argument<Boolean>("autoSync") ?: true
        val listenText = call.argument<String>("listenText")
        column.bind(
            transmitting, count, source, status, devices, canTransmit, showConnect,
            transportLabel, listenText ?: receivingFrom, receiveLevel, showSync, autoSync,
        )
        val width = (host.resources.displayMetrics.widthPixels * 0.86f).toInt()
        val params = WindowManager.LayoutParams(
            width,
            WindowManager.LayoutParams.WRAP_CONTENT,
            overlayType(),
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE,
            PixelFormat.TRANSLUCENT,
        )
        params.gravity = Gravity.CENTER
        wm.addView(column, params)
        panel = column
    }

    private fun showCloseTarget() {
        if (closeTarget != null) return
        val host = activity.applicationContext
        val wm = host.getSystemService(Context.WINDOW_SERVICE) as WindowManager
        val view = CloseBubbleTargetView(host)
        val params = WindowManager.LayoutParams(
            WindowManager.LayoutParams.WRAP_CONTENT,
            WindowManager.LayoutParams.WRAP_CONTENT,
            overlayType(),
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE,
            PixelFormat.TRANSLUCENT,
        )
        params.gravity = Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL
        params.y = 36
        wm.addView(view, params)
        closeTarget = view
    }

    private fun hideCloseTarget() {
        val view = closeTarget ?: return
        val wm = activity.applicationContext.getSystemService(Context.WINDOW_SERVICE) as WindowManager
        try { wm.removeView(view) } catch (_: Exception) {}
        closeTarget = null
    }

    private fun nearClose(params: WindowManager.LayoutParams): Boolean {
        val height = activity.applicationContext.resources.displayMetrics.heightPixels
        return params.y > height - 220
    }

    private fun hidePanel() {
        val view = panel ?: return
        val wm = activity.applicationContext.getSystemService(Context.WINDOW_SERVICE) as WindowManager
        try { wm.removeView(view) } catch (_: Exception) {}
        panel = null
    }

    private fun hideOverlay() {
        hidePanel()
        hideCloseTarget()
        val view = bubble ?: return
        (view as? OrbitalBubbleView)?.release()
        val wm = activity.applicationContext.getSystemService(Context.WINDOW_SERVICE) as WindowManager
        try { wm.removeView(view) } catch (_: Exception) {}
        bubble = null
    }

    private fun bubbleSizePx(context: Context): Int {
        return (OrbitalBubbleView.SIZE_DP * context.resources.displayMetrics.density).toInt()
    }

    private fun restoreBubblePosition(
        context: Context,
        params: WindowManager.LayoutParams,
        size: Int,
    ) {
        val metrics = context.resources.displayMetrics
        val prefs = context.getSharedPreferences(bubblePrefs, Context.MODE_PRIVATE)
        val fallbackX = metrics.widthPixels - size - (24 * metrics.density).toInt()
        val fallbackY = metrics.heightPixels / 3
        params.x = BubblePlacement.clamp(
            prefs.getInt(bubbleXKey, fallbackX),
            size,
            metrics.widthPixels,
        )
        params.y = BubblePlacement.clamp(
            prefs.getInt(bubbleYKey, fallbackY),
            size,
            metrics.heightPixels,
        )
    }

    /// Tras girar la pantalla, la burbuja vuelve a entrar en el tamaño nuevo.
    fun fitBubbleOnScreen() {
        val view = bubble ?: return
        val params = bubbleParams ?: return
        val host = activity.applicationContext
        val wm = host.getSystemService(Context.WINDOW_SERVICE) as WindowManager
        val size = bubbleSizePx(host)
        val metrics = host.resources.displayMetrics
        params.width = size
        params.height = size
        params.x = BubblePlacement.clamp(params.x, size, metrics.widthPixels)
        params.y = BubblePlacement.clamp(params.y, size, metrics.heightPixels)
        try {
            wm.updateViewLayout(view, params)
        } catch (_: Exception) {
        }
    }

    private fun resizeBubble(context: Context, wm: WindowManager) {
        val view = bubble ?: return
        val params = bubbleParams ?: return
        val size = bubbleSizePx(context)
        if (params.width == size && params.height == size) return
        params.width = size
        params.height = size
        val metrics = context.resources.displayMetrics
        params.x = BubblePlacement.clamp(params.x, size, metrics.widthPixels)
        params.y = BubblePlacement.clamp(params.y, size, metrics.heightPixels)
        wm.updateViewLayout(view, params)
    }

    private fun snapAndRemember(
        view: View,
        wm: WindowManager,
        params: WindowManager.LayoutParams,
    ) {
        val context = view.context
        val metrics = context.resources.displayMetrics
        params.x = BubblePlacement.snapX(params.x, params.width, metrics.widthPixels)
        params.y = BubblePlacement.clamp(params.y, params.height, metrics.heightPixels)
        wm.updateViewLayout(view, params)
        context.getSharedPreferences(bubblePrefs, Context.MODE_PRIVATE)
            .edit()
            .putInt(bubbleXKey, params.x)
            .putInt(bubbleYKey, params.y)
            .apply()
    }

    private fun overlayType(): Int {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
        } else {
            @Suppress("DEPRECATION")
            WindowManager.LayoutParams.TYPE_PHONE
        }
    }

    /// La actividad se destruye, por ejemplo al quitar la app de recientes.
    /// Se corta la captura y la sesión, que no se pueden conservar sin
    /// Flutter, y la burbuja queda en reposo. Un toque reabre TK Music.
    fun detachFromActivity() {
        stopCapture()
        stopPlayer()
        eventSink = null
        val wasActive = BubbleOverlayStore.dispatcher.detach(this, attachToken)
        if (!wasActive) return
        if (bubble != null) {
            (bubble as? OrbitalBubbleView)?.bind(false, 0)
            hidePanel()
        }
    }

    fun shutdown() {
        stopCapture()
        stopPlayer()
        hideOverlay()
        BubbleForegroundService.stop(activity.applicationContext)
    }
}

/// Mantiene la captura viva con la app en segundo plano. Tipo
/// mediaProjection, como pide Android.
class LiveCaptureService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val channelId = "tk_music_live"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val manager = getSystemService(NotificationManager::class.java)
            manager.createNotificationChannel(
                NotificationChannel(channelId, "Sonido en vivo", NotificationManager.IMPORTANCE_LOW),
            )
        }
        val notification = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, channelId)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
            .setContentTitle("TK Music")
            .setContentText("Transmitiendo el sonido del teléfono")
            .setSmallIcon(android.R.drawable.ic_media_play)
            .build()
        if (Build.VERSION.SDK_INT >= 29) {
            startForeground(4301, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION)
        } else {
            startForeground(4301, notification)
        }
        return START_STICKY
    }

    companion object {
        fun start(context: Context) {
            val intent = Intent(context, LiveCaptureService::class.java)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, LiveCaptureService::class.java))
        }
    }
}
