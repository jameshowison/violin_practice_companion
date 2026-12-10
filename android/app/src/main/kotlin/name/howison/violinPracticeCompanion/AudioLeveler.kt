package name.howison.violinPracticeCompanion

import android.content.Context
import android.media.MediaMetadataRetriever
import android.net.Uri
import androidx.annotation.OptIn
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.audio.AudioProcessor
import androidx.media3.common.audio.BaseAudioProcessor
import androidx.media3.common.util.UnstableApi
import androidx.media3.transformer.AudioEncoderSettings
import androidx.media3.transformer.Composition
import androidx.media3.transformer.DefaultEncoderFactory
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.Effects
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ExportResult
import androidx.media3.transformer.Transformer
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.nio.ByteBuffer
import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.log10
import kotlin.math.pow
import kotlin.math.roundToInt

/**
 * Writes a copy of a recording with its sound turned up or down by `gainDb`
 * — the Android half of the iOS plugin's `levelAudio` (see
 * `ios/Runner/MediaToolsPlugin.swift`, and `lib/services/loudness_normalizer_io.dart`
 * for the caller, which measured the recording).
 *
 * Media3 Transformer decodes the audio, runs it through [LimiterProcessor]
 * (the gain, then a [PeakLimiter]) and encodes AAC into an MPEG-4 file; a
 * picture it has no effect to apply to is copied (transmuxed) as it was.
 */
@OptIn(UnstableApi::class)
class AudioLeveler(private val context: Context) {

    /** Runs on the main thread: Transformer must be built and started on a Looper thread. */
    fun handle(call: MethodCall, result: MethodChannel.Result) {
        val source = call.argument<String>("source")
        val destination = call.argument<String>("destination")
        val gainDb = call.argument<Double>("gainDb")
        if (source == null || destination == null || gainDb == null) {
            result.error("bad_args", "source, destination and gainDb are required", null)
            return
        }
        val bitRatePerChannel = call.argument<Int>("bitRatePerChannel") ?: 80_000
        val ceilingDb = call.argument<Double>("ceilingDb") ?: PeakLimiter.DEFAULT_CEILING_DB
        // How far ahead to move the sound, as the caller measured it on a
        // first copy (`advanceFrames` at `advanceRate` Hz): this pipeline's
        // AAC came out 448 frames late on the emulator (2026-12-10).
        val advanceFrames = call.argument<Number>("advanceFrames")?.toDouble() ?: 0.0
        val advanceRate = call.argument<Number>("advanceRate")?.toDouble() ?: 0.0

        val before = try {
            probe(source)
        } catch (e: Exception) {
            result.error("level_failed", "Couldn't read the file: ${e.message}", source)
            return
        }
        if (!before.hasAudio) {
            result.error("level_failed", "The file has no audio track.", source)
            return
        }

        File(destination).delete()
        val gain = LimiterProcessor(gainDb, ceilingDb, advanceFrames, advanceRate)
        val encoderFactory = DefaultEncoderFactory.Builder(context)
            .setRequestedAudioEncoderSettings(
                AudioEncoderSettings.Builder()
                    .setBitrate(bitRatePerChannel * before.channels.coerceIn(1, 2))
                    .build()
            )
            .setEnableFallback(true)
            .build()
        val transformer = Transformer.Builder(context)
            .setAudioMimeType(MimeTypes.AUDIO_AAC)
            .setEncoderFactory(encoderFactory)
            .addListener(object : Transformer.Listener {
                override fun onCompleted(composition: Composition, exportResult: ExportResult) {
                    val problem = verify(destination, before)
                    if (problem != null) {
                        File(destination).delete()
                        result.error("level_failed", problem, source)
                        return
                    }
                    result.success(
                        mapOf(
                            "bytes" to File(destination).length(),
                            "clipped" to gain.clipped,
                            "limitedDb" to gain.limitedDb,
                        )
                    )
                }

                override fun onError(
                    composition: Composition,
                    exportResult: ExportResult,
                    exportException: ExportException,
                ) {
                    File(destination).delete()
                    result.error(
                        "level_failed", exportException.message ?: "$exportException", source
                    )
                }
            })
            .build()

        val item = EditedMediaItem.Builder(MediaItem.fromUri(Uri.fromFile(File(source))))
            .setEffects(Effects(listOf<AudioProcessor>(gain), listOf()))
            .build()
        try {
            transformer.start(item, destination)
        } catch (e: Exception) {
            File(destination).delete()
            result.error("level_failed", e.message ?: "$e", source)
        }
    }

