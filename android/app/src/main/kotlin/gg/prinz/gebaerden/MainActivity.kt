package gg.prinz.gebaerden

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.os.Environment
import android.os.PersistableBundle
import androidx.core.content.IntentCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        intent = ownCopy(intent)
        super.onCreate(savedInstanceState)
    }

    override fun onNewIntent(intent: Intent) = super.onNewIntent(ownCopy(intent))

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        BackupFolder.register(messenger, applicationContext)
        MethodChannel(messenger, "gg.prinz.gebaerden/downloads").setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
                    val extras = PersistableBundle()
                    for (key in listOf("id", "label", "plan", "log")) {
                        extras.putString(key, call.argument(key))
                    }
                    extras.putInt("count", call.argument<Int>("count")!!)
                    result.success(PackageJob.start(applicationContext, extras))
                }
                "stop" -> {
                    PackageJob.stop(applicationContext, call.argument("id")!!)
                    result.success(null)
                }
                "keep" -> {
                    PackageJob.keep(applicationContext, call.argument("ids")!!)
                    result.success(null)
                }
                "storage" -> result.success(storage())
                else -> result.notImplemented()
            }
        }
    }

    private fun storage(): Map<String, Any?> {
        val card = getExternalFilesDirs(null).filterNotNull().firstOrNull {
            Environment.getExternalStorageState(it) == Environment.MEDIA_MOUNTED &&
                Environment.isExternalStorageRemovable(it)
        }
        return mapOf(
            "card" to card?.path,
            "cardFree" to card?.usableSpace,
            "free" to filesDir.usableSpace,
        )
    }

    // receive_sharing_intent writes to any file name a foreign app reports and
    // reads paths it has no right to. It only ever gets to see this copy.
    private fun ownCopy(intent: Intent): Intent {
        val stream = IntentCompat.getParcelableExtra(intent, Intent.EXTRA_STREAM, Uri::class.java)
        val source = when (intent.action) {
            Intent.ACTION_VIEW -> intent.data
            Intent.ACTION_SEND -> stream
            Intent.ACTION_SEND_MULTIPLE -> return Intent(Intent.ACTION_MAIN)
            else -> return intent
        } ?: return Intent(Intent.ACTION_MAIN)

        val copy = File(cacheDir, "geteilt.dgsliste")
        copy.delete()
        // Without a copy an error says that this file cannot be read.
        runCatching {
            contentResolver.openInputStream(source)?.use { input ->
                copy.outputStream().use(input::copyTo)
            }
        }
        return Intent(Intent.ACTION_VIEW)
            .setDataAndType(Uri.fromFile(copy), "application/octet-stream")
    }
}
