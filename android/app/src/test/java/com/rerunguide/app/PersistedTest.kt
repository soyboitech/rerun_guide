package com.rerunguide.app

import com.rerunguide.core.*
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** The saved state survives a round trip, and an older build's file keeps the defaults for keys it lacks
 *  (a throw there would wipe every profile and the server link). */
class PersistedTest {
    @Test fun roundTripAndMissingKeys() {
        val p = Persisted(
            profiles = listOf(Profile("p1", "You", "#f0a33a", ThemeID.MIDNIGHT, setOf("genre:Sitcom"), setOf("series:s1"))),
            settings = Settings(crtLines = false, subtitleLanguage = "spa", tuneMode = TuneMode.start, matchContent = true, autoOff = false),
            channelEdits = mapOf("genre:Horror" to ChannelEdit(name = "Shock", order = PlayOrder.inOrder, trailerBreaks = false)),
            customChannels = listOf(ChannelDefinition("custom:1", 50, "Columbo", "Marathon", listOf(RuleChip.series("s1", "Columbo")), PlayOrder.inOrder, isCustom = true)),
            selectedLibraryIDs = listOf("1", "2"),
            serverConfig = ServerConfig(ServerKind.plex, "http://10.0.0.2:32400", "Den", addresses = listOf(PlexAddress("http://10.0.0.2:32400", true, relay = false)), machineID = "m"),
            lastChannelID = "genre:Horror",
            guideFilter = GuideFilter.favorites,
        )
        assertEquals(p, Persisted.fromJson(JSONObject(p.toJson().toString())))

        // A 1.0.4 profile has no favoriteChannelIDs, and its file no version (OrderMigration): 1.
        val old = Persisted.fromJson(JSONObject("""{"currentProfileID":"p1","profiles":[{"id":"p1","name":"You","colorHex":"#f0a33a","theme":"late","hiddenChannelIDs":[]}],
            "settings":{"crtLines":false,"subtitleMode":"auto"}}"""))
        assertEquals(Settings(crtLines = false), old.settings)   // "auto" was the old name of "forced"
        assertTrue(old.settings.autoOff)   // Auto off is on for a file from before it
        assertEquals(Persisted().copy(settings = Settings(crtLines = false), version = 1), old)
    }

    /** A channel that airs a playlist or a collection is saved under "listChannels", so a build that cannot read its chip
     *  still reads the rest; this build reads them back one at a time, skipping one it cannot read. */
    @Test fun listChannels() {
        val show = ChannelDefinition("custom:1", 50, "Columbo", "Marathon", listOf(RuleChip.series("s1", "Columbo")), PlayOrder.inOrder, isCustom = true)
        val mix = ChannelDefinition("custom:2", 51, "Mix", "Playlist", listOf(RuleChip.playlist("pl", "Mix")), PlayOrder.inOrder, isCustom = true)
        val pixar = ChannelDefinition("custom:3", 52, "Pixar", "Collection", listOf(RuleChip.collection("c1", "Pixar")), PlayOrder.inOrder, isCustom = true)
        val o = Persisted(customChannels = listOf(mix, show, pixar), lastChannelID = "custom:3").toJson()
        assertEquals(listOf("custom:1"), o.getJSONArray("customChannels").objects().map { it.getString("id") })
        assertEquals(listOf("custom:2", "custom:3"), o.getJSONArray("listChannels").objects().map { it.getString("id") })
        assertEquals(listOf(show, mix, pixar), Persisted.fromJson(JSONObject(o.toString())).customChannels)   // back as custom channels

        o.getJSONArray("listChannels").getJSONObject(0).put("rule", JSONArray("""[{"teleport":{}}]"""))   // a chip from a newer build
        val back = Persisted.fromJson(JSONObject(o.toString()))
        assertEquals(listOf(show, pixar), back.customChannels)
        assertEquals("custom:3", back.lastChannelID)   // the rest of the state is kept
        assertEquals(listOf(show), Persisted.fromJson(o.put("listChannels", "nonsense")).customChannels)
    }

    /** An edit keeps only what the viewer changed: switching trailers off must not pin the channel's name and number, which
     *  move with the library. */
    @Test fun editKeepsOnlyTheChange() {
        val was = ChannelDefinition("genre:Horror:movies", 12, "Fright Night", "Horror films", emptyList())
        val e = ChannelEdit().recording(was.copy(trailerBreaks = false), was)
        assertEquals(ChannelEdit(trailerBreaks = false), e)
        assertEquals(ChannelEdit(number = 7, trailerBreaks = false), e.recording(was.copy(number = 7, trailerBreaks = false), was.copy(trailerBreaks = false)))
        val start = ChannelEdit(tuneMode = TuneMode.start)   // back to the Settings' way of tuning in: the edit goes
        assertEquals(ChannelEdit(), start.recording(was, was.copy(tuneMode = TuneMode.start)))
    }
}
