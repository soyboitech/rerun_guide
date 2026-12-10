import XCTest
@testable import RerunGuideCore

final class TrackSelectionTests: XCTestCase {
    private let tracks = [
        MediaTrack(id: "1", kind: .audio, language: "eng", title: "English"),
        MediaTrack(id: "2", kind: .subtitle, language: "fre", title: "French (Forced SUBRIP)", isForced: true),
        MediaTrack(id: "3", kind: .subtitle, language: "eng", title: "English (Default Forced SUBRIP)", isDefault: true, isForced: true),
        MediaTrack(id: "4", kind: .subtitle, language: "eng", title: "English (SUBRIP)"),
    ]
    private func pick(_ t: [MediaTrack], _ server: ServerKind?, _ mode: String = "forced", _ lang: String = "eng") -> TrackSelection.Subtitle {
        TrackSelection.preferred(for: t, server: server, audioLanguage: nil, subtitleMode: mode, subtitleLanguage: lang).subtitle
    }

    func testForcedOnlyPicksTheForcedTrackOnEmbyAndJellyfin() {
        XCTAssertEqual(pick(tracks, .emby), .track("3"))
        XCTAssertEqual(pick(tracks, .jellyfin), .track("3"))
        // No forced track in the subtitle language: the device language, then the playing audio's; never a foreign one.
        XCTAssertEqual(pick(tracks, .emby, "forced", "spa"), .track("3"))   // English audio
        XCTAssertEqual(TrackSelection.preferred(for: tracks, server: .emby, audioLanguage: nil, subtitleMode: "forced",
                                                subtitleLanguage: "spa", deviceLanguages: ["fra"]).subtitle, .track("2"))
        XCTAssertEqual(pick([tracks[1], tracks[2]], .emby, "forced", "spa"), .off)   // no audio track to go by
        XCTAssertEqual(pick([MediaTrack(id: "1", kind: .audio, language: "spa", title: "Spanish")] + tracks.dropFirst(), .emby, "forced", "spa"), .off)
        XCTAssertEqual(pick(Array(tracks.prefix(1)) + [tracks[3]], .emby), .off)   // no forced track: none
    }

