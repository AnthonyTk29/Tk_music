package com.tkmusic.app

import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Color
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.drawable.GradientDrawable
import android.view.Gravity
import android.view.View
import android.widget.LinearLayout
import android.widget.SeekBar
import android.widget.TextView

/// Panel compacto de la burbuja: dispositivos, interruptor, volumen y
/// el botón de transmitir o detener. Lo usa la superposición real y
/// también la captura de la interfaz.
class LivePanelView(
    context: Context,
    private val onToggle: (String, Boolean) -> Unit,
    private val onVolume: (String, Int) -> Unit,
    private val onTransmit: () -> Unit,
    private val onClose: () -> Unit,
    private val onConnect: () -> Unit = {},
    private val onDelay: (String, Int) -> Unit = { _, _ -> },
    private val onAutoSync: (Boolean) -> Unit = {},
    private val onResync: () -> Unit = {},
    private val onChannels: (String, String) -> Unit = { _, _ -> },
) : LinearLayout(context) {

    init {
        orientation = VERTICAL
        val pad = dp(16)
        setPadding(pad, pad, pad, pad)
        background = GradientDrawable().apply {
            cornerRadius = dp(22).toFloat()
            setColor(Color.parseColor("#121A2C"))
            setStroke(dp(1), Color.parseColor("#2A3A58"))
        }
    }

    fun bind(
        transmitting: Boolean,
        receivingCount: Int,
        sourceLabel: String,
        status: String,
        devices: List<Map<String, Any?>>,
        canTransmit: Boolean = receivingCount > 0,
        showConnect: Boolean = devices.none { it["connected"] != false },
        transportLabel: String = "",
        receivingFrom: String? = null,
        receiveLevel: Int = 0,
        showSync: Boolean = false,
        autoSync: Boolean = true,
    ) {
        removeAllViews()
        addView(header())
        addView(sourceRow(sourceLabel, transportLabel))
        if (!receivingFrom.isNullOrEmpty()) {
            addView(TextView(context).apply {
                text = receivingFrom
                setTextColor(Color.parseColor("#7EC8FF"))
                textSize = 13f
                setPadding(0, dp(8), 0, dp(4))
            })
            addView(android.widget.ProgressBar(context, null, android.R.attr.progressBarStyleHorizontal).apply {
                max = 100
                progress = receiveLevel.coerceIn(0, 100)
                progressTintList = ColorStateList.valueOf(Color.parseColor("#3FD3FF"))
            })
        }
        addView(section("DISPOSITIVOS CONECTADOS · ${devices.count { it["connected"] != false }}"))
        if (showConnect) {
            addView(TextView(context).apply {
                text = "No hay dispositivos conectados."
                setTextColor(Color.parseColor("#D5DCEC"))
                textSize = 13f
                setPadding(0, dp(8), 0, dp(8))
            })
            addView(connectButton())
        }
        if (showSync) {
            addView(TextView(context).apply {
                text = if (autoSync) "Autosincronizar: sí" else "Autosincronizar: no"
                setTextColor(Color.parseColor("#7EC8FF"))
                textSize = 13f
                setPadding(0, dp(8), 0, dp(4))
                setOnClickListener { onAutoSync(!autoSync) }
            })
            addView(TextView(context).apply {
                text = "Volver a sincronizar"
                setTextColor(Color.WHITE)
                textSize = 13f
                setPadding(0, dp(4), 0, dp(4))
                setOnClickListener { onResync() }
            })
        }
        for (device in devices) addView(deviceRow(device, showSync))
        if (status.isNotEmpty()) {
            addView(TextView(context).apply {
                text = status
                setTextColor(Color.parseColor("#FFC478"))
                textSize = 12f
                setPadding(0, dp(8), 0, 0)
            })
        }
        addView(transmitButton(transmitting, receivingCount, canTransmit))
        addView(TextView(context).apply {
            text = "Mientras transmite, este botón cambia a Detener"
            setTextColor(Color.parseColor("#8E9BB3"))
            textSize = 11f
            gravity = Gravity.CENTER
            setPadding(0, dp(8), 0, 0)
        })
    }

    private fun header(): LinearLayout {
        val row = LinearLayout(context).apply {
            orientation = HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        row.addView(TextView(context).apply {
            text = "♪"
            gravity = Gravity.CENTER
            setTextColor(Color.WHITE)
            textSize = 16f
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(Color.parseColor("#2F7FFF"))
            }
            layoutParams = LayoutParams(dp(36), dp(36))
        })
        val titles = LinearLayout(context).apply {
            orientation = VERTICAL
            setPadding(dp(10), 0, 0, 0)
            layoutParams = LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f)
        }
        titles.addView(TextView(context).apply {
            text = "Transmitir sonido"
            setTextColor(Color.WHITE)
            textSize = 17f
        })
        titles.addView(TextView(context).apply {
            text = "Lo que suena en este teléfono"
            setTextColor(Color.parseColor("#B4BED2"))
            textSize = 12f
        })
        row.addView(titles)
        row.addView(TextView(context).apply {
            text = "✕"
            setTextColor(Color.WHITE)
            textSize = 18f
            gravity = Gravity.CENTER
            setOnClickListener { onClose() }
            layoutParams = LayoutParams(dp(32), dp(32))
        })
        return row
    }

    private fun sourceRow(sourceLabel: String, transportLabel: String): LinearLayout {
        val row = LinearLayout(context).apply {
            orientation = HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, dp(12), 0, dp(4))
        }
        row.addView(TextView(context).apply {
            text = "▸  $sourceLabel"
            setTextColor(Color.WHITE)
            textSize = 13f
            layoutParams = LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f)
        })
        if (transportLabel.isNotEmpty()) {
            row.addView(TextView(context).apply {
                text = transportLabel
                setTextColor(Color.parseColor("#7EC8FF"))
                textSize = 12f
            })
        }
        return row
    }

    private fun section(text: String) = TextView(context).apply {
        this.text = text
        setTextColor(Color.parseColor("#8E9BB3"))
        textSize = 11f
        setPadding(0, dp(10), 0, dp(4))
    }

    private fun deviceRow(device: Map<String, Any?>, showSync: Boolean): LinearLayout {
        val id = device["id"] as? String ?: ""
        val name = device["name"] as? String ?: id
        val enabled = device["enabled"] as? Boolean ?: true
        val live = device["supportsLive"] as? Boolean ?: false
        val switchOn = device["switchEnabled"] as? Boolean ?: (device["connected"] != false)
        val receiveLabel = device["receiveLabel"] as? String
        val volume = (device["volume"] as? Number)?.toInt() ?: 80
        val row = LinearLayout(context).apply {
            orientation = VERTICAL
            setPadding(dp(10), dp(10), dp(10), dp(8))
            background = GradientDrawable().apply {
                cornerRadius = dp(14).toFloat()
                setColor(Color.parseColor("#1B2438"))
            }
            layoutParams = LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT).apply {
                topMargin = dp(8)
            }
        }
        val top = LinearLayout(context).apply {
            orientation = HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        val labels = LinearLayout(context).apply {
            orientation = VERTICAL
            layoutParams = LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f)
        }
        labels.addView(TextView(context).apply {
            text = name
            setTextColor(Color.WHITE)
            textSize = 15f
        })
        labels.addView(TextView(context).apply {
            text = when {
                !receiveLabel.isNullOrEmpty() -> receiveLabel
                !enabled -> "Apagado"
                live -> "Listo"
                else -> "Comprobando..."
            }
            setTextColor(Color.parseColor("#A0AABE"))
            textSize = 12f
        })
        top.addView(labels)
        top.addView(DeviceSwitch(context, enabled, switchOn) { checked ->
            onToggle(id, checked)
        })
        row.addView(top)
        val volumeRow = LinearLayout(context).apply {
            orientation = HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        volumeRow.addView(SeekBar(context).apply {
            max = 100
            progress = volume
            isEnabled = enabled && live
            visibility = if (enabled && switchOn) View.VISIBLE else View.INVISIBLE
            progressTintList = ColorStateList.valueOf(Color.parseColor("#3FD3FF"))
            thumbTintList = ColorStateList.valueOf(Color.WHITE)
            progressBackgroundTintList = ColorStateList.valueOf(Color.parseColor("#31405C"))
            layoutParams = LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f)
            setOnSeekBarChangeListener(object : SeekBar.OnSeekBarChangeListener {
                override fun onProgressChanged(seekBar: SeekBar?, progress: Int, fromUser: Boolean) {
                    if (fromUser) onVolume(id, progress)
                }
                override fun onStartTrackingTouch(seekBar: SeekBar?) {}
                override fun onStopTrackingTouch(seekBar: SeekBar?) {}
            })
        })
        volumeRow.addView(TextView(context).apply {
            text = "$volume%"
            setTextColor(Color.parseColor("#D5DCEC"))
            textSize = 12f
            setPadding(dp(8), 0, 0, 0)
        })
        row.addView(volumeRow)
        if (device["showChannels"] == true) {
            row.addView(channelRow(id, device["channels"] as? String))
        }
        if (showSync) {
            val delay = (device["delayMs"] as? Number)?.toInt() ?: 0
            val sync = device["syncLabel"] as? String ?: ""
            if (sync.isNotEmpty()) {
                row.addView(TextView(context).apply {
                    text = sync
                    setTextColor(Color.parseColor("#A0AABE"))
                    textSize = 12f
                })
            }
            val delayRow = LinearLayout(context).apply {
                orientation = HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
            }
            delayRow.addView(TextView(context).apply {
                text = "−"
                setTextColor(Color.WHITE)
                textSize = 18f
                setPadding(dp(8), 0, dp(8), 0)
                setOnClickListener { onDelay(id, delay - 10) }
            })
            delayRow.addView(TextView(context).apply {
                text = "$delay ms"
                setTextColor(Color.parseColor("#D5DCEC"))
                textSize = 12f
            })
            delayRow.addView(TextView(context).apply {
                text = "+"
                setTextColor(Color.WHITE)
                textSize = 18f
                setPadding(dp(8), 0, dp(8), 0)
                setOnClickListener { onDelay(id, delay + 10) }
            })
            delayRow.addView(TextView(context).apply {
                text = "Restablecer"
                setTextColor(Color.parseColor("#7EC8FF"))
                textSize = 12f
                setPadding(dp(8), 0, 0, 0)
                setOnClickListener { onDelay(id, 0) }
            })
            row.addView(delayRow)
        }
        return row
    }

    private fun channelRow(id: String, channels: String?): LinearLayout {
        val supported = channels != null
        val current = channels ?: "both"
        var leftOn = current != "right"
        var rightOn = current != "left"
        val row = LinearLayout(context).apply {
            orientation = HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, dp(6), 0, 0)
        }
        fun paint(button: TextView, on: Boolean) {
            button.setTextColor(if (!supported) Color.parseColor("#6B7384") else if (on) Color.WHITE else Color.parseColor("#A0AABE"))
            button.background = GradientDrawable().apply {
                cornerRadius = dp(8).toFloat()
                setColor(Color.parseColor(if (supported && on) "#2F7FFF" else "#31405C"))
            }
        }
        lateinit var left: TextView
        lateinit var right: TextView
        fun emit() {
            val next = when {
                leftOn && rightOn -> "both"
                leftOn -> "left"
                else -> "right"
            }
            onChannels(id, next)
        }
        left = TextView(context).apply {
            text = "L"
            gravity = Gravity.CENTER
            setPadding(dp(12), dp(4), dp(12), dp(4))
            setOnClickListener {
                if (!supported) return@setOnClickListener
                if (leftOn && !rightOn) return@setOnClickListener
                leftOn = !leftOn
                paint(this, leftOn)
                emit()
            }
        }
        right = TextView(context).apply {
            text = "R"
            gravity = Gravity.CENTER
            setPadding(dp(12), dp(4), dp(12), dp(4))
            layoutParams = LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT).apply {
                marginStart = dp(8)
            }
            setOnClickListener {
                if (!supported) return@setOnClickListener
                if (rightOn && !leftOn) return@setOnClickListener
                rightOn = !rightOn
                paint(this, rightOn)
                emit()
            }
        }
        paint(left, leftOn)
        paint(right, rightOn)
        row.addView(left)
        row.addView(right)
        return row
    }

    private fun connectButton() = TextView(context).apply {
        text = "Conectar dispositivos"
        setTextColor(Color.WHITE)
        textSize = 15f
        gravity = Gravity.CENTER
        setPadding(0, dp(12), 0, dp(12))
        background = GradientDrawable().apply {
            cornerRadius = dp(22).toFloat()
            setColor(Color.parseColor("#2F7FFF"))
        }
        layoutParams = LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT).apply {
            topMargin = dp(4)
            bottomMargin = dp(8)
        }
        setOnClickListener { onConnect() }
    }

    private fun transmitButton(transmitting: Boolean, count: Int, canTransmit: Boolean) = TextView(context).apply {
        val enabled = transmitting || canTransmit
        text = if (transmitting) "Detener" else "Transmitir a $count dispositivos"
        setTextColor(if (enabled) Color.WHITE else Color.parseColor("#8E9BB3"))
        textSize = 16f
        gravity = Gravity.CENTER
        setPadding(0, dp(14), 0, dp(14))
        background = GradientDrawable(
            GradientDrawable.Orientation.LEFT_RIGHT,
            when {
                transmitting -> intArrayOf(Color.parseColor("#DC4048"), Color.parseColor("#B4232C"))
                enabled -> intArrayOf(Color.parseColor("#3FD3FF"), Color.parseColor("#2F7FFF"))
                else -> intArrayOf(Color.parseColor("#31405C"), Color.parseColor("#31405C"))
            },
        ).apply { cornerRadius = dp(24).toFloat() }
        layoutParams = LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT).apply {
            topMargin = dp(14)
        }
        isEnabled = enabled
        setOnClickListener { if (enabled) onTransmit() }
    }

    private fun dp(value: Int): Int = (value * resources.displayMetrics.density).toInt()
}

/// Interruptor propio: el Switch del sistema no siempre pinta el estado
/// prendido dentro de la superposición.
private class DeviceSwitch(
    context: Context,
    private var checked: Boolean,
    private val editable: Boolean,
    private val onChanged: (Boolean) -> Unit,
) : View(context) {
    private val track = Paint(Paint.ANTI_ALIAS_FLAG)
    private val thumb = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.WHITE }

    init {
        val density = resources.displayMetrics.density
        layoutParams = LinearLayout.LayoutParams((46 * density).toInt(), (28 * density).toInt())
        setOnClickListener {
            if (!editable) return@setOnClickListener
            checked = !checked
            invalidate()
            onChanged(checked)
        }
    }

    override fun onDraw(canvas: Canvas) {
        track.color = Color.parseColor(if (checked) "#2F7FFF" else "#4A5568")
        val radius = height / 2f
        canvas.drawRoundRect(0f, 0f, width.toFloat(), height.toFloat(), radius, radius, track)
        val cx = if (checked) width - radius else radius
        canvas.drawCircle(cx, radius, radius - 3f, thumb)
    }
}
