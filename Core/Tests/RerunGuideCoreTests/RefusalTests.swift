import AVFoundation
import XCTest
@testable import RerunGuideCore

/// A server's "no" to a stream reaches the viewer as one plain sentence (Plex's /decision codes, Emby and Jellyfin's
/// PlaybackInfo ErrorCode), and a Plex Relay link asks for a stream the relay can carry. The servers are stubbed
/// (`PlexAddressTests.Stub`).
final class RefusalTests: XCTestCase {
    typealias Stub = PlexAddressTests.Stub
    override func setUp() { URLProtocol.registerClass(Stub.self); Stub.seen = []; Stub.routes = [:] }
    override func tearDown() { URLProtocol.unregisterClass(Stub.self) }

    private let item = MediaItem(id: "7", kind: .movie, title: "Night Shift", runtime: 5400)

    func testPlexDecisionCodes() {
        XCTAssertEqual(PlexClient.refusal(general: 2013, transcode: nil), "This Plex server won’t stream to this account away from home.")
        XCTAssertEqual(PlexClient.refusal(general: 2000, transcode: nil), "The server can’t play or convert this program for this device.")
        XCTAssertEqual(PlexClient.refusal(general: 1001, transcode: 4005), "The server can’t play or convert this program for this device.")
        // Anything else goes ahead to start.m3u8: direct play or conversion OK, another trouble, no decision read.
        XCTAssertNil(PlexClient.refusal(general: 1000, transcode: 1000))
        XCTAssertNil(PlexClient.refusal(general: 1001, transcode: 1001))
        XCTAssertNil(PlexClient.refusal(general: 2001, transcode: nil))
        XCTAssertNil(PlexClient.refusal(general: nil, transcode: nil))
    }

    func testEmbyAndJellyfinErrorCodes() {
        XCTAssertEqual(JellyfinClient.refusal("NotAllowed"), "The server doesn’t let this account play this program.")
        XCTAssertEqual(JellyfinClient.refusal("RateLimitExceeded"), "The server is at its stream limit. Try again in a moment.")
        XCTAssertEqual(JellyfinClient.refusal("NoCompatibleStream"), "The server has no stream this device can play.")
        XCTAssertNil(JellyfinClient.refusal(nil))
        XCTAssertNil(JellyfinClient.refusal("SomethingNew"))
    }

    /// The load ends with the sentence alone, its whole error text; a decision that refuses nothing still plays.
    func testPlexLoadStopsAtARefusal() async throws {
        let plex = PlexClient(baseURL: URL(string: "https://den.invalid:32400")!, token: "t", clientID: "test")
        Stub.routes["den.invalid/video/:/transcode/universal/decision"] = #"{"MediaContainer":{"generalDecisionCode":2013,"generalDecisionText":"No."}}"#
        do { _ = try await plex.playbackSource(for: item, startingAt: 0, session: "watch"); XCTFail("played") }
        catch { XCTAssertEqual(error.localizedDescription, "This Plex server won’t stream to this account away from home.") }
        XCTAssertEqual(Stub.seen.last?.value(forHTTPHeaderField: "Accept"), "application/json")
        Stub.routes["den.invalid/video/:/transcode/universal/decision"] = #"{"MediaContainer":{"generalDecisionCode":1001}}"#
        let src = try await plex.playbackSource(for: item, startingAt: 0, session: "watch")
        XCTAssertEqual(src.url.path, "/video/:/transcode/universal/start.m3u8")
    }

    /// HDR is tone-mapped where the device can't show it, and everywhere once a screen turned an HDR stream down.
    func testPlexToneMapsHDRTheScreenRefused() async throws {
        let plex = PlexClient(baseURL: URL(string: "https://den.invalid:32400")!, token: "t", clientID: "test")
        Stub.routes["den.invalid/video/:/transcode/universal/decision"] = #"{"MediaContainer":{"generalDecisionCode":1001}}"#
        func toneMaps() async throws -> Bool {
            let src = try await plex.playbackSource(for: item, startingAt: 0, session: "watch")
            let profile = URLComponents(url: src.url, resolvingAgainstBaseURL: false)?.queryItems?
                .first { $0.name == "X-Plex-Client-Profile-Extra" }?.value ?? ""
            return profile.contains("name=video.colorTrc&list=bt709|smpte170m|bt470bg")
        }
        let before = try await toneMaps()
        XCTAssertEqual(before, !AVPlayer.eligibleForHDRPlayback)
        await MainActor.run { PlexClient.hdrRefused = true }
        let after = try? await toneMaps()
        await MainActor.run { PlexClient.hdrRefused = false }
        XCTAssertEqual(after, true)
    }