    /**
     * The gain and the [PeakLimiter], on whatever PCM the decoder hands it
     * (16-bit or float), giving the same back. The limiter holds frames back
     * while it looks ahead, so a call can give back fewer than it took, and
     * every frame keeps its place, so the timing is unchanged.
     */
    private class LimiterProcessor(
        private val gainDb: Double,
        private val ceilingDb: Double,
        private val advanceFrames: Double,
        private val advanceRate: Double,
    ) : BaseAudioProcessor() {
        private var limiter: PeakLimiter? = null
        private var input = FloatArray(0)
        private var output = FloatArray(0)

        @Volatile
        var clipped = 0L
            private set

        @Volatile
        var limitedDb = 0.0
            private set

        override fun onConfigure(
            inputAudioFormat: AudioProcessor.AudioFormat
        ): AudioProcessor.AudioFormat {
            val encoding = inputAudioFormat.encoding
            if (encoding != C.ENCODING_PCM_16BIT && encoding != C.ENCODING_PCM_FLOAT) {
                throw AudioProcessor.UnhandledAudioFormatException(inputAudioFormat)
            }
            return inputAudioFormat
        }

        override fun onFlush() {
            val rate = inputAudioFormat.sampleRate.toDouble()
            limiter = PeakLimiter(
                inputAudioFormat.channelCount,
                rate,
                gainDb,
                ceilingDb,
                if (advanceRate > 0) (advanceFrames * rate / advanceRate).roundToInt() else 0,
            )
        }

        override fun onReset() {
            limiter = null
        }

        private val isFloat get() = inputAudioFormat.encoding == C.ENCODING_PCM_FLOAT

        override fun queueInput(inputBuffer: ByteBuffer) {
            val limiter = limiter ?: return
            val bytesPerSample = if (isFloat) 4 else 2
            val count = inputBuffer.remaining() / bytesPerSample
            if (count == 0) return
            if (input.size < count) input = FloatArray(count)
            if (isFloat) {
                for (i in 0 until count) input[i] = inputBuffer.float
            } else {
                for (i in 0 until count) input[i] = inputBuffer.short / 32768f
            }
            ensureOutput(count)
            write(limiter.process(input, count / limiter.channels, output), limiter)
        }

        // No onQueueEndOfStream: the frames the limiter still holds (its last
        // 5 ms, plus `advance`) are let go. Output handed over at the end of
        // the stream lost the export's last ~116 ms in Media3 1.9.2 (the
        // copy came out 3.91 s for 4.03 s, emulator, 2026-12-10); without it
        // the copy is full length and only that silent-in-practice tail goes.

        private fun ensureOutput(samples: Int) {
            if (output.size < samples) output = FloatArray(samples)
        }

        private fun write(samples: Int, limiter: PeakLimiter) {
            clipped = limiter.clipped
            limitedDb = limiter.maxReductionDb
            if (samples == 0) return
            val bytesPerSample = if (isFloat) 4 else 2
            val out = replaceOutputBuffer(samples * bytesPerSample)
            if (isFloat) {
                for (i in 0 until samples) out.putFloat(output[i])
            } else {
                for (i in 0 until samples) {
                    out.putShort((output[i] * 32768f).roundToInt().coerceIn(-32768, 32767).toShort())
                }
            }
            out.flip()
        }
    }

    private class Probe(
        val hasAudio: Boolean,
        val hasVideo: Boolean,
        val channels: Int,
        val durationMs: Long,
    )

    private fun probe(path: String): Probe {
        val retriever = MediaMetadataRetriever()
        try {
            retriever.setDataSource(path)
            var channels = 2
            val extractor = android.media.MediaExtractor()
            try {
                extractor.setDataSource(path)
                for (i in 0 until extractor.trackCount) {
                    val f = extractor.getTrackFormat(i)
                    if (f.getString(android.media.MediaFormat.KEY_MIME)?.startsWith("audio/") == true &&
                        f.containsKey(android.media.MediaFormat.KEY_CHANNEL_COUNT)
                    ) {
                        channels = f.getInteger(android.media.MediaFormat.KEY_CHANNEL_COUNT)
                        break
                    }
                }
            } finally {
                extractor.release()
            }
            return Probe(
                hasAudio = retriever.extractMetadata(
                    MediaMetadataRetriever.METADATA_KEY_HAS_AUDIO
                ) == "yes",
                hasVideo = retriever.extractMetadata(
                    MediaMetadataRetriever.METADATA_KEY_HAS_VIDEO
                ) == "yes",
                channels = channels,
                durationMs = retriever.extractMetadata(
                    MediaMetadataRetriever.METADATA_KEY_DURATION
                )?.toLongOrNull() ?: 0,
            )
        } finally {
            retriever.release()
        }
    }

    /** Null if [destination] is a faithful replacement for the file [before] describes. */
    private fun verify(destination: String, before: Probe): String? {
        val after = try {
            probe(destination)
        } catch (e: Exception) {
            return "The new file can't be read: ${e.message}"
        }
        if (abs(after.durationMs - before.durationMs) > 100) {
            return "The new file is ${after.durationMs - before.durationMs} ms off the original's length."
        }
        if (!after.hasAudio) return "The new file lost its audio track."
        if (before.hasVideo && !after.hasVideo) return "The new file lost its picture."
        return null
    }
}

