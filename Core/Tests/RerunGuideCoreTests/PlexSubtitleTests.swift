import XCTest
@testable import RerunGuideCore

/// Plex subtitles for the player's program: a text subtitle comes as WebVTT in the playlist instead of burned into the
/// picture, the Settings' Off writes nothing to the account, and the Settings' pick is put back after the decision. The
/// requests are read from `PlexAddressTests.Stub`, after `tracks(for:)` has read the film as every load does first.
final class PlexSubtitleTests: XCTestCase {
    typealias Stub = PlexAddressTests.Stub
    override func setUp() { URLProtocol.registerClass(Stub.self); Stub.seen = []; Stub.routes = [:]; Stub.turns = [:]; Stub.delays = [:] }
    override func tearDown() { URLProtocol.unregisterClass(Stub.self); Stub.turns = [:]; Stub.delays = [:] }

    private let film = MediaItem(id: "7", kind: .movie, title: "Night Shift", runtime: 5400)
    private let decisionPath = "den.invalid/video/:/transcode/universal/decision"

    /// The film's subtitles: English SRT 11, PGS 12, ASS 13; `selected` is the one the account has selected.
    private func streams(selected: Int?) -> String {
        let subs = [(11, "srt"), (12, "pgs"), (13, "ass")].map { id, codec in
            #"{"id":\#(id),"streamType":3,"codec":"\#(codec)","languageCode":"eng"\#(id == selected ? #","selected":true"# : "")}"#
        }
        return #"{"MediaContainer":{"Metadata":[{"Media":[{"Part":[{"id":99,"Stream":[{"id":1,"streamType":1},"#
            + #"{"id":2,"streamType":2,"selected":true},"# + subs.joined(separator: ",") + "]}]}]}]}}"
    }

