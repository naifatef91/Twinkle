package app.twinkle.ui

import app.twinkle.engine.FileProgress
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Each file's time left on the transfer screen comes from that file's own rate. */
class FileRatesTest {
    private val MB = 1024L * 1024

    private fun f(id: Int, done: Long, size: Long = 100 * MB) = FileProgress(id, "f$id", size, done)

    @Test fun twoFilesAtDifferentSpeedsGetTheirOwnTimeLeft() {
        val r = FileRates()
        r.update(listOf(f(1, 0), f(2, 0)), 0)
        r.update(listOf(f(1, 10 * MB), f(2, 2 * MB)), 1000) // 10 MB/s and 2 MB/s
        assertEquals(9L, r.etaSec(f(1, 10 * MB)))   // 90 MB left at 10 MB/s
        assertEquals(49L, r.etaSec(f(2, 2 * MB)))   // 98 MB left at 2 MB/s
    }

    @Test fun aQueuedFileIsWaitingAndHasNoEstimate() {
        val r = FileRates()
        r.update(listOf(f(1, 0), f(2, 0)), 0)
        r.update(listOf(f(1, 5 * MB), f(2, 0)), 1000)
        assertTrue(r.isWaiting(f(2, 0)))
        assertEquals(-1L, r.etaSec(f(2, 0)))
        assertFalse(r.isWaiting(f(1, 5 * MB)))
    }

    @Test fun samplesCloserThanTheMinimumAreIgnored() {
        val r = FileRates(minSampleMs = 500)
        r.update(listOf(f(1, 0)), 0)
        r.update(listOf(f(1, 1 * MB)), 100) // too soon: no rate yet
        assertEquals(-1L, r.etaSec(f(1, 1 * MB)))
        r.update(listOf(f(1, 5 * MB)), 1000)
        assertTrue(r.etaSec(f(1, 5 * MB)) > 0)
    }

    @Test fun theRateIsSmoothedSoTheCountdownDoesNotJump() {
        val r = FileRates()
        r.update(listOf(f(1, 0)), 0)
        r.update(listOf(f(1, 10 * MB)), 1000)  // 10 MB/s
        r.update(listOf(f(1, 10 * MB)), 2000)  // a 1-second stall: smoothed to 6 MB/s, not 0
        assertEquals(15L, r.etaSec(f(1, 10 * MB))) // 90 MB at 6 MB/s
    }

    /** The transfer screen feeds the same snapshot again whenever it recomposes. */
    @Test fun repeatingASnapshotChangesNothing() {
        val r = FileRates()
        r.update(listOf(f(1, 0)), 0)
        repeat(3) { r.update(listOf(f(1, 10 * MB)), 1000) }
        assertEquals(9L, r.etaSec(f(1, 10 * MB))) // 90 MB left at 10 MB/s
    }

    @Test fun finishedAndSkippedFilesAreForgotten() {
        val r = FileRates()
        r.update(listOf(f(1, 0, size = 4 * MB)), 0)
        r.update(listOf(f(1, 2 * MB, size = 4 * MB)), 1000)
        r.update(listOf(f(1, 4 * MB, size = 4 * MB)), 2000)
        assertEquals(-1L, r.etaSec(f(1, 4 * MB, size = 4 * MB)))
    }
}