    /// Foreign language: full subtitles in a language of the viewer's while the audio that will play is in another one,
    /// else Forced only.
    func testForeign() {
        let ja = MediaTrack(id: "a1", kind: .audio, language: "jpn", title: "Japanese", isDefault: true)
        let en = MediaTrack(id: "a2", kind: .audio, language: "eng", title: "English")
        let enServed = MediaTrack(id: "a2", kind: .audio, language: "eng", title: "English", isSelected: true)
        let sdh = MediaTrack(id: "s1", kind: .subtitle, language: "eng", title: "English (SDH)", isHearingImpaired: true)
        let full = MediaTrack(id: "s2", kind: .subtitle, language: "eng", title: "English")
        let forcedEn = MediaTrack(id: "s3", kind: .subtitle, language: "eng", title: "English (Forced)", isForced: true)
        let fr = MediaTrack(id: "s4", kind: .subtitle, language: "fre", title: "French")
        func foreign(_ t: [MediaTrack], _ server: ServerKind = .emby, device: [String] = ["eng"], picked: String? = nil,
                     captions: Bool = false) -> TrackSelection {
            TrackSelection.preferred(for: t, server: server, audioLanguage: nil, subtitleMode: "foreign", subtitleLanguage: "eng",
                                     deviceLanguages: device, captions: captions, pickedAudio: picked)
        }
        // Japanese audio: the full English track, the SDH one only when it is all there is.
        XCTAssertEqual(foreign([ja, sdh, full, forcedEn]).subtitle, .track("s2"))
        XCTAssertEqual(foreign([ja, sdh, forcedEn]).subtitle, .track("s1"))
        // None in the subtitle language: the device's next language that has one.
        XCTAssertEqual(foreign([ja, fr], device: ["deu", "fra"]).subtitle, .track("s4"))
        // None in any of them: Forced only (Emby: a forced track in a language of the viewer's, else none; Plex: the server's).
        XCTAssertEqual(foreign([ja, fr, forcedEn]).subtitle, .track("s3"))
        XCTAssertEqual(foreign([ja, fr]).subtitle, .off)
        XCTAssertEqual(foreign([ja, fr], .plex).subtitle, .auto)
        // Audio in one of the device's languages: Forced only. The Audio language setting is a taste, not a language understood.
        XCTAssertEqual(foreign([ja, full], device: ["eng", "jpn"]).subtitle, .off)
        XCTAssertEqual(TrackSelection.preferred(for: [ja, full], server: .emby, audioLanguage: "jpn", subtitleMode: "foreign",
                                                subtitleLanguage: "eng", deviceLanguages: ["eng"]).subtitle, .track("s2"))
        // A language the server doesn't know: Forced only.
        XCTAssertEqual(foreign([MediaTrack(id: "a3", kind: .audio, language: "und", title: "Unknown"), full]).subtitle, .off)
        // What will play decides: Plex's selected track over the default, the banner's pick over both.
        XCTAssertEqual(foreign([ja, enServed, full], .plex).subtitle, .auto)
        let picked = foreign([ja, enServed, full], .plex, picked: "a1")
        XCTAssertEqual(picked.subtitle, .track("s2")); XCTAssertEqual(picked.audioID, "a1")
        // Emby and Jellyfin: the account's own track, when it isn't the file's default, is asked for by name.
        XCTAssertEqual(foreign([ja, enServed, full], .jellyfin).audioID, "a2")
        XCTAssertNil(foreign([ja, full], .jellyfin).audioID)
        XCTAssertNil(foreign([ja, enServed, full], .plex).audioID)
        // Also when the Audio language setting finds no track of its own.
        XCTAssertEqual(TrackSelection.preferred(for: [ja, enServed, full], server: .jellyfin, audioLanguage: "fre", subtitleMode: "foreign",
                                                subtitleLanguage: "eng", deviceLanguages: ["eng"]).audioID, "a2")
        // On too: the device's next language before any other full track.
        XCTAssertEqual(TrackSelection.preferred(for: [en, fr, full], server: .emby, audioLanguage: nil, subtitleMode: "on",
                                                subtitleLanguage: "deu", deviceLanguages: ["deu", "eng"]).subtitle, .track("s2"))
        // Forced only looks through every device language, in order; captions still win over any mode.
        let forcedFr = MediaTrack(id: "s5", kind: .subtitle, language: "fre", title: "French (Forced)", isForced: true)
        XCTAssertEqual(TrackSelection.preferred(for: [en, forcedFr], server: .emby, audioLanguage: nil, subtitleMode: "forced",
                                                subtitleLanguage: "spa", deviceLanguages: ["deu", "fra"]).subtitle, .track("s5"))
        XCTAssertEqual(foreign([en, sdh, full], captions: true).subtitle, .track("s1"))
    }

    /// The track the server plays for the account: Plex's `selected` streams, Emby and Jellyfin's `DefaultAudioStreamIndex`.
    func testTheTrackTheServerPlays() async throws {
        typealias Stub = PlexAddressTests.Stub
        URLProtocol.registerClass(Stub.self); defer { URLProtocol.unregisterClass(Stub.self); Stub.routes = [:] }
        Stub.routes = [
            "jf.test/Users/u1/Items/x": #"{"MediaSources":[{"Id":"src","DefaultAudioStreamIndex":2,"MediaStreams":[{"Index":1,"Type":"Audio","Language":"eng","IsDefault":true},{"Index":2,"Type":"Audio","Language":"jpn"},{"Index":3,"Type":"Subtitle","Language":"eng"}]}]}"#,
            "plex.test/library/metadata/7": #"{"MediaContainer":{"Metadata":[{"Media":[{"Part":[{"id":99,"Stream":[{"id":1,"streamType":2,"languageCode":"eng","default":true},{"id":2,"streamType":2,"languageCode":"jpn","selected":true},{"id":3,"streamType":3,"selected":true}]}]}]}]}}"#,
        ]
        let jf = JellyfinClient(baseURL: URL(string: "https://jf.test")!, token: "t", userID: "u1", deviceID: "d", kind: .emby)
        let emby = try await jf.tracks(for: MediaItem(id: "x", kind: .movie, title: "F", runtime: 60))
        XCTAssertEqual(emby.filter(\.isSelected).map(\.id), ["2"])
        let plex = PlexClient(baseURL: URL(string: "https://plex.test:32400")!, token: "t", clientID: "d")
        let picked = try await plex.tracks(for: MediaItem(id: "7", kind: .movie, title: "F", runtime: 60))
        XCTAssertEqual(picked.filter(\.isSelected).map(\.id), ["2", "3"])
    }

