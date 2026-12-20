package com.adesmith001.clipshare

import android.content.ContentValues
import android.content.Context
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMuxer
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import java.io.File
import java.nio.ByteBuffer
import java.util.UUID

internal object MediaMerge {
    fun merge(video: File, audio: File, output: File) {
        require(Build.VERSION.SDK_INT >= 28)
        require(!output.exists())
        val videoExtractor = MediaExtractor()
        val audioExtractor = MediaExtractor()
        var muxer: MediaMuxer? = null
        var completed = false
        try {
            videoExtractor.setDataSource(video.absolutePath)
            audioExtractor.setDataSource(audio.absolutePath)
            fun select(extractor: MediaExtractor, prefix: String): MediaFormat {
                val index = (0 until extractor.trackCount).firstOrNull {
                    extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith(prefix) == true
                } ?: error("Missing $prefix track")
                extractor.selectTrack(index)
                return extractor.getTrackFormat(index)
            }
            val videoFormat = select(videoExtractor, "video/")
            val audioFormat = select(audioExtractor, "audio/")
            val writer = MediaMuxer(output.absolutePath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            muxer = writer
            val videoTrack = writer.addTrack(videoFormat)
            val audioTrack = writer.addTrack(audioFormat)
            if (videoFormat.containsKey(MediaFormat.KEY_ROTATION)) {
                writer.setOrientationHint(videoFormat.getInteger(MediaFormat.KEY_ROTATION))
            }
            writer.start()
            val tracks = listOf(videoExtractor to videoTrack, audioExtractor to audioTrack)
            require(tracks.all { (extractor, _) -> extractor.sampleSize > 0 })
            // AAC priming samples can have negative timestamps. Sample size
            // is the reliable end-of-track indicator. Normalize each track.
            val starts = tracks.map { (extractor, _) -> extractor.sampleTime }
            var buffer = ByteBuffer.allocateDirect(1024 * 1024)
            val info = MediaCodec.BufferInfo()
            while (true) {
                val index = tracks.indices.filter { tracks[it].first.sampleSize >= 0 }
                    .minByOrNull { tracks[it].first.sampleTime - starts[it] } ?: break
                val (extractor, track) = tracks[index]
                val size = extractor.sampleSize
                require(size in 1..Int.MAX_VALUE.toLong())
                if (size > buffer.capacity()) buffer = ByteBuffer.allocateDirect(size.toInt())
                buffer.clear()
                val count = extractor.readSampleData(buffer, 0)
                require(count > 0)
                require(extractor.sampleFlags and MediaExtractor.SAMPLE_FLAG_ENCRYPTED == 0)
                info.set(0, count, extractor.sampleTime - starts[index],
                    if (extractor.sampleFlags and MediaExtractor.SAMPLE_FLAG_SYNC != 0) MediaCodec.BUFFER_FLAG_KEY_FRAME else 0)
                writer.writeSampleData(track, buffer, info)
                extractor.advance()
            }
            writer.stop()
            completed = true
        } finally {
            try { muxer?.release() } finally {
                videoExtractor.release()
                audioExtractor.release()
                if (!completed) output.delete()
            }
        }
    }

    fun saveToGallery(context: Context, file: File) {
        require(Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q)
        val resolver = context.contentResolver
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, "ClipShare-${UUID.randomUUID()}.mp4")
            put(MediaStore.MediaColumns.MIME_TYPE, "video/mp4")
            put(MediaStore.MediaColumns.RELATIVE_PATH, "${Environment.DIRECTORY_MOVIES}/ClipShare")
            put(MediaStore.MediaColumns.IS_PENDING, 1)
        }
        val destination = resolver.insert(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, values)
            ?: error("Could not create Gallery entry")
        try {
            file.inputStream().use { input ->
                (resolver.openOutputStream(destination) ?: error("Could not open Gallery entry"))
                    .use { output -> input.copyTo(output) }
            }
            check(resolver.update(destination, ContentValues().apply {
                put(MediaStore.MediaColumns.IS_PENDING, 0)
            }, null, null) == 1)
        } catch (error: Exception) {
            resolver.delete(destination, null, null)
            throw error
        }
    }
}
