package com.odinvideo.mobile

import android.app.*
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.PowerManager
import android.os.SystemClock
import androidx.compose.runtime.*
import kotlinx.coroutines.*
import java.util.UUID

class ExportService : Service() {
    // Shared on the main thread. Keep the project snapshot out of Binder transactions.
    private class Request(val project: Project, val height: Int) {
        val token = UUID.randomUUID().toString()
        var job: Job? = null
        var cancelled = false
    }

    companion object {
        private const val CHANNEL = "exports"
        private const val ACTIVE = 101
        private const val FINISHED = 102
        private var request by mutableStateOf<Request?>(null)
        val running get() = request != null
        var progress by mutableStateOf<Int?>(null)
            private set
        var result by mutableStateOf<String?>(null)
            private set

        fun dismissResult() { result = null }

        fun start(context: Context, project: Project, height: Int) {
            if (running) return
            result = null
            request = Request(project, height)
            try {
                context.startForegroundService(Intent(context, ExportService::class.java))
            } catch (e: RuntimeException) {
                request = null
                result = "Não foi possível iniciar a exportação. Tente novamente."
                android.util.Log.e("ExportService", "Falha ao iniciar", e)
            }
        }

        fun cancel() {
            request?.run {
                cancelled = true
                job?.cancel()
            }
        }
    }

    private val notifications by lazy { getSystemService(NotificationManager::class.java) }
    private val scope = MainScope()
    private var active: Request? = null

    override fun onBind(intent: Intent?) = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val work = request
        if (intent?.action == "cancel") {
            if (work != null && intent.getStringExtra("token") == work.token) cancel()
            if (work == null) stopSelf(startId)
            return START_NOT_STICKY
        }
        if (work == null) {
            stopSelf(startId)
            return START_NOT_STICKY
        }
        if (work.job != null) return START_NOT_STICKY
        active = work
        work.job = scope.launch {
            var outcome = "Exportação cancelada."
            var lock: PowerManager.WakeLock? = null
            try {
                notifications.createNotificationChannel(NotificationChannel(
                    CHANNEL, "Exportações", NotificationManager.IMPORTANCE_LOW))
                notifications.cancel(FINISHED)
                val type = if (Build.VERSION.SDK_INT >= 35) ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROCESSING
                    else ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
                startForeground(ACTIVE, notification(work), type)
                if (work.cancelled) return@launch
                lock = getSystemService(PowerManager::class.java)
                    .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "EditorMobile:Export")
                lock.acquire(6 * 60 * 60 * 1000L)
                var lastUpdate = SystemClock.elapsedRealtime()
                VideoExporter(applicationContext).export(work.project, work.height) { value ->
                    progress = value
                    val now = SystemClock.elapsedRealtime()
                    if (now - lastUpdate >= 1000) {
                        notifyIfEnabled(ACTIVE, notification(work))
                        lastUpdate = now
                    }
                }
                outcome = "Vídeo salvo na galeria, em Movies/EditorMobile."
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                android.util.Log.e("ExportService", "Falha ao exportar", e)
                outcome = "Falha ao exportar. Confira os arquivos e o espaço disponível."
            } finally {
                if (lock?.isHeld == true) lock.release()
                if (request === work) {
                    request = null
                    progress = null
                    result = outcome
                    active = null
                    stopForeground(STOP_FOREGROUND_REMOVE)
                    stopSelf()
                    notifyIfEnabled(FINISHED, notification(null, outcome))
                }
            }
        }
        return START_NOT_STICKY
    }

    private fun notifyIfEnabled(id: Int, notification: Notification) {
        if (Build.VERSION.SDK_INT >= 33 && checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS)
            != PackageManager.PERMISSION_GRANTED) return
        if (notifications.areNotificationsEnabled()) notifications.notify(id, notification)
    }

    private fun notification(work: Request?, message: String? = null): Notification {
        val open = Intent(this, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        val builder = Notification.Builder(this, CHANNEL)
            .setSmallIcon(android.R.drawable.stat_sys_upload)
            .setContentIntent(PendingIntent.getActivity(this, 0, open, PendingIntent.FLAG_IMMUTABLE))
            .setContentTitle(if (work == null) "Editor Mobile" else "Exportando vídeo")
            .setContentText(message ?: progress?.let { "$it%" } ?: "Preparando vídeo…")
            .setAutoCancel(work == null)
            .setOnlyAlertOnce(true)
        if (work != null) {
            val stop = Intent(this, ExportService::class.java).setAction("cancel")
                .setIdentifier(work.token).putExtra("token", work.token)
            val action = PendingIntent.getService(this, 1, stop, PendingIntent.FLAG_IMMUTABLE)
            builder.setOngoing(true).setProgress(100, progress ?: 0, progress == null)
                .addAction(Notification.Action.Builder(null, "Cancelar", action).build())
            if (Build.VERSION.SDK_INT >= 31) builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        }
        return builder.build()
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        cancel()
        stopSelf()
    }

    override fun onDestroy() {
        scope.cancel()
        if (active != null && request === active) {
            request = null
            progress = null
            result = "Exportação interrompida pelo sistema."
        }
        super.onDestroy()
    }
}