    func testBibliographicAndTerminologyCodesMatch() {
        // Emby reports "fre"/"ger", the device locale gives "fra"/"deu".
        XCTAssertEqual(pick(tracks, .emby, "forced", "fra"), .track("2"))
        let ger = [MediaTrack(id: "1", kind: .audio, language: "ger", title: "Deutsch"),
                   MediaTrack(id: "2", kind: .subtitle, language: "ger", title: "Deutsch"),
                   MediaTrack(id: "3", kind: .subtitle, language: "eng", title: "English")]
        XCTAssertEqual(pick(ger, .emby, "on", "deu"), .track("2"))
        XCTAssertEqual(TrackSelection.preferred(for: ger, server: .emby, audioLanguage: "deu", subtitleMode: "off", subtitleLanguage: "eng").audioID, "1")
        XCTAssertTrue(MediaTrack.sameLanguage("CHI", "zho"))
        XCTAssertTrue(MediaTrack.sameLanguage("nob", "nor"))
        XCTAssertTrue(MediaTrack.sameLanguage("NNO", "nor"))
        XCTAssertFalse(MediaTrack.sameLanguage(nil, nil))
        XCTAssertFalse(MediaTrack.sameLanguage("und", "und"))
    }

    func testForcedTrackWithoutLanguageNeverCounts() {
        let t = [tracks[0], MediaTrack(id: "2", kind: .subtitle, language: nil, title: "Forced", isForced: true)]
        XCTAssertEqual(pick(t, .emby), .off)
    }

    func testForcedOnlyStaysWithTheServerOnPlex() {
        XCTAssertEqual(pick(tracks, .plex), .auto)
        XCTAssertEqual(pick(tracks, nil), .auto)
    }

    func testOnAndOff() {
        XCTAssertEqual(pick(tracks, .emby, "on"), .track("4"))
        XCTAssertEqual(pick(tracks, .plex, "on"), .track("4"))
        XCTAssertEqual(pick(tracks, .emby, "off"), .off)
        XCTAssertEqual(pick(Array(tracks.prefix(1)), .emby, "on"), .auto)
        XCTAssertEqual(TrackSelection.preferred(for: tracks, server: .emby, audioLanguage: "eng", subtitleMode: "off", subtitleLanguage: "eng").audioID, "1")
    }

    /// The device's closed captions on: subtitles on whatever the mode, Plex too, with an SDH track first in the
    /// subtitle language (the server's flag, or "SDH" as a word in its title).
    func testCaptionsTurnSubtitlesOnWithSDHFirst() {
        let sdh = MediaTrack(id: "5", kind: .subtitle, language: "eng", title: "English (SDH SUBRIP)")
        let flagged = MediaTrack(id: "6", kind: .subtitle, language: "eng", title: "English CC", isHearingImpaired: true)
        func pick(_ t: [MediaTrack], _ server: ServerKind, _ mode: String, captions: Bool) -> TrackSelection.Subtitle {
            TrackSelection.preferred(for: t, server: server, audioLanguage: nil, subtitleMode: mode, subtitleLanguage: "eng", captions: captions).subtitle
        }
        XCTAssertEqual(pick(tracks + [sdh, flagged], .emby, "off", captions: true), .track("5"))
        XCTAssertEqual(pick(tracks + [sdh, flagged], .plex, "forced", captions: true), .track("5"))
        XCTAssertEqual(pick(tracks + [flagged], .emby, "off", captions: true), .track("6"))
        XCTAssertEqual(pick(tracks, .emby, "off", captions: true), .track("4"))   // no SDH track: the first full one
        XCTAssertEqual(pick(tracks + [sdh], .emby, "on", captions: false), .track("4"))   // without captions, as before
        XCTAssertEqual(pick(tracks + [sdh], .emby, "off", captions: false), .off)
        XCTAssertTrue(sdh.isHearingImpaired)
        XCTAssertFalse(MediaTrack(id: "7", kind: .subtitle, language: "eng", title: "English (SDHC rip)").isHearingImpaired)
    }

