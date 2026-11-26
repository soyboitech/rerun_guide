package com.rerunguide.core

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class OrderMigrationTests {
    /** The parts of the app's ChannelEdit the migration reads, saved the same way (`putOpt`: no key for null). */
    private data class Edit(val name: String? = null, val order: PlayOrder? = null) {
        fun toJson(): JSONObject = JSONObject().putOpt("name", name).putOpt("order", order?.rawValue)

        companion object {
            fun fromJson(o: JSONObject) = Edit(o.stringOrNull("name"), PlayOrder.from(o.stringOrNull("order")))
        }
    }

    private fun migrate(version: Int, edits: MutableMap<String, Edit>) =
        OrderMigration.migrate(version, edits, { it.order }) { it.copy(order = null) }

    /**
     * An older build saved the order with every edit: a rename's Shuffle goes, so a one-show channel is In order again.
     * The viewer's In order or Newest first stays, and so does a Shuffle where it wasn't the default (a marathon, New
     * Releases). Saved and read back, the result is the same and migrates no further.
     */
    @Test fun testVersion1DropsDefaultShuffles() {
        val edits = mutableMapOf(
            "genre:Drama:tv" to Edit("Night Shift", PlayOrder.shuffle),   // renamed only
            "lead:just-added-tv" to Edit("Fresh", PlayOrder.shuffle),
            "genre:Comedy:tv" to Edit(order = PlayOrder.inOrder),
            "director:Ann Lee" to Edit(order = PlayOrder.newestFirst),
            "series:s1" to Edit("Columbo", PlayOrder.shuffle),
            "lead:new-movies" to Edit(order = PlayOrder.shuffle),
        )
        val want = mapOf(
            "genre:Drama:tv" to Edit("Night Shift"),
            "lead:just-added-tv" to Edit("Fresh"),
            "genre:Comedy:tv" to Edit(order = PlayOrder.inOrder),
            "director:Ann Lee" to Edit(order = PlayOrder.newestFirst),
            "series:s1" to Edit("Columbo", PlayOrder.shuffle),
            "lead:new-movies" to Edit(order = PlayOrder.shuffle),
        )
        assertTrue(migrate(1, edits))
        assertEquals(want, edits)
        val json = JSONObject().also { o -> edits.forEach { (id, e) -> o.put(id, e.toJson()) } }.toString()
        val back = JSONObject(json).let { o -> o.keys().asSequence().associateWith { Edit.fromJson(o.getJSONObject(it)) } }.toMutableMap()
        assertEquals(want, back)
        assertFalse(migrate(OrderMigration.version, back))
        assertEquals(want, back)
    }

    /** Version 2 saves the order only once the viewer sets it: its Shuffle stays. */
    @Test fun testVersion2IsUntouched() {
        val edits = mutableMapOf("genre:Drama:tv" to Edit("Night Shift", PlayOrder.shuffle))
        assertFalse(migrate(2, edits))
        assertEquals(mapOf("genre:Drama:tv" to Edit("Night Shift", PlayOrder.shuffle)), edits)
    }
}
