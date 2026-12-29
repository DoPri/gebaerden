package gg.prinz.gebaerden

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.Uri
import android.os.Build
import android.os.PersistableBundle
import androidx.core.app.NotificationCompat
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.net.HttpURLConnection
import java.net.MalformedURLException
import java.net.URL
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import kotlin.concurrent.thread
import org.json.JSONObject

/** Fetches a whole package in one job, see ADR 0017. */
class PackageJob : JobService() {
    override fun onStartJob(params: JobParameters): Boolean {
        val run = PackageRun(this, params)
        runs.put(params.jobId, run)?.halt()
        run.begin()
        return true
    }

    // Android ran out of patience or network. True asks for another go.
    override fun onStopJob(params: JobParameters): Boolean {
        runs.remove(params.jobId)?.halt()
        return true
    }

    // Connections always go through whichever network is default now.
    override fun onNetworkChanged(params: JobParameters) = Unit

    companion object {
        private const val AVERAGE_BYTES = 100_000L
        private const val RETRY_AFTER = 10_000L
        private val runs = ConcurrentHashMap<Int, PackageRun>()

        // Clear of small numbers that other libraries hand out.
        private fun jobId(id: String) = 0x40000000 or (id.hashCode() and 0x3fffffff)

        private fun scheduler(context: Context) =
            context.getSystemService(Context.JOB_SCHEDULER_SERVICE) as JobScheduler

        fun start(context: Context, extras: PersistableBundle): Boolean {
            val jobId = jobId(extras.getString("id")!!)
            if (runs.containsKey(jobId)) return true
            // A job that waits for its turn is replaced, a visible app goes first.
            val scheduler = scheduler(context)

            fun job(byUser: Boolean) =
                JobInfo.Builder(jobId, ComponentName(context, PackageJob::class.java))
                    .setExtras(extras)
                    .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
                    .setPersisted(true)
                    .setBackoffCriteria(RETRY_AFTER, JobInfo.BACKOFF_POLICY_LINEAR)
                    .apply {
                        // A regular job would wait for a network that manages all of it in one go.
                        if (byUser && Build.VERSION.SDK_INT >= 34) {
                            setUserInitiated(true)
                            val bytes = extras.getInt("count") * AVERAGE_BYTES
                            setEstimatedNetworkBytes(bytes, JobInfo.NETWORK_BYTES_UNKNOWN.toLong())
                        }
                    }
                    .build()

            // Android only accepts a user-initiated job while its app is visible.
            return scheduler.schedule(job(byUser = true)) == JobScheduler.RESULT_SUCCESS ||
                scheduler.schedule(job(byUser = false)) == JobScheduler.RESULT_SUCCESS
        }

        /** After this returns, nothing is written for [id] any more. */
        fun stop(context: Context, id: String) {
            runs.remove(jobId(id))?.halt()
            scheduler(context).cancel(jobId(id))
            context.getSystemService(NotificationManager::class.java).cancel(jobId(id))
        }

        /** Stops every package that is not in [ids]. */
        fun keep(context: Context, ids: List<String>) {
            for (job in scheduler(context).allPendingJobs) {
                if (job.service.className != PackageJob::class.java.name) continue
                val id = job.extras.getString("id")!!
                if (id !in ids) stop(context, id)
            }
        }

        internal fun over(run: PackageRun, again: Boolean) {
            if (!runs.remove(run.params.jobId, run)) return
            run.service.jobFinished(run.params, again)
            if (Build.VERSION.SDK_INT < 34) run.clearNotification()
        }
    }
}

/** A notification button. Dart reads this log and catches up once it runs. */
class PackageAction : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val id = intent.data?.schemeSpecificPart ?: return
        PackageJob.stop(context, id)
        val log = intent.getStringExtra("log") ?: return
        // On a full device this note is lost, its package goes on with a later start.
        runCatching { FileOutputStream(log, true).use { it.write("${intent.action}\n".toByteArray()) } }
    }
}

