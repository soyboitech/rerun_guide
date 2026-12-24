import SwiftUI
import RerunGuideCore

/// First launch: welcome → (address) → link/login → libraries → building (port of the design prototype's k_welcome…k_building, startLink, startBuild),
/// wired to the real servers: Plex PIN / plex.tv password, Jellyfin Quick Connect / password, Emby PIN (emby.media/pin) /
/// password, demo library.
extension AppModel {
    /// The PIN / Quick Connect poll loop. One model per app, so a static is enough; cancelled on Back and on restart.
    private static var linkTask: Task<Void, Never>?

    /// Focus index of the Continue button on the address screen (input, found servers…, Continue).
    private var continueIndex: Int { foundServers.count + 1 }
    /// Plex 4-char / Emby 5-digit / Jellyfin 6-digit code, as boxes.
    var linkCodeChars: [String] {
        (linkCode ?? String(repeating: " ", count: serviceKind == .plex ? 4 : serviceKind == .emby ? 5 : 6)).map(String.init)
    }
    /// The code while the page waits for it to be typed: not once it was approved, nor under an error (it may be the reason).
    var waitingCode: String? { linked || authError != nil ? nil : linkCode }
    /// The page a Plex or an Emby code is typed on (Jellyfin's Quick Connect is in its own apps).
    var linkPage: String { serviceKind == .plex ? "plex.tv/link" : "emby.media/pin" }
    /// plex.tv's own picture of the PIN (the pins response names the same URL in its `qr` field): white modules on a
    /// transparent background, 600 px; LinkScreen paints the modules bg on an ink square. Nil while there is nothing to
    /// scan, and off TV, where the browser is on the same device (`linkActions`). Plex only: Emby's pin page takes no code
    /// and a Jellyfin square would need an encoder.
    /// ponytail: an anonymous image GET outside plexRequest (no X-Plex headers) on an undocumented path. If plex.tv drops it
    /// the ink square stays empty and this one line changes; the upgrade is to encode the link URL locally (CoreImage here,
    /// a byte-mode encoder in the ports), which also opens Emby and Jellyfin squares.
    var linkQRImage: String? {
        guard Platform.isTV, serviceKind == .plex, let code = waitingCode,
              code.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }   // a server string goes into a URL path
        return "https://plex.tv/api/v2/pins/qr/" + code
    }
    /// Plex and Emby link an account (plex.tv/link, emby.media/pin) and then pick one of its servers; Jellyfin's Quick
    /// Connect signs in to the one server whose address was typed.
    private var linksAccount: Bool { serviceKind != .jellyfin }
    var buildDone: Bool { !libraryLoading && libraryError == nil && builtCount >= channels.count }

    // MARK: Welcome

    /// The Welcome cards: Plex, Jellyfin, Emby, then the sample station. The screen and VoiceOver both read these.
    static var welcomeCards: [(name: String, desc: String)] {
        [("Plex", "Link this \(Platform.device) to your Plex account"), ("Jellyfin", "Point it at your Jellyfin server"),
         ("Emby", "Link this \(Platform.device) to your Emby account"), ("Sample station", "Take a look with a made-up library")]
    }
    /// Under the Welcome cards, and after each card in VoiceOver: picking one is agreeing to the terms.
    static let welcomeTerms = "By choosing a service or the Sample station, you agree to the terms of use at rerunguide.tv/terms."

    func pressWelcome(_ cmd: RemoteCommand) {
        // Plex / Jellyfin / Emby are one row (k_welcome's step(a, 3, true)); the demo card sits above it, over Emby.
        if cmd == .up, focusIndex < 3 { focusIndex = 3; return }
        if cmd == .down, focusIndex == 3 { focusIndex = 2; return }
        if focusIndex < 3, step(cmd, count: 3, horizontal: true) { return }
        guard cmd == .select else { return }
        authError = nil
        foundServers = []; pendingToken = nil   // Plex PIN results never leak onto another service's address screen
        let picked: ServerKind = [.plex, .jellyfin, .emby, .demo][min(focusIndex, 3)]
        if picked != serviceKind { address = "" }   // a Plex address (port 32400) must not pre-fill the Emby/Jellyfin form
        switch focusIndex {
        case 0: serviceKind = .plex; go(.link)
        case 1: serviceKind = .jellyfin; go(.address)
        case 2: serviceKind = .emby; go(.link)
        default:
            connect(DemoMediaServer(), config: ServerConfig(kind: .demo, baseURL: URL(string: "demo://local")!, name: "Demo library"), token: "")
            go(.libraries)
        }
    }

    // MARK: Address

    /// What the Server address row shows and opens with: the address as typed, or "" while it holds a listed server's
    /// (the pick, which only that row's check mark shows).
    var typedAddress: String { pickedIndex == nil ? address : "" }
    /// The pick, as an index into `foundServers`: the server whose address the field holds. One that answers goes before a
    /// silent one at the same address (the entry a reinstalled server leaves behind).
    var pickedIndex: Int? {
        let there = foundServers.indices.filter { foundServers[$0].baseURL.absoluteString == address }
        return there.first { foundServers[$0].answers } ?? there.first
    }

    func pressAddress(_ cmd: RemoteCommand) {
        if step(cmd, count: continueIndex + 1) { return }
        if cmd == .back { go(.welcome); focusIndex = [ServerKind.plex, .jellyfin, .emby].firstIndex(of: serviceKind) ?? 0; return }
        guard cmd == .select else { return }
        let i = focusIndex
        // Another row takes over: whatever is still being asked is dropped. The pick's own row, while it is asked, waits.
        if i < continueIndex, !(authBusy && pickedIndex == i - 1) { authSerial += 1; authBusy = false }
        if i == 0 { editingField = "addr" }
        else if i < continueIndex {
            let s = foundServers[i - 1]
            // A server from the Plex or Emby account carries its access token, so Select connects. One found on the network still needs sign-in.
            if serviceKind == .plex, !s.accessToken.isEmpty { pickPlex(s); return }
            if serviceKind == .emby, !s.accessToken.isEmpty, let user = pendingToken {
                address = s.baseURL.absoluteString   // the check mark follows the pick while it signs in
                connectEmby(s, connectUserID: user); return
            }
            address = s.baseURL.absoluteString; focusIndex = continueIndex
        }
        else { continueFromAddress() }
    }

    private func continueFromAddress() {
        address = Self.normalized(address)
        guard let url = URL(string: address), url.host != nil else { authError = "Enter an address like 192.168.1.20:\(serviceKind == .plex ? 32400 : 8096)"; return }
        authError = nil
        switch serviceKind {
        case .plex:
            // A GDM-found server carries no token; it goes through the pendingToken / password path like a typed address.
            if let i = pickedIndex, !foundServers[i].accessToken.isEmpty { pickPlex(foundServers[i]); return }
            guard let token = pendingToken else { go(.login); return }
            guard !authBusy else { return }
            authBusy = true; authSerial += 1
            let serial = authSerial
            Task { [self] in
                defer { if authSerial == serial { authBusy = false } }
                if let s = await plexServer(at: url, account: token, serial: serial) { connectPlex(s, account: token) }
            }
        case .jellyfin: checkAddress(url)
        case .emby:
            if let s = foundServers.first(where: { $0.baseURL.absoluteString == address && !$0.accessToken.isEmpty }), let user = pendingToken {
                connectEmby(s, connectUserID: user)
            } else { checkAddress(url) }
        default: go(.login)
        }
    }

    /// A typed Jellyfin or Emby address: on to the next page only once a server answers there, `address` then being where
    /// it did (`JellyfinClient.answering`). Quick Connect switched off has no code to show: straight to the password.
    private func checkAddress(_ url: URL) {
        guard !authBusy else { return }
        authBusy = true; authSerial += 1
        let serial = authSerial, emby = serviceKind == .emby, addresses = JellyfinClient.addresses(address)
        Task { [self] in
            defer { if authSerial == serial { authBusy = false } }
            var asked = Date.now, found = await JellyfinClient.answering(addresses, deviceID: Self.deviceID)
            // Off TV the first LAN request fails at once while the system asks for local-network permission
            // (`PlexAuth.bestAddress`): asked again for as long as one answer may take, from when that question is gone.
            while found == nil, !Platform.isTV, authSerial == serial, Date.now.timeIntervalSince(asked) < 4 {
                try? await Task.sleep(for: .seconds(1))
                if UIApplication.shared.applicationState != .active { asked = .now }
                found = await JellyfinClient.answering(addresses, deviceID: Self.deviceID)
            }
            guard authSerial == serial else { return }   // Back or another row meanwhile
            guard let found else {
                authError = "Nothing answered at \([url.host, url.port.map(String.init)].compactMap { $0 }.joined(separator: ":")). Check the address, and that the server is on."
                    + (url.scheme?.lowercased() == "https" ? " Over https, its certificate must be one this device trusts." : "")
                    + Self.localNetwork
                return
            }
            let password = emby ? true : await JellyfinClient.quickConnectIsOff(baseURL: found, deviceID: Self.deviceID)
            guard authSerial == serial else { return }
            address = found.absoluteString
            go(password ? .login : .link)
        }
    }

    /// Text-field exit (submit, Menu): normalise the address and hand the remote back.
    func endEditing() {
        if editingField == "addr" { address = Self.normalized(address) }
        editingField = nil
    }

    /// UDP-broadcast for servers of `serviceKind` while the address screen has nothing to list (go(.address) calls this).
    func startDiscovery() {
        guard LocalDiscovery.canSearch else { return }   // iPhone, iPad: typed addresses only
        discovering = true
        Task { [self] in
            let found = await LocalDiscovery.find(kind: serviceKind)
            discovering = false
            guard screen == .address, foundServers.isEmpty else { return }
            foundServers = found
            if focusIndex > 0 { focusIndex = continueIndex }   // already on Continue → stay on Continue as rows appear
        }
    }

    /// Trim, prepend http:// when there is no scheme, drop a trailing slash.
    static func normalized(_ s: String) -> String {
        var a = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if !a.isEmpty && !a.contains("://") { a = "http://" + a }
        while a.hasSuffix("/") { a.removeLast() }
        return a
    }

    /// The account's server a typed (or LAN-spotted) Plex address names, or nil with `authError` set. No token goes to
    /// the address itself: `PlexAuth.server(at:)` finds the server on the account and links to an address plex.tv lists.
    /// A result that lands after the viewer moved on (`authSerial`, or another service or sign-in) is dropped.
    private func plexServer(at url: URL, account: String, serial: Int) async -> PlexServer? {
        func current() -> Bool { !Task.isCancelled && authSerial == serial && serviceKind == .plex && pendingToken == account }
        do {
            let s = try await PlexAuth.server(at: url, token: account, clientID: Self.deviceID)
            return current() ? s : nil
        } catch {
            guard current() else { return nil }
            let host = url.host ?? "that address"
            switch error {
            case PlexAuth.AddressError.noServer: authError = "No Plex server answered at \(host). Check the address." + Self.localNetwork
            case PlexAuth.AddressError.notOnAccount: authError = "\(host) is a Plex server, but not one on this Plex account."
            case PlexAuth.AddressError.unreachable:
                authError = "That’s your server, but no address Plex lists for it answered. On a VPN or proxy? Add it to the server’s Custom server access URLs."
            case MediaServerError.unauthorized: authError = "Plex didn’t accept this sign-in. Sign in again."; pendingToken = nil
            default: authError = error.localizedDescription
            }
            return nil
        }
    }

    /// A server of the Plex account picked on the list: straight on when it answered. A silent one is asked again first, by
    /// itself, at the addresses plex.tv has for it now (it may have come up at a new one). Its row keeps the answer, for a
    /// viewer who comes back to the list from Libraries.
    private func pickPlex(_ s: PlexServer) {
        if !s.answers, authBusy, address == s.baseURL.absoluteString { return }   // being asked already; another row takes over
        address = s.baseURL.absoluteString; authError = nil   // the check mark follows the pick
        if s.answers { connectPlex(s); return }
        guard let account = pendingToken else { go(.login); return }
        authBusy = true; authSerial += 1
        let serial = authSerial
        Task { [self] in
            defer { if authSerial == serial { authBusy = false } }
            do {
                let found = try await PlexAuth.servers(token: account, clientID: Self.deviceID, only: s.id).first
                guard authSerial == serial else { return }   // moved on while it was asked
                guard let found else { authError = Self.noAnswer([s]); return }
                foundServers = foundServers.map { $0.id == s.id ? found : $0 }
                address = found.baseURL.absoluteString
                connectPlex(found, account: account)
            } catch { if authSerial == serial { authError = error.localizedDescription } }
        }
    }

    /// What the list says when none of `servers` answered: selecting one asks it again (`pickPlex`).
    private static func noAnswer(_ servers: [PlexServer]) -> String {
        (servers.count == 1 ? "\(servers[0].name) didn’t answer. Check that it’s on, then select it to try again."
            : "None of your servers answered. Check that one is on, then select it to try again.") + localNetwork
    }
    /// Off TV a server at home is silent too while the system's Local Network permission is missing.
    private static let localNetwork = Platform.isTV ? "" : " At home, Rerun Guide also needs Local Network turned on in Settings."

    /// `account`: the plex.tv account token, kept so a server that moves (new LAN or public address) can be found again.
    private func connectPlex(_ s: PlexServer, account: String? = nil) {
        if let a = account ?? pendingToken { Keychain.set(a, for: "plexAccount") }
        connect(PlexClient(baseURL: s.baseURL, token: s.accessToken, clientID: Self.deviceID, serverName: s.name,
                           relay: s.addresses.first { $0.url == s.baseURL }?.relay == true),
                config: ServerConfig(kind: .plex, baseURL: s.baseURL, name: s.name,
                                     addresses: s.addresses.isEmpty ? nil : s.addresses, machineID: s.id), token: s.accessToken)
        go(.libraries)
    }

    /// An Emby Connect server (`EmbyConnect.servers`): trade its access key for a sign-in, then pick libraries.
    private func connectEmby(_ s: PlexServer, connectUserID: String) {
        guard !authBusy else { return }
        authBusy = true; authError = nil; authSerial += 1
        let serial = authSerial
        Task { [self] in
            defer { if authSerial == serial { authBusy = false } }
            do {
                let c = try await JellyfinClient.connectExchange(s, connectUserID: connectUserID, deviceID: Self.deviceID)
                guard authSerial == serial else { return }   // moved on meanwhile
                connect(c, config: ServerConfig(kind: .emby, baseURL: c.baseURL, name: c.serverName, userID: c.userID), token: c.token)
                go(.libraries)
            } catch {
                guard authSerial == serial else { return }
                authError = "Couldn’t sign in to \(s.name): \(error.localizedDescription)"
                if screen == .link { linked = false; focusIndex = 0 }
            }
        }
    }

    // MARK: Link (Plex PIN / Emby PIN / Jellyfin Quick Connect)

    func stopLink() { Self.linkTask?.cancel() }

    func startLink() {
        Self.linkTask?.cancel()
        linked = false; linkCode = nil; authError = nil
        Self.linkTask = Task { [self] in await runLink() }
    }

    /// The link page's buttons; the screen, the remote and VoiceOver all read these. The other way in comes last. Before it,
    /// after a failure, Try again (not when the account has no server, `linked` still: the line says what to do), or off TV,
    /// while a code waits, the page to type it on, over the app (LinkScreen).
    var linkActions: [InfoAction] {
        let other = linksAccount ? InfoAction(label: "Type a server address instead") { [self] in go(.address) }
            : InfoAction(label: "Sign in with a password instead") { [self] in go(.login) }
        if authError != nil, !linked { return [InfoAction(label: "Try again") { [self] in startLink() }, other] }
        if !Platform.isTV, linksAccount, waitingCode != nil {
            return [InfoAction(label: "Open \(linkPage)") { [self] in copyCode(); linkPageOpen = true }, other]
        }
        return [other]
    }

    /// The button that opens the code's page does this first; so does a tap on the code itself. Nothing on a TV, which has
    /// nowhere to paste it.
    func copyCode() {
        #if !os(tvOS)
        guard let code = waitingCode else { return }
        UIPasteboard.general.string = code
        toast("Code copied")
        #endif
    }

    private func runLink() async {
        let id = Self.deviceID
        do {
            if serviceKind == .plex {
                let token = try await approvedCode(request: { try await PlexAuth.requestPIN(clientID: id) }, show: { linkCode = $0.code }) {
                    try await PlexAuth.pollPIN($0, clientID: id)
                }
                linked = true
                let servers = try await PlexAuth.allServers(token: token, clientID: id)
                try Task.checkCancellation()
                switch servers.count {
                case 0: authError = "This Plex account has no Plex Media Server, and Rerun Guide plays the movies and shows on your server. To look around without one, go back and choose Sample station."   // `linked` stays: no Try again (`linkActions`)
                case 1 where servers[0].answers: connectPlex(servers[0], account: token)
                default: listServers(servers, account: token)   // two or more even when one answers: it may not be the one the viewer means
                }
            } else if serviceKind == .emby {
                let account = try await approvedCode(request: { try await EmbyConnect.requestPIN(deviceID: id) }, show: { linkCode = $0.code }) {
                    try await EmbyConnect.pollPIN($0)
                }
                linked = true
                let servers = try await EmbyConnect.servers(account)
                try Task.checkCancellation()
                switch servers.count {
                case 0: throw MediaServerError.refused("No server is linked to that Emby Connect account. In your server’s dashboard, add your Emby Connect email to a user, then try again.")
                case 1: connectEmby(servers[0], connectUserID: account.userID)
                default: listServers(servers, account: account.userID)
                }
            } else {
                guard let url = URL(string: address), url.host != nil else { throw MediaServerError.invalidResponse("bad server address") }
                let qc = try await approvedCode(request: { try await JellyfinClient.quickConnectStart(baseURL: url, deviceID: id) }, show: { linkCode = $0.code }) {
                    try await JellyfinClient.quickConnectIsApproved(baseURL: $0.baseURL, secret: $0.secret, deviceID: id) ? $0 : nil
                }
                linked = true
                let client = try await JellyfinClient.loginWithQuickConnect(baseURL: qc.baseURL, secret: qc.secret, deviceID: id)
                try Task.checkCancellation()
                connect(client, config: ServerConfig(kind: .jellyfin, baseURL: client.baseURL, name: client.serverName, userID: client.userID), token: client.token)
                go(.libraries)
            }
        } catch {
            guard !Task.isCancelled, screen == .link else { return }
            linked = false; authError = error.localizedDescription; focusIndex = 0
        }
    }

    /// The account's servers to pick from, on the address screen. The first that answers is the pick and has the focus (not
    /// the address field); when none does, the first of all, under the line that says so.
    private func listServers(_ servers: [PlexServer], account: String) {
        let i = servers.firstIndex(where: \.answers)
        foundServers = servers; pendingToken = account; address = servers[i ?? 0].baseURL.absoluteString
        go(.address); focusIndex = (i ?? 0) + 1
        if i == nil { authError = Self.noAnswer(servers) }
    }

    func pressLink(_ cmd: RemoteCommand) {
        let acts = linkActions
        if step(cmd, count: acts.count, horizontal: true) { return }
        if cmd == .select { acts[min(focusIndex, acts.count - 1)].run() }
        else if cmd == .back { go(linksAccount ? .welcome : .address); focusIndex = linksAccount ? (serviceKind == .plex ? 0 : 2) : continueIndex }
    }

    // MARK: Login (plex.tv / Jellyfin / Emby password)

    func pressLogin(_ cmd: RemoteCommand) {
        if step(cmd, count: 3) { return }
        if cmd == .back { go(.address); focusIndex = continueIndex; return }
        guard cmd == .select, !authBusy else { return }
        switch focusIndex {
        case 0: editingField = "user"
        case 1: editingField = "pass"
        default: signIn()
        }
    }

    private func signIn() {
        authBusy = true; authError = nil; authSerial += 1
        let serial = authSerial, kind = serviceKind
        Task { [self] in
            defer { if authSerial == serial { authBusy = false } }
            do {
                if kind == .plex {
                    let token: String
                    do { token = try await PlexAuth.signIn(username: username, password: password, clientID: Self.deviceID) }
                    catch MediaServerError.unauthorized {
                        // plex.tv answers 401 both for bad credentials and for a missing 2FA code.
                        guard authSerial == serial else { return }
                        authError = "Wrong email or password. Two-factor on? Type your password followed by the 6-digit code."; return
                    }
                    guard authSerial == serial else { return }   // moved on while plex.tv answered
                    pendingToken = token
                    guard let url = URL(string: address), url.host != nil else { go(.address); return }
                    if let s = await plexServer(at: url, account: token, serial: serial) { connectPlex(s, account: token) }
                } else {
                    guard let url = URL(string: address), url.host != nil else { throw MediaServerError.invalidResponse("bad server address") }
                    let c = try await JellyfinClient.login(baseURL: url, username: username, password: password, deviceID: Self.deviceID, kind: kind)
                    guard authSerial == serial else { return }   // moved on while the server answered
                    connect(c, config: ServerConfig(kind: kind, baseURL: c.baseURL, name: c.serverName, userID: c.userID), token: c.token)
                    go(.libraries)
                }
            } catch { if authSerial == serial { authError = error.localizedDescription } }
        }
    }

    // MARK: Libraries

    /// Fetch the server's libraries into `librarySections`; the saved choice is preselected, else movies/shows default to
    /// On (a re-pick from Settings with nothing saved means "every library"). The view calls this on appear.
    /// What the Libraries rows show for `sections` before the viewer changes any: the saved choice, else movies and shows
    /// (every library on a Settings re-pick, where nothing saved means every library).
    private func libraryPicks(_ sections: [LibrarySection]) -> Set<String> {
        persisted.selectedLibraryIDs.map(Set.init) ?? Set(sections.filter { librariesOrigin == .settings || $0.kind != .other }.map(\.id))
    }

    func fetchLibraries() async {
        authBusy = true; authError = nil
        // The rows show what Continue builds until the list lands (a failed load keeps the saved choice; nothing saved: all).
        librarySelection = libraryPicks(librarySections)
        let serial = authSerial   // a refetch can run outside the screen's own task: what lands after the viewer left is dropped
        defer { if authSerial == serial { authBusy = false } }
        #if !os(tvOS)
        // The LAN address may answer now that local-network access was allowed during sign-in. The pick outlives a Back: it
        // may be the one that revives a plain-http link's client, and a cancelled one would read as unreachable.
        _ = await Task { await pickPlexAddress() }.value
        #endif
        guard authSerial == serial else { return }
        // Dropped (away during the pick, or no address checks out here): say so, not "No libraries reported".
        guard let server else { authError = "Could not connect to the server."; return }
        do {
            let sections = try await server.libraries().filter { $0.itemCount != 0 }   // empty (Emby's Collections, Playlists): nothing to schedule; unknown counts stay
            guard authSerial == serial else { return }
            librarySections = sections
            librarySelection = libraryPicks(sections)
        } catch { if !Task.isCancelled, authSerial == serial { authError = error.localizedDescription } }
    }

    /// Back: Settings re-pick → Settings (saved choice untouched); a Plex or Emby account link with its servers still in memory
    /// → the server list (no new PIN); otherwise Welcome is the signed-out state, as in the prototype's k_libraries.
    func pressLibraries(_ cmd: RemoteCommand) {
        let n = librarySections.count
        if step(cmd, count: n + 1) { return }
        if cmd == .back {
            if librariesOrigin == .settings { librariesOrigin = nil; go(.settings) }
            else if linksAccount, let token = pendingToken, !foundServers.isEmpty {   // back to the account's server list
                let rows = foundServers
                signOut(); pendingToken = token; foundServers = rows; go(.address); focusIndex = continueIndex
            }
            else { signOut() }
            return
        }
        // Its list and picks aren't in yet: nothing to save. No client (dropped, or unchecked on this network): Select checks
        // again (the spinner, then the list or the line). A list that failed to load keeps the saved choice: Continue builds
        // that, rows don't toggle.
        guard cmd == .select, !authBusy else { return }
        if server == nil {
            // Its list never landed: fetch it again. A landed list lacks only the client (dropped on the way out, or by a
            // network change): check the address, busy meanwhile, keeping the list and its unsaved picks. Busy at once: one
            // check; a viewer gone before it starts finds go() cleared busy.
            authBusy = true
            let serial = authSerial, landed = authError == nil
            Task {
                guard authSerial == serial else { return }
                guard landed else { await fetchLibraries(); return }
                let mine = pickGen + 1   // pickPlexAddress bumps it before its first suspension
                await pickPlexAddress()
                guard authSerial == serial else { return }
                authBusy = false
                // Nothing checks out here: say so, rows showing what Continue builds. Not when a newer pick took over or the
                // app left meanwhile (refused): that pick, or the way back's, decides.
                if server == nil, pickGen <= mine, !backgrounded { librarySelection = libraryPicks(librarySections); authError = "Could not connect to the server." }
            }
            return
        }
        if authError != nil { if focusIndex >= n { go(.building) }; return }
        if focusIndex < n {
            let id = librarySections[focusIndex].id
            if librarySelection.contains(id) { librarySelection.remove(id) } else { librarySelection.insert(id) }
        } else {
            persisted.selectedLibraryIDs = librarySelection.count == n ? nil : Array(librarySelection)
            save(); go(.building)
        }
    }

    // MARK: Building

    /// Kept in `loadTask` so Back can cancel the server round trips. An empty result is not an error: the view reads
    /// `buildDone && channels.isEmpty` and offers "Pick other libraries"; `libraryError` means the load threw (Retry).
    func startBuild() {
        builtCount = 0; libraryError = nil; libraryLoading = true
        loadTask?.cancel()
        loadTask = Task { [self] in
            await loadLibrary(force: true)   // a changed selection must be fetched, however fresh the cache is
            if Task.isCancelled { libraryError = nil; return }   // Back: the cancelled request is not a server error
            guard screen == .building else { return }
            reveal()
        }
    }

    /// One tile every 170 ms until every channel is on the board.
    private func reveal() {
        guard screen == .building, builtCount < channels.count else { return }
        withAnimation(.easeOut(duration: 0.3)) { builtCount += max(1, channels.count / 24) }   // ≤ ~4 s however big the lineup
        later("build", seconds: 0.17) { [weak self] in self?.reveal() }
    }

    func pressBuilding(_ cmd: RemoteCommand) {
        if cmd == .back {
            loadTask?.cancel(); cancelTimer("build")
            if librariesOrigin == .settings { librariesOrigin = nil; go(.settings) } else { go(.libraries) }
            return
        }
        guard cmd == .select else { return }
        if libraryError != nil { startBuild(); return }
        guard buildDone else { return }
        if channels.isEmpty { go(.libraries); return }
        librariesOrigin = nil
        guideReset(); go(.guide)
        toast(Platform.isTV ? "We’re live. Press any arrow to start flipping." : "We’re live. \(Platform.verb) a program to start flipping.")
    }
}
