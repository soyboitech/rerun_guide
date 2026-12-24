import Foundation

/// What the servers' device lists call this client: X-Plex-Platform / X-Plex-Device, the MediaBrowser `Device`.
/// iPhone vs iPad comes from the hardware model (no UIKit here); the simulator reports "arm64" and passes as an iPhone.
let clientDevice: (platform: String, device: String) = {
    #if os(tvOS)
    return ("tvOS", "Apple TV")
    #elseif targetEnvironment(macCatalyst) || os(macOS)
    return ("iOS", "Mac")   // Plex has no profile for "macOS" (start.m3u8 → 400); transcodes now send "Generic" (PlexClient.transcodeSource)
    #else
    var u = utsname(); uname(&u)
    let machine = withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    return ("iOS", machine.hasPrefix("iPad") ? "iPad" : "iPhone")
    #endif
}()

/// The app's version for X-Plex-Version and the MediaBrowser `Version`, so a server's device list shows the build that
/// is really talking to it. "1.0" covers a host with no version; under `swift test` it is the test runner's.
let clientVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"

/// Every backend (Plex, Emby, Jellyfin, demo) implements this. The guide and player only ever see this protocol.
public protocol MediaServer: Sendable {
    var kind: ServerKind { get }
    /// Human name shown in Settings ("Living Room", "Basement").
    var serverName: String { get }
    /// Libraries/sections the user can put on the air.
    func libraries() async throws -> [LibrarySection]
    /// Every movie and episode in `sections` (nil = every library). Called at launch once the cache is six hours old, and
    /// on "Rebuild"; the app caches it.
    func libraryItems(in sections: [LibrarySection]?) async throws -> [MediaItem]
    /// The newest items in `sections` (nil = every library) by date added: at most `limit` movies and `limit` episodes per
    /// library, cheap enough to ask every time the app opens. Feeds the channels between full loads.
    func recentlyAdded(in sections: [LibrarySection]?, limit: Int) async throws -> [MediaItem]
    /// Stream URL for `item`, starting `offset` seconds in (the guide joins shows mid-stream).
    /// `session` is a caller-chosen label ("preview", "watch") so a backend keeps one server-side stream per purpose.
    func playbackSource(for item: MediaItem, startingAt offset: TimeInterval, session: String, tracks: TrackSelection) async throws -> PlaybackSource
    /// Audio and subtitle tracks of `item`, for the picker. Empty when the backend can't say.
    func tracks(for item: MediaItem) async throws -> [MediaTrack]
    /// A trailer for `item` (local extra or remote trailer the server can stream), or nil when it has none.
    func trailer(for item: MediaItem, session: String) async throws -> PlaybackSource?
    /// Best-effort release of the server-side stream for `session`; no-op for backends without one.
    func stopPlayback(session: String) async
    /// Marks `item` (an episode itself, not its show) watched for the signed-in user, as the server's own "mark as
    /// watched" does. No-op for the demo.
    func markWatched(_ item: MediaItem) async throws
    /// Tells the server where the viewer is in `item`, as its own apps do, so its Continue Watching keeps the place
    /// (`AppModel.reportTick`: a program started from its beginning). `session`: the stream's label, as in
    /// `playbackSource`. Best effort, given up after 5 s. No-op for the demo.
    func report(_ event: PlaybackReport, item: MediaItem, position: TimeInterval, session: String) async
    /// Absolute, authenticated URL for a server-relative artwork path, or nil.
    func artworkURL(path: String?) -> URL?
    /// The server's playlists or collections (`kind`; every other kind has none), for the New channel picker: each one's
    /// name, id and size. Where a server keeps collections by library, those of `sections` (nil = every library).
    func lists(_ kind: ChannelBuilder.CandidateKind, in sections: [LibrarySection]?) async throws -> [ChannelBuilder.Candidate]
    /// What a playlist or collection holds, in its order (`ChannelBuilder.listItems` finds it in the library).
    func members(of id: String, _ kind: ChannelBuilder.CandidateKind) async throws -> [ListMember]
}

