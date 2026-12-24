import AVFoundation
import Foundation
import os

public struct PlexPIN: Sendable {
    public let id: Int
    /// 4-char code the user types at https://plex.tv/link
    public let code: String
    public init(id: Int, code: String) { self.id = id; self.code = code }
}

public struct PlexServer: Identifiable, Sendable {
    public let id: String
    public let name: String
    /// Best reachable connection (local > remote > relay).
    public let baseURL: URL
    /// Per-server access token (differs from the account token for shared servers).
    public let accessToken: String
    /// Every address plex.tv lists for it, best first, so a device that moves between networks can pick again later
    /// (`AppModel.pickPlexAddress`, which off TV drops the plain-http ones away from the server's network). Empty for a
    /// server found by LAN discovery, which has no token either.
    public let addresses: [PlexAddress]
    /// The owner's plex.tv username when the server is shared with this account; nil for the account's own, an Emby
    /// Connect server or one found on the network.
    public let owner: String?
    /// False for a server of the account that answered at none of its addresses (`PlexAuth.allServers`): switched off,
    /// asleep or out of reach. `baseURL` is then only the best-ranked address, unchecked: the token must not go there.
    public let answers: Bool
    public init(id: String, name: String, baseURL: URL, accessToken: String, addresses: [PlexAddress] = [], owner: String? = nil, answers: Bool = true) {
        self.id = id; self.name = name; self.baseURL = baseURL; self.accessToken = accessToken; self.addresses = addresses
        self.owner = owner; self.answers = answers
    }
}

/// One of a server's addresses, and whether plex.tv says it is on the server's own network.
public struct PlexAddress: Codable, Sendable, Hashable {
    public let url: URL
    public let local: Bool
    /// Plex Relay: plex.tv forwards the stream for a server nothing else reaches. nil in lists saved before it was kept.
    public let relay: Bool?
    public init(url: URL, local: Bool, relay: Bool? = nil) { self.url = url; self.local = local; self.relay = relay }
}

// MARK: - Shared request plumbing

private let plexIdentity = [
    "X-Plex-Product": "Rerun Guide", "X-Plex-Version": clientVersion, "X-Plex-Platform": clientDevice.platform,
    "X-Plex-Device": clientDevice.device, "X-Plex-Device-Name": "Rerun Guide",
]

/// Every plex.tv and PMS request goes through here so the identity headers are always identical.
private func plexRequest(_ url: URL, token: String?, clientID: String, method: String = "GET",
                         timeout: TimeInterval = 30) -> URLRequest {
    var r = URLRequest(url: url, timeoutInterval: timeout)
    r.httpMethod = method
    r.setValue("application/json", forHTTPHeaderField: "Accept")
    r.setValue(clientID, forHTTPHeaderField: "X-Plex-Client-Identifier")
    if let token { r.setValue(token, forHTTPHeaderField: "X-Plex-Token") }
    for (k, v) in plexIdentity { r.setValue(v, forHTTPHeaderField: k) }
    return r
}

/// `base` + `path` (+ query), tolerating a base that carries a path prefix or trailing slash.
private func plexURL(_ base: URL, _ path: String, query: [URLQueryItem] = []) -> URL {
    var c = URLComponents(url: base, resolvingAgainstBaseURL: false)!
    c.path = (c.path.hasSuffix("/") ? String(c.path.dropLast()) : c.path) + path
    c.queryItems = query.isEmpty ? nil : query
    return c.url!
}

// MARK: - plex.tv

/// plex.tv account flow: request PIN → user enters it at plex.tv/link → poll → token → list servers.
public enum PlexAuth {
    /// plex.tv username/password sign-in (the "Type a server address instead" path). Returns the account token.
    /// Plex 2FA: user appends the 6-digit code to the password (official Plex guidance for apps using this endpoint); the UI says so.
    public static func signIn(username: String, password: String, clientID: String) async throws -> String {
        var req = plexRequest(URL(string: "https://plex.tv/api/v2/users/signin")!, token: nil, clientID: clientID, method: "POST")
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let unreserved = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        req.httpBody = Data([("login", username), ("password", password)]
            .map { "\($0)=\($1.addingPercentEncoding(withAllowedCharacters: unreserved) ?? $1)" }
            .joined(separator: "&").utf8)
        // HTTP.data already maps 401 (bad credentials / missing 2FA code) to .unauthorized.
        return try await HTTP.json(req, as: SignInResponse.self).authToken
    }

    private struct SignInResponse: Decodable { let authToken: String }

    private struct PINResponse: Decodable { let id: Int; let code: String; let authToken: String? }

    private struct Resource: Decodable {
        struct Connection: Decodable { let uri: String; let `protocol`: String; let local: Bool; let relay: Bool; let address: String?; let port: Int? }
        let name: String
        let clientIdentifier: String
        /// Comma-separated, e.g. "server" or "client,player".
        let provides: String
        let accessToken: String?
        let connections: [Connection]?
        /// The server's "Secure connections: Required": no plain-http address for it.
        let httpsRequired: Bool?
        /// plex.tv sees this device and the server at the same public IP: the device is on the server's network.
        let publicAddressMatches: Bool?
        /// False for a server shared with this account; `sourceTitle` then names its owner.
        let owned: Bool?
        let sourceTitle: String?
        var owner: String? { owned == false && sourceTitle?.isEmpty == false ? sourceTitle : nil }
    }
    private struct Identity: Decodable { struct Inner: Decodable { let machineIdentifier: String? }; let MediaContainer: Inner }

    /// `strong=true` yields the long OAuth code; omitting it yields the 4-char code for plex.tv/link.
    public static func requestPIN(clientID: String) async throws -> PlexPIN {
        let req = plexRequest(URL(string: "https://plex.tv/api/v2/pins")!, token: nil, clientID: clientID, method: "POST")
        let pin: PINResponse = try await HTTP.json(req)
        return PlexPIN(id: pin.id, code: pin.code)
    }

    /// nil until the user has claimed the PIN.
    public static func pollPIN(_ pin: PlexPIN, clientID: String) async throws -> String? {
        let req = plexRequest(URL(string: "https://plex.tv/api/v2/pins/\(pin.id)")!, token: nil, clientID: clientID)
        do { return try await pollAnswer { try await HTTP.json(req, as: PINResponse.self).authToken } }
        catch MediaServerError.http(404, _) { throw MediaServerError.notFound("PIN expired. Request a new code") }
    }

    private static let resourcesURL = URL(string: "https://plex.tv/api/v2/resources?includeHttps=1&includeRelay=1&includeIPv6=0")!

