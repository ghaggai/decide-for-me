package com.ghaggai.decideforme

import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.text.Layout
import android.text.StaticLayout
import android.text.TextPaint
import androidx.core.content.FileProvider
import java.io.File

object ShareCard {
    fun share(context: Context, decision: Decision, background: Int = Color.parseColor("#4F46E5"), foreground: Int = Color.WHITE) {
        val size = 1080
        val bitmap = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        canvas.drawColor(background)

        fun text(value: String, textSize: Float, top: Float, bold: Boolean = false) {
            val paint = TextPaint(Paint.ANTI_ALIAS_FLAG)
            paint.color = foreground
            paint.textSize = textSize
            paint.isFakeBoldText = bold
            val layout = StaticLayout.Builder.obtain(value, 0, value.length, paint, size - 160)
                .setAlignment(Layout.Alignment.ALIGN_CENTER)
                .setMaxLines(3)
                .setEllipsize(android.text.TextUtils.TruncateAt.END)
                .build()
            canvas.save()
            canvas.translate(80f, top)
            layout.draw(canvas)
            canvas.restore()
        }

        when (decision.kind) {
            "options" -> {
                text(Logic.labelOf(decision), 60f, 140f)
                text("The universe picked", 44f, 440f)
                text(Logic.resultOf(decision), 130f, 520f, bold = true)
            }
            "quick" -> {
                text("Quick flip", 60f, 140f)
                text("The universe says", 44f, 440f)
                text(Logic.resultOf(decision), 260f, 510f, bold = true)
            }
            else -> {
                text("Should I ${decision.question.trimEnd('?')}?", 60f, 140f)
                text("The universe says", 44f, 440f)
                text(Logic.resultOf(decision), 260f, 510f, bold = true)
            }
        }
        text("Decide For Me", 40f, 960f)

        val folder = File(context.cacheDir, "cards").apply { mkdirs() }
        val file = File(folder, "decision.png")
        file.outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
        val uri = FileProvider.getUriForFile(context, "${context.packageName}.files", file)

        val send = Intent(Intent.ACTION_SEND)
            .setType("image/png")
            .putExtra(Intent.EXTRA_STREAM, uri)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        send.clipData = ClipData.newRawUri("", uri)
        context.startActivity(Intent.createChooser(send, "Share"))
    }
}