    /// Audio in the chosen language is a main track, the server's default first, never a commentary or a description.
    /// The device asking for audio descriptions takes a description track first, in the chosen language or else the
    /// language of the program's default track.
    func testAudioSkipsCommentaryAndTakesDescriptionsWhenAsked() {
        let a = [MediaTrack(id: "1", kind: .audio, language: "eng", title: "Commentary with the director"),
                 MediaTrack(id: "2", kind: .audio, language: "eng", title: "English (AC3 5.1)", isDefault: true),
                 MediaTrack(id: "3", kind: .audio, language: "eng", title: "English Descriptive Audio"),
                 MediaTrack(id: "4", kind: .audio, language: "spa", title: "Spanish"),
                 MediaTrack(id: "5", kind: .audio, language: "spa", title: "Spanish (DVS)")]
        func audio(_ t: [MediaTrack], _ lang: String?, description: Bool = false) -> String? {
            TrackSelection.preferred(for: t, server: .plex, audioLanguage: lang, subtitleMode: "off", subtitleLanguage: "eng",
                                     audioDescription: description).audioID
        }
        XCTAssertEqual(audio(a, "eng"), "2")
        XCTAssertEqual(audio(a, "spa"), "4")
        let twoMain = [MediaTrack(id: "8", kind: .audio, language: "eng", title: "English (AAC Stereo)"),
                       MediaTrack(id: "9", kind: .audio, language: "eng", title: "English (AC3 5.1)", isDefault: true)]
        XCTAssertEqual(audio(twoMain, "eng"), "9")                  // two main tracks: the server's default, not the first
        XCTAssertNil(audio(a, nil))                                 // no language chosen: the server's default
        XCTAssertNil(audio([a[0], a[2], a[3]], "eng"))              // only a commentary and a description: the server's default
        XCTAssertEqual(audio(a, "eng", description: true), "3")
        XCTAssertEqual(audio(a, "spa", description: true), "5")
        XCTAssertEqual(audio(a, nil, description: true), "3")       // the default track's language
        XCTAssertEqual(audio(Array(a.prefix(2)), "eng", description: true), "2")   // none: the main track
        XCTAssertNil(audio(a, "ger", description: true))
    }
}

final class SegmentsTests: XCTestCase {
    private func path(_ container: String, _ codec: String, _ method: String) -> String {
        "/videos/1/master.m3u8?VideoCodec=\(codec)&SegmentContainer=\(container)&SubtitleMethod=\(method)"
    }

    func testOnlyAnHlsRenditionRidesInThePlaylist() {
        XCTAssertTrue(JellyfinClient.segments(path("mp4", "h264,hevc", "Hls"), kind: .emby, picked: true, hevc: false).subtitleInPlaylist)
        XCTAssertFalse(JellyfinClient.segments(path("mp4", "h264,hevc", "Encode"), kind: .emby, picked: true, hevc: false).subtitleInPlaylist)   // burned in
        XCTAssertFalse(JellyfinClient.segments(path("mp4", "h264,hevc", "Hls"), kind: .emby, picked: false, hevc: false).subtitleInPlaylist)
    }

    func testEverySwitchToTSAlsoNarrowsToH264() {
        for (kind, method, hevc) in [(ServerKind.emby, "Hls", true), (.emby, "Hls", false), (.emby, "Encode", false), (.jellyfin, "Hls", false)] {
            XCTAssertEqual(JellyfinClient.segments(path("mp4", "h264,hevc", method), kind: kind, picked: true, hevc: hevc).path, path("ts", "h264", method))
        }
        // Jellyfin keeps fMP4 for an HEVC source and for a burn-in.
        XCTAssertEqual(JellyfinClient.segments(path("mp4", "h264,hevc", "Hls"), kind: .jellyfin, picked: true, hevc: true).path, path("mp4", "h264,hevc", "Hls"))
        XCTAssertEqual(JellyfinClient.segments(path("mp4", "h264,hevc", "Encode"), kind: .jellyfin, picked: true, hevc: false).path, path("mp4", "h264,hevc", "Encode"))
    }
}
