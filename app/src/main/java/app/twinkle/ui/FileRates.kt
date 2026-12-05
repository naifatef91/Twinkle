package app.twinkle.ui

import app.twinkle.engine.FileProgress
import kotlin.math.ceil

/**
 * Per-file speed and time left for the transfer screen. Several files move at once (one per stream), so each
 * file's time left comes from its own rate, not the overall speed. Fed with every snapshot; the rate is the
 * bytes a file gained over at least [minSampleMs], smoothed so the countdown does not jump around.
 */
class FileRates(private val minSampleMs: Long = 500) {
    private class Rate(var lastDone: Long, var lastMs: Long, var bps: Double = 0.0)

    private val rates = HashMap<Int, Rate>()

    /** [nowMs] is the transfer's own clock (Snapshot.elapsedMs). */
    fun update(files: List<FileProgress>, nowMs: Long) {
        for (f in files) {
            if (f.skipped || (f.size > 0 && f.done >= f.size)) { rates.remove(f.id); continue }
            val r = rates.getOrPut(f.id) { Rate(f.done, nowMs) }
            val dt = nowMs - r.lastMs
            if (dt < minSampleMs) continue
            val inst = (f.done - r.lastDone).coerceAtLeast(0) * 1000.0 / dt
            r.bps = if (r.bps == 0.0) inst else r.bps * 0.6 + inst * 0.4
            r.lastDone = f.done
            r.lastMs = nowMs
        }
    }

    /** Seconds until [f] is complete, or -1 while its rate is not known yet (not started, or just started). */
    fun etaSec(f: FileProgress): Long {
        val bps = rates[f.id]?.bps ?: return -1
        if (bps < 1024) return -1
        return ceil((f.size - f.done).coerceAtLeast(0) / bps).toLong()
    }

    /** True for a file that has not received a single byte and is not moving: it is queued behind others. */
    fun isWaiting(f: FileProgress): Boolean = f.done == 0L && (rates[f.id]?.bps ?: 0.0) == 0.0
}