/**
 * Applies a gain, then holds every sample under a ceiling by turning the
 * sound down smoothly just before each peak and back up after it: what lets
 * a quiet recording with a few sharp peaks (a bumped microphone) be brought
 * up to the target loudness. `PeakLimiter` in `ios/Runner/MediaToolsPlugin.swift`
 * is the same algorithm, line for line; change both together.
 *
 * For each frame, the gain it needs is ceiling / (gain × its largest
 * channel), or 1. The limiter takes the least of that over the next
 * `lookahead` frames (5 ms), averages that over the same span, so a dip
 * becomes a straight ramp down that reaches its depth on the peak, and lets
 * it recover no faster than an 80 ms release. The channels move together, so
 * the stereo picture stays put.
 *
 * Looking ahead means a frame comes back `lookahead − 1` frames after it went
 * in; [finish] returns the last ones. The caller writes them out in order, so
 * every frame keeps its place and the timing is unchanged. With no peak over
 * the ceiling the gain stays exactly 1, and the output is the plain gain.
 *
 * [advance] moves the sound that many frames earlier, for an encoder that
 * delays it: the first [advance] frames are dropped, and [finish] ends with
 * as many frames of silence, so the count still matches the input's.
 */
class PeakLimiter(
    val channels: Int,
    sampleRate: Double,
    gainDb: Double,
    ceilingDb: Double,
    private val advance: Int = 0,
) {
    companion object {
        /** Leaves room for the AAC encoder, which can overshoot a sample peak. */
        const val DEFAULT_CEILING_DB = -1.0
        const val LOOKAHEAD_SECONDS = 0.005
        const val RELEASE_SECONDS = 0.08
    }

    private val gain = 10.0.pow(gainDb / 20)
    private val ceiling = 10.0.pow(ceilingDb / 20)
    private val lookahead = maxOf(1, (sampleRate * LOOKAHEAD_SECONDS).roundToInt())
    private val release = 1 - exp(-1 / (sampleRate * RELEASE_SECONDS))

    /** The last `lookahead` input frames, by frame index modulo `lookahead`. */
    private val frames = FloatArray(lookahead * channels)

    /** The windowed minima, likewise, and their running sum. */
    private val minima = DoubleArray(lookahead) { 1.0 }
    private var minimaSum = lookahead.toDouble()

    /** A monotonic queue of (frame, needed gain) for the sliding minimum. */
    private val queueFrame = LongArray(lookahead + 1)
    private val queueGain = DoubleArray(lookahead + 1)
    private var queueHead = 0
    private var queueCount = 0
    private var envelope = 1.0
    private var taken = 0L
    private var lowest = 1.0

    /** Samples clamped at full scale after limiting; 0 unless the ceiling is above it. */
    var clipped = 0L
        private set

    /** The most any moment was turned down, in dB (0 if none was). */
    val maxReductionDb: Double get() = -20 * log10(lowest)

    /** How many samples [finish] will give back, at most. */
    val heldBack: Int get() = (lookahead - 1 + advance) * channels

    /**
     * Takes [count] interleaved frames from [input], writes the frames that
     * are ready to [output] (which must have room for as many), and returns
     * how many samples it wrote.
     */
    fun process(input: FloatArray, count: Int, output: FloatArray): Int {
        var written = 0
        for (f in 0 until count) {
            written = step(input, f * channels, output, written)
        }
        return written
    }

    /** Writes the frames still held back: call once, after the last [process]. */
    fun finish(output: FloatArray): Int {
        val silence = FloatArray(channels)
        var written = 0
        repeat(lookahead - 1) { written = step(silence, 0, output, written) }
        repeat(minOf(advance.toLong(), taken - (lookahead - 1)).toInt() * channels) {
            output[written++] = 0f
        }
        return written
    }

    private fun step(input: FloatArray, offset: Int, output: FloatArray, written: Int): Int {
        val n = taken
        taken++
        val slot = (n % lookahead).toInt()
        var peak = 0.0
        for (c in 0 until channels) {
            val v = input[offset + c]
            frames[slot * channels + c] = v
            peak = maxOf(peak, abs(v).toDouble())
        }
        val loud = peak * gain
        val needed = if (loud > ceiling) ceiling / loud else 1.0

        // The least needed gain over the last `lookahead` frames.
        while (queueCount > 0) {
            val back = (queueHead + queueCount - 1) % queueGain.size
            if (queueGain[back] < needed) break
            queueCount--
        }
        val tail = (queueHead + queueCount) % queueGain.size
        queueFrame[tail] = n
        queueGain[tail] = needed
        queueCount++
        while (queueFrame[queueHead] <= n - lookahead) {
            queueHead = (queueHead + 1) % queueGain.size
            queueCount--
        }
        val windowMin = queueGain[queueHead]

        minimaSum += windowMin - minima[slot]
        minima[slot] = windowMin

        // Frame n − (lookahead − 1) has now seen every frame up to n.
        val out = n - (lookahead - 1)
        if (out < 0) return written
        val smoothed = minimaSum / lookahead
        envelope = minOf(smoothed, envelope + (1 - envelope) * release)
        if (envelope < lowest) lowest = envelope
        val g = gain * envelope
        if (out < advance) return written
        val outSlot = (out % lookahead).toInt()
        var w = written
        for (c in 0 until channels) {
            var v = frames[outSlot * channels + c] * g
            if (v > 1) {
                v = 1.0
                clipped++
            } else if (v < -1) {
                v = -1.0
                clipped++
            }
            output[w++] = v.toFloat()
        }
        return w
    }
}
