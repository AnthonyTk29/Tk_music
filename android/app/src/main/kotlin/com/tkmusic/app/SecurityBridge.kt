package com.tkmusic.app

import android.app.Activity
import android.content.ContentUris
import android.media.MediaExtractor
import android.media.MediaFormat
import android.net.Uri
import android.os.Build
import android.provider.DocumentsContract
import android.provider.MediaStore
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.io.InputStream
import kotlin.concurrent.thread

// Canal tk_music/security: lo que necesita la "Revisión de seguridad" en
// Android. Recorre carpetas habilitadas (SAF), lee el principio de los
// archivos, mide audios con MediaExtractor y borra lo que el usuario elige.
// La decisión de qué es peligroso se toma en Dart (file_inspector.dart).
class SecurityBridge(private val activity: Activity) {
    companion object {
        const val DELETE_REQUEST_CODE = 4203
    }

    private val resolver get() = activity.contentResolver

    // Borrado de la biblioteca en Android 11+: el sistema muestra su propia
    // confirmación y avisa el resultado en onActivityResult.
    private var pendingDelete: Pair<MethodChannel.Result, List<String>>? = null

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "listAllFiles" -> {
                val uri = call.argument<String>("uri")
                val maxDepth = call.argument<Number>("maxDepth")?.toInt() ?: 14
                if (uri == null) result.error("BAD_ARGS", "Falta uri", null)
                else listAllFiles(uri, maxDepth, result)
            }
            "readHead" -> {
                val id = call.argument<String>("id")
                val count = call.argument<Number>("count")?.toInt() ?: 4096
                if (id == null) result.error("BAD_ARGS", "Falta id", null)
                else readHead(id, count, result)
            }
            "probeAudio" -> probeAudio(call.argument<List<String>>("ids") ?: emptyList(), result)
            "sha256" -> {
                val id = call.argument<String>("id")
                if (id == null) result.error("BAD_ARGS", "Falta id", null)
                else sha256(id, result)
            }
            "apkManifest" -> {
                val id = call.argument<String>("id")
                if (id == null) result.error("BAD_ARGS", "Falta id", null)
                else apkManifest(id, result)
            }
            "deleteUris" -> deleteUris(call.argument<List<String>>("uris") ?: emptyList(), result)
            "deleteMediaFiles" ->
                deleteMediaFiles(call.argument<List<String>>("paths") ?: emptyList(), result)
            else -> result.notImplemented()
        }
    }

    private fun reply(block: () -> Unit) = activity.runOnUiThread(block)

    private data class Pending(val docId: String, val path: String, val depth: Int)

    // Todos los archivos de la carpeta habilitada (y las carpetas de la
    // raíz), con su carpeta legible ("Pendrive/Música").
    private fun listAllFiles(uriString: String, maxDepth: Int, result: MethodChannel.Result) {
        thread {
            try {
                val tree = Uri.parse(uriString)
                val rootDocId = DocumentsContract.getTreeDocumentId(tree)
                val rootName = rootDocId.substringAfterLast('/').substringAfterLast(':')
                    .ifEmpty { "Almacenamiento" }
                val projection = arrayOf(
                    DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                    DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                    DocumentsContract.Document.COLUMN_MIME_TYPE,
                    DocumentsContract.Document.COLUMN_SIZE
                )
                val items = mutableListOf<Map<String, Any?>>()
                val pending = ArrayDeque<Pending>()
                pending.add(Pending(rootDocId, rootName, 0))
                while (pending.isNotEmpty() && items.size < 200000) {
                    val (docId, path, depth) = pending.removeFirst()
                    val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, docId)
                    try {
                        resolver.query(children, projection, null, null, null)?.use { c ->
                            while (c.moveToNext()) {
                                val childId = c.getString(0) ?: continue
                                val name = c.getString(1) ?: childId.substringAfterLast('/')
                                val isDir = c.getString(2) == DocumentsContract.Document.MIME_TYPE_DIR
                                val uri = DocumentsContract.buildDocumentUriUsingTree(tree, childId)
                                if (isDir) {
                                    if (depth == 0) {
                                        items.add(mapOf(
                                            "id" to uri.toString(), "name" to name,
                                            "location" to path, "size" to 0L,
                                            "isDirectory" to true, "atRoot" to true
                                        ))
                                    }
                                    if (depth < maxDepth) pending.add(Pending(childId, "$path/$name", depth + 1))
                                } else {
                                    items.add(mapOf(
                                        "id" to uri.toString(), "name" to name,
                                        "location" to path,
                                        "size" to (if (c.isNull(3)) 0L else c.getLong(3)),
                                        "isDirectory" to false, "atRoot" to (depth == 0)
                                    ))
                                }
                            }
                        }
                    } catch (e: Exception) {
                        // Una subcarpeta que no se puede leer no frena el resto.
                        if (depth == 0) throw e
                    }
                }
                reply { result.success(items) }
            } catch (e: SecurityException) {
                reply { result.error("NO_PERMISSION", e.message, null) }
            } catch (e: Exception) {
                reply { result.error("LIST_FAILED", e.message, null) }
            }
        }
    }

    private fun open(id: String): InputStream? =
        if (id.startsWith("content://")) resolver.openInputStream(Uri.parse(id))
        else FileInputStream(File(id))

    private fun readHead(id: String, count: Int, result: MethodChannel.Result) {
        thread {
            val bytes = try {
                open(id)?.use { input ->
                    val buffer = ByteArray(count)
                    var read = 0
                    while (read < count) {
                        val n = input.read(buffer, read, count - read)
                        if (n <= 0) break
                        read += n
                    }
                    buffer.copyOf(read)
                } ?: ByteArray(0)
            } catch (e: Exception) {
                ByteArray(0)
            }
            reply { result.success(bytes) }
        }
    }

    // Duración y bitrate de cada audio; null si el decodificador no lo pudo
    // abrir (dañado).
    private fun probeAudio(ids: List<String>, result: MethodChannel.Result) {
        thread {
            val out = ids.map { id ->
                val extractor = MediaExtractor()
                try {
                    if (id.startsWith("content://")) {
                        extractor.setDataSource(activity, Uri.parse(id), null)
                    } else {
                        extractor.setDataSource(id)
                    }
                    var probe: Map<String, Any?>? = null
                    for (i in 0 until extractor.trackCount) {
                        val f = extractor.getTrackFormat(i)
                        val mime = f.getString(MediaFormat.KEY_MIME) ?: continue
                        if (!mime.startsWith("audio/")) continue
                        val durationUs =
                            if (f.containsKey(MediaFormat.KEY_DURATION)) f.getLong(MediaFormat.KEY_DURATION) else 0L
                        val bitrate =
                            if (f.containsKey(MediaFormat.KEY_BIT_RATE)) f.getInteger(MediaFormat.KEY_BIT_RATE) else null
                        probe = mapOf("durationMs" to durationUs / 1000, "bitrate" to bitrate)
                        break
                    }
                    probe
                } catch (e: Exception) {
                    null
                } finally {
                    extractor.release()
                }
            }
            reply { result.success(out) }
        }
    }

    // Huella SHA-256 del archivo entero (para la lista de virus conocidos).
    private fun sha256(id: String, result: MethodChannel.Result) {
        thread {
            val hex = try {
                open(id)?.use { input ->
                    val digest = java.security.MessageDigest.getInstance("SHA-256")
                    val buffer = ByteArray(64 * 1024)
                    while (true) {
                        val n = input.read(buffer)
                        if (n <= 0) break
                        digest.update(buffer, 0, n)
                    }
                    digest.digest().joinToString("") { "%02x".format(it) }
                }
            } catch (e: Exception) {
                null
            }
            reply { result.success(hex) }
        }
    }

    // El AndroidManifest.xml de un APK (para ver qué permisos pide).
    private fun apkManifest(id: String, result: MethodChannel.Result) {
        thread {
            val bytes = try {
                open(id)?.use { input ->
                    java.util.zip.ZipInputStream(input).use { zip ->
                        var found: ByteArray? = null
                        while (true) {
                            val entry = zip.nextEntry ?: break
                            if (entry.name == "AndroidManifest.xml") {
                                found = zip.readBytes()
                                break
                            }
                        }
                        found
                    }
                }
            } catch (e: Exception) {
                null
            }
            reply { result.success(bytes) }
        }
    }

    // Archivos de una carpeta habilitada (content://…): se borran directo.
    private fun deleteUris(uris: List<String>, result: MethodChannel.Result) {
        thread {
            val deleted = uris.filter { id ->
                try {
                    DocumentsContract.deleteDocument(resolver, Uri.parse(id))
                } catch (e: java.io.FileNotFoundException) {
                    true
                } catch (e: Exception) {
                    false
                }
            }
            reply { result.success(deleted) }
        }
    }

    // Archivos de la biblioteca (rutas de MediaStore). En Android 11+ el
    // sistema pide confirmación con su propia ventana.
    private fun deleteMediaFiles(paths: List<String>, result: MethodChannel.Result) {
        if (pendingDelete != null) {
            result.error("BUSY", "Ya hay un borrado esperando confirmación", null)
            return
        }
        thread {
            val found = mutableListOf<Pair<String, Uri>>()
            for (path in paths) {
                try {
                    resolver.query(
                        MediaStore.Audio.Media.EXTERNAL_CONTENT_URI,
                        arrayOf(MediaStore.Audio.Media._ID),
                        "${MediaStore.Audio.Media.DATA} = ?",
                        arrayOf(path), null
                    )?.use { c ->
                        if (c.moveToFirst()) {
                            found.add(path to ContentUris.withAppendedId(
                                MediaStore.Audio.Media.EXTERNAL_CONTENT_URI, c.getLong(0)))
                        }
                    }
                } catch (e: Exception) {
                    // Sin datos en MediaStore: no se puede borrar desde acá.
                }
            }
            if (found.isEmpty()) {
                reply { result.success(emptyList<String>()) }
                return@thread
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                reply {
                    try {
                        val request = MediaStore.createDeleteRequest(resolver, found.map { it.second })
                        pendingDelete = result to found.map { it.first }
                        activity.startIntentSenderForResult(
                            request.intentSender, DELETE_REQUEST_CODE, null, 0, 0, 0
                        )
                    } catch (e: Exception) {
                        pendingDelete = null
                        result.error("DELETE_FAILED", e.message, null)
                    }
                }
            } else {
                val deleted = found.filter { (path, uri) ->
                    try {
                        resolver.delete(uri, null, null) > 0 || !File(path).exists()
                    } catch (e: Exception) {
                        false
                    }
                }.map { it.first }
                reply { result.success(deleted) }
            }
        }
    }

    // Lo llama MainActivity.onActivityResult.
    fun onDeleteResult(resultCode: Int) {
        val (result, paths) = pendingDelete ?: return
        pendingDelete = null
        result.success(if (resultCode == Activity.RESULT_OK) paths else emptyList<String>())
    }
}