    /// Why `server(at:)` turned an address down: nothing Plex answered there, it's not a server on this account, or it
    /// is but none of the addresses plex.tv lists for it answered.
    public enum AddressError: Error, Sendable { case noServer, notOnAccount, unreachable }

    /// The account's server that `url` (an address the viewer typed or picked from a LAN reply) says it is. The address
    /// only names the server: its /identity, asked without a token, gives the machine; plex.tv must list that machine on
    /// this account; and the connection then goes to whichever address plex.tv lists for it answers as that machine (on the LAN,
    /// usually the plex.direct one, whose certificate is the server's own). No token is sent to the typed host unless
    /// plex.tv lists it, so a typo, or a LAN device claiming to be the server, gets nothing.
    public static func server(at url: URL, token: String, clientID: String) async throws -> PlexServer {
        // An address copied from a browser is cut before /web; one without a port is asked at Plex's own too (the first
        // to answer does: it only names the machine).
        guard var at = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw AddressError.noServer }
        at.percentEncodedPath = at.percentEncodedPath.split(separator: "/").prefix { $0.lowercased() != "web" }.map { "/" + $0 }.joined()
        var bases = [at.url]
        if at.port == nil, at.scheme?.lowercased() == "http" { at.port = 32400; bases.append(at.url) }
        let found = await withTaskGroup(of: String?.self) { group -> String? in
            for base in bases.compactMap({ $0 }) {
                group.addTask { (try? await HTTP.json(plexRequest(plexURL(base, "/identity"), token: nil, clientID: clientID, timeout: 8), as: Identity.self))?.MediaContainer.machineIdentifier }
            }
            for await id in group { if let id { group.cancelAll(); return id } }
            return nil
        }
        guard let id = found else { throw AddressError.noServer }
        let resources: [Resource] = try await HTTP.json(plexRequest(resourcesURL, token: token, clientID: clientID))
        guard let r = resources.first(where: { $0.clientIdentifier == id && $0.provides.split(separator: ",").contains("server") }),
              let serverToken = r.accessToken else { throw AddressError.notOnAccount }   // no token of its own: never send it the account's
        let known = ranked(r)
        guard let best = await bestAddress(trusted(known, r), machineID: id, clientID: clientID, waitForLAN: true) else { throw AddressError.unreachable }
        return PlexServer(id: id, name: r.name, baseURL: best, accessToken: serverToken, addresses: known, owner: r.owner)
    }

    /// plex.tv's addresses for the server, best first. A LAN connection also gets its plain http://address:port, unless
    /// the server requires secure connections: where the router blocks DNS answers that point at private IPs (DNS
    /// rebinding protection), the plex.direct name never resolves and that is the only way in at home. It ranks after
    /// the https ones, and like every address it must answer as this machine before a token goes to it (`trusted`).
    private static func ranked(_ r: Resource) -> [PlexAddress] {
        var all: [(rank: Int, address: PlexAddress)] = []
        for c in r.connections ?? [] {
            if let u = URL(string: c.uri) { all.append((priority(c) * 1000 + all.count, PlexAddress(url: u, local: c.local, relay: c.relay))) }
            if c.local, !c.relay, r.httpsRequired != true, let a = c.address, let p = c.port, let u = URL(string: "http://\(a):\(p)") {
                all.append((1 * 1000 + all.count, PlexAddress(url: u, local: true, relay: false)))   // priority of a local http connection
            }
        }
        var seen = Set<URL>()
        return all.sorted { $0.rank < $1.rank }.map(\.address).filter { seen.insert($0.url).inserted }
    }

    /// The ones of `ranked` worth probing from here. iPhone, iPad and Mac take a plain-http one (plex.tv's or the LAN
    /// one above) only when plex.tv says they are on the server's network: elsewhere (a café, a hotel) whoever answers
    /// there can pose as the server and read the token in the clear. The whole list is still saved, so
    /// `AppModel.pickPlexAddress`, which filters the same way, finds the LAN one again at home. A TV doesn't move networks.
    private static func trusted(_ ranked: [PlexAddress], _ r: Resource) -> [PlexAddress] {
        #if os(tvOS)
        return ranked
        #else
        return r.publicAddressMatches == true ? ranked : ranked.filter { $0.url.scheme != "http" }
        #endif
    }

    /// The token plex.tv hands out now for the server `machineID`, asked with the account `token` (`SignInCheck.PlexTV`);
    /// nil when it no longer lists that server for the account. `servers(only:)` can't tell that from a server that doesn't
    /// answer. A listed server without a token throws, like any other answer that settles nothing.
    public static func currentToken(machineID: String, token: String, clientID: String) async throws -> String? {
        let resources: [Resource] = try await HTTP.json(plexRequest(resourcesURL, token: token, clientID: clientID, timeout: 8))
        guard let r = resources.first(where: { $0.clientIdentifier == machineID }) else { return nil }
        guard let serverToken = r.accessToken else { throw MediaServerError.invalidResponse("no token for the server") }
        return serverToken
    }

    /// Whether plex.tv sees this device on `machineID`'s network (`publicAddressMatches`), asked with the account
    /// `token`. iPhone, iPad and Mac trust a plain-http address only then. No token, an error or no answer: false.
    /// 8 s, not 30: a plain-http link waits on this at launch. ponytail: it means "same public IP", which a shared exit
    /// (carrier-grade NAT, one VPN) also gives off the server's network; plex.tv offers nothing finer.
    public static func onServerNetwork(machineID: String, token: String?, clientID: String) async -> Bool {
        guard let token, let resources = try? await HTTP.json(plexRequest(resourcesURL, token: token, clientID: clientID, timeout: 8),
                                                              as: [Resource].self) else { return false }
        return resources.first { $0.clientIdentifier == machineID }?.publicAddressMatches == true
    }

    /// Every server on the account that answers, or with `only`, just that machineIdentifier (finding a moved server).
    public static func servers(token: String, clientID: String, only: String? = nil) async throws -> [PlexServer] {
        try await allServers(token: token, clientID: clientID, only: only).filter(\.answers)
    }

    /// Every server on the account in plex.tv's order, for sign-in: one that doesn't answer is there too (`answers`
    /// false), so the viewer reads that it is off instead of that there is none. All are asked at once, so the wait is the
    /// slowest one's, not the sum. `only`: as in `servers`.
    /// shortcut: no limit on how many at once; ask in batches if an account with dozens of shared servers shows good ones
    /// as silent (selecting one asks it alone).
    public static func allServers(token: String, clientID: String, only: String? = nil) async throws -> [PlexServer] {
        let resources: [Resource] = try await HTTP.json(plexRequest(resourcesURL, token: token, clientID: clientID))
        return await withTaskGroup(of: (Int, PlexServer?).self) { group in
            for (i, r) in resources.enumerated() where r.provides.split(separator: ",").contains("server") && (only == nil || r.clientIdentifier == only) {
                guard let serverToken = r.accessToken else { continue }   // no token of its own: never send it the account's
                group.addTask {
                    // Probe LAN addresses even for shared servers: a family member's Apple TV usually sits on the server's LAN, and
                    // going out via the public address hairpins through the router (verified: /identity answers, big pages time out).
                    // Only an address whose /identity reports this server's machineIdentifier counts (firstAnswering).
                    let ranked = Self.ranked(r)
                    let found = await bestAddress(trusted(ranked, r), machineID: r.clientIdentifier, clientID: clientID, waitForLAN: true)
                    // One plex.tv knows no address for gets a name that leads nowhere, its own, so that it is listed too.
                    guard let url = found ?? ranked.first?.url ?? URL(string: "https://\(r.clientIdentifier).invalid") else { return (i, nil) }
                    return (i, PlexServer(id: r.clientIdentifier, name: r.name, baseURL: url, accessToken: serverToken, addresses: ranked,
                                          owner: r.owner, answers: found != nil))
                }
            }
            var servers: [Int: PlexServer] = [:]
            for await (i, s) in group { servers[i] = s }
            return resources.indices.compactMap { servers[$0] }
        }
    }

    /// The first of `ranked` that answers as `machineID` (all probed at once, GET /identity; 2 s for LAN, 4 s otherwise).
    /// `waitForLAN`, iPhone / iPad / Mac only: when only a non-LAN address answered, try the LAN ones twice more, 2 s
    /// apart (at most ~10 s more away from home). The first LAN request fails while the system asks for local-network permission, and settling for the
    /// public address hairpins every request through the router (big library pages time out). tvOS has no such prompt.
    public static func bestAddress(_ ranked: [PlexAddress], machineID: String, clientID: String, waitForLAN: Bool = false) async -> URL? {
        let found = await firstAnswering(ranked, machineID: machineID, clientID: clientID)
        #if !os(tvOS)
        let lan = ranked.filter(\.local)
        if waitForLAN, !lan.isEmpty, !lan.contains(where: { $0.url == found }) {
            for _ in 0..<2 {
                try? await Task.sleep(for: .seconds(2))
                if let url = await firstAnswering(lan, machineID: machineID, clientID: clientID) { return url }
            }
        }
        #endif
        return found
    }

    /// Probes every address at once; the best-ranked one whose /identity reports `machineID` wins (a stranger's LAN at
    /// the same IP can't impersonate the server).
    private static func firstAnswering(_ ranked: [PlexAddress], machineID: String, clientID: String) async -> URL? {
        await withTaskGroup(of: Int?.self) { group in
            for (i, a) in ranked.enumerated() {
                group.addTask {
                    let req = plexRequest(plexURL(a.url, "/identity"), token: nil, clientID: clientID, timeout: a.local ? 2 : 4)   // a LAN server answers in ms
                    return (try? await HTTP.json(req, as: Identity.self))?.MediaContainer.machineIdentifier == machineID ? i : nil
                }
            }
            var best: Int?
            for await i in group {
                guard let i, i < best ?? .max else { continue }
                best = i
                if i == 0 { group.cancelAll(); break }  // nothing can beat the top candidate; stop waiting on the rest
            }
            return best.map { ranked[$0].url }
        }
    }

    private static func priority(_ c: Resource.Connection) -> Int {
        (c.local ? 0 : c.relay ? 2 : 1) * 2 + (c.protocol == "https" ? 0 : 1)
    }
}

