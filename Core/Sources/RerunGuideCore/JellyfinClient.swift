import Foundation
import os

/// Emby and Jellyfin share one client; `kind` selects the few places they differ.
public final class JellyfinClient: MediaServer, Sendable {
    public let kind: ServerKind
    public let baseURL: URL
    public let token: String
    public let userID: String
    public let deviceID: String

    public let serverName: String

    /// Streaming cap in kbit/s, 0 = original. Sent as MaxStreamingBitrate in PlaybackInfo and its DeviceProfile.
    public let maxBitrateKbps: Int

    /// `session` label → PlaySessionId of the transcode last started for it, so the next load (or stopPlayback) can kill it.
    private let sessions = OSAllocatedUnfairLock<[String: String]>(initialState: [:])
    /// MediaSources[0].Id per item, filled by `tracks(for:)` and by each stream made. Emby (verified on 4.10) only honours
    /// AudioStreamIndex / SubtitleStreamIndex when the PlaybackInfo query also names the MediaSourceId; Jellyfin doesn't
    /// mind it. Progress reports name it too.
    private let sourceIDs = OSAllocatedUnfairLock<[String: String]>(initialState: [:])
    /// The audio and subtitle stream indices that play, per item, for its progress reports: those the stream was asked
    /// with, else the source's defaults for this account (subtitle -1: none). Kept apart from `sessions`, which a
    /// reload or Home clears while the reports go on.
    private let played = OSAllocatedUnfairLock<[String: Played]>(initialState: [:])
    private struct Played: Sendable { let audio: Int?; let subtitle: Int }

    public init(baseURL: URL, token: String, userID: String, deviceID: String, kind: ServerKind, serverName: String = "", maxBitrateKbps: Int = 0) {
        self.maxBitrateKbps = maxBitrateKbps
        self.serverName = serverName.isEmpty ? (baseURL.host ?? kind.displayName) : serverName
        precondition(kind == .emby || kind == .jellyfin)
        let s = baseURL.absoluteString
        self.baseURL = s.hasSuffix("/") ? URL(string: String(s.dropLast())) ?? baseURL : baseURL
        self.token = token; self.userID = userID; self.deviceID = deviceID; self.kind = kind
    }

    // MARK: - Sign-in

    private struct Auth: Decodable { struct User: Decodable { let Id: String }; let AccessToken: String; let User: User }

    /// Username/password sign-in. Returns a ready client; persist its `baseURL` (https when that answered, see
    /// `secureBase`), `token` and `userID`.
    public static func login(baseURL: URL, username: String, password: String, deviceID: String, kind: ServerKind) async throws -> JellyfinClient {
        let anon = JellyfinClient(baseURL: await secureBase(baseURL, deviceID: deviceID), token: "", userID: "", deviceID: deviceID, kind: kind)
        let body = try JSONSerialization.data(withJSONObject: ["Username": username, "Pw": password])
        return await anon.signedIn(try await HTTP.json(anon.request("/Users/AuthenticateByName", method: "POST", body: body)))
    }

    /// Where a sign-in goes: `baseURL` with https in place of http when a server answers there (port 443 when no port
    /// was typed, the typed port otherwise), else `baseURL` as given. A typed address with no scheme is taken as http
    /// (`AppModel.normalized`), and the password or the Quick Connect secret must not cross in the clear, or be lost
    /// to a proxy's redirect (a 405), when the server has TLS. The question is /System/Info/Public, asked without a
    /// token and without following redirects: only the asked address may answer.
    // ponytail: that address only (an http side that redirects to another name or path is not followed), and asked on
    // every attempt: remember the answer if a port that swallows the question (a firewall that drops 443; a server's
    // plain port refuses a TLS hello at once) makes each try wait out the 4 seconds.
    // Only at sign-in: a link saved earlier keeps its scheme until the viewer signs out and in, and the addresses an
    // Emby Connect account lists are used as listed. An http:// typed on purpose is asked too; typing the port
    // (host:80) stays on http.
    static func secureBase(_ baseURL: URL, deviceID: String) async -> URL {
        guard baseURL.scheme?.lowercased() == "http", var c = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { return baseURL }
        c.scheme = "https"
        guard let https = c.url else { return baseURL }
        return await answers(https, deviceID: deviceID) ? https : baseURL
    }

    /// `secureBase`'s question: whether a server itself answers at `base`, within 4 seconds.
    private static func answers(_ base: URL, deviceID: String) async -> Bool {
        struct Info: Decodable { let Id: String }
        var p = anonymous(baseURL: base, deviceID: deviceID).request("/System/Info/Public")
        p.timeoutInterval = 4
        return (try? await HTTP.json(p, as: Info.self, redirects: false)) != nil
    }