/// A progress report (`MediaServer.report`): the program started, is at a place playing or paused, or was left.
public enum PlaybackReport: Sendable { case start, playing, paused, stop }

/// One entry of a playlist or collection as the server lists it: a film or an episode, or a whole show (a Plex collection
/// can hold shows).
public enum ListMember: Equatable, Sendable { case item(MediaItem), show(id: String, title: String) }

public extension MediaServer {
    var serverName: String { kind.displayName }
    func libraries() async throws -> [LibrarySection] { [] }
    func recentlyAdded(in sections: [LibrarySection]?, limit: Int) async throws -> [MediaItem] { [] }
    func trailer(for item: MediaItem, session: String) async throws -> PlaybackSource? { nil }
    func tracks(for item: MediaItem) async throws -> [MediaTrack] { [] }
    /// Server-default tracks (the guide preview, trailers).
    func playbackSource(for item: MediaItem, startingAt offset: TimeInterval, session: String) async throws -> PlaybackSource {
        try await playbackSource(for: item, startingAt: offset, session: session, tracks: TrackSelection())
    }
    func stopPlayback(session: String) async {}
    func markWatched(_ item: MediaItem) async throws {}
    func report(_ event: PlaybackReport, item: MediaItem, position: TimeInterval, session: String) async {}
    func lists(_ kind: ChannelBuilder.CandidateKind, in sections: [LibrarySection]?) async throws -> [ChannelBuilder.Candidate] { [] }
    func members(of id: String, _ kind: ChannelBuilder.CandidateKind) async throws -> [ListMember] { [] }
    /// Wide art for the preview window, falling back to the poster.
    func backdropURL(for item: MediaItem) -> URL? { artworkURL(path: item.backdropPath ?? item.artworkPath) }
}

public enum MediaServerError: Error, LocalizedError, Sendable {
    case unauthorized
    case http(Int, String)
    case invalidResponse(String)
    case notFound(String)
    /// The server answered and said no (an account's limits, no stream for this device). The sentence is written for the
    /// viewer and is the whole message.
    case refused(String)

    public var errorDescription: String? {
        switch self {
        case .unauthorized: return "Not authorized. Sign in again."
        case .http(let code, _): return "Server returned \(code)"
        case .invalidResponse(let why): return "Unexpected response: \(why)"
        case .notFound(let what): return "Not found: \(what)"
        case .refused(let why): return why
        }
    }
}

/// One refused request (`MediaServerError.unauthorized`) is a question, not a verdict: a server can refuse a single trailer
/// or stream, and Plex refuses everything for a while when it can't reach plex.tv to look the token up. The app asks
/// (`AppModel.checkSignIn`), and `verdict` says what the answers come to.
public enum SignInCheck {
    /// The server's answer when it is asked for its libraries, which it owes every sign-in it knows. `unclear`: none, or
    /// one that says nothing about the sign-in (busy, starting up).
    public enum Answer: Sendable { case allowed, refused, unclear }
    /// plex.tv's answer when it is asked, with the account's token, for the token of a server that refused: it doesn't
    /// take the account's token, it no longer lists the server for the account, it hands out the same token again, or a
    /// new one, with the server's own answer to that. `unclear`: no answer, or no account token to ask with.
    public enum PlexTV: Sendable { case refused, gone, same, new(String, Answer), unclear }
    /// `unclear`: nothing changes, and the next refusal asks again. `renew`: go on with this token.
    public enum Verdict: Equatable, Sendable { case fine, unclear, askPlexTV, renew(String), signOut }

    public static func ask(_ server: any MediaServer) async -> Answer {
        do { _ = try await server.libraries(); return .allowed }
        catch MediaServerError.unauthorized { return .refused }
        catch { return .unclear }
    }