internal class PackageRun(val service: PackageJob, val params: JobParameters) {
    private val extras = params.extras
    private val id = extras.getString("id")!!
    private val label = extras.getString("label")!!
    private val log = File(extras.getString("log")!!)
    private val total = extras.getInt("count")
    private val pool = Executors.newFixedThreadPool(CONNECTIONS)
    private val notifications = service.getSystemService(NotificationManager::class.java)
    private val lock = Any()

    @Volatile private var halted = false
    private var done = 0
    private var shownAt = 0L

    // No network or no server, which says nothing about any file.
    @Volatile private var offline = false
    @Volatile private var stuck = false
    private val unanswered = ConcurrentLinkedQueue<File>()
    private val silence = AtomicInteger()

    fun begin() {
        if (Build.VERSION.SDK_INT >= 26) {
            notifications.createNotificationChannel(
                NotificationChannel(CHANNEL, "Downloads", NotificationManager.IMPORTANCE_LOW)
                    .apply { description = "Fortschritt beim Herunterladen" }
            )
        }
        if (Build.VERSION.SDK_INT >= 34) {
            service.setNotification(
                params,
                params.jobId,
                notification(),
                JobService.JOB_END_NOTIFICATION_POLICY_REMOVE,
            )
        } else {
            notifications.notify(params.jobId, notification())
        }
        thread(name = "package") { work() }
    }

    fun halt() {
        synchronized(lock) { halted = true }
        pool.shutdownNow()
    }

    fun clearNotification() = notifications.cancel(params.jobId)

    private fun work() {
        val plan = runCatching { JSONObject(File(extras.getString("plan")!!).readText()) }.getOrNull()
        // Without a plan there is nothing to repeat either.
        if (plan != null) fetchAll(plan)
        synchronized(lock) {
            if (halted) return
            halted = true
        }
        PackageJob.over(this, again = offline && !stuck)
    }

    private fun fetchAll(plan: JSONObject) {
        // Only Android itself may create this app's folder on an SD card.
        service.getExternalFilesDirs(null)
        val folder = File(plan.getString("folder"))
        if (!folder.isDirectory && !folder.mkdirs()) return giveUp(noFolder(folder))
        val settled = HashSet<String>()
        if (log.exists()) {
            log.forEachLine {
                settled += it.substringBefore('\t')
                if (it.endsWith("\tok")) done++
            }
        }
        // Left behind by a run that was killed.
        folder.listFiles { file -> parts in file.name }?.forEach { it.delete() }

        val files = plan.getJSONArray("files")
        for (at in 0 until files.length()) {
            val file = files.getJSONObject(at)
            val name = file.getString("name")
            if (name in settled) continue
            val url = file.getString("url")
            runCatching { pool.execute { fetch(File(folder, name), url) } }
        }
        pool.shutdown()
        runCatching { pool.awaitTermination(Long.MAX_VALUE, TimeUnit.NANOSECONDS) }
        if (!offline && !stuck) unanswered.forEach { settle(it, null, false) }
    }

    // A halted run may still be reading, so a new one needs parts of its own.
    private val parts = ".${params.jobId}."
    private val partSuffix = "$parts${System.nanoTime()}.part"

    private fun fetch(target: File, url: String) {
        if (halted || offline || stuck) return
        if (target.exists()) return settle(target, null, true)

        // An SD card that fills up cuts files short without any error.
        val onCard = onCard(target)
        val spare = if (onCard) CARD_RESERVE else SPARE_BYTES
        if (onCard) obstacle(target, spare)?.let { return giveUp(it) }

        val part = File(target.path + partSuffix)
        for (attempt in 0 until ATTEMPTS) {
            val loaded = try {
                load(url, part)
            } catch (_: MalformedURLException) {
                false
            } catch (_: IOException) {
                part.delete()
                if (halted) return
                // Neither another try nor another file helps.
                obstacle(target, spare)?.let { return giveUp(it) }
                if (!online()) offline = true
                if (offline || stuck) return
                try {
                    Thread.sleep(1000L shl attempt)
                } catch (_: InterruptedException) {
                    return
                }
                continue
            } catch (_: Exception) {
                false
            }
            silence.set(0)
            return settle(target, part.takeIf { loaded }, loaded)
        }
        unanswered += target
        if (silence.incrementAndGet() >= PATIENCE) offline = true
    }

