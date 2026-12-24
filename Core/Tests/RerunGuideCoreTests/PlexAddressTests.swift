import XCTest
@testable import RerunGuideCore

/// `PlexAuth.server(at:)`: a typed Plex address only names a server on the account; the connection goes to an address plex.tv
/// lists for it, and no token goes anywhere but plex.tv while that is checked. `PlexAuth.allServers`: the account's list at
/// sign-in. plex.tv and the servers are stubbed.
final class PlexAddressTests: XCTestCase {
    /// Canned answers by "host/path", or "host/path#start" for one page of a Plex list; every request is recorded.
    final class Stub: URLProtocol {
        nonisolated(unsafe) static var routes: [String: String] = [:]
        nonisolated(unsafe) static var seen: [URLRequest] = []
        /// `seen`'s bodies, in step: URLSession hands a body over as a stream.
        nonisolated(unsafe) static var bodies: [Data] = []
        static func body(of r: URLRequest) -> Data {
            if let d = r.httpBody { return d }
            guard let s = r.httpBodyStream else { return Data() }
            s.open(); defer { s.close() }
            var d = Data(), buf = [UInt8](repeating: 0, count: 4096)
            while case let n = s.read(&buf, maxLength: buf.count), n > 0 { d.append(buf, count: n) }
            return d
        }
        /// Answers given in turn for "host/path" (the last one again and again; "fail" is no answer), ahead of `routes`; and
        /// a wait before the answer for "host/path".
        nonisolated(unsafe) static var turns: [String: [String]] = [:]
        nonisolated(unsafe) static var delays: [String: TimeInterval] = [:]
        static func turn(_ key: String) -> String? {
            guard let t = turns[key], let first = t.first else { return nil }
            if t.count > 1 { turns[key] = Array(t.dropFirst()) }
            return first
        }
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}
        override func startLoading() {
            Self.seen.append(request); Self.bodies.append(Self.body(of: request))
            let page = request.value(forHTTPHeaderField: "X-Plex-Container-Start").map { "#" + $0 } ?? ""
            let key = "\(request.url?.host ?? "")\(request.url?.path ?? "")"
            guard let url = request.url, let body = Self.turn(key) ?? Self.routes[key + page] ?? Self.routes[key], body != "fail" else {
                client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost)); return
            }
            if let wait = Self.delays[key] { Thread.sleep(forTimeInterval: wait) }
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                                cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func setUp() {
        URLProtocol.registerClass(Stub.self)
        Stub.seen = []
        Stub.routes = [
            "plex.tv/api/v2/resources": #"""
                [{"name":"Den","clientIdentifier":"m1","provides":"server","accessToken":"server-token","owned":true,"publicAddressMatches":true,
                  "connections":[{"uri":"http://192.168.1.5:32400","protocol":"http","local":true,"relay":false},
                                 {"uri":"https://1-2-3-4.abc.plex.direct:32400","protocol":"https","local":false,"relay":false}]},
                 {"name":"Cabin","clientIdentifier":"m3","provides":"server","accessToken":"cabin-token","owned":true,
                  "connections":[{"uri":"https://5-6-7-8.def.plex.direct:32400","protocol":"https","local":false,"relay":false}]},
                 {"name":"Attic","clientIdentifier":"m4","provides":"server","accessToken":"attic-token","owned":true,"publicAddressMatches":true,
                  "connections":[{"uri":"https://attic.invalid:32400","protocol":"https","local":true,"relay":false,"address":"192.168.1.4","port":32400}]},
                 {"name":"Vault","clientIdentifier":"m5","provides":"server","accessToken":"vault-token","owned":true,"httpsRequired":true,"publicAddressMatches":true,
                  "connections":[{"uri":"https://vault.invalid:32400","protocol":"https","local":true,"relay":false,"address":"192.168.1.6","port":32400}]},
                 {"name":"Loft","clientIdentifier":"m6","provides":"server","accessToken":"loft-token","owned":true,"publicAddressMatches":false,
                  "connections":[{"uri":"https://loft.invalid:32400","protocol":"https","local":true,"relay":false,"address":"192.168.1.16","port":32400}]},
                 {"name":"Shed","clientIdentifier":"m7","provides":"server","accessToken":"shed-token","owned":true,"sourceTitle":"me",
                  "connections":[{"uri":"https://shed.invalid:32400","protocol":"https","local":false,"relay":false},
                                 {"uri":"http://203.0.113.17:32400","protocol":"http","local":false,"relay":false}]},
                 {"name":"Nana's","clientIdentifier":"m8","provides":"server","accessToken":"nana-token","owned":false,"sourceTitle":"nana",
                  "connections":[{"uri":"https://nana.invalid:32400","protocol":"https","local":false,"relay":false}]},
                 {"name":"Gran","clientIdentifier":"m9","provides":"server","accessToken":"gran-token","owned":false,"sourceTitle":"",
                  "connections":[{"uri":"https://gran.invalid:32400","protocol":"https","local":false,"relay":false}]},
                 {"name":"Phone","clientIdentifier":"p1","provides":"client,player","accessToken":"x","owned":true,"connections":[]}]
                """#,
            "192.168.1.4/identity": #"{"MediaContainer":{"machineIdentifier":"m4"}}"#,   // Attic: its plex.direct name won't resolve
            "192.168.1.6/identity": #"{"MediaContainer":{"machineIdentifier":"m5"}}"#,   // Vault: the same, but secure connections only
            "192.168.1.5/identity": #"{"MediaContainer":{"machineIdentifier":"m1"}}"#,
            "10.8.0.2/identity": #"{"MediaContainer":{"machineIdentifier":"m1"}}"#,      // says it's Den; plex.tv doesn't list it
            "192.168.1.9/identity": #"{"MediaContainer":{"machineIdentifier":"m2"}}"#,   // a Plex server, not this account's
            "192.168.1.3/identity": #"{"MediaContainer":{"machineIdentifier":"m3"}}"#,   // Cabin, whose listed address is down
            "192.168.1.7/identity": #"<html>router</html>"#,                              // not a Plex server
            "loft.invalid/identity": #"{"MediaContainer":{"machineIdentifier":"m6"}}"#,   // Loft and Shed answer at both
            "192.168.1.16/identity": #"{"MediaContainer":{"machineIdentifier":"m6"}}"#,
            "shed.invalid/identity": #"{"MediaContainer":{"machineIdentifier":"m7"}}"#,
            "203.0.113.17/identity": #"{"MediaContainer":{"machineIdentifier":"m7"}}"#,   // Shed's custom http access URL
            "nana.invalid/identity": #"{"MediaContainer":{"machineIdentifier":"m8"}}"#,   // Nana's and Gran: shared with the account
            "gran.invalid/identity": #"{"MediaContainer":{"machineIdentifier":"m9"}}"#,
        ]
    }
    override func tearDown() { URLProtocol.unregisterClass(Stub.self) }

    func server(_ address: String) async throws -> PlexServer {
        try await PlexAuth.server(at: URL(string: address)!, token: "account-token", clientID: "test")
    }

    func testAddressNamesTheServerPlexTVListsTheWay() async throws {
        let s = try await server("http://192.168.1.5:32400")
        XCTAssertEqual(s.id, "m1"); XCTAssertEqual(s.name, "Den")
        XCTAssertEqual(s.accessToken, "server-token")
        XCTAssertEqual(s.baseURL.absoluteString, "http://192.168.1.5:32400")
        XCTAssertEqual(s.addresses.map(\.url.absoluteString), ["http://192.168.1.5:32400", "https://1-2-3-4.abc.plex.direct:32400"])

        // A host plex.tv doesn't list that claims to be Den only names it: the connection goes to Den's listed address.
        let claimed = try await server("http://10.8.0.2:32400")
        XCTAssertEqual(claimed.baseURL.absoluteString, "http://192.168.1.5:32400")
        XCTAssertEqual(claimed.addresses, s.addresses)

        // A router that blocks DNS answers pointing at private IPs: the LAN plex.direct name fails, its plain address works.
        let attic = try await server("http://192.168.1.4:32400")
        XCTAssertEqual(attic.baseURL.absoluteString, "http://192.168.1.4:32400")
        XCTAssertEqual(attic.addresses.map(\.url.absoluteString), ["https://attic.invalid:32400", "http://192.168.1.4:32400"])

        // Copied from a browser; and without a port, asked at Plex's own too.
        let pasted = try await server("http://192.168.1.5:32400/web/index.html#!/")
        XCTAssertEqual(pasted.id, "m1")
        Stub.seen = []; _ = try? await server("http://192.168.1.250")
        XCTAssertEqual(Set(Stub.seen.map { $0.url?.port }), [nil, 32400])
    }

    func testOtherAddressesAreTurnedDown() async {
        for (address, want) in [("http://192.168.1.9:32400", PlexAuth.AddressError.notOnAccount),
                                ("http://192.168.1.3:32400", .unreachable), ("http://192.168.1.6:32400", .unreachable),
                                ("http://192.168.1.7", .noServer), ("http://192.168.1.250:32400", .noServer)] {
            do { _ = try await server(address); XCTFail("\(address) accepted") }
            catch { XCTAssertEqual(error as? PlexAuth.AddressError, want, address) }
        }
    }

    /// No token at all goes anywhere but plex.tv while the address is checked: the account token is plex.tv's, and the
    /// server's token is only used later, by the connection, at an address plex.tv listed.
    func testTokensOnlyGoToPlexTV() async {
        for a in ["http://192.168.1.5:32400", "http://10.8.0.2:32400", "http://192.168.1.9:32400", "http://192.168.1.3:32400"] {
            _ = try? await server(a)
        }
        XCTAssertFalse(Stub.seen.isEmpty)
        for r in Stub.seen where r.url?.host != "plex.tv" {
            XCTAssertNil(r.value(forHTTPHeaderField: "X-Plex-Token"), r.url!.absoluteString)
            XCTAssertFalse(r.url!.absoluteString.contains("token"), r.url!.absoluteString)
        }
        XCTAssertTrue(Stub.seen.contains { $0.url?.host == "plex.tv" && $0.value(forHTTPHeaderField: "X-Plex-Token") == "account-token" })
    }

    /// Off TV (these tests run on macOS) a plain-http address, the LAN one or one plex.tv lists, is probed only when plex.tv
    /// says this device is on the server's network: elsewhere whoever answers there would get the token in the clear. It is
    /// still saved, so the device finds it again at home.
    func testPlainHTTPOnlyOnTheServersNetwork() async throws {
        let attic = try await PlexAuth.servers(token: "account-token", clientID: "test", only: "m4")   // publicAddressMatches true
        XCTAssertEqual(attic.first?.baseURL.absoluteString, "http://192.168.1.4:32400")
        for (id, https, http) in [("m6", "https://loft.invalid:32400", "http://192.168.1.16:32400"),     // false: the LAN one
                                  ("m7", "https://shed.invalid:32400", "http://203.0.113.17:32400")] {   // missing: a listed one
            Stub.seen = []
            let s = try await PlexAuth.servers(token: "account-token", clientID: "test", only: id).first
            XCTAssertEqual(s?.baseURL.absoluteString, https, id)
            XCTAssertEqual(s?.addresses.map(\.url.absoluteString), [https, http], id)
            XCTAssertFalse(Stub.seen.contains { $0.url?.scheme == "http" }, id)   // never asked
        }
        // A typed plain-http address that answers as Loft only names it: the link goes to Loft's https address.
        let loft = try await server("http://192.168.1.16:32400")
        XCTAssertEqual(loft.baseURL.absoluteString, "https://loft.invalid:32400")
        XCTAssertEqual(loft.addresses.map(\.url.absoluteString), ["https://loft.invalid:32400", "http://192.168.1.16:32400"])
    }

    /// A server shared with the account names its owner (plex.tv's sourceTitle, when owned is false); the account's own
    /// servers, and a shared one with an empty sourceTitle, name none.
    func testSharedServerNamesItsOwner() async throws {
        func owner(_ id: String) async throws -> String? {
            let s = try await PlexAuth.servers(token: "account-token", clientID: "test", only: id)
            XCTAssertEqual(s.count, 1, id)
            return s.first?.owner
        }
        let nana = try await owner("m8"), gran = try await owner("m9"), shed = try await owner("m7")
        XCTAssertEqual(nana, "nana"); XCTAssertNil(gran); XCTAssertNil(shed)
        let typed = try await server("https://nana.invalid:32400")
        XCTAssertEqual(typed.owner, "nana")
    }

    /// Sign-in lists every server of the account in plex.tv's order, the silent ones marked, with their best address and
    /// their token for a second try; a server without a token of its own and a player stay out. All are asked at once:
    /// Vault and Barn take 4 s each (off TV a silent LAN address is tried twice more, 2 s apart).
    func testSignInListsSilentServersToo() async throws {
        Stub.routes["plex.tv/api/v2/resources"] = #"""
            [{"name":"Vault","clientIdentifier":"m5","provides":"server","accessToken":"vault-token","owned":true,
              "connections":[{"uri":"https://relay.invalid:8443","protocol":"https","local":false,"relay":true},
                             {"uri":"https://vault.invalid:32400","protocol":"https","local":true,"relay":false}]},
             {"name":"Nana's","clientIdentifier":"m8","provides":"server","accessToken":"nana-token","owned":false,"sourceTitle":"nana",
              "connections":[{"uri":"https://nana.invalid:32400","protocol":"https","local":false,"relay":false}]},
             {"name":"Barn","clientIdentifier":"m10","provides":"server","accessToken":"barn-token","owned":false,"sourceTitle":"dana",
              "connections":[{"uri":"https://barn.invalid:32400","protocol":"https","local":true,"relay":false}]},
             {"name":"Cellar","clientIdentifier":"m11","provides":"server","accessToken":"cellar-token","owned":true},
             {"name":"Lodger","clientIdentifier":"m9","provides":"server","owned":true,
              "connections":[{"uri":"https://gran.invalid:32400","protocol":"https","local":false,"relay":false}]},
             {"name":"Phone","clientIdentifier":"p1","provides":"client,player","accessToken":"x","owned":true,"connections":[]}]
            """#
        let start = Date.now
        let all = try await PlexAuth.allServers(token: "account-token", clientID: "test")
        XCTAssertLessThan(Date.now.timeIntervalSince(start), 7)
        XCTAssertEqual(all.map(\.name), ["Vault", "Nana's", "Barn", "Cellar"])
        XCTAssertEqual(all.map(\.answers), [false, true, false, false])
        XCTAssertEqual(all.map(\.baseURL.absoluteString), ["https://vault.invalid:32400", "https://nana.invalid:32400", "https://barn.invalid:32400",
                                                           "https://m11.invalid"])   // plex.tv knows no address for Cellar
        XCTAssertEqual(all.map(\.accessToken), ["vault-token", "nana-token", "barn-token", "cellar-token"])
        XCTAssertEqual(all.map(\.owner), [nil, "nana", "dana", nil])
        XCTAssertTrue(Stub.seen.allSatisfy { $0.url?.host == "plex.tv" || $0.value(forHTTPHeaderField: "X-Plex-Token") == nil })
        // `servers` leaves the silent ones out, with `only` too: a moved server is only taken where it answers.
        let silent = try await PlexAuth.servers(token: "account-token", clientID: "test", only: "m11")
        XCTAssertTrue(silent.isEmpty)
        Stub.routes["plex.tv/api/v2/resources"] = "[]"
        let none = try await PlexAuth.allServers(token: "account-token", clientID: "test")
        XCTAssertTrue(none.isEmpty)
    }

    /// plex.tv's relay flag is kept with each address (a relay link gets the relay's stream cap); the plain LAN address
    /// added for a local connection is never a relay. A list saved before the flag was kept still reads.
    func testRelayFlagIsKept() async throws {
        Stub.routes["plex.tv/api/v2/resources"] = #"""
            [{"name":"Barn","clientIdentifier":"m10","provides":"server","accessToken":"barn-token","owned":true,"publicAddressMatches":true,
              "connections":[{"uri":"https://barn.invalid:32400","protocol":"https","local":true,"relay":false,"address":"192.168.1.20","port":32400},
                             {"uri":"https://relay.invalid:8443","protocol":"https","local":false,"relay":true}]}]
            """#
        Stub.routes["192.168.1.20/identity"] = #"{"MediaContainer":{"machineIdentifier":"m10"}}"#
        let barn = try await PlexAuth.servers(token: "account-token", clientID: "test", only: "m10").first
        XCTAssertEqual(barn?.addresses.map(\.url.absoluteString), ["https://barn.invalid:32400", "http://192.168.1.20:32400", "https://relay.invalid:8443"])
        XCTAssertEqual(barn?.addresses.map(\.relay), [false, false, true])
        let saved = try JSONDecoder().decode(PlexAddress.self, from: Data(#"{"url":"https://barn.invalid:32400","local":true}"#.utf8))
        XCTAssertNil(saved.relay)
    }

    /// The token plex.tv hands out now for one server: nil only when plex.tv answered and doesn't list it, so no answer is
    /// never taken for a server gone from the account.
    func testCurrentToken() async throws {
        func ask(_ id: String) async throws -> String? {
            try await PlexAuth.currentToken(machineID: id, token: "account-token", clientID: "test")
        }
        let listed = try await ask("m3"), gone = try await ask("m2")   // Cabin, whose address is down; not on this account
        XCTAssertEqual(listed, "cabin-token"); XCTAssertNil(gone)
        Stub.routes["plex.tv/api/v2/resources"] = nil
        do { _ = try await ask("m3"); XCTFail("no answer taken for one") } catch is URLError {}
    }

    /// `onServerNetwork` is true only when plex.tv says so for that machine; anything else is false.
    func testOnServerNetworkFailsClosed() async {
        func ask(_ id: String, token: String? = "account-token") async -> Bool {
            await PlexAuth.onServerNetwork(machineID: id, token: token, clientID: "test")
        }
        let noToken = await ask("m4", token: nil)
        XCTAssertFalse(noToken); XCTAssertTrue(Stub.seen.isEmpty)
        let attic = await ask("m4"), loft = await ask("m6"), shed = await ask("m7"), unknown = await ask("m2")
        XCTAssertTrue(attic); XCTAssertFalse(loft); XCTAssertFalse(shed); XCTAssertFalse(unknown)
        Stub.routes["plex.tv/api/v2/resources"] = "<html>maintenance</html>"
        let garbled = await ask("m4")
        XCTAssertFalse(garbled)
        Stub.routes["plex.tv/api/v2/resources"] = nil   // plex.tv unreachable
        let offline = await ask("m4")
        XCTAssertFalse(offline)
    }
}
