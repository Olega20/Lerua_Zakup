package com.olega20.leruazakup

import android.Manifest
import android.content.pm.PackageManager
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import androidx.annotation.Keep
import java.io.File
import kotlin.concurrent.thread
import org.json.JSONArray

@Keep
class VoiceInput(
    private val context: android.content.Context,
    private val foregroundSince: () -> Long,
    private val contextBias: () -> VoiceBridge.Bias,
    private val emit: (String, Int, String) -> Unit
) {
    private val main = android.os.Handler(android.os.Looper.getMainLooper())
    @Volatile private var active = true
    fun stop() { active = false }
    private external fun openModel(model: String, vad: String): Long
    private external fun push(handle: Long, samples: ShortArray, count: Int): String?
    private external fun closeModel(handle: Long)
    private external fun setContext(handle: Long, text: ByteArray)

    private fun unpack(name: String): File {
        val file = File.createTempFile("tiny", ".model", context.cacheDir)
        try {
            // Android asset merger expands .gz files and strips the suffix during packaging.
            context.assets.open("tiny/$name").use { stream ->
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

    fun start() {
        emit("loading", 0, "")
        thread(name = "TinyASR") {
            var handle = 0L
            var recorder: AudioRecord? = null
            try {
                handle = load()
                check(handle != 0L)
                main.post { if (active) emit("loaded", 0, "") }
                if (!active || context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) return@thread
                val mono = AudioFormat.CHANNEL_IN_MONO
                val pcm = AudioFormat.ENCODING_PCM_16BIT
                val minimum = AudioRecord.getMinBufferSize(16000, mono, pcm)
                check(minimum > 0)
                val mic = AudioRecord(MediaRecorder.AudioSource.VOICE_RECOGNITION,
                    16000, mono, pcm, maxOf(64000, minimum))
                recorder = mic
                if (!active) return@thread
                val started = android.os.SystemClock.elapsedRealtime()
                mic.startRecording()
                check(mic.recordingState == AudioRecord.RECORDSTATE_RECORDING)
                main.post { if (active) emit("ready", 0, "") }
                val buffer = ShortArray(1600)
                var sequence = 0
                var peak = 0
                var frames = 0L
                var lastMeter = 0L
                var applied: VoiceBridge.Bias? = null
                while (active) {
                    val n = mic.read(buffer, 0, buffer.size)
                    check(n > 0)
                    for (j in 0 until n) peak = maxOf(peak, kotlin.math.abs(buffer[j].toInt()))
                    frames += n
                    if (frames - lastMeter >= 8000) {
                        val level = peak
                        val ticks = (frames / 1600).toInt()
                        main.post { if (active) emit("meter", ticks, level.toString()) }
                        peak = 0
                        lastMeter = frames
                    }
                    if (!active) break
                    val snapshot = contextBias()
                    if (applied !== snapshot) {
                        setContext(handle, snapshot.text.toByteArray(Charsets.UTF_8))
                        applied = snapshot
                    }
                    val events = JSONArray(checkNotNull(push(handle, buffer, n)))
                    for (i in 0 until events.length()) {
                        val event = events.getJSONObject(i)
                        val kind = event.getString("type")
                        if (kind != "commit") {
                            if (kind == "eou" || (kind == "partial" &&
                                (event.optJSONArray("open")?.length() ?: 0) +
                                (event.optJSONArray("tail")?.length() ?: 0) > 0)) {
                                main.post { if (active) emit(kind, 0, "") }
                            }
                            continue
                        }
                        val words = event.getJSONArray("words")
                        // Session timestamps are relative to the first PCM frame. Reject
                        // buffered speech from a previous foreground interval as well.
                        val first = words.optJSONObject(0)?.optDouble("start", -1.0) ?: continue
                        if (first < 0) continue
                        val spoken = started + (first * 1000).toLong()
                        val phrase = (0 until words.length()).joinToString(" ") {
                            words.getJSONObject(it).getString("text")
                        }
                        val seq = ++sequence
                        main.post {
                            if (!active) return@post
                            if (snapshot === contextBias() &&
                                spoken >= maxOf(foregroundSince(), snapshot.since)) emit("final", seq, phrase)
                            else emit("stale", seq, "")
                        }
                    }
                }
            } catch (_: Exception) {
                // Report locally without logging audio or transcripts.
            } catch (_: LinkageError) {
                // Unsupported ABI or missing native library.
            } finally {
                recorder?.release()
                if (handle != 0L) {
                    setContext(handle, ByteArray(0))
                    closeModel(handle)
                }
                val error = if (handle == 0L) "model" else "microphone"
                main.post {

                    if (active) {
                        active = false
                        emit(error, 0, "")
                    }
                }
            }
        }
    }
}
