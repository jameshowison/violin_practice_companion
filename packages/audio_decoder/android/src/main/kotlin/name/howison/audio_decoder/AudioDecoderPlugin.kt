package name.howison.audio_decoder

import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.concurrent.thread

/**
 * Decodes any container the platform can open — mp3, m4a/aac, ogg, flac, and
 * the audio track of an mp4 — to mono `Float32` PCM at the source sample rate,
 * for analysis (in Stringlings, score-to-audio alignment) on the Dart side.
 *
 * Checked 2026-11-17 on dev-android, imported through Stringlings' picker:
 * the 320 kbps stereo Happy Farmer mp3 (71.4 s, 44.1 kHz) aligned to 21
 * anchors spanning 6.66–63.14 s. The iOS decoder, checked earlier with an
 * older aligner, gave 6.87–66.57 s. A wrong sample rate would scale every
 * anchor (48/44.1 is 9%, the SBR trap below is 2x) and push the end past
 * the file.
 *
 * WAV never arrives here: `package:wav` reads it in pure Dart, which is faster
 * than a channel round trip and works under `flutter test`. See
 * `lib/src/audio_decoder_io.dart`.
 *
 * A Flutter plugin: the generated registrant attaches it.
 */
class AudioDecoderPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private var channel: MethodChannel? = null
    private var cacheDir: File? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        cacheDir = binding.applicationContext.cacheDir
        channel = MethodChannel(binding.binaryMessenger, CHANNEL_NAME).also {
            it.setMethodCallHandler(this)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method != "decodeToPcm") {
            result.notImplemented()
            return
        }
        val path = call.argument<String>("path")
        if (path == null) {
            result.error("bad_args", "path is required", null)
            return
        }
        // Whole-file decode is seconds of CPU for a long recording, and this
        // callback runs on the UI thread. The result must be posted back to it.
        thread(name = "audio-decode") {
            try {
                val out = File.createTempFile("pcm_", ".f32", cacheDir)
                val decoded =
                    try {
                        decode(path, out)
                    } catch (e: Throwable) {
                        out.delete()
                        throw e
                    }
                // The samples go back as a file, not in the reply: the
                // channel's codec writes a float array one value at a time
                // into a doubling buffer, which for a 200 s 48 kHz track
                // asked for 64 MB on top of the array and threw
                // OutOfMemoryError on the main thread (2026-12-18). The Dart
                // side reads the file and deletes it.
                postToMain {
                    result.success(
                        mapOf(
                            "sampleRate" to decoded.sampleRate,
                            "samplesPath" to out.absolutePath,
                            "frames" to decoded.frames,
                        )
                    )
                }
            } catch (e: Throwable) {
                // Throwable, so an OutOfMemoryError answers the call rather
                // than leaving the Dart side waiting for ever.
                postToMain { result.error("decode_failed", e.message ?: "$e", path) }
            }
        }
    }

    private fun postToMain(block: () -> Unit) {
        android.os.Handler(android.os.Looper.getMainLooper()).post(block)
    }

    private class Decoded(val frames: Long, val sampleRate: Double)

    /**
     * Pulls PCM out of the first audio track. MediaCodec emits whatever the
     * source's channel count and encoding are, so the mixdown to mono and the
     * conversion to float both happen here — unlike AVFoundation on iOS, there
     * is no way to ask the decoder to do it.
     */
    private fun decode(path: String, out: File): Decoded {
        val extractor = MediaExtractor()
        extractor.setDataSource(path)

        var trackIndex = -1
        var format: MediaFormat? = null
        for (i in 0 until extractor.trackCount) {
            val candidate = extractor.getTrackFormat(i)
            if (candidate.getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true) {
                trackIndex = i
                format = candidate
                break
            }
        }
        if (trackIndex < 0 || format == null) {
            extractor.release()
            // An imported video with no audio track is a real case; the Dart
            // side turns this into "plays, but cannot drive the highlight".
            throw IllegalStateException("The file has no audio track.")
        }

        extractor.selectTrack(trackIndex)
        // The container's claim. Only a starting guess: see the output-format
        // branch below, which replaces both with what the decoder emits.
        var sampleRate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
        var channels =
            if (format.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) {
                format.getInteger(MediaFormat.KEY_CHANNEL_COUNT).coerceAtLeast(1)
            } else {
                1
            }

        val codec = MediaCodec.createDecoderByType(format.getString(MediaFormat.KEY_MIME)!!)
        codec.configure(format, null, null, 0)
        codec.start()

        // Mixed to mono chunk by chunk and streamed to [out], so memory
        // stays one chunk whatever the length. Holding the PCM bytes and
        // converting at the end kept the file about four times over (bytes,
        // their copy, the interleaved floats, the mixdown) and ran a 200 s
        // stereo 48 kHz mp3 out of a 192 MB heap (2026-12-18).
        val mono = MonoWriter(FileOutputStream(out))
        val info = MediaCodec.BufferInfo()
        var sawInputEnd = false
        var sawOutputEnd = false
        var pcmEncoding = AudioFormatEncoding.PCM_16BIT

        try {
            while (!sawOutputEnd) {
                if (!sawInputEnd) {
                    val inputIndex = codec.dequeueInputBuffer(TIMEOUT_US)
                    if (inputIndex >= 0) {
                        val buffer = codec.getInputBuffer(inputIndex)!!
                        val size = extractor.readSampleData(buffer, 0)
                        if (size < 0) {
                            codec.queueInputBuffer(
                                inputIndex, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM
                            )
                            sawInputEnd = true
                        } else {
                            codec.queueInputBuffer(inputIndex, 0, size, extractor.sampleTime, 0)
                            extractor.advance()
                        }
                    }
                }

                val outputIndex = codec.dequeueOutputBuffer(info, TIMEOUT_US)
                when {
                    outputIndex >= 0 -> {
                        val buffer = codec.getOutputBuffer(outputIndex)!!
                        if (info.size > 0) {
                            buffer.limit(info.offset + info.size)
                            buffer.position(info.offset)
                            buffer.order(ByteOrder.nativeOrder())
                            if (pcmEncoding == AudioFormatEncoding.PCM_FLOAT) {
                                mono.appendFloat(buffer, channels)
                            } else {
                                mono.appendPcm16(buffer, channels)
                            }
                        }
                        codec.releaseOutputBuffer(outputIndex, false)
                        if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) {
                            sawOutputEnd = true
                        }
                    }
                    outputIndex == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        // Devices differ on whether they emit 16-bit or float
                        // PCM, and the real answer only arrives here — the
                        // input format does not state it.
                        val out = codec.outputFormat
                        pcmEncoding = AudioFormatEncoding.of(out)
                        // HE-AAC (SBR) and parametric stereo are signalled
                        // at HALF the rate and with one channel in the
                        // container, and decode to twice the rate and two
                        // channels. Trusting the container there reports
                        // 22.05 kHz for 44.1 kHz PCM, which stretches every
                        // alignment anchor by 2x — a wrong-but-plausible
                        // result rather than a failure.
                        if (out.containsKey(MediaFormat.KEY_SAMPLE_RATE)) {
                            sampleRate = out.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                        }
                        if (out.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) {
                            channels = out.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                                .coerceAtLeast(1)
                        }
                    }
                }
            }
        } finally {
            mono.close()
            codec.stop()
            codec.release()
            extractor.release()
        }

        return Decoded(mono.frames, sampleRate.toDouble())
    }

    private enum class AudioFormatEncoding {
        PCM_16BIT,
        PCM_FLOAT;

        companion object {
            fun of(format: MediaFormat): AudioFormatEncoding {
                if (!format.containsKey(MediaFormat.KEY_PCM_ENCODING)) return PCM_16BIT
                // android.media.AudioFormat.ENCODING_PCM_FLOAT == 4
                return if (format.getInteger(MediaFormat.KEY_PCM_ENCODING) == 4) {
                    PCM_FLOAT
                } else {
                    PCM_16BIT
                }
            }
        }
    }

    companion object {
        private const val CHANNEL_NAME = "audio_decoder"
        private const val TIMEOUT_US = 10_000L
    }
}