// MARK: - Plex Media Server

public final class PlexClient: MediaServer, Sendable {
    public let kind: ServerKind = .plex
    public let baseURL: URL
    public let token: String
    public let clientID: String

    public let serverName: String

    /// Streaming cap in kbit/s, 0 = original. Applied to transcode/direct-stream requests.
    public let maxBitrateKbps: Int
    /// `baseURL` is a Plex Relay address (`PlexAddress.relay`): streams get the relay's cap (`capQuery`).
    public let relay: Bool
    /// The screen turned an HDR stream down although `AVPlayer.eligibleForHDRPlayback` said it could show HDR. Set by the
    /// player, cleared when the app comes back to the foreground; meanwhile Plex tone-maps HDR (`transcodeSource`).
    @MainActor public static var hdrRefused = false
    /// The part and streams `tracks(for:)` read last, by rating key: `playbackSource` follows them to the subtitle that
    /// will show (the pick, or the one Plex has selected) without asking again.
    private let kept = OSAllocatedUnfairLock<(key: String, partID: Int, streams: [Stream])?>(initialState: nil)
    /// A film's picks, its decision and the put-back (`playbackSource`), as one task a cancelled load can't cut short. The
    /// next load of that film waits for it before it reads the streams: read between the two PUTs, the Settings' pick
    /// would pass for the account's own and be "put back" for good.
    private let units = OSAllocatedUnfairLock<[String: Task<Data?, Never>]>(initialState: [:])

    public init(baseURL: URL, token: String, clientID: String, serverName: String = "Plex", maxBitrateKbps: Int = 0, relay: Bool = false) {
        self.serverName = serverName; self.maxBitrateKbps = maxBitrateKbps; self.relay = relay
        self.baseURL = baseURL; self.token = token; self.clientID = clientID
    }