    /// The servers a typed or pasted address can mean, best first. A page's address is cut down to its server: no query,
    /// no fragment, nothing from /web (the web client) on. Any other path stays, a proxy's prefix. A typed port is the
    /// only one tried, over https before http; without one, https on 443 and 8920 come before http on 8096 and 80. A typed
    /// https:// is never tried over http; a typed http:// is still tried over https first (`secureBase`).
    public static func addresses(_ typed: String) -> [URL] {
        var s = String(typed.trimmingCharacters(in: .whitespacesAndNewlines).prefix { $0 != "?" && $0 != "#" })
        if !s.contains("://") { s = "http://" + s }
        guard var c = URLComponents(string: s), c.host?.isEmpty == false else { return [] }
        c.percentEncodedPath = c.percentEncodedPath.split(separator: "/").prefix { $0.lowercased() != "web" }.map { "/" + $0 }.joined()
        let https = c.scheme?.lowercased() == "https"
        let ways: [(scheme: String, port: Int?)] = if let p = c.port { [("https", p), ("http", p)] }
            else { [("https", nil), ("https", 8920), ("http", 8096), ("http", nil)] }
        return ways.filter { !https || $0.scheme == "https" }.compactMap { c.scheme = $0.scheme; c.port = $0.port; return c.url }
    }

    /// The best of `addresses` (they come best first) that a server answers at, or nil. All are asked at the same time;
    /// a better one is waited for, a worse one never.
    public static func answering(_ addresses: [URL], deviceID: String) async -> URL? {
        let asks = addresses.map { url in Task { await answers(url, deviceID: deviceID) } }
        defer { asks.forEach { $0.cancel() } }
        for (url, ask) in zip(addresses, asks) where await ask.value { return url }
        return nil
    }

    /// Jellyfin Quick Connect (Jellyfin only): show `code`, user approves it in Settings › Quick Connect, poll, then exchange.
    /// Every call is unauthenticated but carries the MediaBrowser header so the server records the device.
    /// `baseURL`: where the code was made (`secureBase`), and so where to ask about it and sign in with it.
    public struct QuickConnectSession: Sendable { public let code: String; public let secret: String; public let baseURL: URL
        public init(code: String, secret: String, baseURL: URL) { self.code = code; self.secret = secret; self.baseURL = baseURL } }

    public static func quickConnectStart(baseURL: URL, deviceID: String) async throws -> QuickConnectSession {
        struct Start: Decodable { let Code: String, Secret: String }
        let anon = anonymous(baseURL: await secureBase(baseURL, deviceID: deviceID), deviceID: deviceID)
        guard try await HTTP.json(anon.request("/QuickConnect/Enabled"), as: Bool.self) else { throw MediaServerError.notFound("Quick Connect") }
        let s: Start
        do { s = try await HTTP.json(anon.request("/QuickConnect/Initiate", method: "POST")) }
        catch MediaServerError.http(405, _) { s = try await HTTP.json(anon.request("/QuickConnect/Initiate")) } // 10.8 only routes GET
        return QuickConnectSession(code: s.Code, secret: s.Secret, baseURL: anon.baseURL)
    }

    /// Whether the server says Quick Connect is switched off. No answer is a no: the Quick Connect page then asks for
    /// itself, and says what went wrong.
    public static func quickConnectIsOff(baseURL: URL, deviceID: String) async -> Bool {
        var r = anonymous(baseURL: baseURL, deviceID: deviceID).request("/QuickConnect/Enabled")
        r.timeoutInterval = 4
        return (try? await HTTP.json(r, as: Bool.self)) == false
    }

    /// true once the user has approved the code. Throws `notFound` when the code has expired.
    public static func quickConnectIsApproved(baseURL: URL, secret: String, deviceID: String) async throws -> Bool {
        struct State: Decodable { let Authenticated: Bool }
        let anon = anonymous(baseURL: baseURL, deviceID: deviceID)
        do { return try await pollAnswer { try await HTTP.json(anon.request("/QuickConnect/Connect", query: ["secret": secret]), as: State.self).Authenticated } ?? false }
        catch MediaServerError.http(404, _) { throw MediaServerError.notFound("Quick Connect code (expired)") }
    }

    public static func loginWithQuickConnect(baseURL: URL, secret: String, deviceID: String) async throws -> JellyfinClient {
        let anon = anonymous(baseURL: baseURL, deviceID: deviceID)
        let body = try JSONSerialization.data(withJSONObject: ["Secret": secret])
        return await anon.signedIn(try await HTTP.json(anon.request("/Users/AuthenticateWithQuickConnect", method: "POST", body: body)))
    }

    /// Emby Connect (Emby only): trade a server's Connect access key (`EmbyConnect.servers`) for a local sign-in, trying its
    /// addresses in order, LAN first, with short timeouts so a viewer away from home doesn't sit on the LAN one.
    public static func connectExchange(_ server: PlexServer, connectUserID: String, deviceID: String) async throws -> JellyfinClient {
        struct Exchange: Decodable { let LocalUserId: String; let AccessToken: String }
        var last: Error = MediaServerError.notFound("an address for \(server.name)")
        var answered: Error? = nil   // a server's own refusal says more than another address timing out
        for a in server.addresses.isEmpty ? [PlexAddress(url: server.baseURL, local: false)] : server.addresses {
            if a.local {   // on another network a LAN address can be any device: send the key only if it answers as this server
                struct Info: Decodable { let Id: String? }
                var p = JellyfinClient(baseURL: a.url, token: "", userID: "", deviceID: deviceID, kind: .emby).request("/System/Info/Public")
                p.timeoutInterval = 4
                #if os(tvOS)
                let tries = 1
                #else
                let tries = 3   // the first fails at once while the system asks for local-network permission (`PlexAuth.bestAddress`), and the remote address would be kept for good
                #endif
                var info: Info?
                for n in 0..<tries {
                    if n > 0 { try? await Task.sleep(for: .seconds(2)) }
                    do { info = try await HTTP.json(p, as: Info.self); break } catch URLError.timedOut { break } catch {}   // away from home it times out: once is enough
                }
                guard info?.Id == server.id else { continue }
            }
            let keyed = JellyfinClient(baseURL: a.url, token: server.accessToken, userID: "", deviceID: deviceID, kind: .emby, serverName: server.name)
            var r = keyed.request("/Connect/Exchange", query: ["format": "json", "ConnectUserId": connectUserID])
            r.timeoutInterval = a.local ? 4 : 10
            do {
                let e: Exchange = try await HTTP.json(r)
                return JellyfinClient(baseURL: a.url, token: e.AccessToken, userID: e.LocalUserId, deviceID: deviceID, kind: .emby, serverName: server.name)
            } catch let e as MediaServerError {
                answered = answered ?? e
            } catch { last = error }
        }
        throw answered ?? last
    }

