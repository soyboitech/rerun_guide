import XCTest
@testable import RerunGuideCore

/// `HTTP.data` refuses an https → http redirect (the token header would follow it in the clear) and follows any other.
/// Of the refusals only a 401 puts the sign-in in question. With `redirects: false` it follows none: that is how a typed
/// address is asked for a server, and how a sign-in first asks it over https (testSignInAsksForHttpsFirst).
final class HTTPRedirectTests: XCTestCase {
    /// https://a.test/up → https://b.test/ok, https://a.test/down → http://b.test/ok; b.test/ok answers "ok". tls.test
    /// answers as a server: Quick Connect's two calls (switched off under /off), and /System/Info/Public on every other
    /// path; over http it never answers. So does lan.test, on http and 8096 alone. a.test/hop's own /System/Info/Public
    /// only points at tls.test. Records what was asked.
    final class Hops: URLProtocol {
        nonisolated(unsafe) static var seen: [URL] = []
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}
        override func startLoading() {
            let url = request.url!
            Self.seen.append(url)
            if url.host == "tls.test", url.scheme == "http" { return }
            let hop = ["/up": "https://b.test/ok", "/down": "http://b.test/ok", "/hop/System/Info/Public": "https://tls.test/System/Info/Public"][url.path]
            let server = url.host == "tls.test" || url.absoluteString.hasPrefix("http://lan.test:8096/")
            let tls = ["Enabled": url.path.hasPrefix("/off/") ? "false" : "true", "Initiate": #"{"Code":"123456","Secret":"s"}"#][url.lastPathComponent] ?? #"{"Id":"s1"}"#
            let refused = url.path == "/401-parental" ? ["X-Application-Error-Code": "ParentalControl"] : nil   // Emby's marker
            let response = HTTPURLResponse(url: url, statusCode: hop == nil ? Int(url.lastPathComponent.prefix(3)) ?? 200 : 302, httpVersion: nil,
                                           headerFields: hop.map { ["Location": $0] } ?? refused)!
            if let hop { client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: hop)!), redirectResponse: response) }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data((server ? tls : hop == nil ? "ok" : "moved").utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func setUp() { URLProtocol.registerClass(Hops.self); Hops.seen = [] }
    override func tearDown() { URLProtocol.unregisterClass(Hops.self) }

    func get(_ url: String) async throws -> String {
        var r = URLRequest(url: URL(string: url)!)
        r.setValue("secret", forHTTPHeaderField: "X-Plex-Token")
        return String(decoding: try await HTTP.data(r), as: UTF8.self)
    }

    func testHttpsToHttpRedirectIsRefused() async throws {
        do { _ = try await get("https://a.test/down"); XCTFail("followed https → http") }
        catch MediaServerError.http(let code, _) { XCTAssertEqual(code, 302) }
        XCTAssertEqual(Hops.seen.map(\.absoluteString), ["https://a.test/down"])
    }

    /// A 403, or Emby's marked 401, refuses a good token (an access schedule, a proxy): the app must not take it for a
    /// sign-out and drop the link.
    func testOnly401IsUnauthorized() async throws {
        do { _ = try await get("https://a.test/401"); XCTFail("401 passed") }
        catch MediaServerError.unauthorized {}
        do { _ = try await get("https://a.test/403"); XCTFail("403 passed") }
        catch MediaServerError.http(let code, _) { XCTAssertEqual(code, 403) }
        do { _ = try await get("https://a.test/401-parental"); XCTFail("401 passed") }   // Emby, outside an access schedule
        catch MediaServerError.http(let code, _) { XCTAssertEqual(code, 401) }
    }

    /// A typed address has no scheme and is taken as http: the password and the Quick Connect code go over https when
    /// the server itself answers there (tls.test), and to the address as typed when something else does (plain.test)
    /// or when https only points elsewhere (a.test/hop). Nothing else is asked over http.
    func testSignInAsksForHttpsFirst() async throws {
        for typed in ["http://tls.test:8920/jf", "http://plain.test", "http://a.test/hop"] {
            _ = try? await JellyfinClient.login(baseURL: URL(string: typed)!, username: "u", password: "p", deviceID: "d", kind: .jellyfin)
        }
        let qc = try await JellyfinClient.quickConnectStart(baseURL: URL(string: "http://tls.test")!, deviceID: "d")
        XCTAssertEqual(qc.baseURL.absoluteString, "https://tls.test")   // where the app then asks about the code and signs in
        XCTAssertEqual(Hops.seen.map { $0.absoluteString.trimmingCharacters(in: ["?"]) }, [   // the client's empty query
            "https://tls.test:8920/jf/System/Info/Public", "https://tls.test:8920/jf/Users/AuthenticateByName",
            "https://plain.test/System/Info/Public", "http://plain.test/Users/AuthenticateByName",
            "https://a.test/hop/System/Info/Public", "http://a.test/hop/Users/AuthenticateByName",
            "https://tls.test/System/Info/Public", "https://tls.test/QuickConnect/Enabled", "https://tls.test/QuickConnect/Initiate"])
    }

    /// What a typed or pasted address can mean, best first: a page's address is cut down to its server, a proxy's prefix
    /// stays, a typed port is the only one, https comes before http.
    func testTypedAddresses() {
        func tried(_ typed: String) -> [String] { JellyfinClient.addresses(typed).map(\.absoluteString) }
        XCTAssertEqual(tried(" 192.168.1.20/ "), ["https://192.168.1.20", "https://192.168.1.20:8920", "http://192.168.1.20:8096", "http://192.168.1.20"])
        XCTAssertEqual(tried("http://nas:8096/web/index.html#!/home"), ["https://nas:8096", "http://nas:8096"])
        XCTAssertEqual(tried("https://example.com/jellyfin/web/"), ["https://example.com/jellyfin", "https://example.com:8920/jellyfin"])
        XCTAssertEqual(tried("HTTPS://web.example.com:8443/webmail?next=/web"), ["https://web.example.com:8443/webmail"])
        XCTAssertEqual(tried("nas:/Web/"), ["https://nas", "https://nas:8920", "http://nas:8096", "http://nas"])
        XCTAssertEqual(tried("http://"), [])
    }

    /// All of them are asked at the same time and the best server wins, without a wait for a worse one (tls.test's http
    /// ones never answer). A page that isn't a server's counts for nothing. Quick Connect is off only when the server says so.
    func testBestAnsweringAddress() async {
        func found(_ typed: String) async -> String? {
            await JellyfinClient.answering(JellyfinClient.addresses(typed), deviceID: "d")?.absoluteString
        }
        let start = Date.now
        let tls = await found("tls.test"), lan = await found("lan.test/jf/web/"), page = await found("plain.test")
        XCTAssertEqual([tls, lan, page], ["https://tls.test", "http://lan.test:8096/jf", nil])
        XCTAssertLessThan(Date.now.timeIntervalSince(start), 3)
        for (server, want) in [("https://tls.test/off", true), ("https://tls.test", false), ("https://plain.test", false)] {
            let off = await JellyfinClient.quickConnectIsOff(baseURL: URL(string: server)!, deviceID: "d")
            XCTAssertEqual(off, want, server)
        }
    }

    /// A sign-in poll goes on through a request that failed on the way or a busy server: the code on screen stays good. An
    /// expired code, a refusal and a cancel end it.
    func testSignInPollOutlivesAFailedRequest() async throws {
        for status in [503, 429] {   // Hops answers with the status the path ends in: here the PIN's id
            let token = try await PlexAuth.pollPIN(PlexPIN(id: status, code: "AB12"), clientID: "c")
            XCTAssertNil(token)
        }
        let blip = try await pollAnswer { () -> Bool? in throw URLError(.networkConnectionLost) }
        XCTAssertNil(blip)
        do { _ = try await PlexAuth.pollPIN(PlexPIN(id: 404, code: "AB12"), clientID: "c"); XCTFail("expired") }
        catch MediaServerError.notFound {}
        do { _ = try await PlexAuth.pollPIN(PlexPIN(id: 401, code: "AB12"), clientID: "c"); XCTFail("refused") }
        catch MediaServerError.unauthorized {}
        do { _ = try await pollAnswer { () -> Bool? in throw URLError(.cancelled) }; XCTFail("cancelled") }
        catch let e as URLError { XCTAssertEqual(e.code, .cancelled) }
    }

    /// The code on screen stays while the answer is "not yet". An expired one makes way for a fresh one by itself, at most
    /// ten; a server that hands out none (Quick Connect switched off) isn't asked again.
    @MainActor func testExpiredSignInCodeIsReplaced() async throws {
        var made = 0, asked = 0, shown: [Int] = []
        let account = try await approvedCode(every: .zero, request: { made += 1; return made }, show: { shown.append($0) }) { code -> String? in
            asked += 1
            if code < 3 { throw MediaServerError.notFound("expired") }
            return asked < 6 ? nil : "account"
        }
        XCTAssertEqual(account, "account"); XCTAssertEqual(shown, [1, 2, 3]); XCTAssertEqual(asked, 6)
        made = 0
        do { _ = try await approvedCode(every: .zero, request: { made += 1 }, show: { _ in }) { _ -> String? in throw MediaServerError.notFound("expired") }; XCTFail("no end") }
        catch MediaServerError.refused { XCTAssertEqual(made, 10) }
        do { _ = try await approvedCode(request: { made += 1; throw MediaServerError.notFound("off") }, show: { _ in }) { _ -> String? in nil }; XCTFail("off") }
        catch MediaServerError.notFound { XCTAssertEqual(made, 11) }
    }

    func testOtherRedirectsAreFollowed() async throws {
        let body = try await get("https://a.test/up")
        XCTAssertEqual(body, "ok")
        XCTAssertEqual(Hops.seen.map(\.absoluteString), ["https://a.test/up", "https://b.test/ok"])
    }
}