    // Plex omits any field it has no value for, so everything but keys/titles is optional.
    private struct Container<T: Decodable>: Decodable {
        struct Inner: Decodable { let totalSize: Int?; let Directory: [T]?; let Metadata: [T]? }
        let MediaContainer: Inner
    }
    private struct Directory: Decodable { let key: String; let type: String; let title: String? }
    private struct Metadata: Decodable {
        struct Tag: Decodable { let tag: String }
        let ratingKey: String
        let title: String?
        /// A film's cut ("Directors Cut"), from the file name's {edition-…}.
        let editionTitle: String?
        let year: Int?
        /// Unix seconds.
        let addedAt: Int?
        /// Milliseconds.
        let duration: Int?
        /// Times this account watched it (or marked it watched); absent = never. Stopping partway only sets viewOffset.
        let viewCount: Int?
        let thumb: String?
        let art: String?
        let summary: String?
        let contentRating: String?
        /// Extras only: "trailer", "behindTheScenes", …
        let subtype: String?
        let index: Int?
        let parentIndex: Int?
        let grandparentTitle: String?
        let grandparentRatingKey: String?
        let grandparentThumb: String?
        let grandparentArt: String?
        let Genre: [Tag]?
        let Director: [Tag]?
        let Role: [Tag]?
        /// 0 to 10. Lenient: one odd value must not fail the whole page.
        let audienceRating: LenientDouble?, rating: LenientDouble?
        /// This account's own rating, 0 to 10; absent = not rated.
        let userRating: LenientDouble?
        /// In a playlist or collection: "movie", "episode", "show", "season". A playlist's size is `leafCount`, a collection's
        /// `childCount`. Lenient: an older server sends them as text.
        let type: String?, leafCount: LenientDouble?, childCount: LenientDouble?
        var genres: [String] { Genre?.map(\.tag) ?? [] }
        var directors: [String] { Director?.map(\.tag) ?? [] }
        var actors: [String] { (Role ?? []).prefix(6).map(\.tag) }
        var runtime: TimeInterval? { duration.flatMap { $0 > 0 ? TimeInterval($0) / 1000 : nil } }
        var watched: Bool { (viewCount ?? 0) > 0 }
        var score: Double? { audienceRating?.value ?? rating?.value }
        /// Rated four stars or more: Plex's favorite.
        var loved: Bool { (userRating?.value ?? 0) >= 8 }
    }
    /// `/library/metadata/{key}` → Media[0].Part[0].Stream[]; streamType 1 video, 2 audio, 3 subtitle.
    private struct Stream: Decodable {
        let id: Int; let streamType: Int; let codec: String?
        /// "English" / "eng" (ISO 639-2/B).
        let language: String?; let languageCode: String?
        /// title is a custom name ("Commentary"); displayTitle is Plex's summary ("English (AAC Stereo)").
        let title: String?; let displayTitle: String?
        let `default`: Bool?; let forced: Bool?
        /// Plex's "SDH" flag on a subtitle.
        let hearingImpaired: Bool?
        /// The one of its kind the part plays for this account: Plex's own choice, or the last pick put on the part.
        let selected: Bool?
    }
    private struct StreamMetadata: Decodable {
        struct Media: Decodable { struct Part: Decodable { let id: Int; let Stream: [Stream]? }; let Part: [Part]? }
        let Media: [Media]?
    }

    private func request(_ path: String, query: [URLQueryItem] = []) -> URLRequest {
        plexRequest(plexURL(baseURL, path, query: query), token: token, clientID: clientID)
    }

    private func sections() async throws -> [Directory] {
        try await HTTP.json(request("/library/sections"), as: Container<Directory>.self).MediaContainer.Directory ?? []
    }

    public func libraries() async throws -> [LibrarySection] {
        let dirs = try await sections()
        // Counts come from a zero-size page's totalSize, all sections at once; a failed count is just nil.
        let counts = await withTaskGroup(of: (Int, Int?).self) { group in
            for (i, d) in dirs.enumerated() {
                group.addTask {
                    // totalSize is only reported when paging via the container HEADERS (verified on PMS 1.43); the query form returns every item.
                    var req = self.request("/library/sections/\(d.key)/all")
                    req.setValue("0", forHTTPHeaderField: "X-Plex-Container-Start")
                    req.setValue("0", forHTTPHeaderField: "X-Plex-Container-Size")
                    return (i, (try? await HTTP.json(req, as: Container<Metadata>.self))?.MediaContainer.totalSize)
                }
            }
            return await group.reduce(into: [Int: Int]()) { if let n = $1.1 { $0[$1.0] = n } }
        }
        return dirs.enumerated().map { i, d in
            LibrarySection(id: d.key, title: d.title ?? d.key,
                           kind: d.type == "movie" ? .movies : d.type == "show" ? .shows : .other, itemCount: counts[i])
        }
    }

    public func libraryItems(in sections: [LibrarySection]?) async throws -> [MediaItem] {
        let dirs = try await directories(sections)
        // Joined in section order, not finish order: shuffle channels keep library order, so a race here would give
        // every device (and every refresh) a different lineup.
        return try await withThrowingTaskGroup(of: (Int, [MediaItem]).self) { group in
            for (i, d) in dirs.enumerated() { group.addTask { (i, try await self.items(in: d)) } }
            var parts = [[MediaItem]](repeating: [], count: dirs.count)
            for try await (i, items) in group { parts[i] = items }
            return parts.flatMap { $0 }
        }
    }

    /// The newest `limit` movies or episodes of each section, by date added: one small page per section (plus one request
    /// for the episodes' shows), so the app can run it every time it opens.
    public func recentlyAdded(in sections: [LibrarySection]?, limit: Int) async throws -> [MediaItem] {
        var out: [MediaItem] = []
        for d in try await directories(sections) {
            if d.type == "movie" {
                out += (try await page(section: d.key, type: 1, start: 0, size: limit, sort: "addedAt:desc").Metadata ?? [])
                    .compactMap { movie($0, section: d.key) }
                continue
            }
            let episodes = try await page(section: d.key, type: 4, start: 0, size: limit, sort: "addedAt:desc").Metadata ?? []
            let keys = Array(Set(episodes.compactMap(\.grandparentRatingKey))).sorted()
            let shows = keys.isEmpty ? [] : try await HTTP.json(request("/library/metadata/\(keys.joined(separator: ","))"),
                                                                as: Container<Metadata>.self).MediaContainer.Metadata ?? []
            let showByKey = Dictionary(shows.map { ($0.ratingKey, $0) }, uniquingKeysWith: { a, _ in a })
            out += episodes.compactMap { e in episode(e, show: e.grandparentRatingKey.flatMap { showByKey[$0] }, section: d.key) }
        }
        return out
    }

    /// The movie and TV sections to load: the chosen ones, or every one the server has.
    private func directories(_ sections: [LibrarySection]?) async throws -> [Directory] {
        guard let sections else { return try await self.sections().filter { $0.type == "movie" || $0.type == "show" } }
        return sections.compactMap { s in
            switch s.kind {
            case .movies: Directory(key: s.id, type: "movie", title: s.title)
            case .shows: Directory(key: s.id, type: "show", title: s.title)
            case .other: nil
            }
        }
    }

    private func items(in section: Directory) async throws -> [MediaItem] {
        if section.type == "movie" {
            return try await all(section: section.key, type: 1).compactMap { movie($0, section: section.key) }
        }
        // Genres, cast, rating and the blurb live on the show (type=2), not the episode (type=4); join on grandparentRatingKey.
        async let shows = all(section: section.key, type: 2)
        async let episodes = all(section: section.key, type: 4)
        let showByKey = Dictionary(try await shows.map { ($0.ratingKey, $0) }, uniquingKeysWith: { a, _ in a })
        return try await episodes.compactMap { e in
            episode(e, show: e.grandparentRatingKey.flatMap { showByKey[$0] }, section: section.key)
        }
    }