    /// A decision whose part names subtitle `id` (as `how`), or no subtitle stream at all. Its stream ids are strings, as
    /// the server sends them there (the metadata sends numbers).
    private static func decision(_ id: Int?, _ how: String = "copy") -> String {
        let sub = id.map { #",{"id":"\#($0)","streamType":3,"decision":"\#(how)","location":"segments-subs"}"# } ?? ""
        return #"{"MediaContainer":{"generalDecisionCode":1001,"Metadata":[{"Media":[{"Part":[{"Stream":[{"id":"1","streamType":1}"#
            + sub + "]}]}]}]}}"
    }

    private func client(selected: Int?, decisions: [String]) -> PlexClient {
        Stub.routes = ["den.invalid/library/metadata/7": streams(selected: selected), "den.invalid/library/parts/99": ""]
        Stub.turns = [decisionPath: decisions]
        return PlexClient(baseURL: URL(string: "https://den.invalid:32400")!, token: "t", clientID: "test")
    }

    /// The requests so far: "PUT subtitleStreamID=11", "decision", or the path.
    private func calls() -> [String] {
        Stub.seen.compactMap { r -> String? in
            guard let u = r.url else { return nil }
            let q = URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems ?? []
            if r.httpMethod == "PUT" { return "PUT " + q.filter { $0.name != "allParts" }.map { "\($0.name)=\($0.value ?? "")" }.joined(separator: "&") }
            return u.path.hasSuffix("/decision") ? "decision" : u.path
        }
    }

    /// `sel` for the film whose account has `selected`, with the decisions answered in turn: the source and the requests
    /// after the read.
    private func load(_ sel: TrackSelection, selected: Int? = nil, decisions: [String], session: String = "watch") async throws
        -> (src: PlaybackSource, calls: [String], query: [String: String]) {
        let plex = client(selected: selected, decisions: decisions)
        _ = try await plex.tracks(for: film)   // as every load does; the guide's preview after a viewing finds the film kept
        Stub.seen = []
        let src = try await plex.playbackSource(for: film, startingAt: 600, session: session, tracks: sel)
        let query = Dictionary((URLComponents(url: src.url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") },
                               uniquingKeysWith: { a, _ in a })
        return (src, calls(), query)
    }

    private func settings(_ s: TrackSelection.Subtitle) -> TrackSelection { var t = TrackSelection(subtitle: s); t.bySettings = true; return t }
    private func vtt(_ q: [String: String]) -> Bool { q["X-Plex-Client-Profile-Extra"]?.contains("container=webvtt&subtitleCodec=webvtt") == true }

    /// The subtitle Plex selected itself (the Settings' Forced only): an SRT comes as text, nothing is PUT. Nothing in play,
    /// a selected PGS, and the guide's preview ask exactly what they asked before.
    func testTheServersOwnChoice() async throws {
        let srt = try await load(settings(.auto), selected: 11, decisions: [Self.decision(11)])
        XCTAssertEqual(srt.calls, ["decision"])
        XCTAssertTrue(vtt(srt.query)); XCTAssertNil(srt.query["subtitles"]); XCTAssertTrue(srt.src.subtitleInPlaylist)
        let base = ["path", "mediaIndex", "partIndex", "protocol", "directPlay", "directStream", "fastSeek", "offset", "session",
                    "X-Plex-Client-Identifier", "X-Plex-Token", "X-Plex-Platform", "X-Plex-Product", "X-Plex-Version", "X-Plex-Client-Profile-Extra"]
        for (name, l) in [("none", try await load(settings(.auto), decisions: [Self.decision(nil)])),
                          ("pgs", try await load(settings(.auto), selected: 12, decisions: [Self.decision(12, "burn")])),
                          ("preview", try await load(TrackSelection(), selected: 11, decisions: [Self.decision(11)], session: "preview"))] {
            XCTAssertEqual(Set(l.query.keys), Set(base + (name == "preview" ? ["maxVideoBitrate", "videoResolution"] : [])), name)   // the preview's cap
            XCTAssertFalse(vtt(l.query), name); XCTAssertFalse(l.src.subtitleInPlaylist, name)
            XCTAssertEqual(l.calls, ["decision"], name)
        }
    }

    /// The Settings' pick is PUT, asked for, and the account's own put back (none: "0"); one the account has selected
    /// already is not PUT at all. The viewer's pick in the banner stays, as in Plex's own apps.
    func testTheSettingsPickIsPutBack() async throws {
        let none = try await load(settings(.track("11")), decisions: [Self.decision(11)])
        XCTAssertEqual(none.calls, ["PUT subtitleStreamID=11", "decision", "PUT subtitleStreamID=0"])
        XCTAssertEqual(none.query["subtitles"], "auto"); XCTAssertTrue(vtt(none.query)); XCTAssertTrue(none.src.subtitleInPlaylist)
        let pgs = try await load(settings(.track("11")), selected: 12, decisions: [Self.decision(11)])
        XCTAssertEqual(pgs.calls, ["PUT subtitleStreamID=11", "decision", "PUT subtitleStreamID=12"])
        let same = try await load(settings(.track("11")), selected: 11, decisions: [Self.decision(11)])
        XCTAssertEqual(same.calls, ["decision"])
        let viewer = try await load(TrackSelection(subtitle: .track("11")), decisions: [Self.decision(11)])
        XCTAssertEqual(viewer.calls, ["PUT subtitleStreamID=11", "decision"])
        XCTAssertTrue(viewer.src.subtitleInPlaylist)
    }

    /// A decision without the pick: another load of this film (here, or on another device of the account) put its pick
    /// back between, or PUT its own. The pick once more, then the subtitle read before goes back; the first decision's only
    /// when the read already showed the pick. Missed twice, the subtitle counts as not in the playlist. The viewer's pick
    /// is asked for again and stays.
    func testAnotherPickInTheDecision() async throws {
        // Another device's Settings pick (12) landed between our PUT and our decision: the "none" read before goes back.
        let once = try await load(settings(.track("11")), decisions: [Self.decision(12), Self.decision(11)])
        XCTAssertEqual(once.calls, ["PUT subtitleStreamID=11", "decision", "PUT subtitleStreamID=11", "decision", "PUT subtitleStreamID=0"])
        XCTAssertTrue(once.src.subtitleInPlaylist)
        let viewer = try await load(TrackSelection(subtitle: .track("11")), decisions: [Self.decision(12), Self.decision(11)])
        XCTAssertEqual(viewer.calls, ["PUT subtitleStreamID=11", "decision", "PUT subtitleStreamID=11", "decision"])
        let ours = try await load(settings(.track("11")), selected: 11, decisions: [Self.decision(12), Self.decision(11)])
        XCTAssertEqual(ours.calls, ["decision", "PUT subtitleStreamID=11", "decision", "PUT subtitleStreamID=12"])
        // The first decision named none, as the other load put the account's "none" back: that is what goes back.
        let race = try await load(settings(.track("11")), selected: 11, decisions: [Self.decision(nil), Self.decision(11)])
        XCTAssertEqual(race.calls, ["decision", "PUT subtitleStreamID=11", "decision", "PUT subtitleStreamID=0"])
        // A first answer that can't be read tells nothing: the subtitle read before goes back.
        let unread = try await load(settings(.track("11")), selected: 12, decisions: ["oops", Self.decision(11)])
        XCTAssertEqual(unread.calls, ["PUT subtitleStreamID=11", "decision", "PUT subtitleStreamID=11", "decision", "PUT subtitleStreamID=12"])
        let twice = try await load(settings(.track("11")), decisions: [Self.decision(nil), Self.decision(12)])
        XCTAssertEqual(twice.calls, ["PUT subtitleStreamID=11", "decision", "PUT subtitleStreamID=11", "decision", "PUT subtitleStreamID=0"])
        XCTAssertFalse(twice.src.subtitleInPlaylist)
    }

    /// An answer that can't be read tells nothing: the text the request asked for is looked for in the playlist, and the
    /// subtitle read before goes back.
    func testAnUnreadableDecision() async throws {
        let own = try await load(settings(.auto), selected: 11, decisions: ["oops"])
        XCTAssertEqual(own.calls, ["decision"]); XCTAssertTrue(vtt(own.query)); XCTAssertTrue(own.src.subtitleInPlaylist)
        let pick = try await load(settings(.track("11")), decisions: ["oops"])
        XCTAssertEqual(pick.calls, ["PUT subtitleStreamID=11", "decision", "PUT subtitleStreamID=11", "decision", "PUT subtitleStreamID=0"])
        XCTAssertTrue(pick.src.subtitleInPlaylist)
    }

    /// A load cancelled before its unit sends nothing; one cancelled during the decision asks no second decision (that
    /// would end the stream the next channel's load is starting under the same session), only puts back.
    func testACancelledLoadAsksNoMore() async throws {
        let plex = client(selected: nil, decisions: [Self.decision(11)])
        _ = try await plex.tracks(for: film)
        Stub.seen = []
        let film = film, sel = settings(.track("11"))
        let early = Task { () async throws -> PlaybackSource in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await plex.playbackSource(for: film, startingAt: 600, session: "watch", tracks: sel)
        }
        _ = try? await early.value
        XCTAssertEqual(calls(), [])
    }

    /// The picks, the decision and the put-back are one unit: a load cancelled during the decision (which misses here)
    /// still puts the account's pick back, asks nothing more, and the next read of the film waits for it.
    func testOneUnitPerFilm() async throws {
        let plex = client(selected: nil, decisions: [Self.decision(12)])
        _ = try await plex.tracks(for: film)
        Stub.seen = []; Stub.delays = [decisionPath: 0.4]
        let film = film, sel = settings(.track("11"))
        let first = Task { try await plex.playbackSource(for: film, startingAt: 600, session: "watch", tracks: sel) }
        try await Task.sleep(for: .milliseconds(150))
        first.cancel()
        _ = try await plex.tracks(for: film)
        XCTAssertEqual(calls(), ["PUT subtitleStreamID=11", "decision", "PUT subtitleStreamID=0", "/library/metadata/7"])
        _ = try? await first.value
    }

    /// Burned in after all: not in the playlist. ASS and picture subtitles are asked burned in, as before.
    func testBurnedIn() async throws {
        let burned = try await load(settings(.track("11")), decisions: [Self.decision(11, "burn")])
        XCTAssertFalse(burned.src.subtitleInPlaylist)
        let ass = try await load(settings(.track("13")), decisions: [Self.decision(13, "burn")])
        XCTAssertEqual(ass.query["subtitles"], "burn"); XCTAssertFalse(vtt(ass.query)); XCTAssertFalse(ass.src.subtitleInPlaylist)
        XCTAssertEqual(ass.calls, ["PUT subtitleStreamID=13", "decision", "PUT subtitleStreamID=0"])
    }

    /// Off by the Settings (the subtitle retry's Off keeps that flag) writes nothing: `skipSubtitles=1` alone. Off by the
    /// viewer is PUT, as in Plex's own apps.
    func testOff() async throws {
        let quiet = try await load(settings(.off), selected: 11, decisions: [Self.decision(nil)])
        XCTAssertEqual(quiet.calls, ["decision"]); XCTAssertEqual(quiet.query["skipSubtitles"], "1"); XCTAssertFalse(vtt(quiet.query))
        let viewer = try await load(TrackSelection(subtitle: .off), selected: 11, decisions: [Self.decision(nil)])
        XCTAssertEqual(viewer.calls, ["PUT subtitleStreamID=0", "decision"])
    }

    /// A decision whose subtitle part is odd still refuses; an odd refusal part still names the subtitle.
    func testTheTwoReadsStayApart() async throws {
        let odd = #"{"MediaContainer":{"generalDecisionCode":2013,"Metadata":[{"Media":[{"Part":[{"Stream":[{"id":"x","streamType":3}]}]}]}]}}"#
        XCTAssertNil(PlexClient.decidedSubtitle(Data(odd.utf8)))
        XCTAssertNil(PlexClient.decidedSubtitle(Data("oops".utf8)))
        let none = PlexClient.decidedSubtitle(Data(Self.decision(nil).utf8))   // read, and no subtitle in it
        XCTAssertNotNil(none); XCTAssertNil(none?.id)
        do { _ = try await load(settings(.auto), selected: 11, decisions: [odd]); XCTFail("played") }
        catch { XCTAssertEqual(error.localizedDescription, "This Plex server won’t stream to this account away from home.") }
        let subtitleOnly = #"{"MediaContainer":{"generalDecisionCode":"odd","Metadata":[{"Media":[{"Part":[{"Stream":[{"id":11,"streamType":3,"decision":"copy"}]}]}]}]}}"#
        XCTAssertEqual(PlexClient.decidedSubtitle(Data(subtitleOnly.utf8))?.id, 11)
    }
}
