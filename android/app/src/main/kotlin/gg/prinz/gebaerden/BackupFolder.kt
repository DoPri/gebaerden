package gg.prinz.gebaerden

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec

/** Files in a picked folder, for lib/platform/folder.dart. */
class BackupFolder private constructor(private val context: Context) : MethodChannel.MethodCallHandler {
    private val resolver = context.contentResolver

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        runCatching { answer(call) }
            .onSuccess(result::success)
            .onFailure { result.error("folder", it.toString(), null) }
    }

    private fun answer(call: MethodCall): String? {
        when (call.method) {
            "name" -> return name(call.uri())
            "create" -> return create(call.uri(), call.argument("name")!!)
            "write" -> resolver.openOutputStream(call.uri())!!.use { it.write(call.argument<ByteArray>("bytes")!!) }
            "delete" -> DocumentsContract.deleteDocument(resolver, call.uri())
            "release" -> resolver.releasePersistableUriPermission(
                call.uri(),
                Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION,
            )
            "schedule" -> BackupJob.schedule(context)
            "cancel" -> BackupJob.cancel(context)
            else -> error(call.method)
        }
        return null
    }

    private fun MethodCall.uri() = Uri.parse(argument<String>("uri"))

    private fun document(folder: Uri) =
        DocumentsContract.buildDocumentUriUsingTree(folder, DocumentsContract.getTreeDocumentId(folder))

    private fun name(address: Uri): String? {
        val document = if (DocumentsContract.isDocumentUri(context, address)) address else document(address)
        return resolver.query(document, arrayOf(Document.COLUMN_DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) it.getString(0) else null
        }
    }

    // Any other type would make Android append its own extension.
    private fun create(folder: Uri, name: String): String =
        DocumentsContract.createDocument(resolver, document(folder), "application/octet-stream", name)!!.toString()

    companion object {
        /** This queue keeps slow storage off Android's main thread. */
        fun register(messenger: BinaryMessenger, context: Context) = MethodChannel(
            messenger,
            "gg.prinz.gebaerden/folder",
            StandardMethodCodec.INSTANCE,
            messenger.makeBackgroundTaskQueue(),
        ).setMethodCallHandler(BackupFolder(context))
    }
}