    private func movie(_ m: Metadata, section: String) -> MediaItem? {
        guard let runtime = m.runtime else { return nil }
        let added = m.addedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        return MediaItem(id: m.ratingKey, kind: .movie, title: MediaItem.title(m.title ?? "Untitled", edition: m.editionTitle), year: m.year, genres: m.genres,
                         runtime: runtime, artworkPath: m.thumb, backdropPath: m.art, overview: m.summary,
                         contentRating: m.contentRating, directors: m.directors, actors: m.actors,
                         libraryID: section, addedAt: added, watched: m.watched, rating: m.score, favorite: m.loved)
    }

    private func episode(_ e: Metadata, show: Metadata?, section: String) -> MediaItem? {
        guard let runtime = e.runtime else { return nil }
        let added = e.addedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        return MediaItem(id: e.ratingKey, kind: .episode, title: e.title ?? "Untitled", seriesTitle: e.grandparentTitle,
                         seriesID: e.grandparentRatingKey, season: e.parentIndex, episode: e.index, year: e.year,
                         genres: show?.genres ?? [], runtime: runtime, artworkPath: e.grandparentThumb ?? e.thumb,
                         backdropPath: e.grandparentArt ?? e.art, overview: e.summary,
                         contentRating: show?.contentRating, directors: show?.directors ?? [],
                         actors: show?.actors ?? [], libraryID: section, addedAt: added, watched: e.watched, favorite: show?.loved == true)
    }

    /// Every item of a section of one type (1 film, 2 show, 4 episode). `excludeElements=Media` drops the Media/Part/Stream
    /// subtree (the bulk of an episode's JSON); everything `Metadata` decodes, `duration` included, is an attribute or tag
    /// of the item itself.
    private func all(section key: String, type: Int) async throws -> [Metadata] {
        try await all("/library/sections/\(key)/all", Self.ofType(type))
    }
    private static func ofType(_ type: Int, sort: String? = nil) -> [URLQueryItem] {
        [URLQueryItem(name: "type", value: "\(type)"), URLQueryItem(name: "excludeElements", value: "Media")]
            + (sort.map { [URLQueryItem(name: "sort", value: $0)] } ?? [])
    }

    /// Every item of a library section at `path`, 500 at a time: page 0 learns `totalSize`, the rest load 4 at a time,
    /// joined in page order.
    private func all(_ path: String, _ query: [URLQueryItem]) async throws -> [Metadata] {
        let first = try await page(path, query, start: 0)
        var out = first.Metadata ?? []
        // ponytail: totalSize is the server's word; capped at 2M items so a bogus one can't allocate forever.
        let starts = Array(stride(from: 500, to: min(first.totalSize ?? 0, 2_000_000), by: 500))
        guard !out.isEmpty, !starts.isEmpty else { return out }
        // ponytail: 4 in flight per call; movies, shows and episodes fetch in parallel, so URLSession's 6-per-host cap is the real ceiling.
        let pages = try await withThrowingTaskGroup(of: (Int, [Metadata]).self) { group -> [Int: [Metadata]] in
            var pages: [Int: [Metadata]] = [:]
            var i = 0
            while i < starts.count || !group.isEmpty {
                if i < starts.count, i - pages.count < 4 {
                    let s = starts[i]; i += 1
                    group.addTask { (s, try await self.page(path, query, start: s).Metadata ?? []) }
                } else if let (s, items) = try await group.next() {
                    pages[s] = items
                }
            }
            return pages
        }
        for s in starts { out += pages[s] ?? [] }
        return out
    }

    /// Every item of a playlist or a collection, or the lists themselves, 500 at a time, each page from where the last one
    /// ended, until `totalSize` is reached or a page comes back empty: Plex's documentation asks for a long list in pages
    /// and promises neither a `totalSize` nor full pages.
    private func list(_ path: String, _ query: [URLQueryItem]) async throws -> [Metadata] {
        var out: [Metadata] = []
        while out.count < 100_000 {   // ponytail: at most 100k items, so a server that never runs dry can't keep this reading
            let p = try await page(path, query, start: out.count)
            out += p.Metadata ?? []
            if p.Metadata?.isEmpty != false || out.count >= p.totalSize ?? .max { break }
        }
        return out
    }

    private func page(section key: String, type: Int, start: Int, size: Int = 500, sort: String? = nil) async throws -> Container<Metadata>.Inner {
        try await page("/library/sections/\(key)/all", Self.ofType(type, sort: sort), start: start, size: size)
    }
    private func page(_ path: String, _ query: [URLQueryItem], start: Int, size: Int = 500) async throws -> Container<Metadata>.Inner {
        var req = request(path, query: query)
        req.setValue("\(start)", forHTTPHeaderField: "X-Plex-Container-Start")
        req.setValue("\(size)", forHTTPHeaderField: "X-Plex-Container-Size")
        return try await HTTP.json(req, as: Container<Metadata>.self).MediaContainer
    }

    // MARK: Playlists and collections

    public func lists(_ kind: ChannelBuilder.CandidateKind, in sections: [LibrarySection]?) async throws -> [ChannelBuilder.Candidate] {
        var found: [Metadata] = []
        switch kind {
        case .playlist: found = try await list("/playlists", [URLQueryItem(name: "playlistType", value: "video")])
        case .collection: for d in try await directories(sections) { found += try await list("/library/sections/\(d.key)/collections", []) }
        default: break
        }
        return found.map {
            ChannelBuilder.Candidate(name: $0.title ?? "Untitled", id: $0.ratingKey,
                                     count: ($0.leafCount?.value ?? $0.childCount?.value).flatMap { Int(exactly: $0) } ?? 0)
        }
    }

    /// Films and episodes as items, shows as shows. Only the id and what `Duplicates.key` reads matter here, so an episode
    /// is read without its show.
    public func members(of id: String, _ kind: ChannelBuilder.CandidateKind) async throws -> [ListMember] {
        let path = kind == .playlist ? "/playlists/\(id)/items" : "/library/collections/\(id)/children"
        return try await list(path, [URLQueryItem(name: "excludeElements", value: "Media")]).compactMap { m in
            switch m.type {
            case "movie": movie(m, section: "").map(ListMember.item)
            case "episode": episode(m, show: nil, section: "").map(ListMember.item)
            case "show": .show(id: m.ratingKey, title: m.title ?? "")
            default: nil   // ponytail: a season in a collection is skipped; its show's episodes would do, if one turns up
            }
        }
    }

