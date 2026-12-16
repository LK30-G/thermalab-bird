package io.github.thezenox.thermalab

import kotlin.math.abs

/** Return an index, not a fabricated resolution. Only the ordinary base preview
 * may use a non-standard aspect ratio when that is all the camera advertises. */
internal fun rearPreviewIndex(widths: IntArray, heights: IntArray, low: Boolean, strict: Boolean): Int {
    require(widths.size == heights.size)
    val valid = widths.indices.filter { widths[it] > 0 && heights[it] > 0 }
    val standard = valid.filter {
        val w = widths[it].toLong()
        val h = heights[it].toLong()
        w * 3 == h * 4 || w * 9 == h * 16
    }
    val choices = if (strict || standard.isNotEmpty()) standard else valid
    return choices.minByOrNull {
        abs(widths[it].toLong() - if (low) 640 else 1280) +
            abs(heights[it].toLong() - if (low) 480 else 720)
    } ?: -1
}
