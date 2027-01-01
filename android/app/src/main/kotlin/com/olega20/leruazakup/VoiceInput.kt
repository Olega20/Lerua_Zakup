package com.olega20.leruazakup

import android.Manifest
import android.app.Activity
import android.content.pm.PackageManager
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import androidx.annotation.Keep
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import kotlin.concurrent.thread
import org.json.JSONArray

@Keep
class VoiceInput(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "lerua_zakup/voice")
    private external fun openModel(model: String, vad: String): Long
    private external fun push(handle: Long, samples: ShortArray, count: Int): String?
    private external fun closeModel(handle: Long)

    @Volatile private var active: Int? = null
    private var waiting: Int? = null
    private var resumed = false
    private var running = false

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
                    val id = call.arguments as Int
                    if (!resumed || running || waiting != null) {
                        result.error("busy", null, null)
                        return@setMethodCallHandler
                    }
                    if (permitted()) start(id) else {
                        waiting = id
                        activity.requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), 4812)
                    }
                }
                "stop" -> stop()
                else -> return@setMethodCallHandler result.notImplemented()
            }
            result.success(null)
        }
    }

    private fun permitted() = activity.checkSelfPermission(Manifest.permission.RECORD_AUDIO) ==
        PackageManager.PERMISSION_GRANTED

    fun permissionResult() {
        val id = waiting ?: return
        if (!permitted()) {
            waiting = null
            emit("denied", id)
        } else if (resumed) resume()
    }

    fun resume() {
        resumed = true
        val id = waiting ?: return
        if (permitted()) {
            waiting = null
            start(id)
        }
    }

    fun pause() {
        resumed = false
        active?.let { emit("off", it) }
        active = null
    }

    fun stop() {
        waiting?.let { emit("off", it) }
        waiting = null
        active = null
    }

    private fun emit(event: String, id: Int, seq: Int = 0, text: String = "") {
        channel.invokeMethod(event, listOf(id, seq, text))
    }

    private fun unpack(name: String): File {
        val file = File.createTempFile("tiny", ".model", activity.cacheDir)
        try {
            // Android asset merger expands .gz files and strips the suffix during packaging.
            activity.assets.open("tiny/$name").use { stream ->
                file.outputStream().use { stream.copyTo(it) }
            }
            return file
        } catch (error: Throwable) {
            file.delete()
            throw error
        }
    }

    private fun load(): Long {
        System.loadLibrary("commands")
        val model = unpack("en-ru-uk.tzf")
        try {
            val vad = unpack("silero_vad.onnx")
            try {
                return openModel(model.path, vad.path)
            } finally { vad.delete() }
        } finally { model.delete() }
    }

    private fun start(id: Int) {
        active = id
        running = true
        thread(name = "TinyASR") {
            var handle = 0L
            var recorder: AudioRecord? = null
            try {
                handle = load()
                check(handle != 0L)
                if (active != id || !permitted()) return@thread
                val mono = AudioFormat.CHANNEL_IN_MONO
                val pcm = AudioFormat.ENCODING_PCM_16BIT
                val minimum = AudioRecord.getMinBufferSize(16000, mono, pcm)
                check(minimum > 0)
                val mic = AudioRecord(MediaRecorder.AudioSource.VOICE_RECOGNITION,
                    16000, mono, pcm, maxOf(64000, minimum))
                recorder = mic
                if (active != id) return@thread
                mic.startRecording()
                check(mic.recordingState == AudioRecord.RECORDSTATE_RECORDING)
                activity.runOnUiThread { if (active == id) emit("ready", id) }
                val buffer = ShortArray(1600)
                var sequence = 0
                while (active == id) {
                    val n = mic.read(buffer, 0, buffer.size)
                    check(n > 0)
                    val events = JSONArray(push(handle, buffer, n) ?: continue)
                    for (i in 0 until events.length()) {
                        val event = events.getJSONObject(i)
                        if (event.getString("type") != "commit") continue
                        val words = event.getJSONArray("words")
                        val phrase = (0 until words.length()).joinToString(" ") {
                            words.getJSONObject(it).getString("text")
                        }
                        val seq = ++sequence
                        activity.runOnUiThread { if (active == id) emit("final", id, seq, phrase) }
                    }
                }
            } catch (_: Exception) {
                // Report locally without logging audio or transcripts.
            } catch (_: LinkageError) {
                // Unsupported ABI or missing native library.
            } finally {
                recorder?.release()
                if (handle != 0L) closeModel(handle)
                val error = if (handle == 0L) "model" else "microphone"
                activity.runOnUiThread {
                    running = false
                    if (active == id) {
                        active = null
                        emit(error, id)
                    }
                }
            }
        }
    }
}