    private fun onCard(file: File) = !file.path.startsWith(service.filesDir.path)

    // Internal storage is never out, it can only lack room for a folder.
    private fun noFolder(folder: File) = if (onCard(folder)) "away" else "full"

    private fun obstacle(target: File, spare: Long) = when {
        !target.parentFile!!.isDirectory -> noFolder(target.parentFile!!)
        target.parentFile!!.usableSpace < spare -> "full"
        else -> null
    }

    /** False when a server will not change its mind. */
    private fun load(url: String, part: File): Boolean {
        val connection = URL(url).openConnection() as HttpURLConnection
        connection.connectTimeout = TIMEOUT
        connection.readTimeout = TIMEOUT
        val code = connection.responseCode
        if (code != 200) {
            connection.disconnect()
            if (code in 400..499 && code != 408 && code != 429) return false
            throw IOException("HTTP $code")
        }
        // Read to its end, a connection then serves another file.
        connection.inputStream.use { input ->
            part.outputStream().use { output ->
                input.copyTo(output)
                // Without this neither errors nor free space of an SD card are known.
                output.fd.sync()
            }
        }
        return true
    }

    private fun online(): Boolean =
        service.getSystemService(ConnectivityManager::class.java).activeNetwork != null

    private fun settle(target: File, part: File?, ok: Boolean) = synchronized(lock) {
        if (halted) {
            part?.delete()
            return@synchronized
        }
        val there = part == null || part.renameTo(target)
        val state = if (ok && there) "ok" else "failed"
        if (!note("${target.name}\t$state")) return@synchronized
        if (state == "ok") done++

        // Android drops updates that come faster.
        val now = System.currentTimeMillis()
        if (now - shownAt >= 1000) {
            shownAt = now
            notifications.notify(params.jobId, notification())
        }
    }

    /** Ends this run. DGS Lernen says so and offers to go on. */
    private fun giveUp(reason: String) = synchronized(lock) {
        if (!halted && !stuck) stuck = note(reason)
    }

    /** False without room for a line. This run then ends and tries again later. */
    private fun note(line: String) = try {
        FileOutputStream(log, true).use { it.write("$line\n".toByteArray()) }
        true
    } catch (_: IOException) {
        offline = true
        false
    }

    private fun notification(): Notification {
        val open = PendingIntent.getActivity(
            service,
            params.jobId,
            Intent(service, MainActivity::class.java).setAction(Intent.ACTION_MAIN),
            PendingIntent.FLAG_IMMUTABLE,
        )
        return NotificationCompat.Builder(service, CHANNEL)
            .setSmallIcon(R.mipmap.ic_launcher_foreground)
            .setContentTitle(label)
            .setContentText("$done von $total")
            .setProgress(total, done, false)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setOnlyAlertOnce(true)
            .setOngoing(true)
            .setContentIntent(open)
            .addAction(0, "Pausieren", button("pause"))
            .addAction(0, "Abbrechen", button("cancel"))
            .build()
    }

    private fun button(action: String): PendingIntent = PendingIntent.getBroadcast(
        service,
        params.jobId,
        Intent(action, Uri.fromParts("package", id, null), service, PackageAction::class.java)
            .putExtra("log", log.path),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
    )

    private companion object {
        const val CHANNEL = "downloads"
        const val CONNECTIONS = 4
        const val ATTEMPTS = 3

        // Files in a row without an answer until a server counts as down.
        const val PATIENCE = 8
        const val TIMEOUT = 30_000
        const val SPARE_BYTES = 5_000_000L
        const val CARD_RESERVE = 20_000_000L
    }
}
