package com.rerunguide.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import com.sun.net.httpserver.HttpServer
import kotlinx.coroutines.runBlocking
import java.net.InetSocketAddress

class TrackSelectionTests {
    private val tracks = listOf(
        MediaTrack("1", MediaTrack.Kind.audio, "eng", "English"),
        MediaTrack("2", MediaTrack.Kind.subtitle, "fre", "French (Forced SUBRIP)", isForced = true),
        MediaTrack("3", MediaTrack.Kind.subtitle, "eng", "English (Default Forced SUBRIP)", isDefault = true, isForced = true),
        MediaTrack("4", MediaTrack.Kind.subtitle, "eng", "English (SUBRIP)"),
    )
    private fun pick(t: List<MediaTrack>, server: ServerKind?, mode: String = "forced", lang: String = "eng") =
        TrackSelection.preferred(t, server, null, mode, lang).subtitle
    private fun track(id: String) = TrackSelection.Subtitle.track(id)

    @Test fun testForcedOnlyPicksTheForcedTrackOnEmbyAndJellyfin() {
        assertEquals(track("3"), pick(tracks, ServerKind.emby))
        assertEquals(track("3"), pick(tracks, ServerKind.jellyfin))
        // No forced track in the subtitle language: the device language, then the playing audio's; never a foreign one.
        assertEquals(track("3"), pick(tracks, ServerKind.emby, "forced", "spa"))   // English audio
        assertEquals(track("2"), TrackSelection.preferred(tracks, ServerKind.emby, null, "forced", "spa", deviceLanguages = listOf("fra")).subtitle)
        assertEquals(TrackSelection.Subtitle.off, pick(listOf(tracks[1], tracks[2]), ServerKind.emby, "forced", "spa"))   // no audio track to go by
        assertEquals(TrackSelection.Subtitle.off, pick(listOf(MediaTrack("1", MediaTrack.Kind.audio, "spa", "Spanish")) + tracks.drop(1), ServerKind.emby, "forced", "spa"))
        assertEquals(TrackSelection.Subtitle.off, pick(listOf(tracks[0], tracks[3]), ServerKind.emby))   // no forced track: none
    }