    /// A video this device wouldn't start as it is (`TrackSelection.convert`): Plex is asked for H.264 with no video
    /// copied, Jellyfin and Emby for neither the file nor a copy (Emby reads that in the query), Emby in TS.
    func testConvertedVideo() async throws {
        let plex = PlexClient(baseURL: URL(string: "https://den.invalid:32400")!, token: "t", clientID: "test")
        Stub.routes["den.invalid/video/:/transcode/universal/decision"] = #"{"MediaContainer":{"generalDecisionCode":1001}}"#
        Stub.routes["jf.invalid/Items/7/PlaybackInfo"] = #"{"MediaSources":[{"Id":"7","TranscodingUrl":"/videos/7/master.m3u8?VideoCodec=h264,hevc&SegmentContainer=mp4"}]}"#
        for convert in [false, true] {
            var sel = TrackSelection(); sel.convert = convert
            let p = try await plex.playbackSource(for: item, startingAt: 0, session: "watch", tracks: sel)
            let q = URLComponents(url: p.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertEqual(q.first { $0.name == "directStream" }?.value, convert ? "0" : "1")
            XCTAssertEqual(q.first { $0.name == "X-Plex-Client-Profile-Extra" }?.value?.contains("videoCodec=\(convert ? "h264" : "h264,hevc")&"), true)
            for kind in [ServerKind.jellyfin, .emby] {
                let jf = JellyfinClient(baseURL: URL(string: "https://jf.invalid")!, token: "t", userID: "u", deviceID: "d", kind: kind)
                let j = try await jf.playbackSource(for: item, startingAt: 0, session: "watch", tracks: sel)
                XCTAssertEqual(j.url.query()?.contains(convert && kind == .emby ? "VideoCodec=h264&SegmentContainer=ts" : "VideoCodec=h264,hevc&SegmentContainer=mp4"), true)
                let body = try JSONSerialization.jsonObject(with: Stub.bodies.last ?? Data()) as? [String: Any]
                for key in ["EnableDirectPlay", "EnableDirectStream", "AllowVideoStreamCopy"] { XCTAssertEqual(body?[key] as? Bool, !convert, key) }
                let asked = Stub.seen.last?.url?.query() ?? ""
                for key in ["EnableDirectPlay", "EnableDirectStream"] { XCTAssertTrue(asked.contains("\(key)=\(!convert)"), key) }
            }
        }
    }

    func testJellyfinLoadStopsAtARefusal() async {
        let jf = JellyfinClient(baseURL: URL(string: "https://jf.invalid")!, token: "t", userID: "u", deviceID: "d", kind: .jellyfin)
        Stub.routes["jf.invalid/Items/7/PlaybackInfo"] = #"{"ErrorCode":"RateLimitExceeded"}"#   // no MediaSources: it still decodes
        do { _ = try await jf.playbackSource(for: item, startingAt: 0, session: "watch"); XCTFail("played") }
        catch { XCTAssertEqual(error.localizedDescription, "The server is at its stream limit. Try again in a moment.") }
    }

    /// A refused request (401) and what it comes to, for every combination of answers (`SignInCheck`): only a sign-in that
    /// is really dead signs the device out.
    func testRefusedSignIn() {
        typealias C = SignInCheck
        for kind in [ServerKind.plex, .jellyfin, .emby] {
            XCTAssertEqual(C.verdict(kind, .allowed), .fine)
            XCTAssertEqual(C.verdict(kind, .unclear), .unclear)
            XCTAssertEqual(C.verdict(kind, .refused), kind == .plex ? .askPlexTV : .signOut)
        }
        let plexTV: [(C.PlexTV, C.Verdict)] = [
            (.refused, .signOut), (.gone, .signOut), (.same, .unclear), (.unclear, .unclear),
            (.new("t2", .allowed), .renew("t2")), (.new("t2", .refused), .signOut), (.new("t2", .unclear), .unclear)]
        for (says, want) in plexTV { XCTAssertEqual(C.verdict(.plex, .refused, plexTV: says), want, "\(says)") }
    }

    /// Plex Relay: at most 1.5 Mbps at 480p whatever Settings says, the preview included. Off the relay, as before.
    func testRelayCapsTheStream() {
        func cap(_ kbps: Int, _ session: String = "watch", relay: Bool) -> String {
            PlexClient.capQuery(kbps, session: session, relay: relay).map { "\($0.name)=\($0.value ?? "")" }.joined(separator: "&")
        }
        XCTAssertEqual(cap(0, relay: true), "maxVideoBitrate=1500&videoResolution=720x480")
        XCTAssertEqual(cap(20000, relay: true), "maxVideoBitrate=1500&videoResolution=720x480")
        XCTAssertEqual(cap(0, "preview", relay: true), "maxVideoBitrate=1500&videoResolution=720x480")
        XCTAssertEqual(cap(0, relay: false), "")
        XCTAssertEqual(cap(8000, relay: false), "maxVideoBitrate=8000&videoResolution=1920x1080")
        XCTAssertEqual(cap(2000, relay: false), "maxVideoBitrate=2000&videoResolution=1280x720")
        XCTAssertEqual(cap(0, "preview", relay: false), "maxVideoBitrate=4000&videoResolution=1280x720")
    }
}
