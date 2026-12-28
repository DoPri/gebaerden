package gg.prinz.gebaerden

import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.ComponentName
import android.content.Context
import android.os.Handler
import android.os.Looper
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor.DartEntrypoint
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.TimeUnit

/** Runs backgroundBackup() from lib/main.dart once a day, without a screen. */
class BackupJob : JobService() {
    private var engine: FlutterEngine? = null

    override fun onStartJob(params: JobParameters): Boolean {
        val engine = FlutterEngine(applicationContext)
        this.engine = engine
        val messenger = engine.dartExecutor.binaryMessenger
        BackupFolder.register(messenger, applicationContext)
        MethodChannel(messenger, "gg.prinz.gebaerden/backup").setMethodCallHandler { _, result ->
            result.success(null)
            // An engine cannot be destroyed during its own call.
            Handler(Looper.getMainLooper()).post {
                close()
                jobFinished(params, false)
            }
        }
        engine.dartExecutor.executeDartEntrypoint(
            DartEntrypoint(FlutterInjector.instance().flutterLoader().findAppBundlePath(), "backgroundBackup"),
        )
        return true
    }

    override fun onStopJob(params: JobParameters): Boolean {
        close()
        return false
    }

    private fun close() {
        engine?.destroy()
        engine = null
    }

    companion object {
        private const val ID = 0x20000000

        private fun scheduler(context: Context) = context.getSystemService(JobScheduler::class.java)

        fun schedule(context: Context) {
            // Scheduling again would restart its 24 hours.
            if (scheduler(context).getPendingJob(ID) != null) return
            val job = JobInfo.Builder(ID, ComponentName(context, BackupJob::class.java))
                .setPeriodic(TimeUnit.DAYS.toMillis(1))
                .setPersisted(true)
                .build()
            scheduler(context).schedule(job)
        }

        fun cancel(context: Context) = scheduler(context).cancel(ID)
    }
}