    /** Foreign language: full subtitles in a language of the viewer's while the audio that will play is in another one,
     *  else Forced only. */
    @Test fun testForeign() {
        val ja = MediaTrack("a1", MediaTrack.Kind.audio, "jpn", "Japanese", isDefault = true)
        val en = MediaTrack("a2", MediaTrack.Kind.audio, "eng", "English")
        val enServed = MediaTrack("a2", MediaTrack.Kind.audio, "eng", "English", isSelected = true)
        val sdh = MediaTrack("s1", MediaTrack.Kind.subtitle, "eng", "English (SDH)", hearingImpaired = true)
        val full = MediaTrack("s2", MediaTrack.Kind.subtitle, "eng", "English")
        val forcedEn = MediaTrack("s3", MediaTrack.Kind.subtitle, "eng", "English (Forced)", isForced = true)
        val fr = MediaTrack("s4", MediaTrack.Kind.subtitle, "fre", "French")
        fun foreign(t: List<MediaTrack>, server: ServerKind = ServerKind.emby, device: List<String> = listOf("eng"), picked: String? = null,
                    captions: Boolean = false) =
            TrackSelection.preferred(t, server, null, "foreign", "eng", deviceLanguages = device, captions = captions, pickedAudio = picked)
        // Japanese audio: the full English track, the SDH one only when it is all there is.
        assertEquals(track("s2"), foreign(listOf(ja, sdh, full, forcedEn)).subtitle)
        assertEquals(track("s1"), foreign(listOf(ja, sdh, forcedEn)).subtitle)
        // None in the subtitle language: the device's next language that has one.
        assertEquals(track("s4"), foreign(listOf(ja, fr), device = listOf("deu", "fra")).subtitle)
        // None in any of them: Forced only (Emby: a forced track in a language of the viewer's, else none; Plex: the server's).
        assertEquals(track("s3"), foreign(listOf(ja, fr, forcedEn)).subtitle)
        assertEquals(TrackSelection.Subtitle.off, foreign(listOf(ja, fr)).subtitle)
        assertEquals(TrackSelection.Subtitle.auto, foreign(listOf(ja, fr), ServerKind.plex).subtitle)
        // Audio in one of the device's languages: Forced only. The Audio language setting is a taste, not a language understood.
        assertEquals(TrackSelection.Subtitle.off, foreign(listOf(ja, full), device = listOf("eng", "jpn")).subtitle)
        assertEquals(track("s2"), TrackSelection.preferred(listOf(ja, full), ServerKind.emby, "jpn", "foreign", "eng", deviceLanguages = listOf("eng")).subtitle)
        // A language the server doesn't know: Forced only.
        assertEquals(TrackSelection.Subtitle.off, foreign(listOf(MediaTrack("a3", MediaTrack.Kind.audio, "und", "Unknown"), full)).subtitle)
        // What will play decides: Plex's selected track over the default, the banner's pick over both.
        assertEquals(TrackSelection.Subtitle.auto, foreign(listOf(ja, enServed, full), ServerKind.plex).subtitle)
        val picked = foreign(listOf(ja, enServed, full), ServerKind.plex, picked = "a1")
        assertEquals(track("s2"), picked.subtitle); assertEquals("a1", picked.audioID)
        // Emby and Jellyfin: the account's own track, when it isn't the file's default, is asked for by name.
        assertEquals("a2", foreign(listOf(ja, enServed, full), ServerKind.jellyfin).audioID)
        assertNull(foreign(listOf(ja, full), ServerKind.jellyfin).audioID)
        assertNull(foreign(listOf(ja, enServed, full), ServerKind.plex).audioID)
        // Also when the Audio language setting finds no track of its own.
        assertEquals("a2", TrackSelection.preferred(listOf(ja, enServed, full), ServerKind.jellyfin, "fre", "foreign", "eng", deviceLanguages = listOf("eng")).audioID)
        // On too: the device's next language before any other full track.
        assertEquals(track("s2"), TrackSelection.preferred(listOf(en, fr, full), ServerKind.emby, null, "on", "deu", deviceLanguages = listOf("deu", "eng")).subtitle)
        // Forced only looks through every device language, in order; captions still win over any mode.
        val forcedFr = MediaTrack("s5", MediaTrack.Kind.subtitle, "fre", "French (Forced)", isForced = true)
        assertEquals(track("s5"), TrackSelection.preferred(listOf(en, forcedFr), ServerKind.emby, null, "forced", "spa", deviceLanguages = listOf("deu", "fra")).subtitle)
        assertEquals(track("s1"), foreign(listOf(en, sdh, full), captions = true).subtitle)
    }

