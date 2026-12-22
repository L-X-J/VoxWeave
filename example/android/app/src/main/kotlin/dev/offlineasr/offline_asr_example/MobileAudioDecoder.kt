package dev.offlineasr.offline_asr_example

import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.os.SystemClock
import java.io.Closeable
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sin

internal class IncompleteMobileAudio : IllegalStateException("Decoded audio is shorter than the source track.")

internal object MobileAudioDecoder {
    private const val sampleRate = 16000
    private const val dequeueTimeoutUs = 10000L

    fun decode(input: File, output: File) {
        require(input.isFile && input != output)
        val extractor = MediaExtractor()
        try {
            // Pass an already-open local file, with exact bounds, to the extractor.
            FileInputStream(input).use { source ->
                extractor.setDataSource(source.fd, 0, input.length())
            }
            val track = (0 until extractor.trackCount).firstOrNull {
                extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true
            } ?: error("No local audio track.")
            val format = extractor.getTrackFormat(track)
            val mime = format.getString(MediaFormat.KEY_MIME) ?: error("No audio codec.")
            extractor.selectTrack(track)
            val codec = MediaCodec.createDecoderByType(mime)
            try {
                codec.configure(format, null, null, 0)
                codec.start()
                WaveWriter(output).use { writer ->
                    val packetSpanUs = drain(extractor, codec, writer)
                    val declaredUs = if (format.containsKey(MediaFormat.KEY_DURATION)) {
                        format.getLong(MediaFormat.KEY_DURATION)
                    } else {
                        0L
                    }
                    // Variable-bitrate MP3 headers can have inaccurate durations.
                    // Prefer the timestamp span of the packets actually read in that case.
                    val expectedUs = if (mime == "audio/mpeg" && packetSpanUs > 0) {
                        packetSpanUs
                    } else {
                        max(declaredUs, packetSpanUs)
                    }
                    writer.finish(expectedUs)
                }
            } finally {
                codec.release()
            }
        } finally {
            extractor.release()
        }
    }

