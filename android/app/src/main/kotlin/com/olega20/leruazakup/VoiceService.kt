package com.olega20.leruazakup

import android.app.*
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import java.lang.ref.WeakReference

class VoiceService : Service() {
    companion object {
        var owner: WeakReference<VoiceBridge>? = null
        private const val CHANNEL = "offline_voice"
        private const val NOTICE = 4813
        private const val STOP = "stop.voice"
    }

    private var session = -1
    private var input: VoiceInput? = null
    private var client: WeakReference<VoiceBridge>? = null
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent == null || intent.action == STOP) {
            finish("off")
            return START_NOT_STICKY
        }
        val id = intent.getIntExtra("session", -1)
        val bridge = owner?.get()
        if (bridge == null || !bridge.owns(id) || !bridge.resumed) {
            bridge?.end("off", id)
            finish("off")
            return START_NOT_STICKY
        }
        if (input != null) return START_NOT_STICKY
        session = id
        client = owner
        try {
            val manager = getSystemService(NotificationManager::class.java)
            if (Build.VERSION.SDK_INT >= 26) {
                manager.createNotificationChannel(NotificationChannel(CHANNEL,
                    "Голосовые команды", NotificationManager.IMPORTANCE_LOW))
                if (manager.getNotificationChannel(CHANNEL).importance == NotificationManager.IMPORTANCE_NONE) {
                    finish("notifications")
                    return START_NOT_STICKY
                }
            }
            val open = PendingIntent.getActivity(this, 0,
                Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or
                    Intent.FLAG_ACTIVITY_CLEAR_TOP), PendingIntent.FLAG_IMMUTABLE)
            val stop = PendingIntent.getService(this, 1,
                Intent(this, VoiceService::class.java).setAction(STOP), PendingIntent.FLAG_IMMUTABLE)
            val notice = NotificationCompat.Builder(this, CHANNEL)
                .setSmallIcon(android.R.drawable.ic_btn_speak_now)
                .setContentTitle("Леруа Закуп · микрофон включён")
                .setContentText("Для команды откройте приложение и повторите фразу")
                .setContentIntent(open).setOngoing(true).setOnlyAlertOnce(true)
                .setDeleteIntent(stop)
                .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
                .addAction(android.R.drawable.ic_media_pause, "Выключить микрофон", stop)
                .build()
            ServiceCompat.startForeground(this, NOTICE, notice,
                if (Build.VERSION.SDK_INT >= 30) ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE else 0)
            input = VoiceInput(this, { bridge.foregroundSince }, { bridge.bias }, { bridge.continuous }) { event, seq, text ->
                if (session == id) {
                    when (event) {
                        "loading", "loaded", "meter", "partial", "partial_nav", "settled_nav", "commit_nav", "eou", "stale", "ready", "timing", "timing_detail", "final" -> client?.get()?.emit(event, id, seq, text)
                        else -> finish(event)
                    }
                }
            }.also { it.start() }
        } catch (_: RuntimeException) {
            finish("microphone")
        }
        return START_NOT_STICKY
    }

    private fun finish(event: String) {
        release(event)
        stopSelf()
    }

    private fun release(event: String) {
        input?.stop()
        input = null
        client?.get()?.end(event, session)
        client = null
        session = -1
        stopForeground(STOP_FOREGROUND_REMOVE)
    }

    override fun onDestroy() {
        release("off")
        super.onDestroy()
    }
}