    /// First part's id and streams of `/library/metadata/{key}`; throws when the item has no playable part.
    private func streams(for key: String) async throws -> (partID: Int, streams: [Stream]) {
        let part = try await HTTP.json(request("/library/metadata/\(key)"), as: Container<StreamMetadata>.self)
            .MediaContainer.Metadata?.first?.Media?.first?.Part?.first
        guard let part else { throw MediaServerError.notFound("media part for \(key)") }
        return (part.id, part.Stream ?? [])
    }

    public func tracks(for item: MediaItem) async throws -> [MediaTrack] {
        await settled(item.id)
        let part = try await streams(for: item.id)
        kept.withLock { $0 = (item.id, part.partID, part.streams) }
        return part.streams.compactMap { s in
            guard let kind: MediaTrack.Kind = s.streamType == 2 ? .audio : s.streamType == 3 ? .subtitle : nil else { return nil }
            var title = s.displayTitle ?? s.title ?? s.language ?? s.codec ?? "Track \(s.id)"
            // "Commentary · English (AAC Stereo)", but the title alone once it names the summary or the language ("English
            // (SDH)" over "English", "Spanish (Castilian)" over "Español"), and the summary alone if it holds the title.
            if let t = s.title, !t.isEmpty, let d = s.displayTitle, !d.isEmpty {
                let names = [d] + [MediaTrack.languageName(s.languageCode)].compactMap { $0 }
                title = names.contains { t.localizedCaseInsensitiveContains($0) } ? t : d.localizedCaseInsensitiveContains(t) ? d : "\(t) · \(d)"
            }
            return MediaTrack(id: String(s.id), kind: kind, language: s.languageCode, title: title,
                              isDefault: s.default ?? false, isForced: s.forced ?? false, isHearingImpaired: s.hearingImpaired ?? false,
                              isSelected: s.selected ?? false)
        }
    }

    /// The player's program (`session` "watch") with `tracks`. The transcoder follows the part's *selected* streams, and
    /// the only way to pick them is the PUT every official client makes: it becomes this account's choice for the film in
    /// every Plex app, as a pick in Plex's own apps does. So a pick in the banner is PUT and stays; the Settings' subtitle
    /// (`bySettings`) is PUT, asked for and put back, and the session keeps what it decided (a jump that restarts the
    /// transcoder included, burned in or not: measured 2026-12-09); their Off is no PUT at all (`skipSubtitles=1` alone
    /// leaves the subtitle out). A failed PUT just means the server's choice plays. A text subtitle, the pick or with none
    /// the one Plex has selected, comes as WebVTT in the playlist rather than burned into the picture
    /// (`subtitleInPlaylist`). Any other session (the guide's preview) gets the server's choice as before, with no metadata
    /// round trip. An audio pick stays a PUT.
    public func playbackSource(for item: MediaItem, startingAt offset: TimeInterval, session: String, tracks: TrackSelection) async throws -> PlaybackSource {
        guard session == "watch" else { return try await transcodeSource(ratingKey: item.id, offset: offset, session: session, subtitle: tracks.subtitle) }
        await settled(item.id)   // the Settings' pick of an earlier load, still on its way back
        var part = kept.withLock { $0?.key == item.id ? $0 : nil }.map { (partID: $0.partID, streams: $0.streams) }
        if part == nil, !tracks.isDefault { part = try await streams(for: item.id) }
        let subs = part?.streams.filter { $0.streamType == 3 } ?? []
        let selected = subs.first { $0.selected == true }.map { String($0.id) }
        let pick: String? = if case .track(let id) = tracks.subtitle { id } else { nil }
        let shown = pick ?? (tracks.subtitle == .auto ? selected : nil)
        let text = subs.contains { String($0.id) == shown && Self.textCodecs.contains($0.codec?.lowercased() ?? "") }
        let put: String? = switch tracks.subtitle {
        case .off: tracks.bySettings ? nil : "0"
        case .track(let id): tracks.bySettings && id == selected ? nil : id
        case .auto: nil
        }
        let back = tracks.bySettings && pick != nil && put != nil ? selected ?? "0" : nil
        let query = await transcodeQuery(ratingKey: item.id, offset: offset, session: session, subtitle: tracks.subtitle, text: text, convert: tracks.convert)
        var answer: Data?
        if let partID = part?.partID, tracks.audioID != nil || pick != nil || put != nil {
            try Task.checkCancellation()   // nothing PUT yet, so nothing to put back
            // Once the load is cancelled the unit asks no more decisions, only puts back: a /decision under the session ends
            // the stream sent under it, and the next channel's may be on its way.
            let gone = OSAllocatedUnfairLock(initialState: false)
            let unit = Task { [self] in
                await select(partID, audio: tracks.audioID, subtitle: put)
                var answer: Data? = nil, restore = back
                if !gone.withLock({ $0 }) { answer = await decide(query) }
                // Another subtitle in the decision, or none: another load of this film (here, or on another device of the
                // account, on the same channel) put its pick back meanwhile, or PUT its own. Once more. What goes back is
                // the subtitle read before; but a read that already showed the pick (nothing PUT, nothing to put back) may
                // have been another load's pick, and if the second decision has ours, the first one's subtitle (none: "0")
                // is the better guess at the account's own. ponytail: two devices whose Settings pick different subtitles
                // of one film in the same second can still leave one of those picks on it, as every pick stayed before.
                let first = Self.decidedSubtitle(answer)
                if let pick, first?.id.map(String.init) != pick, !gone.withLock({ $0 }) {
                    await select(partID, subtitle: pick); answer = await decide(query)
                    if tracks.bySettings, back == nil, let first, Self.decidedSubtitle(answer)?.id.map(String.init) == pick {
                        restore = first.id.map(String.init) ?? "0"
                    }
                }
                if let restore { await select(partID, subtitle: restore) }
                return answer
            }
            units.withLock { $0[item.id] = unit }
            answer = await withTaskCancellationHandler { await unit.value } onCancel: { gone.withLock { $0 = true } }
            units.withLock { if $0[item.id] == unit { $0[item.id] = nil } }
        } else { answer = await decide(query) }
        try Self.refuse(answer, ratingKey: item.id)
        // An answer that can't be read tells nothing either way: the request asked for the text, so the player looks for it.
        let decided = Self.decidedSubtitle(answer)
        let inPlaylist = text && decided.map { $0.id != nil && $0.decision != "burn" && (pick == nil || $0.id.map(String.init) == pick) } ?? text
        return PlaybackSource(url: plexURL(baseURL, "/video/:/transcode/universal/start.m3u8", query: query),
                              startsAtOffset: true, subtitleInPlaylist: inPlaylist)
    }

    /// Waits for the picks and put-back of this film that an earlier load started (`units`).
    private func settled(_ key: String) async {
        if let unit = units.withLock({ $0[key] }) { _ = await unit.value }
    }

