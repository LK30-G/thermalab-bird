package io.github.thezenox.thermalab

import android.graphics.Bitmap
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.media.MediaMuxer
import android.util.Log
import android.view.Surface
import java.io.File
import java.nio.ByteBuffer

/**
 * Encodes RGBA frames handed over from Flutter into an H.264 MP4 file.
 *
 * Frames are drawn onto the encoder's input surface; a background thread
 * drains the encoder into the muxer. Timestamps come from the frame calls,
 * so a variable frame rate is recorded as it happened.
 */
class VideoEncoder(
    private val path: String,
    private val width: Int,
    private val height: Int,
    fps: Int,
) {
    init {
        require(width > 0 && height > 0 && width.toLong() * height <= Int.MAX_VALUE / 4)
    }

    private val expectedFrameBytes = width * height * 4
    private val stateLock = Any()
    private val codec: MediaCodec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
    private val surface: Surface
    private val muxer = MediaMuxer(path, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
    private val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
    private var track = -1
    @Volatile private var muxerStarted = false
    @Volatile private var wroteSample = false
    private val drainThread: Thread
    private var drainExited = false
    @Volatile private var abortDrain = false
    @Volatile private var finished = false

    init {
        val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, width, height).apply {
            setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
            setInteger(MediaFormat.KEY_BIT_RATE, width * height * 6)
            setInteger(MediaFormat.KEY_FRAME_RATE, fps)
            setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
        }
        codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        surface = codec.createInputSurface()
        codec.start()
        drainThread = Thread({
            try {
                drain()
            } catch (e: Exception) {
                Log.w(TAG, "encoder drain", e)
            } finally {
                val cleanup = synchronized(stateLock) {
                    drainExited = true
                    abortDrain
                }
                if (cleanup) releaseRecording(drained = false)
            }
        }, "t2s-video-drain").apply { start() }
    }

    /** Draws one RGBA frame (width * height * 4 bytes). */
    fun addFrame(rgba: ByteArray) {
        validateFrameSize(rgba.size, width, height)
        synchronized(stateLock) {
            if (finished) return
            bitmap.copyPixelsFromBuffer(ByteBuffer.wrap(rgba, 0, expectedFrameBytes))
            val canvas = surface.lockHardwareCanvas()
            try {
                canvas.drawBitmap(bitmap, 0f, 0f, null)
            } finally {
                surface.unlockCanvasAndPost(canvas)
            }
        }
    }

    private inline fun attempt(label: String, action: () -> Unit): Boolean {
        return try {
            action()
            true
        } catch (e: Exception) {
            Log.w(TAG, label, e)
            false
        }
    }

    /** Called only off the UI thread. Detach writers before waiting for EOS. */
    fun finish(): String? {
        synchronized(stateLock) {
            if (finished) return null
            finished = true
            attempt("signal EOS") { codec.signalEndOfInputStream() }
        }
        attempt("join drain") { drainThread.join(5000) }
        synchronized(stateLock) {
            if (!drainExited) {
                // A native write may still own a codec buffer. Transfer cleanup
                // to the drain thread instead of releasing it under that write.
                abortDrain = true
                Log.w(TAG, "Drain did not exit; discarding recording")
                return null
            }
        }
        return releaseRecording(drained = true)
    }

    private fun releaseRecording(drained: Boolean): String? {
        attempt("codec stop") { codec.stop() }
        attempt("codec release") { codec.release() }
        attempt("surface release") { surface.release() }
        // Some codecs announce a format even if they emit no video samples.
        val muxerOk = muxerStarted && attempt("muxer stop") { muxer.stop() } &&
            wroteSample && drained
        attempt("muxer release") { muxer.release() }
        attempt("bitmap recycle") { bitmap.recycle() }
        if (!muxerOk) {
            attempt("delete invalid recording") { File(path).delete() }
            return null
        }
        return path
    }

    private fun drain() {
        val info = MediaCodec.BufferInfo()
        while (!abortDrain) {
            val index = try {
                codec.dequeueOutputBuffer(info, 10_000)
            } catch (e: IllegalStateException) {
                return
            }
            when {
                index == MediaCodec.INFO_TRY_AGAIN_LATER -> continue
                index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                    track = muxer.addTrack(codec.outputFormat)
                    muxer.start()
                    muxerStarted = true
                }
                index >= 0 -> {
                    val buffer = codec.getOutputBuffer(index)
                    if (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0) {
                        info.size = 0
                    }
                    if (info.size > 0 && muxerStarted && buffer != null) {
                        buffer.position(info.offset)
                        buffer.limit(info.offset + info.size)
                        muxer.writeSampleData(track, buffer, info)
                        wroteSample = true
                    }
                    codec.releaseOutputBuffer(index, false)
                    if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) return
                }
            }
        }
    }

    companion object {
        internal fun validateFrameSize(actualBytes: Int, width: Int, height: Int) {
            require(width > 0 && height > 0 && width.toLong() * height <= Int.MAX_VALUE / 4)
            require(actualBytes == width * height * 4) {
                "Expected ${width * height * 4} RGBA bytes, got $actualBytes"
            }
        }

        private const val TAG = "T2sVideoEncoder"
    }
}
