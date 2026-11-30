package vn.scanpdf.scanpdf

import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Process
import android.provider.OpenableColumns
import androidx.core.content.IntentCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors

internal class ShareInbox(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "vn.scanpdf/inbox")
    private val root = File(activity.cacheDir, "scanpdf-inbox")
    private val worker = Executors.newSingleThreadExecutor()
    private var receiving = false
    private var closed = false
    private var pending: Map<String, Any>? = null

    init {
        channel.setMethodCallHandler { call, result ->
            if (call.method == "take") {
                result.success(pending)
                pending = null
            } else {
                result.notImplemented()
            }
        }
        worker.execute {
            val expired = System.currentTimeMillis() - 24 * 60 * 60 * 1000L
            root.listFiles()?.filter { it.lastModified() < expired }?.forEach { it.delete() }
        }
    }

    fun receive(intent: Intent) {
        if (intent.action != Intent.ACTION_SEND && intent.action != Intent.ACTION_SEND_MULTIPLE) return
        if (closed || receiving || pending != null) return
        val type = intent.type?.lowercase()
        val limit = 50
        val uris = try {
            if (type != null && type != "application/pdf" && type != "*/*" &&
                type != "application/octet-stream" && !type.startsWith("image/")) {
                throw InvalidShare("Chỉ hỗ trợ PDF và ảnh.")
            }
            val stream = if (intent.action == Intent.ACTION_SEND) {
                listOfNotNull(IntentCompat.getParcelableExtra(intent, Intent.EXTRA_STREAM, Uri::class.java))
            } else {
                IntentCompat.getParcelableArrayListExtra(intent, Intent.EXTRA_STREAM, Uri::class.java).orEmpty()
            }
            val items = if (stream.isNotEmpty()) stream else {
                val clip = intent.clipData
                List(minOf(clip?.itemCount ?: 0, limit + 1)) { clip!!.getItemAt(it).uri }
                    .filterNotNull()
            }
            if (items.isEmpty() || items.size > limit) throw InvalidShare("Chia sẻ tối đa $limit tệp mỗi lượt.")
            items
        } catch (failure: Exception) {
            publish(mapOf("error" to (failure.message.takeIf { failure is InvalidShare }
                ?: "Không thể đọc tệp được chia sẻ.")))
            return
        }
        receiving = true
        worker.execute {
            val staged = mutableListOf<File>()
            val batch: Map<String, Any> = try {
                check(root.exists() || root.mkdirs())
                var total = 0L
                var pdfCount = 0
                val files = uris.map { uri ->
                    val authority = uri.authority
                    if (uri.scheme != "content" || authority == null ||
                        authority == activity.packageName || authority.startsWith(activity.packageName + ".") ||
                        activity.checkUriPermission(uri, Process.myPid(), Process.myUid(),
                            Intent.FLAG_GRANT_READ_URI_PERMISSION) != PackageManager.PERMISSION_GRANTED) {
                        throw InvalidShare("Ứng dụng gửi chưa cấp quyền đọc tệp.")
                    }
                    val file = File.createTempFile("incoming-", ".bin", root)
                    staged.add(file)
                    val remaining = 40L * 1024 * 1024 - total
                    val size = copy(uri, file, remaining)
                    total += size
                    val header = ByteArray(5)
                    val isPdf = file.inputStream().use { it.read(header) == header.size } &&
                        header.contentEquals("%PDF-".toByteArray(Charsets.US_ASCII))
                    if (isPdf) {
                        pdfCount++
                        if (pdfCount > 8) throw InvalidShare("Chia sẻ tối đa 8 tệp PDF mỗi lượt.")
                    } else if (size > 12L * 1024 * 1024) {
                        throw InvalidShare("Mỗi ảnh tối đa 12 MiB.")
                    }
                    mapOf("path" to file.path, "name" to name(uri, isPdf), "pdf" to isPdf)
                }
                mapOf("files" to files)
            } catch (failure: Exception) {
                staged.forEach { it.delete() }
                mapOf("error" to (failure.message.takeIf { failure is InvalidShare }
                    ?: "Không thể đọc tệp được chia sẻ."))
            }
            activity.runOnUiThread {
                receiving = false
                if (closed) staged.forEach { it.delete() } else publish(batch)
            }
        }
    }

    private fun publish(batch: Map<String, Any>) {
        pending = batch
        channel.invokeMethod("available", null)
    }

    private fun copy(uri: Uri, file: File, maxBytes: Long): Long {
        var total = 0L
        val input = activity.contentResolver.openInputStream(uri)
            ?: throw InvalidShare("Không thể mở tệp được chia sẻ.")
        input.use { source ->
            file.outputStream().use { destination ->
                val buffer = ByteArray(32 * 1024)
                while (true) {
                    val length = source.read(buffer)
                    if (length < 0) break
                    total += length
                    if (total > maxBytes) throw InvalidShare("Vượt giới hạn 12 MiB mỗi ảnh hoặc 40 MiB mỗi lượt.")
                    destination.write(buffer, 0, length)
                }
            }
        }
        if (total == 0L) throw InvalidShare("Tệp được chia sẻ trống.")
        return total
    }

    private fun name(uri: Uri, isPdf: Boolean): String = try {
        activity.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME),
            null, null, null)?.use { cursor ->
            if (cursor.moveToFirst()) cursor.getString(0)?.take(120) else null
        } ?: if (isPdf) "Tài liệu.pdf" else "Ảnh"
    } catch (_: Exception) {
        if (isPdf) "Tài liệu.pdf" else "Ảnh"
    }

    fun close() {
        closed = true
        channel.setMethodCallHandler(null)
        val items = pending?.get("files") as? List<*>
        pending = null
        worker.execute {
            items?.forEach { item ->
                val path = (item as? Map<*, *>)?.get("path") as? String
                if (path != null) File(path).delete()
            }
        }
        worker.shutdown()
    }

    private class InvalidShare(message: String) : Exception(message)
}
