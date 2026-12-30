package com.tkmusic.app

import android.animation.ValueAnimator
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.DashPathEffect
import android.graphics.Paint
import android.graphics.RectF
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import android.view.View
import android.view.animation.LinearInterpolator
import kotlin.math.cos
import kotlin.math.min
import kotlin.math.sin

/// Burbuja con el anillo orbital del diseño aprobado.
///
/// El anillo gira solo mientras se transmite. En reposo queda quieto y sin
/// anillo. Si la pantalla se apaga, o Android tiene las animaciones
/// desactivadas, el anillo se dibuja quieto y no hay animador corriendo.
class OrbitalBubbleView(context: Context) : View(context) {
    private val fill = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.parseColor("#2F7FFF")
        style = Paint.Style.FILL
    }
    private val ring = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.parseColor("#3FD3FF")
        style = Paint.Style.STROKE
        strokeWidth = dp(2.5f)
        pathEffect = DashPathEffect(floatArrayOf(dp(7f), dp(5f)), 0f)
    }
    private val dot = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.parseColor("#7EE7FF")
        style = Paint.Style.FILL
    }
    private val badge = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.WHITE
        style = Paint.Style.FILL
    }
    private val badgeText = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.parseColor("#1046D6")
        textAlign = Paint.Align.CENTER
        textSize = dp(12f)
        isFakeBoldText = true
    }
    private val icon = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.WHITE
        style = Paint.Style.STROKE
        strokeWidth = dp(2.5f)
        strokeCap = Paint.Cap.ROUND
    }

    private var transmitting = false
    private var deviceCount = 0
    private var angle = 0f
    private var animator: ValueAnimator? = null
    private var screenOn = true
    private var receiverRegistered = false

    private val screenReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            screenOn = intent?.action != Intent.ACTION_SCREEN_OFF
            syncAnimation()
        }
    }

    fun bind(transmitting: Boolean, deviceCount: Int) {
        this.transmitting = transmitting
        this.deviceCount = deviceCount
        syncAnimation()
        invalidate()
    }

    /// Corta el animador y suelta el receptor de pantalla. Se llama al
    /// ocultar la burbuja.
    fun release() {
        stopAnimator()
        unregisterScreen()
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        screenOn = isScreenInteractive()
        registerScreen()
        syncAnimation()
    }

    override fun onDetachedFromWindow() {
        release()
        super.onDetachedFromWindow()
    }

    override fun onDraw(canvas: Canvas) {
        val cx = width / 2f
        val cy = height / 2f
        val radius = min(width, height) / 2f
        val bubbleRadius = radius - dp(14f)

        if (transmitting) {
            canvas.drawCircle(cx, cy, radius - dp(4f), ring)
            // Tres puntos sobre el anillo, como en el boceto.
            for (i in 0 until 3) {
                val radians = Math.toRadians((angle + i * 120f).toDouble())
                val orbit = radius - dp(4f)
                canvas.drawCircle(
                    cx + (cos(radians) * orbit).toFloat(),
                    cy + (sin(radians) * orbit).toFloat(),
                    dp(3.5f),
                    dot,
                )
            }
        }

        canvas.drawCircle(cx, cy, bubbleRadius, fill)
        drawHeadphones(canvas, cx, cy, bubbleRadius)

        if (transmitting && deviceCount > 0) {
            val bx = cx + bubbleRadius * 0.72f
            val by = cy - bubbleRadius * 0.72f
            canvas.drawCircle(bx, by, dp(9f), badge)
            val label = if (deviceCount > 9) "9+" else deviceCount.toString()
            canvas.drawText(label, bx, by + dp(4f), badgeText)
        }
    }

    private fun drawHeadphones(canvas: Canvas, cx: Float, cy: Float, bubbleRadius: Float) {
        val box = RectF(
            cx - bubbleRadius * 0.46f,
            cy - bubbleRadius * 0.42f,
            cx + bubbleRadius * 0.46f,
            cy + bubbleRadius * 0.18f,
        )
        canvas.drawArc(box, 200f, 140f, false, icon)
        val cup = Paint(icon).apply { style = Paint.Style.FILL }
        val cupW = bubbleRadius * 0.16f
        val cupH = bubbleRadius * 0.34f
        canvas.drawRoundRect(
            box.left - cupW * 0.2f,
            cy - cupH * 0.15f,
            box.left + cupW,
            cy + cupH,
            cupW * 0.4f,
            cupW * 0.4f,
            cup,
        )
        canvas.drawRoundRect(
            box.right - cupW,
            cy - cupH * 0.15f,
            box.right + cupW * 0.2f,
            cy + cupH,
            cupW * 0.4f,
            cupW * 0.4f,
            cup,
        )
    }

    private fun syncAnimation() {
        val shouldSpin = transmitting && screenOn && animationsEnabled() && isAttachedToWindow
        if (shouldSpin) startAnimator() else stopAnimator()
        if (!transmitting) angle = 0f
        invalidate()
    }

    private fun startAnimator() {
        if (animator?.isRunning == true) return
        animator = ValueAnimator.ofFloat(0f, 360f).apply {
            duration = 2400
            repeatCount = ValueAnimator.INFINITE
            interpolator = LinearInterpolator()
            addUpdateListener {
                angle = it.animatedValue as Float
                invalidate()
            }
            start()
        }
    }

    private fun stopAnimator() {
        animator?.cancel()
        animator = null
    }

    private fun animationsEnabled(): Boolean {
        val scale = Settings.Global.getFloat(
            context.contentResolver,
            Settings.Global.ANIMATOR_DURATION_SCALE,
            1f,
        )
        return scale > 0f
    }

    private fun isScreenInteractive(): Boolean {
        val power = context.getSystemService(Context.POWER_SERVICE) as PowerManager
        return power.isInteractive
    }

    private fun registerScreen() {
        if (receiverRegistered) return
        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_SCREEN_OFF)
            addAction(Intent.ACTION_SCREEN_ON)
        }
        if (Build.VERSION.SDK_INT >= 33) {
            context.registerReceiver(screenReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            context.registerReceiver(screenReceiver, filter)
        }
        receiverRegistered = true
    }

    private fun unregisterScreen() {
        if (!receiverRegistered) return
        try {
            context.unregisterReceiver(screenReceiver)
        } catch (_: Exception) {
        }
        receiverRegistered = false
    }

    private fun dp(value: Float): Float = value * resources.displayMetrics.density
}