/**
 * Mono `Float32` samples in native byte order, written one decoder output
 * chunk at a time. Averages channels rather than taking the first: a
 * recording with the instrument panned to one side would otherwise analyse
 * as near-silence.
 *
 * Kept to plain loops on purpose: two denser versions of this mixdown sent
 * the Kotlin K2 compiler into a diagnostics loop at full CPU (2026-12-18).
 */
private class MonoWriter(private val stream: FileOutputStream) {
    private var scratch = ByteBuffer.allocate(0)
    var frames = 0L
        private set

    /** [bytes] is positioned on the chunk, in native byte order. */
    fun appendPcm16(bytes: ByteBuffer, channels: Int) {
        val shorts = bytes.asShortBuffer()
        val count = shorts.remaining() / channels
        val target = room(count)
        val scale = 1f / (32768f * channels)
        var frame = 0
        while (frame < count) {
            var sum = 0f
            var c = 0
            while (c < channels) {
                sum += shorts.get().toFloat()
                c++
            }
            target.putFloat(sum * scale)
            frame++
        }
        flush(target, count)
    }

    /** [bytes] is positioned on the chunk, in native byte order. */
    fun appendFloat(bytes: ByteBuffer, channels: Int) {
        val floats = bytes.asFloatBuffer()
        val count = floats.remaining() / channels
        val target = room(count)
        val scale = 1f / channels
        var frame = 0
        while (frame < count) {
            var sum = 0f
            var c = 0
            while (c < channels) {
                sum += floats.get()
                c++
            }
            target.putFloat(sum * scale)
            frame++
        }
        flush(target, count)
    }

    fun close() {
        stream.close()
    }

    private fun room(count: Int): ByteBuffer {
        val needed = count * 4
        if (scratch.capacity() < needed) {
            scratch = ByteBuffer.allocate(needed).order(ByteOrder.nativeOrder())
        }
        scratch.clear()
        return scratch
    }

    private fun flush(target: ByteBuffer, count: Int) {
        stream.write(target.array(), 0, count * 4)
        frames += count
    }
}
