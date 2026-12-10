import XCTest
@testable import RerunGuideCore

/// `report`: what each server's own apps send while a program plays. The servers are stubbed with `PlexAddressTests.Stub`.
/// The rule that decides when (AppModel+Watch) needs the app: the web's progress-report.test.ts covers it.
final class ProgressReportTests: XCTestCase {
    typealias Stub = PlexAddressTests.Stub
    let film = MediaItem(id: "m9", kind: .movie, title: "Film", runtime: 6000)

    override func setUp() {
        URLProtocol.registerClass(Stub.self)
        Stub.seen = []; Stub.bodies = []
        Stub.routes = ["plex.test/:/timeline": "", "jf.test/Videos/ActiveEncodings": "",
                       "jf.test/Sessions/Playing": "", "jf.test/Sessions/Playing/Progress": "", "jf.test/Sessions/Playing/Stopped": "",
                       // PlaybackInfo as a server that transcodes answers it: one source, a play session, the account's two default streams.
                       "jf.test/Items/m9/PlaybackInfo": #"""
                           {"PlaySessionId":"ps1","MediaSources":[{"Id":"src9","SupportsDirectPlay":false,"TranscodingUrl":"/videos/m9/master.m3u8?a=1",
                            "DefaultAudioStreamIndex":2,"DefaultSubtitleStreamIndex":4}]}
                           """#]
    }
    override func tearDown() { URLProtocol.unregisterClass(Stub.self) }

    func testPlexTimelineUnderTheStreamsOwnSession() async throws {
        for (event, state) in [(PlaybackReport.start, "playing"), (.playing, "playing"), (.paused, "paused"), (.stop, "stopped")] {
            Stub.seen = []
            await PlexClient(baseURL: URL(string: "https://plex.test:32400")!, token: "tok", clientID: "dev").report(event, item: film, position: 61.5, session: "watch")
            XCTAssertEqual(Stub.seen.count, 1, state)
            let r = try XCTUnwrap(Stub.seen.first), url = try XCTUnwrap(r.url)
            XCTAssertEqual(r.httpMethod, "GET", state)
            XCTAssertEqual(url.path, "/:/timeline", state)
            XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.map { "\($0.name)=\($0.value ?? "")" },
                           ["ratingKey=m9", "key=/library/metadata/m9", "identifier=com.plexapp.plugins.library", "state=\(state)",
                            "time=61500", "duration=6000000"], state)
            XCTAssertEqual(r.value(forHTTPHeaderField: "X-Plex-Session-Identifier"), "dev-watch", state)
            XCTAssertEqual(r.value(forHTTPHeaderField: "X-Plex-Token"), "tok", state)
        }
    }

    /// The reports `block` made, as JSON objects, in order.
    func reports(_ block: (JellyfinClient) async throws -> Void, kind: ServerKind = .jellyfin) async throws -> [[String: Any]] {
        Stub.seen = []; Stub.bodies = []
        try await block(JellyfinClient(baseURL: URL(string: "https://jf.test")!, token: "tok", userID: "u1", deviceID: "dev", kind: kind))
        return try zip(Stub.seen, Stub.bodies).filter { $0.0.url?.path.hasPrefix("/Sessions/Playing") == true }.map { r, body in
            XCTAssertEqual(r.httpMethod, "POST")
            return try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any]).merging(["path": r.url!.path]) { a, _ in a }
        }
    }

    func testJellyfinAndEmbyNameTheStreamAndItsPlaySessionOnlyWhileItRuns() async throws {
        for kind in [ServerKind.jellyfin, .emby] {
            let got = try await reports({ jf in
                _ = try await jf.playbackSource(for: film, startingAt: 0, session: "watch", tracks: TrackSelection())
                await jf.report(.start, item: film, position: 61.5, session: "watch")
                await jf.report(.playing, item: film, position: 71.5, session: "watch")
                await jf.report(.stop, item: film, position: 75, session: "watch")   // its play session still held (a skip to live plays on): named, it would end the stream
                await jf.stopPlayback(session: "watch")   // a reload or Home: the reports go on without the play session
                await jf.report(.paused, item: film, position: 75, session: "watch")
            }, kind: kind)
            let k = "\(kind)"
            XCTAssertEqual(got.map { $0["path"] as? String }, ["/Sessions/Playing", "/Sessions/Playing/Progress", "/Sessions/Playing/Stopped", "/Sessions/Playing/Progress"], k)
            for o in got { XCTAssertEqual([o["ItemId"] as? String, o["MediaSourceId"] as? String], ["m9", "src9"], k) }
            XCTAssertEqual(got.map { $0["PositionTicks"] as? Int64 }, [615_000_000, 715_000_000, 750_000_000, 750_000_000], k)
            XCTAssertEqual(got.map { $0["PlaySessionId"] as? String }, ["ps1", "ps1", nil, nil], k)
            // The server's own pick when the app asked for none, in every report but the stop.
            XCTAssertEqual(got.map { $0["AudioStreamIndex"] as? Int }, [2, 2, nil, 2], k)
            XCTAssertEqual(got.map { $0["SubtitleStreamIndex"] as? Int }, [4, 4, nil, 4], k)
            XCTAssertEqual(got.map { $0["IsPaused"] as? Bool }, [nil, false, nil, true], k)
            XCTAssertEqual(got.map { $0["EventName"] as? String }, [nil, "TimeUpdate", nil, "Pause"], k)
        }
    }

    func testPicksAreTheStreamsOwn() async throws {
        for (tracks, audio, subtitle) in [(TrackSelection(audioID: "3", subtitle: .track("5")), 3, 5), (TrackSelection(subtitle: .off), 2, -1)] {
            let got = try await reports { jf in
                _ = try await jf.playbackSource(for: film, startingAt: 0, session: "watch", tracks: tracks)
                await jf.report(.start, item: film, position: 61.5, session: "watch")
            }
            XCTAssertEqual(got.count, 1)
            XCTAssertEqual(got.first?["AudioStreamIndex"] as? Int, audio)
            XCTAssertEqual(got.first?["SubtitleStreamIndex"] as? Int, subtitle)
        }
    }

    func testDemoAsksNothing() async {
        await DemoMediaServer().report(.start, item: film, position: 61.5, session: "watch")
        XCTAssertTrue(Stub.seen.isEmpty)
    }
}
