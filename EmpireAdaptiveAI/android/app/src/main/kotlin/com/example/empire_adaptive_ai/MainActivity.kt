package com.example.empire_adaptive_ai

import android.app.Activity
import android.content.Intent
import android.net.Uri
import androidx.documentfile.provider.DocumentFile
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    private var pending: MethodChannel.Result? = null
    private val pickCode = 4201

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "empire_adaptive_ai/folders")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "pickFolder" -> {
                        if (pending != null) result.error("BUSY", "A picker is already open", null)
                        else {
                            pending = result
                            startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT_TREE), pickCode)
                        }
                    }
                    "syncFolder" -> {
                        val ref = call.argument<String>("ref")!!
                        Thread {
                            try {
                                val files = sync(Uri.parse(ref))
                                runOnUiThread { result.success(files) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("FOLDER_READ_FAILED", e.message, null) }
                            }
                        }.start()
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode != pickCode) return super.onActivityResult(requestCode, resultCode, data)
        val uri = if (resultCode == Activity.RESULT_OK) data?.data else null
        if (uri != null) contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
        pending?.success(uri?.toString())
        pending = null
    }

    private fun sync(tree: Uri): List<Map<String, Any>> {
        val root = DocumentFile.fromTreeUri(this, tree)
        require(root != null && root.canRead()) { "Folder access was lost. Add the folder again." }
        val base = File(filesDir, "imports/" + Integer.toHexString(tree.toString().hashCode()))
        val out = mutableListOf<Map<String, Any>>()
        fun visit(dir: DocumentFile, rel: String) {
            for (item in dir.listFiles()) {
                val name = (item.name ?: continue).replace('/', '_')
                if (name == "." || name == "..") continue
                if (item.isDirectory) { visit(item, "$rel$name/"); continue }
                val target = File(base, rel + name)
                val size = item.length()
                val modified = item.lastModified()
                var copied = false
                if (size <= 50L * 1024 * 1024) {
                    try {
                        if (!target.exists() || target.length() != size || target.lastModified() < modified) {
                            target.parentFile?.mkdirs()
                            contentResolver.openInputStream(item.uri)!!.use { i -> target.outputStream().use { o -> i.copyTo(o) } }
                        }
                        copied = true
                    } catch (_: Exception) { target.delete() }
                }
                out.add(mapOf("path" to if (copied) target.absolutePath else "", "relPath" to rel + name,
                    "sizeBytes" to size, "modifiedMs" to modified))
            }
        }
        visit(root, "")
        return out
    }
}