    /// A PUT on the part: the streams its transcodes follow ("0" for no subtitle). A failed one just means the server's
    /// choice plays.
    private func select(_ partID: Int, audio: String? = nil, subtitle: String?) async {
        var query = [URLQueryItem(name: "allParts", value: "1")]
        if let audio { query.append(URLQueryItem(name: "audioStreamID", value: audio)) }
        if let subtitle { query.append(URLQueryItem(name: "subtitleStreamID", value: subtitle)) }
        guard query.count > 1 else { return }
        var put = request("/library/parts/\(partID)", query: query)
        put.httpMethod = "PUT"
        do { _ = try await HTTP.data(put) } catch { print("PlexClient.select: streams on part \(partID):", error) }
    }

    /// Best-effort `/video/:/transcode/universal/stop` for this device's `session`; PMS prunes stragglers itself.
    /// Gives up after 5 s: the guide's preview and the player's next load wait for it.
    public func stopPlayback(session: String) async {
        var stop = request("/video/:/transcode/universal/stop", query: [URLQueryItem(name: "session", value: "\(clientID)-\(session)")])
        stop.timeoutInterval = 5
        _ = try? await HTTP.data(stop)
    }

    /// Plex's own `/:/timeline`, as its apps send it while a program plays: the item, its state, the place and the length
    /// in ms. `X-Plex-Session-Identifier` is the transcode's own session, so if a stop ever ends a stream, it is this one.
    public func report(_ event: PlaybackReport, item: MediaItem, position: TimeInterval, session: String) async {
        let state = switch event { case .start, .playing: "playing"; case .paused: "paused"; case .stop: "stopped" }
        var r = request("/:/timeline", query: [
            ("ratingKey", item.id), ("key", "/library/metadata/\(item.id)"), ("identifier", "com.plexapp.plugins.library"),
            ("state", state), ("time", "\(Int(position * 1000))"), ("duration", "\(Int(item.runtime * 1000))"),
        ].map { URLQueryItem(name: $0, value: $1) })
        r.setValue("\(clientID)-\(session)", forHTTPHeaderField: "X-Plex-Session-Identifier")
        r.timeoutInterval = 5
        _ = try? await HTTP.data(r)
    }

    /// Plex's own "mark as played": PUT /:/scrobble, keyed by the item's ratingKey.
    public func markWatched(_ item: MediaItem) async throws {
        var put = request("/:/scrobble", query: [URLQueryItem(name: "identifier", value: "com.plexapp.plugins.library"),
                                                 URLQueryItem(name: "key", value: item.id)])
        put.httpMethod = "PUT"
        _ = try await HTTP.data(put)
    }

    /// One request to `/library/metadata/{key}/extras`; prefers a trailer, falls back to any extra, nil when there are none.
    /// Episodes have no extras of their own, so look at the show.
    public func trailer(for item: MediaItem, session: String) async throws -> PlaybackSource? {
        let key = item.kind == .episode ? item.seriesID ?? item.id : item.id
        let extras = try await HTTP.json(request("/library/metadata/\(key)/extras"), as: Container<Metadata>.self).MediaContainer.Metadata ?? []
        guard let extra = extras.first(where: { $0.subtype == "trailer" }) ?? extras.first else { return nil }
        return try await transcodeSource(ratingKey: extra.ratingKey, offset: 0, session: session)
    }

    /// The subtitle codecs Plex sends as WebVTT segments (measured for SRT, 2026-12-09). Picture subtitles (PGS, VobSub)
    /// and ASS are burned into the picture.
    static let textCodecs: Set<String> = ["srt", "subrip", "mov_text", "webvtt", "vtt", "smi", "ttml"]

    /// Universal-transcoder HLS start for any rating key (items and extras alike) with the server's choice of tracks: the
    /// guide's preview and trailers. Throws `.refused` when /decision says the server won't stream it at all.
    private func transcodeSource(ratingKey: String, offset: TimeInterval, session: String,
                                 subtitle: TrackSelection.Subtitle = .auto) async throws -> PlaybackSource {
        let query = await transcodeQuery(ratingKey: ratingKey, offset: offset, session: session, subtitle: subtitle, text: false)
        try Self.refuse(await decide(query), ratingKey: ratingKey)
        return PlaybackSource(url: plexURL(baseURL, "/video/:/transcode/universal/start.m3u8", query: query), startsAtOffset: true)
    }

    /// The query of a stream that the server starts at `offset`. The session id is stable per device + purpose, so a
    /// reload replaces the old transcode instead of adding one. Subtitles: a pick (`.track`) is burned into the picture
    /// (`subtitles=burn`), or with `text` sent as WebVTT segments (`subtitles=auto` and the WebVTT target, which also
    /// sends the text subtitle Plex has selected itself under `.auto`); `.off` → `skipSubtitles=1`; `.auto` → nothing.
    /// Those are the values other Plex clients send; `subtitles=none` is not seen anywhere, so it isn't used.
    /// `convert`: no video is copied, all of it comes as H.264, HDR in SDR colors (measured on PMS 1.43.6, 2026-12-24);
    /// the audio is copied as ever.
    private func transcodeQuery(ratingKey: String, offset: TimeInterval, session: String, subtitle: TrackSelection.Subtitle,
                                text: Bool, convert: Bool = false) async -> [URLQueryItem] {
        // fMP4 HLS (container=mp4) with hevc in the target, so HEVC sources direct-stream instead of transcoding; HEVC over
        // HLS needs fMP4 per Apple's spec. Profile-Extra grammar as in Plex's own clients.
        // The target only counts under X-Plex-Platform "Generic" (measured on PMS 1.43.5, 2026-10-26): "tvOS", "iOS" and
        // "Android" pick built-in profiles that answer MPEG-TS and re-encode HEVC to H.264 (iOS/Android also E-AC3 to AAC)
        // whatever the target says, and "macOS" is a 400. "Generic" copies HEVC (hvc1 init) and E-AC3 into fMP4 and
        // transcodes only codecs the target leaves out. So transcodes say "Generic"; every other request keeps the real platform.
        var profile = "add-transcode-target(type=videoProfile&context=streaming&protocol=hls&container=mp4"
            + "&videoCodec=\(convert ? "h264" : "h264,hevc")&audioCodec=aac,ac3,eac3)"
        // Copied HDR10 / Dolby Vision 8 HEVC is a lone VIDEO-RANGE=PQ variant, which AVPlayer refuses on a screen that can't
        // show HDR ("Cannot open", CoreMedia -17223; SDR TVs, the simulator). So does an Apple TV whose TV can't take HDR
        // just then, though `eligibleForHDRPlayback` says yes (AVError -11868, `hdrRefused`; seen on two Apple TVs on
        // 2026-12-06, while the same stream played on one of them later). There Plex must tone-map: HEVC whose transfer
        // is tagged anything but SDR transcodes to BT.709 (measured: a bare notMatch on PQ transcodes but stays PQ), while
        // untagged files, most SDR rips, still copy.
        if await MainActor.run(body: { PlexClient.hdrRefused }) || !AVPlayer.eligibleForHDRPlayback {
            profile += "+add-limitation(scope=videoCodec&scopeName=hevc&type=match&name=video.colorTrc&list=bt709|smpte170m|bt470bg&isRequired=false)"
        }
        if text { profile += "+add-transcode-target(type=subtitleProfile&context=streaming&protocol=hls&container=webvtt&subtitleCodec=webvtt)" }
        var query = [
            ("path", "/library/metadata/\(ratingKey)"), ("mediaIndex", "0"), ("partIndex", "0"),
            ("protocol", "hls"), ("directPlay", "0"), ("directStream", convert ? "0" : "1"), ("fastSeek", "1"),
            ("offset", "\(Int(offset))"), ("session", "\(clientID)-\(session)"),
            ("X-Plex-Client-Identifier", clientID), ("X-Plex-Token", token),
            ("X-Plex-Platform", "Generic"), ("X-Plex-Product", plexIdentity["X-Plex-Product"]!),
            ("X-Plex-Version", plexIdentity["X-Plex-Version"]!), ("X-Plex-Client-Profile-Extra", profile),
        ].map { URLQueryItem(name: $0, value: $1) } + Self.capQuery(maxBitrateKbps, session: session, relay: relay)
        switch subtitle {
        case .track: query.append(URLQueryItem(name: "subtitles", value: text ? "auto" : "burn"))
        case .off: query.append(URLQueryItem(name: "skipSubtitles", value: "1"))
        case .auto: break
        }
        return query
    }

