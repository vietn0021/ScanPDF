package vn.scanpdf.scanpdf

import android.graphics.BitmapFactory
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

internal class ScanOcr(messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "vn.scanpdf/ocr")
    private val recognizer = TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS)
    private val executor = Executors.newSingleThreadExecutor()
    private val busy = AtomicBoolean()

    init {
        channel.setMethodCallHandler { call, result ->
            val bytes = call.arguments as? ByteArray
            when {
                call.method != "recognize" -> result.notImplemented()
                bytes == null || bytes.size !in 1..12 * 1024 * 1024 ->
                    result.error("INVALID_IMAGE", null, null)
                !busy.compareAndSet(false, true) -> result.error("OCR_BUSY", null, null)
                else -> executor.execute { recognize(bytes, result) }
            }
        }
    }

    private fun recognize(bytes: ByteArray, result: MethodChannel.Result) {
        val info = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, info)
        if (info.outWidth !in 1..2400 || info.outHeight !in 1..2400) {
            busy.set(false)
            result.error("INVALID_IMAGE", null, null)
            return
        }
        val bitmap = BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
        if (bitmap == null) {
            busy.set(false)
            result.error("INVALID_IMAGE", null, null)
            return
        }
        try {
            recognizer.process(InputImage.fromBitmap(bitmap, 0)).addOnCompleteListener { task ->
                try {
                    if (!task.isSuccessful) {
                        result.error("OCR_FAILED", null, null)
                    } else {
                        val lines = task.result.textBlocks.asSequence().flatMap { it.lines.asSequence() }
                            .mapNotNull { line ->
                                val box = line.boundingBox ?: return@mapNotNull null
                                val text = line.text.trim().take(300)
                                if (text.isEmpty() || box.width() < 1 || box.height() < 1) {
                                    return@mapNotNull null
                                }
                                listOf(
                                    text,
                                    (box.left.toDouble() / info.outWidth).coerceIn(0.0, 1.0),
                                    (box.top.toDouble() / info.outHeight).coerceIn(0.0, 1.0),
                                    (box.right.toDouble() / info.outWidth).coerceIn(0.0, 1.0),
                                    (box.bottom.toDouble() / info.outHeight).coerceIn(0.0, 1.0),
                                )
                            }.take(250).toList()
                        result.success(lines)
                    }
                } finally {
                    bitmap.recycle()
                    busy.set(false)
                }
            }
        } catch (_: Exception) {
            bitmap.recycle()
            busy.set(false)
            result.error("OCR_FAILED", null, null)
        }
    }

    fun close() {
        channel.setMethodCallHandler(null)
        executor.shutdown()
        recognizer.close()
    }
}