    private static func anonymous(baseURL: URL, deviceID: String) -> JellyfinClient {
        JellyfinClient(baseURL: baseURL, token: "", userID: "", deviceID: deviceID, kind: .jellyfin)
    }

    /// Auth result → ready client, named after the server when it will say (best-effort; host otherwise).
    private func signedIn(_ auth: Auth) async -> JellyfinClient {
        struct Info: Decodable { let ServerName: String? }
        let name = (try? await HTTP.json(request("/System/Info/Public"), as: Info.self))?.ServerName ?? ""
        return JellyfinClient(baseURL: baseURL, token: auth.AccessToken, userID: auth.User.Id, deviceID: deviceID, kind: kind, serverName: name)
    }

    // MARK: - Library

    /// Wire shape of a BaseItemDto; property names mirror the JSON so no CodingKeys are needed.
    private struct Item: Decodable {
        struct Person: Decodable { let Name: String?, `Type`: String? }
        let Id: String, Name: String?, `Type`: String
        let SeriesName: String?, SeriesId: String?, ParentIndexNumber: Int?, IndexNumber: Int?
        let ProductionYear: Int?, RunTimeTicks: Int64?, Genres: [String]?
        let ImageTags: [String: String]?, SeriesPrimaryImageTag: String?
        let BackdropImageTags: [String]?, ParentBackdropImageTags: [String]?, ParentBackdropItemId: String?
        let Overview: String?, OfficialRating: String?, People: [Person]?
        let DateCreated: String?
        /// The file, for a film's cut ({edition-…}); movies only.
        let Path: String?
        /// This user's state. Both servers send it on /Users/{id}/Items unless EnableUserData=false (verified on Emby 4.10).
        struct UserData: Decodable { let Played: Bool?, IsFavorite: Bool? }
        let UserData: UserData?
        /// 0 to 10, films. Emby sends it only when Fields asks for it.
        let CommunityRating: LenientDouble?
        /// A playlist's or collection's size (Jellyfin sends it only when Fields asks for it), and a playlist's "Video" or "Audio".
        let ChildCount: Int?, MediaType: String?
        /// Emby writes 7 fractional digits ("2026-02-12T08:00:00.0000000Z"); ISO8601DateFormatter wants at most 3, so cut them.
        var added: Date? { DateCreated.flatMap { try? Date(String($0.prefix(19)) + "Z", strategy: .iso8601) } }

        var hasBackdrop: Bool { !(BackdropImageTags ?? []).isEmpty }
        func people(_ type: String) -> [String] { (People ?? []).filter { $0.`Type` == type }.compactMap(\.Name) }
    }
    private struct Page: Decodable { let Items: [Item]; let TotalRecordCount: Int }

    public func libraries() async throws -> [LibrarySection] {
        struct View: Decodable { let Id: String, Name: String?, CollectionType: String? }
        struct Views: Decodable { let Items: [View] }
        let views: Views = try await HTTP.json(request("/Users/\(userID)/Views"))
        // Counts are a nicety: one request per view, in parallel, nil when a view won't count.
        let counts = await withTaskGroup(of: (Int, Int?).self, returning: [Int?].self) { group in
            for (i, v) in views.Items.enumerated() {
                let id = v.Id
                group.addTask { (i, try? await self.count(in: id)) }
            }
            var counts = [Int?](repeating: nil, count: views.Items.count)
            for await (i, n) in group { counts[i] = n }
            return counts
        }
        return zip(views.Items, counts).map { v, n in
            let kind: LibrarySection.Kind = switch v.CollectionType { case "movies": .movies; case "tvshows": .shows; default: .other }
            return LibrarySection(id: v.Id, title: v.Name ?? "", kind: kind, itemCount: n)
        }
    }

    private func count(in viewID: String) async throws -> Int {
        let page: Page = try await HTTP.json(request("/Users/\(userID)/Items", query: [
            "ParentId": viewID, "Recursive": "true", "IncludeItemTypes": "Movie,Series", "IsMissing": "false", "Limit": "1"]))
        return page.TotalRecordCount
    }

