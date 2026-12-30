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
class FloatingLiveBridge(private val activity: Activity) {
    companion object {
        const val CAPTURE_REQUEST = 4301
        const val OVERLAY_REQUEST = 4302
    }

    private val main = Handler(Looper.getMainLooper())
    private var eventSink: EventChannel.EventSink? = null
    private var pendingCapture: MethodChannel.Result? = null
    private var projection: MediaProjection? = null
    private var recorder: AudioRecord? = null
    private var capturing = false
    private val pendingPcm = ArrayList<Byte>()
    private var track: AudioTrack? = null
    private var volume = 1f

    private var bubble: View? = null
    private var panel: View? = null
    private var closeTarget: View? = null
    private var bubbleParams: WindowManager.LayoutParams? = null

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
            return "No se pudo abrir la captura del sonido. Revisá el permiso de micrófono: Android lo pide para esta captura, pero TK Music no graba el micrófono."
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
    }

    private fun writePlayer(pcm: ByteArray) {
        track?.write(pcm, 0, pcm.size)
    }

    private fun stopPlayer() {
        try { track?.stop() } catch (_: Exception) {}
        track?.release()
        track = null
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

    private fun emit(type: String, payload: Map<String, Any?> = emptyMap()) {
        main.post {
            eventSink?.success(payload + ("type" to type))
        }
    }

    private fun showOverlay(call: MethodCall) {
        if (overlayPermission() != "granted") return
        val transmitting = call.argument<Boolean>("transmitting") ?: false
        val panelOpen = call.argument<Boolean>("panelOpen") ?: false
        val count = call.argument<Number>("receivingCount")?.toInt() ?: 0
        main.post {
            ensureBubble(transmitting, count)
            if (panelOpen) showPanel(call) else hidePanel()
        }
    }

    private fun ensureBubble(transmitting: Boolean, count: Int) {
        val wm = activity.getSystemService(Context.WINDOW_SERVICE) as WindowManager
        if (bubble == null) {
            val size = (72 * activity.resources.displayMetrics.density).toInt()
            val view = TextView(activity).apply {
                text = "♪"
                textSize = 26f
                setTextColor(Color.WHITE)
                gravity = Gravity.CENTER
                background = GradientDrawable().apply {
                    shape = GradientDrawable.OVAL
                    setColor(Color.parseColor("#2F7FFF"))
                }
            }
            val params = WindowManager.LayoutParams(
                size, size,
                overlayType(),
                WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE,
                PixelFormat.TRANSLUCENT,
            )
            params.gravity = Gravity.TOP or Gravity.START
            params.x = activity.resources.displayMetrics.widthPixels - size - 24
            params.y = activity.resources.displayMetrics.heightPixels / 3
            var downX = 0f
            var downY = 0f
            var startX = 0
            var startY = 0
            var moved = false
            view.setOnTouchListener { _, event ->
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
                            emit("tap")
                        } else if (nearClose(params)) {
                            emit("dismiss")
                        }
                        true
                    }
                    else -> false
                }
            }
            wm.addView(view, params)
            bubble = view
            bubbleParams = params
        }
        (bubble as? TextView)?.text = if (transmitting && count > 0) "$count" else "♪"
    }

    private fun showPanel(call: MethodCall) {
        hidePanel()
        val wm = activity.getSystemService(Context.WINDOW_SERVICE) as WindowManager
        val transmitting = call.argument<Boolean>("transmitting") ?: false
        val count = call.argument<Number>("receivingCount")?.toInt() ?: 0
        val source = call.argument<String>("sourceLabel") ?: "Sonido del teléfono"
        val status = call.argument<String>("status") ?: ""
        @Suppress("UNCHECKED_CAST")
        val devices = call.argument<List<Map<String, Any?>>>("devices") ?: emptyList()
        val column = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(28, 24, 28, 24)
            setBackgroundColor(Color.parseColor("#121A2C"))
        }
        column.addView(TextView(activity).apply {
            text = "Transmitir sonido"
            setTextColor(Color.WHITE)
            textSize = 18f
        })
        column.addView(TextView(activity).apply {
            text = source
            setTextColor(Color.parseColor("#B4BED2"))
            textSize = 13f
        })
        for (device in devices) {
            val id = device["id"] as? String ?: continue
            val name = device["name"] as? String ?: id
            val enabled = device["enabled"] as? Boolean ?: true
            val live = device["supportsLive"] as? Boolean ?: false
            val volumeValue = (device["volume"] as? Number)?.toInt() ?: 80
            val row = LinearLayout(activity).apply {
                orientation = LinearLayout.VERTICAL
                setPadding(0, 16, 0, 8)
            }
            row.addView(TextView(activity).apply {
                text = name
                setTextColor(Color.WHITE)
                textSize = 15f
            })
            row.addView(TextView(activity).apply {
                text = when {
                    !live -> "Actualizá TK Music en ese equipo"
                    enabled -> "Conectado"
                    else -> "Conectado · apagado para esta transmisión"
                }
                setTextColor(Color.parseColor("#A0AABE"))
                textSize = 12f
            })
            row.addView(Switch(activity).apply {
                isChecked = enabled && live
                isEnabled = live
                setOnCheckedChangeListener { _, checked ->
                    emit("toggle", mapOf("id" to id, "enabled" to checked))
                }
            })
            row.addView(SeekBar(activity).apply {
                max = 100
                progress = volumeValue
                isEnabled = enabled && live
                setOnSeekBarChangeListener(object : SeekBar.OnSeekBarChangeListener {
                    override fun onProgressChanged(seekBar: SeekBar?, progress: Int, fromUser: Boolean) {
                        if (fromUser) emit("volume", mapOf("id" to id, "volume" to progress))
                    }
                    override fun onStartTrackingTouch(seekBar: SeekBar?) {}
                    override fun onStopTrackingTouch(seekBar: SeekBar?) {}
                })
            })
            column.addView(row)
        }
        if (status.isNotEmpty()) {
            column.addView(TextView(activity).apply {
                text = status
                setTextColor(Color.parseColor("#FFC478"))
                textSize = 12f
            })
        }
        column.addView(TextView(activity).apply {
            text = if (transmitting) "Detener" else "Transmitir a $count dispositivos"
            setTextColor(Color.WHITE)
            textSize = 16f
            gravity = Gravity.CENTER
            setPadding(0, 22, 0, 22)
            setBackgroundColor(if (transmitting) Color.parseColor("#DC4048") else Color.parseColor("#2FA0FF"))
            setOnClickListener { emit("transmit") }
        })
        column.addView(TextView(activity).apply {
            text = "Cerrar"
            setTextColor(Color.parseColor("#B4BED2"))
            gravity = Gravity.CENTER
            setPadding(0, 16, 0, 0)
            setOnClickListener { emit("closePanel") }
        })
        val width = (activity.resources.displayMetrics.widthPixels * 0.86f).toInt()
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
        val wm = activity.getSystemService(Context.WINDOW_SERVICE) as WindowManager
        val size = (64 * activity.resources.displayMetrics.density).toInt()
        val view = TextView(activity).apply {
            text = "✕"
            textSize = 24f
            setTextColor(Color.WHITE)
            gravity = Gravity.CENTER
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(Color.parseColor("#E23B3B"))
            }
        }
        val params = WindowManager.LayoutParams(
            size, size, overlayType(),
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE,
            PixelFormat.TRANSLUCENT,
        )
        params.gravity = Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL
        params.y = 48
        wm.addView(view, params)
        closeTarget = view
    }

    private fun hideCloseTarget() {
        val view = closeTarget ?: return
        val wm = activity.getSystemService(Context.WINDOW_SERVICE) as WindowManager
        try { wm.removeView(view) } catch (_: Exception) {}
        closeTarget = null
    }

    private fun nearClose(params: WindowManager.LayoutParams): Boolean {
        val height = activity.resources.displayMetrics.heightPixels
        return params.y > height - 220
    }

    private fun hidePanel() {
        val view = panel ?: return
        val wm = activity.getSystemService(Context.WINDOW_SERVICE) as WindowManager
        try { wm.removeView(view) } catch (_: Exception) {}
        panel = null
    }

    private fun hideOverlay() {
        hidePanel()
        hideCloseTarget()
        val view = bubble ?: return
        val wm = activity.getSystemService(Context.WINDOW_SERVICE) as WindowManager
        try { wm.removeView(view) } catch (_: Exception) {}
        bubble = null
    }

    private fun overlayType(): Int {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
        } else {
            @Suppress("DEPRECATION")
            WindowManager.LayoutParams.TYPE_PHONE
        }
    }

    fun shutdown() {
        stopCapture()
        stopPlayer()
        hideOverlay()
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
