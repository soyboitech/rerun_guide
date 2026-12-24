package com.rerunguide.app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** A held Up / Down pages 500 ms after its press, then every 400 ms, never twice for one repeat, and only from the
 *  repeats of the key that armed it, until that key comes up. The center button's hold is one such page: let go before it,
 *  it was a press. */
class HoldPagerTest {
    private val up = 19; private val down = 20   // KeyEvent.KEYCODE_DPAD_UP / _DOWN

    /** Of the repeats of `key` at these ms after its press at `at`, the ones that paged. */
    private fun HoldPager.pages(key: Int, at: Long, repeats: List<Long>) = repeats.filter { repeat(key, at + it) }

    @Test fun pagesFromTheRepeats() {
        val p = HoldPager()
        // Android 12+: the first repeat at the 400 ms long-press timeout, then one every 50 ms.
        p.arm(down, 1000)
        assertEquals(listOf(500L, 900L, 1300L), p.pages(down, 1000, (400L..1400L step 50).toList()))
        // Fire OS: the first at 500 ms.
        p.arm(down, 5000)
        assertEquals(listOf(500L, 900L), p.pages(down, 5000, (500L..1000L step 50).toList()))
        // HDMI-CEC: the TV sends the key again about every half second, each with a down time of its own (the pager
        // never reads down times); each one is a page.
        p.arm(up, 9000)
        assertEquals(listOf(500L, 1000L, 1500L), p.pages(up, 9000, listOf(500L, 1000L, 1500L)))
        // A stalled main thread delivers late: one page for the late repeat, and the next counts from it.
        p.arm(down, 20000)
        assertEquals(listOf(1600L, 2000L), p.pages(down, 20000, listOf(400L, 1600L, 1650L, 2000L)))
    }

    @Test fun onlyTheHeldKeyPages() {
        val p = HoldPager()
        assertFalse(p.repeat(down, 600))                       // never armed
        p.arm(down, 1000)
        assertFalse(p.repeat(up, 1600))                        // another key's repeats don't count
        p.release(up)                                          // nor its release
        assertEquals(listOf(500L), p.pages(down, 1000, listOf(450L, 500L, 550L)))
        p.release(down)                                        // its own release ends the hold
        assertFalse(p.repeat(down, 2000))
        p.arm(down, 3000)                                      // a new press starts over
        assertFalse(p.repeat(down, 3450))
        p.arm(null)                                            // any other key ends the hold
        assertFalse(p.repeat(down, 4000))
    }

    @Test fun aReleaseBeforeTheFirstPageIsAPress() {
        val p = HoldPager(); val center = 23   // KEYCODE_DPAD_CENTER
        p.arm(center, 1000)
        assertFalse(p.repeat(center, 1450))                    // held, but not for long enough
        assertFalse(p.release(down))                           // another key's release is not its own
        assertTrue(p.release(center))
        assertFalse(p.release(center))                         // once
        p.arm(center, 2000)
        assertTrue(p.repeat(center, 2500))                     // the hold: letting go after it is nothing more
        assertFalse(p.release(center))
        p.arm(center, 3000); p.arm(null)                       // called off by another key, or by the app losing the keys
        assertFalse(p.release(center))
    }
}