    public func libraryItems(in sections: [LibrarySection]?) async throws -> [MediaItem] {
        // Episodes usually carry no Genres/People/rating of their own; inherit from the series. Episodes are also not asked
        // for Genres/People: a 10k-episode library's per-episode cast list is tens of MB of JSON on every full load.
        let series = Dictionary(try await items(types: "Series", fields: Self.seriesFields).map { ($0.Id, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [MediaItem] = []
        for parent in sections?.map(\.id) ?? [nil] { // ponytail: sections fetched one after another; a task group if many large views make launch slow
            for (types, fields) in Self.fetches {
                out += try await items(types: types, fields: fields, parent: parent).compactMap { mediaItem($0, series: series, parent: parent) }
            }
        }
        return out
    }

    /// The newest `limit` movies and `limit` episodes of each library, by date added, plus their series: a few small requests,
    /// so the app can run it every time it opens.
    public func recentlyAdded(in sections: [LibrarySection]?, limit: Int) async throws -> [MediaItem] {
        var found: [(item: Item, parent: String?)] = []
        for parent in sections?.map(\.id) ?? [nil] {
            for (types, fields) in Self.fetches {
                found += try await items(types: types, fields: fields, parent: parent, newest: limit).map { ($0, parent) }
            }
        }
        let ids = Array(Set(found.compactMap(\.item.SeriesId))).sorted()
        let series = ids.isEmpty ? [:] : Dictionary(try await items(types: "Series", fields: Self.seriesFields, ids: ids)
            .map { ($0.Id, $0) }, uniquingKeysWith: { a, _ in a })
        return found.compactMap { mediaItem($0.item, series: series, parent: $0.parent) }
    }

    private static let seriesFields = "Genres,People,OfficialRating"
    private static let fetches = [("Movie", "Genres,People,Overview,ProductionYear,OfficialRating,DateCreated,Path,CommunityRating"),
                                  ("Episode", "Overview,SeriesPrimaryImage,ProductionYear,OfficialRating,DateCreated")]

    private func mediaItem(_ i: Item, series: [String: Item], parent: String?) -> MediaItem? {
        func or<C: Collection>(_ a: C?, _ b: C?) -> C? { a?.isEmpty == false ? a : b }
        func backdrop(_ id: String) -> String { "/Items/\(id)/Images/Backdrop/0" }
        guard let ticks = i.RunTimeTicks, ticks > 0 else { return nil }
        let isEpisode = i.`Type` == "Episode"
        let show = isEpisode ? i.SeriesId.flatMap { series[$0] } : nil
        let own = i.ImageTags?["Primary"].map { _ in "/Items/\(i.Id)/Images/Primary" }
        let art = isEpisode && i.SeriesPrimaryImageTag != nil && i.SeriesId != nil ? "/Items/\(i.SeriesId!)/Images/Primary" : own
        let wide: String? = if i.hasBackdrop { backdrop(i.Id) }
            else if !(i.ParentBackdropImageTags ?? []).isEmpty, let p = i.ParentBackdropItemId ?? i.SeriesId { backdrop(p) }
            else if let show, show.hasBackdrop { backdrop(show.Id) }
            else { nil }
        return MediaItem(id: i.Id, kind: isEpisode ? .episode : .movie,
                         title: isEpisode ? i.Name ?? "" : MediaItem.title(i.Name ?? "", edition: MediaItem.edition(inPath: i.Path)),
                         seriesTitle: i.SeriesName, seriesID: i.SeriesId, season: i.ParentIndexNumber, episode: i.IndexNumber,
                         year: i.ProductionYear, genres: or(show?.Genres, i.Genres) ?? [],
                         runtime: TimeInterval(ticks) / 10_000_000, artworkPath: art, backdropPath: wide,
                         overview: or(i.Overview, nil), contentRating: or(i.OfficialRating, show?.OfficialRating),
                         directors: or(i.people("Director"), show?.people("Director")) ?? [],
                         actors: Array((or(i.people("Actor"), show?.people("Actor")) ?? []).prefix(6)),
                         libraryID: parent, addedAt: i.added, watched: i.UserData?.Played == true,
                         rating: isEpisode ? nil : i.CommunityRating?.value,
                         favorite: i.UserData?.IsFavorite == true || show?.UserData?.IsFavorite == true)
    }

    /// Playlists, or collections ("BoxSet"): a music playlist is no channel. These servers keep collections apart from the
    /// libraries, so `sections` plays no part.
    public func lists(_ kind: ChannelBuilder.CandidateKind, in sections: [LibrarySection]?) async throws -> [ChannelBuilder.Candidate] {
        guard kind.fromServer else { return [] }
        return try await items(types: kind == .playlist ? "Playlist" : "BoxSet", fields: "ChildCount").filter { $0.MediaType != "Audio" }
            .map { ChannelBuilder.Candidate(name: $0.Name ?? "Untitled", id: $0.Id, count: $0.ChildCount ?? 0) }
    }

    /// In the list's own order: a query of its own, since `items` sorts by name. Only what `listItems` matches on is asked
    /// for: Emby leaves the year out unless asked, and a film's cut is read from its path.
    public func members(of id: String, _ kind: ChannelBuilder.CandidateKind) async throws -> [ListMember] {
        var all: [Item] = []
        while true {
            var query = ["Fields": "ProductionYear,Path", "StartIndex": "\(all.count)", "Limit": "500"]
            if kind == .playlist { query["UserId"] = userID } else { query["ParentId"] = id }
            let page: Page = try await HTTP.json(request(kind == .playlist ? "/Playlists/\(id)/Items" : "/Users/\(userID)/Items", query: query))
            all += page.Items
            if page.Items.isEmpty || all.count >= page.TotalRecordCount { break }
        }
        return all.compactMap { i in
            switch i.`Type` {
            case "Series": .show(id: i.Id, title: i.Name ?? "")
            case "Movie", "Episode": mediaItem(i, series: [:], parent: nil).map(ListMember.item)
            default: nil
            }
        }
    }

    /// Pages through /Users/{id}/Items, optionally under one view. Jellyfin always sends OfficialRating/ProductionYear;
    /// Emby (verified on 4.10) omits them unless they are listed in Fields, and both ignore Fields values they don't know.
    /// `newest`: one page of that many, newest first by date added. `ids`: only those items.
    private func items(types: String, fields: String, parent: String? = nil, newest: Int? = nil, ids: [String]? = nil) async throws -> [Item] {
        var all: [Item] = []
        while true {
            var query = ["Recursive": "true", "IncludeItemTypes": types, "IsMissing": "false", "SortBy": "SortName",
                         "Fields": fields, "StartIndex": "\(all.count)", "Limit": "500"]
            query["ParentId"] = parent
            if let newest { query["SortBy"] = "DateCreated"; query["SortOrder"] = "Descending"; query["Limit"] = "\(newest)" }
            if let ids { query["Ids"] = ids.joined(separator: ",") }
            let page: Page = try await HTTP.json(request("/Users/\(userID)/Items", query: query))
            all += page.Items
            if newest != nil || page.Items.isEmpty || all.count >= page.TotalRecordCount { return all }
        }
    }

    // MARK: - Playback

    /// AVPlayer-shaped profile: mp4/mov direct play only (no mkv); everything else becomes HLS, fMP4 first (HEVC is
    /// only legal in fMP4 per Apple HLS spec 1.5), ts h264-only as the fallback for servers without fMP4 HLS.
    /// The HLS playlist is full-length VOD starting at 0 (StartTimeTicks is ignored for hls); the player seeks to the offset.
    /// Text subtitles (subrip/srt, mov_text, vtt, external .srt) ride along as WebVTT HLS renditions, so a sub track no longer
    /// forces a burn-in transcode: Jellyfin picks that from the vtt/Hls SubtitleProfile alone; Emby (verified on 4.10) also
    /// needs "ManifestSubtitles":"vtt" on the HLS TranscodingProfiles (Jellyfin ignores the unknown field), and without the
    /// SubtitleProfile it burns in. ponytail: on Emby ASS and PGS/VobSub still burn in (full encode; ASS is never offered as
    /// a rendition), and an mp4 with a selected sub goes HLS instead of direct play.
    /// Emby (verified on 4.10) gets HLS audio as E-AC-3 only, always encoded (AllowAudioStreamCopy=false in the request): its
    /// fMP4 muxer breaks both other ways when the stream starts mid-file. An AC-3/E-AC-3 copy whose video keyframe sits a
    /// segment or more before the start gets a header-only first segment (moov with no dac3/dec3, no media) → AVPlayer fails
    /// with CoreMedia -16046 before the first frame (Challengers, Beavis and Butt-Head Do Christmas); an AAC encode restarts
    /// with tfdt back at 0 → frozen picture (Shrek). E-AC-3 encodes give clean segments with A/V aligned from 0.
    /// ponytail: this re-encodes AAC audio too, though an AAC copy plays fine; copying it needs a per-source request
    /// (the copy switch is per request), worth it only if E-AC-3 encoding costs the server noticeably.
    private static func deviceProfile(maxBitrate bps: Int, emby: Bool) -> String { """
    {"MaxStreamingBitrate":\(bps),
     "DirectPlayProfiles":[{"Type":"Video","Container":"mp4,m4v,mov","VideoCodec":"h264,hevc","AudioCodec":"aac,ac3,eac3,alac,flac"}],
     "TranscodingProfiles":[
       {"Type":"Video","Container":"mp4","Protocol":"hls","VideoCodec":"h264,hevc","AudioCodec":"\(emby ? "eac3" : "aac,ac3,eac3")",
        "Context":"Streaming","MinSegments":2,"BreakOnNonKeyFrames":true,"MaxAudioChannels":"6","ManifestSubtitles":"vtt"},
       {"Type":"Video","Container":"ts","Protocol":"hls","VideoCodec":"h264","AudioCodec":"aac,ac3,eac3",
        "Context":"Streaming","MinSegments":2,"BreakOnNonKeyFrames":true,"MaxAudioChannels":"6","ManifestSubtitles":"vtt"}],
     "CodecProfiles":[],"SubtitleProfiles":[{"Format":"vtt","Method":"Hls"}]}
    """ }

    public func playbackSource(for item: MediaItem, startingAt offset: TimeInterval, session: String, tracks: TrackSelection) async throws -> PlaybackSource {
        try await playbackSource(itemID: item.id, startingAt: offset, session: session, tracks: tracks)
    }

    /// Audio/subtitle streams of the item's first MediaSource (same DTO on Emby and Jellyfin); id = the stream Index.
    public func tracks(for item: MediaItem) async throws -> [MediaTrack] {
        struct Stream: Decodable { let Index: Int, `Type`: String, Codec: String?, Language: String?, Title: String?
            let DisplayTitle: String?, DisplayLanguage: String?, IsDefault: Bool?, IsForced: Bool?, IsHearingImpaired: Bool? }
        /// `DefaultAudioStreamIndex`: the audio the server plays for this account (its own pick, or the account's choice).
        struct Source: Decodable { let Id: String?; let MediaStreams: [Stream]?; let DefaultAudioStreamIndex: Int? }
        struct Detail: Decodable { let MediaSources: [Source]? }
        let d: Detail = try await HTTP.json(request("/Users/\(userID)/Items/\(item.id)", query: ["Fields": "MediaStreams"]))
        if let sid = d.MediaSources?.first?.Id { sourceIDs.withLock { $0[item.id] = sid } }
        let served = d.MediaSources?.first?.DefaultAudioStreamIndex
        return (d.MediaSources?.first?.MediaStreams ?? []).compactMap { s in
            let kind: MediaTrack.Kind
            switch s.`Type` { case "Audio": kind = .audio; case "Subtitle": kind = .subtitle; default: return nil }
            return MediaTrack(id: String(s.Index), kind: kind, language: s.Language,
                              title: s.DisplayTitle ?? s.Title ?? s.DisplayLanguage ?? s.Codec ?? "",
                              isDefault: s.IsDefault ?? false, isForced: s.IsForced ?? false, isHearingImpaired: s.IsHearingImpaired ?? false,
                              isSelected: kind == .audio && s.Index == served)
        }
    }

    /// Local trailer extra of the movie (or, for an episode, its series) via the same PlaybackInfo flow; nil when none.
    /// RemoteTrailers are YouTube links AVPlayer can't play, so they are ignored.
    public func trailer(for item: MediaItem, session: String) async throws -> PlaybackSource? {
        struct Extra: Decodable { let Id: String }
        let owner = item.kind == .episode ? (item.seriesID ?? item.id) : item.id
        let extras: [Extra] = try await HTTP.json(request("/Users/\(userID)/Items/\(owner)/LocalTrailers"))
        guard let id = extras.first?.Id else { return nil }
        return try await playbackSource(itemID: id, startingAt: 0, session: session)
    }

    /// Best-effort kill of the transcode last started for `session` (DELETE /Videos/ActiveEncodings; Jellyfin requires the
    /// PlaySessionId, Emby accepts it). A direct-play source stores an id too, which makes the DELETE a harmless no-op.
    /// Gives up after 5 s: the guide's preview and the player's next load wait for it.
    public func stopPlayback(session: String) async {
        guard let id = sessions.withLock({ $0.removeValue(forKey: session) }) else { return }
        var stop = request("/Videos/ActiveEncodings", query: ["DeviceId": deviceID, "PlaySessionId": id], method: "DELETE")
        stop.timeoutInterval = 5
        _ = try? await HTTP.data(stop)
    }

    /// POST /Sessions/Playing, …/Progress and …/Stopped, as both servers' own apps send them. Start and progress name the
    /// play session and the audio and subtitle that play: Jellyfin (up to 10.11) stores a report's two indices as the
    /// account's choice for the item, a missing one included, and it counts a play at the start. The stop names no play
    /// session: Jellyfin would end its transcode, and the app stops its own streams.
    public func report(_ event: PlaybackReport, item: MediaItem, position: TimeInterval, session: String) async {
        var o: [String: Any] = ["ItemId": item.id, "PositionTicks": Int64(position * 10_000_000)]
        if let sid = sourceIDs.withLock({ $0[item.id] }) { o["MediaSourceId"] = sid }
        if event != .stop {
            if let play = sessions.withLock({ $0[session] }) { o["PlaySessionId"] = play }
            let p = played.withLock { $0[item.id] }
            if let a = p?.audio { o["AudioStreamIndex"] = a }
            o["SubtitleStreamIndex"] = p?.subtitle ?? -1
        }
        if event == .playing || event == .paused { o["IsPaused"] = event == .paused; o["EventName"] = event == .paused ? "Pause" : "TimeUpdate" }
        let path = switch event {
        case .start: "/Sessions/Playing"
        case .playing, .paused: "/Sessions/Playing/Progress"
        case .stop: "/Sessions/Playing/Stopped"
        }
        var r = request(path, method: "POST", body: try? JSONSerialization.data(withJSONObject: o, options: .sortedKeys))
        r.timeoutInterval = 5
        _ = try? await HTTP.data(r)
    }

    /// Both servers' "mark played" for this user: POST /Users/{id}/PlayedItems/{item}.
    public func markWatched(_ item: MediaItem) async throws {
        _ = try await HTTP.data(request("/Users/\(userID)/PlayedItems/\(item.id)", method: "POST"))
    }

    private func playbackSource(itemID: String, startingAt offset: TimeInterval, session: String, tracks: TrackSelection = TrackSelection()) async throws -> PlaybackSource {
        struct Stream: Decodable { let `Type`: String?; let Codec: String? }
        struct Source: Decodable {
            let Id: String; let SupportsDirectPlay: Bool?; let SupportsDirectStream: Bool?; let TranscodingUrl: String?; let MediaStreams: [Stream]?
            let DefaultAudioStreamIndex: Int?; let DefaultSubtitleStreamIndex: Int?
        }
        struct Info: Decodable { let MediaSources: [Source]?; let PlaySessionId: String?; let ErrorCode: String? }
        await stopPlayback(session: session)   // a reload replaces this purpose's transcode instead of adding one
        // 0 = original, sent as 120 Mbps (no real cap). ponytail: the muted 788-px guide preview is capped at 4 Mbps
        // regardless, so sources above that transcode instead of remuxing; drop the cap if a software-only server can't keep up.
        var kbps = maxBitrateKbps > 0 ? maxBitrateKbps : 120_000
        if session == "preview" { kbps = min(kbps, 4000) }
        // Chosen streams by index (PlaybackInfoDto.AudioStreamIndex / SubtitleStreamIndex, same names on Emby). -1 = no
        // subtitle: the server looks up stream index -1, finds none, and the manifest carries no sub. A chosen audio or
        // subtitle track turns direct play off so the server muxes that audio into HLS and lists text subs as renditions
        // (Jellyfin marks the chosen one DEFAULT=YES, Emby none; the player selects it); a PGS/VobSub pick is burned in.
        // `convert`: neither the file nor a copy of its video.
        let copy = !tracks.convert, direct: Bool = copy && tracks.audioID == nil && { if case .track = tracks.subtitle { false } else { true } }()
        var picks = tracks.audioID.flatMap(Int.init).map { ",\"AudioStreamIndex\":\($0)" } ?? ""
        switch tracks.subtitle {
        case .track(let id): picks += Int(id).map { ",\"SubtitleStreamIndex\":\($0)" } ?? ""
        case .off: picks += ",\"SubtitleStreamIndex\":-1"
        case .auto: break
        }
        let body = """
        {"UserId":"\(userID)","DeviceProfile":\(Self.deviceProfile(maxBitrate: kbps * 1000, emby: kind == .emby)),"StartTimeTicks":\(Int64(offset * 10_000_000)),
         "MaxStreamingBitrate":\(kbps * 1000),"EnableDirectPlay":\(direct),"EnableDirectStream":\(copy),"EnableTranscoding":true,
         "AutoOpenLiveStream":true,"AllowVideoStreamCopy":\(copy),"AllowAudioStreamCopy":\(kind != .emby)\(picks)}
        """
        // Emby (verified on 4.10) reads the stream indices and the direct-play switch from the QUERY STRING only (its own web
        // client sends them there), while Jellyfin reads the body. Send both so one request shape works on either server.
        var query = ["UserId": userID, "StartTimeTicks": "\(Int64(offset * 10_000_000))", "MaxStreamingBitrate": "\(kbps * 1000)",
                     "EnableDirectPlay": "\(direct)", "EnableDirectStream": "\(copy)", "EnableTranscoding": "true",
                     "AllowAudioStreamCopy": kind == .emby ? "false" : "true"]
        if !tracks.isDefault {
            var sid = sourceIDs.withLock { $0[itemID] }
            if sid == nil {   // the picker always lists tracks first; this is the fallback for a direct call
                struct Src: Decodable { let Id: String? }; struct D: Decodable { let MediaSources: [Src]? }
                sid = (try? await HTTP.json(request("/Users/\(userID)/Items/\(itemID)", query: ["Fields": "MediaSources"]), as: D.self))?.MediaSources?.first?.Id
            }
            query["MediaSourceId"] = sid
        }
        if let a = tracks.audioID.flatMap(Int.init) { query["AudioStreamIndex"] = "\(a)" }
        switch tracks.subtitle {
        case .track(let id): if let i = Int(id) { query["SubtitleStreamIndex"] = "\(i)" }
        case .off: query["SubtitleStreamIndex"] = "-1"
        case .auto: break
        }
        let info: Info = try await HTTP.json(request("/Items/\(itemID)/PlaybackInfo", query: query, method: "POST", body: Data(body.utf8)))
        let play = info.PlaySessionId
        sessions.withLock { $0[session] = play }
        if let why = Self.refusal(info.ErrorCode) { throw MediaServerError.refused(why) }
        guard let src = info.MediaSources?.first else { throw MediaServerError.invalidResponse("no MediaSources for \(itemID)") }
        let subtitle: Int
        switch tracks.subtitle {
        case .track(let id): subtitle = Int(id) ?? -1
        case .off: subtitle = -1
        case .auto: subtitle = src.DefaultSubtitleStreamIndex ?? -1
        }
        sourceIDs.withLock { $0[itemID] = src.Id }
        played.withLock { $0[itemID] = Played(audio: tracks.audioID.flatMap(Int.init) ?? src.DefaultAudioStreamIndex, subtitle: subtitle) }
        // An audio pick turns direct play off, and for a file that needs nothing done (an mp4 with its one AAC track) Emby
        // then answers "direct stream" with no TranscodingUrl: play the file as it is.
        // ponytail: a non-default audio pick on such a file plays its default audio; send it to HLS if that ever matters.
        if src.SupportsDirectPlay == true || (src.TranscodingUrl == nil && src.SupportsDirectStream == true) {
            return PlaybackSource(url: url("/Videos/\(itemID)/stream", query: [
                "Static": "true", "MediaSourceId": src.Id, "DeviceId": deviceID, "api_key": token]), startsAtOffset: false)
        }
        guard var path = src.TranscodingUrl else { throw MediaServerError.invalidResponse("no playable source for \(itemID)") }
        if !path.hasPrefix("/") { path = "/" + path }
        let hevc = src.MediaStreams?.contains { $0.`Type` == "Video" && ["hevc", "h265"].contains($0.Codec?.lowercased()) } ?? false
        let hlsSubs: Bool
        (path, hlsSubs) = Self.segments(path, kind: kind, picked: { if case .track = tracks.subtitle { true } else { false } }(), hevc: hevc, convert: tracks.convert)
        // Emby omits the token from TranscodingUrl; Jellyfin includes it (api_key= or, 10.9+, ApiKey=).
        if !path.lowercased().contains("api_key=") && !path.lowercased().contains("apikey=") {
            path += (path.contains("?") ? "&" : "?") + "api_key=" + token
        }
        guard let url = URL(string: baseURL.absoluteString + path) else { throw MediaServerError.invalidResponse("bad TranscodingUrl \(path)") }
        return PlaybackSource(url: url, startsAtOffset: false, subtitleInPlaylist: hlsSubs)
    }

    /// The viewer's sentence for PlaybackInfo's ErrorCode (the same three on both servers), or nil to go on. It comes
    /// with no MediaSources, so without it the viewer would only hear that the answer was unexpected.
    static func refusal(_ code: String?) -> String? {
        switch code {
        case "NotAllowed": "The server doesn’t let this account play this program."
        case "RateLimitExceeded": "The server is at its stream limit. Try again in a moment."
        case "NoCompatibleStream": "The server has no stream this device can play."
        default: nil
        }
    }

    /// Emby (verified on 4.10) restarts the encoder of an fMP4 HLS stream mid-play with segments whose tfdt starts over at 0
    /// and no EXT-X-DISCONTINUITY; AVPlayer freezes on the jump back (a burned-in subtitle restarts it within a minute).
    /// Its TS segments keep the source timestamps across restarts. A burn-in re-encodes to H.264 anyway, which TS carries.
    /// A WebVTT rendition goes TS too: both servers stamp every subtitle segment X-TIMESTAMP-MAP=MPEGTS:900000 (Emby 4.10
    /// ignores VttTimestampMap; Jellyfin releases before PR #17299), which matches TS video (PTS from 10 s) and puts cues 10 s late
    /// over fMP4 (tfdt from 0). AVPlayer decodes no HEVC in TS, so every switch to TS also narrows VideoCodec to H.264
    /// (an HEVC source is re-encoded; with VAAPI hardware encoding the first segment is ready in under a second). ponytail: on
    /// Jellyfin an HEVC source keeps fMP4 and late cues; extend the switch once it's checked on a Jellyfin server.
    /// An HEVC remux stays fMP4 elsewhere. `convert`, a re-encode to H.264, goes TS on Emby like a burn-in. Not on Jellyfin:
    /// for an account that may not convert video it copies the HEVC all the same, which in TS is sound without a picture.
    /// Only a pick the server lists as an HLS rendition (SubtitleMethod=Hls) rides in the playlist; a burn-in (Encode) is in
    /// the picture. Returns the rewritten TranscodingUrl path and whether the pick is a playlist rendition.
    static func segments(_ path: String, kind: ServerKind, picked: Bool, hevc: Bool, convert: Bool = false) -> (path: String, subtitleInPlaylist: Bool) {
        let hlsSubs = picked && path.contains("SubtitleMethod=Hls")
        guard (kind == .emby && (convert || path.contains("SubtitleMethod=Encode"))) || (hlsSubs && (kind == .emby || !hevc)) else { return (path, hlsSubs) }
        return (path.replacingOccurrences(of: "SegmentContainer=mp4", with: "SegmentContainer=ts")
                    .replacingOccurrences(of: "VideoCodec=h264,hevc", with: "VideoCodec=h264"), hlsSubs)
    }

    public func artworkURL(path: String?) -> URL? {
        path.map { url($0, query: ["maxWidth": "600", "api_key": token]) }
    }

    // MARK: - HTTP

    private func url(_ path: String, query: [String: String]) -> URL {
        var c = URLComponents(string: baseURL.absoluteString + path)!
        c.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        return c.url!
    }

    /// MediaBrowser auth on every request. Jellyfin reads `Authorization`, Emby reads `X-Emby-Authorization` /
    /// `X-Emby-Token`; each ignores the other's header, so send all. Emby rejects the scheme without a DeviceId.
    private func request(_ path: String, query: [String: String] = [:], method: String = "GET", body: Data? = nil) -> URLRequest {
        var r = URLRequest(url: url(path, query: query), timeoutInterval: 30)
        r.httpMethod = method
        r.httpBody = body
        var auth = "MediaBrowser Client=\"Rerun Guide\", Device=\"\(clientDevice.device)\", DeviceId=\"\(deviceID)\", Version=\"\(clientVersion)\""
        if !token.isEmpty { auth += ", Token=\"\(token)\""; r.setValue(token, forHTTPHeaderField: "X-Emby-Token") }
        r.setValue(auth, forHTTPHeaderField: "Authorization")
        r.setValue(auth, forHTTPHeaderField: "X-Emby-Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        if body != nil { r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        return r
    }
}