    private fun drain(extractor: MediaExtractor, codec: MediaCodec, writer: WaveWriter): Long {
        val info = MediaCodec.BufferInfo()
        var inputEnded = false
        var exhausted = false
        var outputEnded = false
        var sampler: PcmSampler? = null
        var lastProgress = SystemClock.elapsedRealtime()
        var firstPacketUs: Long? = null
        var lastPacketUs = 0L
        while (!outputEnded) {
            var queued = 0
            while (!inputEnded && queued < 8) {
                val index = codec.dequeueInputBuffer(0)
                if (index < 0) break
                val size = if (exhausted) {
                    -1
                } else {
                    val buffer = codec.getInputBuffer(index) ?: error("Missing codec input buffer.")
                    buffer.clear()
                    extractor.readSampleData(buffer, 0)
                }
                if (size < 0) {
                    codec.queueInputBuffer(index, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                    inputEnded = true
                } else {
                    val timestampUs = extractor.sampleTime
                    if (timestampUs >= 0) {
                        if (firstPacketUs == null) firstPacketUs = timestampUs
                        lastPacketUs = timestampUs
                    }
                    codec.queueInputBuffer(index, 0, size, timestampUs, 0)
                    exhausted = !extractor.advance()
                }
                queued++
                lastProgress = SystemClock.elapsedRealtime()
            }

            var waitUs = if (inputEnded || queued == 0) dequeueTimeoutUs else 0L
            for (attempt in 0 until 16) {
                val index = codec.dequeueOutputBuffer(info, waitUs)
                waitUs = 0L
                if (index == MediaCodec.INFO_TRY_AGAIN_LATER) break
                if (index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                    val format = PcmFormat(codec.outputFormat)
                    if (sampler?.format != format) {
                        sampler?.finish()
                        sampler = PcmSampler(format, writer)
                    }
                    continue
                }
                if (index < 0) continue
                try {
                    if (info.size > 0 && info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0) {
                        val buffer = codec.getOutputBuffer(index) ?: error("Missing codec output buffer.")
                        buffer.clear()
                        buffer.limit(info.offset + info.size)
                        buffer.position(info.offset)
                        val frameSampler = sampler ?: PcmSampler(PcmFormat(codec.getOutputFormat(index)), writer)
                        frameSampler.consume(buffer.order(ByteOrder.nativeOrder()))
                        sampler = frameSampler
                    }
                    outputEnded = info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
                } finally {
                    codec.releaseOutputBuffer(index, false)
                }
                lastProgress = SystemClock.elapsedRealtime()
                if (outputEnded) break
            }
            check(SystemClock.elapsedRealtime() - lastProgress < 20_000) { "Local audio decoder stalled." }
        }
        sampler?.finish()
        return lastPacketUs - (firstPacketUs ?: lastPacketUs)
    }

    private data class PcmFormat(val channels: Int, val rate: Int, val encoding: Int) {
        constructor(format: MediaFormat) : this(
            format.getInteger(MediaFormat.KEY_CHANNEL_COUNT),
            format.getInteger(MediaFormat.KEY_SAMPLE_RATE),
            if (format.containsKey(MediaFormat.KEY_PCM_ENCODING)) {
                format.getInteger(MediaFormat.KEY_PCM_ENCODING)
            } else {
                AudioFormat.ENCODING_PCM_16BIT
            },
        )
    }

    private class PcmSampler(val format: PcmFormat, private val writer: WaveWriter) {
        private val floatingPoint = format.encoding == AudioFormat.ENCODING_PCM_FLOAT
        private val bytesPerFrame = format.channels * if (floatingPoint) 4 else 2
        private val resampler = if (format.rate == sampleRate) null else Resampler(format.rate, writer)

        init {
            require(format.channels in 1..32 && format.rate in 1000..384000)
            require(floatingPoint || format.encoding == AudioFormat.ENCODING_PCM_16BIT)
        }

        fun consume(buffer: ByteBuffer) {
            require(buffer.remaining() % bytesPerFrame == 0)
            while (buffer.hasRemaining()) {
                var sum = 0.0
                repeat(format.channels) {
                    sum += if (floatingPoint) buffer.float.toDouble() * 32768.0 else buffer.short.toDouble()
                }
                val mono = sum / format.channels
                if (resampler == null) writer.write(mono) else resampler.add(mono)
            }
        }

        fun finish() {
            resampler?.finish()
        }
    }

    // A short polyphase windowed-sinc filter avoids aliasing when downsampling.
    // Only the frames around the next output sample are kept in memory.
    private class Resampler(private val inputRate: Int, private val writer: WaveWriter) {
        private val radius = 24
        private val phaseCount = 128
        private val history = DoubleArray(radius * 4)
        private val filter = makeFilter()
        private var inputFrames = 0L
        private var outputFrames = 0L

        private fun makeFilter(): Array<DoubleArray> {
            val cutoff = 0.94 * min(1.0, sampleRate.toDouble() / inputRate)
            return Array(phaseCount) { phase ->
                val taps = DoubleArray(radius * 2) { tap ->
                    val distance = tap - radius + 1 - phase.toDouble() / phaseCount
                    val window = 0.5 + 0.5 * cos(PI * distance / radius)
                    val angle = PI * cutoff * distance
                    if (angle == 0.0) cutoff * window else cutoff * window * sin(angle) / angle
                }
                val gain = taps.sum()
                for (i in taps.indices) taps[i] /= gain
                taps
            }
        }

        fun add(value: Double) {
            history[(inputFrames % history.size).toInt()] = value
            inputFrames++
            while (outputFrames * inputRate / sampleRate + radius < inputFrames) {
                writeSample()
            }
        }

        fun finish() {
            while (outputFrames * inputRate < inputFrames * sampleRate) writeSample()
        }

        private fun writeSample() {
            val position = outputFrames * inputRate
            val center = position / sampleRate
            val phase = (position % sampleRate * phaseCount / sampleRate).toInt()
            val taps = filter[phase]
            var value = 0.0
            for (i in taps.indices) {
                val index = center - radius + 1 + i
                if (index >= 0 && index < inputFrames) {
                    value += taps[i] * history[(index % history.size).toInt()]
                }
            }
            writer.write(value)
            outputFrames++
        }
    }

    private class WaveWriter(private val path: File) : Closeable {
        private val output = FileOutputStream(path)
        private val buffer = ByteArray(8192)
        private var used = 0
        private var samples = 0L

        init {
            output.write(ByteArray(44))
        }

        fun write(sample: Double) {
            val value = sample.roundToInt().coerceIn(-32768, 32767)
            buffer[used++] = value.toByte()
            buffer[used++] = (value shr 8).toByte()
            samples++
            if (used == buffer.size) flush()
        }

        private fun flush() {
            output.write(buffer, 0, used)
            used = 0
        }

        fun finish(expectedUs: Long) {
            val byteCount = samples * 2
            require(byteCount in 2..(0xffffffffL - 36)) { "Decoded WAV is empty or too large." }
            val durationUs = samples * 1_000_000 / sampleRate
            val toleranceUs = (expectedUs / 1000).coerceIn(100_000L, 500_000L)
            if (durationUs + toleranceUs < expectedUs) throw IncompleteMobileAudio()
            flush()
            val header = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN)
            header.put("RIFF".toByteArray(Charsets.US_ASCII)).putInt((byteCount + 36).toInt())
            header.put("WAVEfmt ".toByteArray(Charsets.US_ASCII)).putInt(16)
            header.putShort(1).putShort(1).putInt(sampleRate).putInt(sampleRate * 2).putShort(2).putShort(16)
            header.put("data".toByteArray(Charsets.US_ASCII)).putInt(byteCount.toInt())
            RandomAccessFile(path, "rw").use { it.write(header.array()) }
        }

        override fun close() {
            output.close()
        }
    }
}
