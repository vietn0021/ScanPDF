package vn.scanpdf.scanpdf

import android.app.Activity
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.util.PathUtils
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.concurrent.Executors
import kotlin.math.max

class MainActivity : FlutterActivity() {
    private companion object {
        const val SAVE_PDF = 6428
        val storedPdf = Regex("scanpdf-[A-Za-z0-9_=-]+-[a-fA-F0-9-]+-document\\.pdf")
    }
    private var pendingSave: Pair<File, MethodChannel.Result>? = null
    private var inbox: ShareInbox? = null
    private val renderer = Executors.newSingleThreadExecutor()

    @Suppress("DEPRECATION") // The integer-flags overload also works before Android 13.
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        inbox = ShareInbox(this, flutterEngine.dartExecutor.binaryMessenger)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "vn.scanpdf/app")
            .setMethodCallHandler { call, result ->
                if (call.method == "version") {
                    result.success(packageManager.getPackageInfo(packageName, 0).versionName)
                } else {
                    result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "vn.scanpdf/storage")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "saveCopy", "saveTextDocument" -> saveCopy(
                        call.argument("path"), call.argument("filename"),
                        call.method == "saveTextDocument", result
                    )
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "vn.scanpdf/pdf")
            .setMethodCallHandler { call, result ->
                if (call.method != "render") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val path = call.argument<String>("path")
                val page = call.argument<Int>("page")
                if (path == null || page == null) {
                    result.error("INVALID_PDF", null, null)
                    return@setMethodCallHandler
                }
                renderer.execute {
                    try {
                        val file = File(path).canonicalFile
                        val root = File(cacheDir, "scanpdf-cloud").canonicalPath
                        require(file.path.startsWith(root + File.separator))
                        val bytes = renderPage(file, page)
                        runOnUiThread { result.success(bytes) }
                    } catch (_: Exception) {
                        runOnUiThread { result.error("INVALID_PDF", null, null) }
                    }
                }
            }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState == null) inbox?.receive(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        inbox?.receive(intent)
    }

    private fun saveCopy(path: String?, filename: String?, textExport: Boolean, result: MethodChannel.Result) {
        if (pendingSave != null) {
            result.error("SAVE_IN_PROGRESS", null, null)
            return
        }
        try {
            require(path != null && filename != null && filename.length <= 104)
            require(filename.none {
                it.isISOControl() || it == '/' || it == '\\'
            })
            val file = File(path).canonicalFile
            require(file.isFile)
            val mime = if (textExport) {
                val folder = file.parentFile ?: error("Missing export directory")
                require(folder.parentFile == cacheDir.canonicalFile && folder.name.startsWith("scanpdf-text-"))
                when {
                    file.name == "document.docx" && filename.endsWith(".docx") ->
                        "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
                    file.name == "document.pdf" && filename.endsWith(".pdf") -> "application/pdf"
                    else -> error("Unsupported document type")
                }
            } else {
                val root = File(PathUtils.getDataDirectory(this)).canonicalFile
                require(filename.endsWith(".pdf") && file.parentFile == root && storedPdf.matches(file.name))
                "application/pdf"
            }
            val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = mime
                putExtra(Intent.EXTRA_TITLE, filename)
                putExtra(Intent.EXTRA_LOCAL_ONLY, true)
            }
            pendingSave = file to result
            startActivityForResult(intent, SAVE_PDF)
        } catch (_: Exception) {
            pendingSave = null
            result.error("SAVE_FAILED", null, null)
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != SAVE_PDF) return
        val (file, reply) = pendingSave ?: return
        pendingSave = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            reply.success(false)
            return
        }
        renderer.execute {
            try {
                require(uri.scheme == "content")
                file.inputStream().use { source ->
                    checkNotNull(contentResolver.openOutputStream(uri, "wt")).use { target ->
                        source.copyTo(target)
                    }
                }
                runOnUiThread { reply.success(true) }
            } catch (_: Exception) {
                runOnUiThread { reply.error("SAVE_FAILED", null, null) }
            }
        }
    }

    override fun onDestroy() {
        pendingSave?.second?.success(false)
        pendingSave = null
        inbox?.close()
        renderer.shutdown()
        super.onDestroy()
    }

    private fun renderPage(file: File, index: Int): ByteArray {
        ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY).use { input ->
            PdfRenderer(input).use { pdf ->
                pdf.openPage(index).use { page ->
                    val scale = 1440f / max(page.width, page.height)
                    val width = max(1, (page.width * scale).toInt())
                    val height = max(1, (page.height * scale).toInt())
                    val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
                    try {
                        bitmap.eraseColor(Color.WHITE)
                        page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                        return ByteArrayOutputStream().use { output ->
                            check(bitmap.compress(Bitmap.CompressFormat.JPEG, 88, output))
                            output.toByteArray()
                        }
                    } finally {
                        bitmap.recycle()
                    }
                }
            }
        }
    }
}