    /// `plexTV`: nil until it has been asked. The same token again is no reason to sign out: plex.tv stands by it, so the
    /// server is the one that can't tell, and signing in again would only bring that token back.
    public static func verdict(_ kind: ServerKind, _ server: Answer, plexTV: PlexTV? = nil) -> Verdict {
        switch (server, plexTV) {
        case (.allowed, _): .fine
        case (.unclear, _): .unclear
        case (.refused, _) where kind != .plex: .signOut
        case (.refused, nil): .askPlexTV
        case (.refused, .new(let token, .allowed)): .renew(token)
        case (.refused, .refused), (.refused, .gone), (.refused, .new(_, .refused)): .signOut
        case (.refused, .same), (.refused, .unclear), (.refused, .new(_, .unclear)): .unclear
        }
    }
}

/// Minimal shared HTTP helper. Throws `MediaServerError` on non-2xx, which includes an https → http redirect it refused.
public enum HTTP {
    /// `redirects: false`: a 3xx is the answer (so it throws), for a question only the asked address may answer.
    public static func data(_ request: URLRequest, redirects: Bool = true) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: request, delegate: redirects ? NoDowngrade.shared : NoDowngrade.none)
        guard let http = response as? HTTPURLResponse else { throw MediaServerError.invalidResponse("not HTTP") }
        guard (200..<300).contains(http.statusCode) else {
            // 401 only: a 403 refuses a good token (a Jellyfin access schedule, remote access off, a proxy's block), and
            // `.unauthorized` puts the sign-in in question (`SignInCheck`). Emby's parental controls refuse with a 401 of
            // their own, marked X-Application-Error-Code: ParentalControl.
            if http.statusCode == 401, http.value(forHTTPHeaderField: "X-Application-Error-Code") != "ParentalControl" { throw MediaServerError.unauthorized }
            throw MediaServerError.http(http.statusCode, String(decoding: data, as: UTF8.self))
        }
        return data
    }

    public static func json<T: Decodable>(_ request: URLRequest, as type: T.Type = T.self, redirects: Bool = true) async throws -> T {
        let data = try await data(request, redirects: redirects)
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw MediaServerError.invalidResponse("\(error)") }
    }
}

/// One ask of a sign-in poll, which goes on for minutes: a request that got no answer (a Wi-Fi blip, the app suspended
/// mid-request) or that the server was too busy for is nil, "not yet", so the code on screen stays good. Anything else
/// the server said, an expired code included, is thrown.
func pollAnswer<T>(_ ask: () async throws -> T?) async throws -> T? {
    do { return try await ask() }
    catch let e as URLError where e.code != .cancelled { return nil }
    catch MediaServerError.http(let code, _) where code == 429 || code >= 500 { return nil }
}

/// Shows a sign-in code and asks every 3 s until it is approved. The viewer types it elsewhere, or off TV on a page over
/// the app; an app iOS suspends meanwhile goes on with the same code when it is back. A code the server no longer knows
/// (`notFound`) is replaced by a fresh one (the viewer just reads the new code), at most ten of them.
@MainActor
public func approvedCode<Code: Sendable, Answer: Sendable>(
    every pause: Duration = .seconds(3), request: @MainActor () async throws -> Code, show: @MainActor (Code) -> Void,
    poll: @MainActor (Code) async throws -> Answer?
) async throws -> Answer {
    for _ in 0..<10 {
        let code = try await request()
        try Task.checkCancellation()   // left meanwhile: the page may be asking for another code already
        show(code)
        do {
            while true {
                try await Task.sleep(for: pause)
                if let answer = try await poll(code) { return answer }
            }
        } catch MediaServerError.notFound { }   // expired
    }
    throw MediaServerError.refused("The code expired. Try again for a new one.")
}

/// Stops an https → http redirect: the token header would follow it in the clear. Stopped, the 3xx itself comes back.
/// `none` stops every redirect.
private final class NoDowngrade: NSObject, URLSessionTaskDelegate, Sendable {
    static let shared = NoDowngrade(follows: true), none = NoDowngrade(follows: false)
    let follows: Bool
    init(follows: Bool) { self.follows = follows }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        let https = { (r: URLRequest?) in r?.url?.scheme?.lowercased() == "https" }
        return !follows || https(task.currentRequest) && !https(request) ? nil : request
    }
}