    /** The track the server plays for the account: Plex's `selected` streams, Emby and Jellyfin's `DefaultAudioStreamIndex`. */
    @Test fun testTheTrackTheServerPlays() {
        val answers = mapOf(
            "/Users/u1/Items/x" to """{"MediaSources":[{"Id":"src","DefaultAudioStreamIndex":2,"MediaStreams":[{"Index":1,"Type":"Audio","Language":"eng","IsDefault":true},{"Index":2,"Type":"Audio","Language":"jpn"},{"Index":3,"Type":"Subtitle","Language":"eng"}]}]}""",
            "/library/metadata/7" to """{"MediaContainer":{"Metadata":[{"Media":[{"Part":[{"id":99,"Stream":[{"id":1,"streamType":2,"languageCode":"eng","default":true},{"id":2,"streamType":2,"languageCode":"jpn","selected":true},{"id":3,"streamType":3,"selected":true}]}]}]}]}}""")
        val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0).apply {
            createContext("/") { ex ->
                val b = (answers[ex.requestURI.path] ?: "{}").toByteArray(); ex.sendResponseHeaders(200, b.size.toLong()); ex.responseBody.use { it.write(b) }
            }
            start()
        }
        try {
            val base = "http://127.0.0.1:${server.address.port}"
            val film = MediaItem(id = "x", kind = MediaItem.Kind.movie, title = "F", runtime = 60.0)
            val emby = runBlocking { JellyfinClient(base, "t", "u1", "d", ServerKind.emby).tracks(film) }
            assertEquals(listOf("2"), emby.filter { it.isSelected }.map { it.id })
            val plex = runBlocking { PlexClient(base, "t", "d").tracks(film.copy(id = "7")) }
            assertEquals(listOf("2", "3"), plex.filter { it.isSelected }.map { it.id })
        } finally { server.stop(0) }
    }

    @Test fun testBibliographicAndTerminologyCodesMatch() {
        // Emby reports "fre"/"ger", the device locale gives "fra"/"deu".
        assertEquals(track("2"), pick(tracks, ServerKind.emby, "forced", "fra"))
        val ger = listOf(MediaTrack("1", MediaTrack.Kind.audio, "ger", "Deutsch"), MediaTrack("2", MediaTrack.Kind.subtitle, "ger", "Deutsch"),
            MediaTrack("3", MediaTrack.Kind.subtitle, "eng", "English"))
        assertEquals(track("2"), pick(ger, ServerKind.emby, "on", "deu"))
        assertEquals("1", TrackSelection.preferred(ger, ServerKind.emby, "deu", "off", "eng").audioID)
        assertTrue(MediaTrack.sameLanguage("CHI", "zho"))
        assertTrue(MediaTrack.sameLanguage("nob", "nor"))
        assertTrue(MediaTrack.sameLanguage("NNO", "nor"))
        assertFalse(MediaTrack.sameLanguage(null, null))
        assertFalse(MediaTrack.sameLanguage("und", "und"))
    }

    @Test fun testForcedTrackWithoutLanguageNeverCounts() {
        val t = listOf(tracks[0], MediaTrack("2", MediaTrack.Kind.subtitle, null, "Forced", isForced = true))
        assertEquals(TrackSelection.Subtitle.off, pick(t, ServerKind.emby))
    }

    @Test fun testOnlyAnHlsRenditionRidesInThePlaylist() {
        fun path(c: String, m: String) = "/videos/1/master.m3u8?VideoCodec=h264,hevc&SegmentContainer=$c&SubtitleMethod=$m"
        assertTrue(JellyfinClient.segments(path("mp4", "Hls"), ServerKind.emby, true, false).second)
        assertFalse(JellyfinClient.segments(path("mp4", "Encode"), ServerKind.emby, true, false).second)   // burned in
        assertFalse(JellyfinClient.segments(path("mp4", "Hls"), ServerKind.emby, false, false).second)
        // Emby: always TS; ExoPlayer plays HEVC in TS, so VideoCodec stays. Jellyfin: TS for a rendition, unless HEVC.
        assertEquals(path("ts", "Hls"), JellyfinClient.segments(path("mp4", "Hls"), ServerKind.emby, true, true).first)
        assertEquals(path("ts", "Hls"), JellyfinClient.segments(path("mp4", "Hls"), ServerKind.jellyfin, true, false).first)
        assertEquals(path("mp4", "Hls"), JellyfinClient.segments(path("mp4", "Hls"), ServerKind.jellyfin, true, true).first)
        assertEquals(path("mp4", "Encode"), JellyfinClient.segments(path("mp4", "Encode"), ServerKind.jellyfin, true, false).first)
    }

    @Test fun testForcedOnlyStaysWithTheServerOnPlex() {
        assertEquals(TrackSelection.Subtitle.auto, pick(tracks, ServerKind.plex))
        assertEquals(TrackSelection.Subtitle.auto, pick(tracks, null))
    }

    @Test fun testOnAndOff() {
        assertEquals(track("4"), pick(tracks, ServerKind.emby, "on"))
        assertEquals(track("4"), pick(tracks, ServerKind.plex, "on"))
        assertEquals(TrackSelection.Subtitle.off, pick(tracks, ServerKind.emby, "off"))
        assertEquals(TrackSelection.Subtitle.auto, pick(tracks.take(1), ServerKind.emby, "on"))
        assertEquals("1", TrackSelection.preferred(tracks, ServerKind.emby, "eng", "off", "eng").audioID)
    }

    /** The device's closed captions on: subtitles on whatever the mode, Plex too, with an SDH track first in the
     *  subtitle language (the server's flag, or "SDH" as a word in its title). */
    @Test fun testCaptionsTurnSubtitlesOnWithSDHFirst() {
        val sdh = MediaTrack("5", MediaTrack.Kind.subtitle, "eng", "English (SDH SUBRIP)")
        val flagged = MediaTrack("6", MediaTrack.Kind.subtitle, "eng", "English CC", hearingImpaired = true)
        fun captioned(t: List<MediaTrack>, server: ServerKind, mode: String, captions: Boolean) =
            TrackSelection.preferred(t, server, null, mode, "eng", captions = captions).subtitle
        assertEquals(track("5"), captioned(tracks + sdh + flagged, ServerKind.emby, "off", captions = true))
        assertEquals(track("5"), captioned(tracks + sdh + flagged, ServerKind.plex, "forced", captions = true))
        assertEquals(track("6"), captioned(tracks + flagged, ServerKind.emby, "off", captions = true))
        assertEquals(track("4"), captioned(tracks, ServerKind.emby, "off", captions = true))   // no SDH track: the first full one
        assertEquals(track("4"), captioned(tracks + sdh, ServerKind.emby, "on", captions = false))   // without captions, as before
        assertEquals(TrackSelection.Subtitle.off, captioned(tracks + sdh, ServerKind.emby, "off", captions = false))
        assertTrue(sdh.isHearingImpaired)
        assertFalse(MediaTrack("7", MediaTrack.Kind.subtitle, "eng", "English (SDHC rip)").isHearingImpaired)
    }

    /** Audio in the chosen language is a main track, the server's default first, never a commentary or a description.
     *  The device asking for audio descriptions takes a description track first, in the chosen language or else the
     *  language of the program's default track. */
    @Test fun testAudioSkipsCommentaryAndTakesDescriptionsWhenAsked() {
        val a = listOf(MediaTrack("1", MediaTrack.Kind.audio, "eng", "Commentary with the director"),
                       MediaTrack("2", MediaTrack.Kind.audio, "eng", "English (AC3 5.1)", isDefault = true),
                       MediaTrack("3", MediaTrack.Kind.audio, "eng", "English Descriptive Audio"),
                       MediaTrack("4", MediaTrack.Kind.audio, "spa", "Spanish"),
                       MediaTrack("5", MediaTrack.Kind.audio, "spa", "Spanish (DVS)"))
        fun audio(t: List<MediaTrack>, lang: String?, description: Boolean = false) =
            TrackSelection.preferred(t, ServerKind.plex, lang, "off", "eng", audioDescription = description).audioID
        assertEquals("2", audio(a, "eng"))
        assertEquals("4", audio(a, "spa"))
        val twoMain = listOf(MediaTrack("8", MediaTrack.Kind.audio, "eng", "English (AAC Stereo)"),
                             MediaTrack("9", MediaTrack.Kind.audio, "eng", "English (AC3 5.1)", isDefault = true))
        assertEquals("9", audio(twoMain, "eng"))                  // two main tracks: the server's default, not the first
        assertNull(audio(a, null))                                // no language chosen: the server's default
        assertNull(audio(listOf(a[0], a[2], a[3]), "eng"))        // only a commentary and a description: the server's default
        assertEquals("3", audio(a, "eng", description = true))
        assertEquals("5", audio(a, "spa", description = true))
        assertEquals("3", audio(a, null, description = true))     // the default track's language
        assertEquals("2", audio(a.take(2), "eng", description = true))   // none: the main track
        assertNull(audio(a, "ger", description = true))
    }
}