    /// PMS 1.43 can answer start.m3u8 with 400 unless this client first asked for a decision on the same query, as every
    /// official client does: a GET on /decision. Its answer, which can come with an error status; nil when none came.
    private func decide(_ query: [URLQueryItem]) async -> Data? {
        var decision = URLRequest(url: plexURL(baseURL, "/video/:/transcode/universal/decision", query: query))
        decision.timeoutInterval = 10
        decision.setValue("application/json", forHTTPHeaderField: "Accept")
        do { return try await HTTP.data(decision) }
        catch MediaServerError.http(_, let body) { return Data(body.utf8) }
        catch { return nil }
    }

    /// A refusal in a decision is the viewer's answer; anything else, a failed or unreadable decision included, still
    /// gives start its try.
    private static func refuse(_ answer: Data?, ratingKey: String) throws {
        guard let d = answer.flatMap({ try? JSONDecoder().decode(Decision.self, from: $0).MediaContainer }),
              let why = refusal(general: d.generalDecisionCode, transcode: d.transcodeDecisionCode) else { return }
        print("PlexClient.transcodeSource: /decision for \(ratingKey):", d.generalDecisionCode ?? 0, d.generalDecisionText ?? "")
        throw MediaServerError.refused(why)
    }

    /// The decision's subtitle stream: its id, and "burn" when Plex burns it into the picture; no id when the part has none.
    /// nil when the part can't be read. Read apart from the rest, every field optional, so nothing in it can switch the
    /// refusal check off.
    static func decidedSubtitle(_ answer: Data?) -> (id: Int?, decision: String?)? {
        // Lenient: the decision sends a stream's id as a string ("251367"), where the metadata sends a number.
        struct S: Decodable { let id: LenientDouble?; let streamType: LenientDouble?; let decision: String? }
        struct Part: Decodable { let Stream: [S]? }
        struct Media: Decodable { let Part: [Part]? }
        struct M: Decodable { let Media: [Media]? }
        struct Inner: Decodable { let Metadata: [M]? }
        struct D: Decodable { let MediaContainer: Inner }
        let part = answer.flatMap { try? JSONDecoder().decode(D.self, from: $0) }?.MediaContainer.Metadata?.first?.Media?.first?.Part?.first
        guard let streams = part?.Stream else { return nil }
        guard let s = streams.first(where: { $0.streamType?.value == 3 }) else { return (nil, nil) }
        guard let id = s.id?.value.map({ Int($0) }) else { return nil }
        return (id, s.decision)
    }

    /// maxVideoBitrate and the videoResolution that goes with it for a `session` stream under the Settings cap `setting`
    /// (kbit/s; 0 = original, and neither is sent). The guide preview is a muted ~800 px window: at most 720p / 4 Mbps
    /// (or lower if Settings says so), so browsing the guide never spins up a full-rate transcode. directStream=1 stays,
    /// so only sources above the cap transcode. ponytail: an h264 source above the cap transcodes rather than
    /// direct-streams, which is intended.
    static func capQuery(_ setting: Int, session: String, relay: Bool) -> [URLQueryItem] {
        var cap = setting
        if session == "preview" { cap = cap > 0 ? min(cap, 4000) : 4000 }
        // Plex Relay carries only about 1 to 2 Mbps, so anything more buffers whatever Settings asks for.
        if relay { cap = cap > 0 ? min(cap, 1500) : 1500 }
        guard cap > 0 else { return [] }
        return [URLQueryItem(name: "maxVideoBitrate", value: "\(cap)"),
                URLQueryItem(name: "videoResolution", value: cap <= 1500 ? "720x480" : cap <= 4000 ? "1280x720" : "1920x1080")]
    }

    private struct Decision: Decodable {
        struct Inner: Decodable { let generalDecisionCode: Int?; let generalDecisionText: String?; let transcodeDecisionCode: Int? }
        let MediaContainer: Inner
    }

    /// The viewer's sentence for a /decision that means no stream will come, or nil to go ahead. General 2013: the
    /// server doesn't stream to this account from outside its own network. General 2000 (neither direct play nor
    /// conversion) or transcode 4005: nothing this device can play.
    static func refusal(general: Int?, transcode: Int?) -> String? {
        if general == 2013 { return "This Plex server won’t stream to this account away from home." }
        if general == 2000 || transcode == 4005 { return "The server can’t play or convert this program for this device." }
        return nil
    }

    public func artworkURL(path: String?) -> URL? {
        guard let path else { return nil }
        return plexURL(baseURL, "/photo/:/transcode", query: [
            URLQueryItem(name: "width", value: "400"), URLQueryItem(name: "height", value: "600"),
            URLQueryItem(name: "minSize", value: "1"), URLQueryItem(name: "url", value: path),
            URLQueryItem(name: "X-Plex-Token", value: token),
        ])
    }
}
