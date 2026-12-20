package com.adesmith001.clipshare

import android.media.MediaExtractor
import android.media.MediaFormat
import android.test.InstrumentationTestCase
import java.io.File
import java.util.UUID

@Suppress("DEPRECATION")
class MediaMergeTest : InstrumentationTestCase() {
    fun testCreatorVideoAndAudioAreCombined() {
        val directory = File(instrumentation.targetContext.cacheDir, UUID.randomUUID().toString())
        check(directory.mkdir())
        try {
            fun fixture(name: String): File = File(directory, name).also { file ->
                instrumentation.context.assets.open(name).use { input ->
                    file.outputStream().use { output -> input.copyTo(output) }
                }
            }
            val output = File(directory, "merged.mp4")
            MediaMerge.merge(fixture("video.mp4"), fixture("audio.m4a"), output)
            val extractor = MediaExtractor()
            try {
                extractor.setDataSource(output.absolutePath)
                val formats = (0 until extractor.trackCount).map { extractor.getTrackFormat(it) }
                assertEquals(2, formats.size)
                assertTrue(formats.any { it.getString(MediaFormat.KEY_MIME)?.startsWith("video/") == true })
                assertTrue(formats.any { it.getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true })
            } finally { extractor.release() }
        } finally { directory.deleteRecursively() }
    }
}
