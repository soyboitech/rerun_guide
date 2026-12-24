package com.rerunguide.app

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Intent
import android.net.Uri
import com.rerunguide.core.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.net.URL

/* First launch: welcome → (address) → link/login → libraries → building (port of the design prototype's k_welcome…k_building, startLink, startBuild),
 * wired to the real servers: Plex PIN / plex.tv password, Jellyfin Quick Connect / password, Emby PIN (emby.media/pin) /
 * password, demo library.
 * The PIN / Quick Connect poll loop is `AppModel.linkTask` (the Swift `static var linkTask`). */

/** Focus index of the Continue button on the address screen (input, found servers…, Continue). */
private val AppModel.continueIndex: Int get() = foundServers.size + 1
/** What the Server address row shows and its text entry starts with: an address the viewer typed. Empty while the field
 *  holds a listed server's (the first one on landing, or a pick), whose row has the check mark instead. */
val AppModel.typedAddress: String get() = if (pickedIndex == null) address else ""
/** The pick, as an index into `foundServers`: the server whose address the field holds. One that answers goes before a
 *  silent one at the same address (the entry a reinstalled server leaves behind). */
val AppModel.pickedIndex: Int?
    get() {
        val there = foundServers.indices.filter { foundServers[it].baseURL == address }
        return there.firstOrNull { foundServers[it].answers } ?: there.firstOrNull()
    }
/** Plex 4-char / Emby 5-digit / Jellyfin 6-digit code, as boxes. */
val AppModel.linkCodeChars: List<String>
    get() = (linkCode ?: " ".repeat(when (serviceKind) { ServerKind.plex -> 4; ServerKind.emby -> 5; else -> 6 })).map { it.toString() }
/** The code while the page waits for it to be typed: not once it was approved, nor under an error (it may be the reason). */
val AppModel.waitingCode: String? get() = if (linked || authError != null) null else linkCode
/** The page a Plex or an Emby code is typed on (Jellyfin's Quick Connect is in its own apps). */
val AppModel.linkPage: String get() = if (serviceKind == ServerKind.plex) "plex.tv/link" else "emby.media/pin"
/** plex.tv's own picture of the PIN, white modules on transparent; LinkScreen paints them bg on an ink square. Null while
 *  there is nothing to scan, and off TV, where the browser is on the same device (`linkActions`). Plex only (the Swift
 *  `linkQRImage`).
 *  ponytail: an anonymous image GET on an undocumented path; if plex.tv drops it the square stays empty, the upgrade is a local encoder. */
val AppModel.linkQRImage: String?
    get() = waitingCode?.takeIf { Platform.isTV && serviceKind == ServerKind.plex && it.all { c -> c in 'A'..'Z' || c in 'a'..'z' || c in '0'..'9' } }
        ?.let { "https://plex.tv/api/v2/pins/qr/$it" }
/** Plex and Emby link an account (plex.tv/link, emby.media/pin) and then pick one of its servers; Jellyfin's Quick
 *  Connect signs in to the one server whose address was typed. */
private val AppModel.linksAccount: Boolean get() = serviceKind != ServerKind.jellyfin
val AppModel.buildDone: Boolean get() = !libraryLoading && libraryError == null && builtCount >= channels.size

/** `URL(string:)?.host`: null when the address doesn't parse or names no host. */
private fun hostOf(address: String): String? = runCatching { URL(address).host }.getOrNull()?.takeIf { it.isNotEmpty() }
/** Swift's `error.localizedDescription`: the transport failures read as URLError's text, not the JVM exception's
 *  ("Failed to connect to /192.168.1.20:8096"); MediaServerError's message is already its errorDescription. */
internal fun errorText(e: Throwable): String = when (e) {
    is java.net.ConnectException, is java.net.NoRouteToHostException -> "Could not connect to the server."
    is java.net.UnknownHostException -> "A server with the specified hostname could not be found."
    is java.net.SocketTimeoutException -> "The request timed out."
    is java.net.SocketException -> "The network connection was lost."
    is javax.net.ssl.SSLException -> "An SSL error has occurred and a secure connection to the server cannot be made."
    is org.json.JSONException -> "The data couldn’t be read because it isn’t in the correct format."
    // An answer cut off partway has a message that can name Java classes.
    else -> e.localizedMessage?.let { if (it.startsWith("unexpected end of stream")) "The network connection was lost." else it } ?: "The operation couldn’t be completed."
}

// MARK: Welcome

/** The Welcome cards, name and line: Plex, Jellyfin, Emby, then the sample library. The screen and TalkBack read these. */
val AppModel.Companion.welcomeCards: List<Pair<String, String>>
    get() = listOf(
        "Plex" to "Link this ${Platform.device} to your Plex account",
        "Jellyfin" to "Point it at your Jellyfin server",
        "Emby" to "Link this ${Platform.device} to your Emby account",
        "Sample station" to "Take a look with a made-up library",
    )

/** Under the Welcome cards, and after each card in TalkBack: picking one is agreeing to the terms. */
val AppModel.Companion.welcomeTerms: String
    get() = "By choosing a service or the Sample station, you agree to the terms of use at rerunguide.tv/terms."

fun AppModel.pressWelcome(cmd: RemoteCommand) {
    // Plex / Jellyfin / Emby are one row (k_welcome's step(a, 3, true)); the demo card sits above it, over Emby.
    if (cmd == RemoteCommand.up && focusIndex < 3) { focusIndex = 3; return }
    if (cmd == RemoteCommand.down && focusIndex == 3) { focusIndex = 2; return }
    if (focusIndex < 3 && step(cmd, count = 3, horizontal = true)) return
    if (cmd != RemoteCommand.select) return
    authError = null
    foundServers = emptyList(); pendingToken = null   // Plex PIN results never leak onto another service's address screen
    val picked = listOf(ServerKind.plex, ServerKind.jellyfin, ServerKind.emby, ServerKind.demo)[minOf(focusIndex, 3)]
    if (picked != serviceKind) address = ""   // a Plex address (port 32400) must not pre-fill the Emby/Jellyfin form
    when (focusIndex) {
        0 -> { serviceKind = ServerKind.plex; go(Screen.link) }
        1 -> { serviceKind = ServerKind.jellyfin; go(Screen.address) }
        2 -> { serviceKind = ServerKind.emby; go(Screen.link) }
        else -> {
            connect(DemoMediaServer(), ServerConfig(ServerKind.demo, "demo://local", "Demo library"), "")
            go(Screen.libraries)
        }
    }
}

// MARK: Address

fun AppModel.pressAddress(cmd: RemoteCommand) {
    if (step(cmd, count = continueIndex + 1)) return
    if (cmd == RemoteCommand.back) {
        go(Screen.welcome)
        focusIndex = listOf(ServerKind.plex, ServerKind.jellyfin, ServerKind.emby).indexOf(serviceKind).let { if (it < 0) 0 else it }
        return
    }
    if (cmd != RemoteCommand.select) return
    val i = focusIndex
    // Another row takes over: whatever is still being asked is dropped. The pick's own row, while it is asked, waits.
    if (i < continueIndex && !(authBusy && pickedIndex == i - 1)) { authSerial += 1; authBusy = false }
    if (i == 0) editingField = "addr"
    else if (i < continueIndex) {
        val s = foundServers[i - 1]
        // A server from the Plex or Emby account carries its access token, so Select connects. One found on the network still needs sign-in.
        if (serviceKind == ServerKind.plex && s.accessToken.isNotEmpty()) { pickPlex(s); return }
        val user = pendingToken
        if (serviceKind == ServerKind.emby && s.accessToken.isNotEmpty() && user != null) {
            address = s.baseURL   // the check mark follows the pick while it signs in
            connectEmby(s, user); return
        }
        address = s.baseURL; focusIndex = continueIndex
    }
    else continueFromAddress()
}

private fun AppModel.continueFromAddress() {
    address = AppModel.normalized(address)
    val host = hostOf(address)
    if (host == null) { authError = "Enter an address like 192.168.1.20:${if (serviceKind == ServerKind.plex) 32400 else 8096}"; return }
    authError = null
    when (serviceKind) {
        ServerKind.plex -> {
            // A GDM-found server carries no token; it goes through the pendingToken / password path like a typed address.
            pickedIndex?.let { foundServers[it] }?.takeIf { it.accessToken.isNotEmpty() }?.let { pickPlex(it); return }
            val token = pendingToken ?: run { go(Screen.login); return }
            if (authBusy) return
            authBusy = true; authSerial += 1
            val url = address; val serial = authSerial
            scope.launch {
                try { plexServer(url, token, serial)?.let { connectPlex(it, account = token) } }
                finally { if (authSerial == serial) authBusy = false }
            }
        }
        ServerKind.jellyfin -> checkAddress(URL(address))
        ServerKind.emby -> {
            val s = foundServers.firstOrNull { it.baseURL == address && it.accessToken.isNotEmpty() }
            val user = pendingToken
            if (s != null && user != null) connectEmby(s, user) else checkAddress(URL(address))
        }
        else -> go(Screen.login)
    }
}

/** A typed Jellyfin or Emby address: on to the next page only once a server answers there, `address` then being where it
 *  did (`JellyfinClient.answering`). Quick Connect switched off has no code to show: straight to the password. */
private fun AppModel.checkAddress(url: URL) {
    if (authBusy) return
    authBusy = true; authSerial += 1
    val serial = authSerial; val emby = serviceKind == ServerKind.emby; val addresses = JellyfinClient.addresses(address)
    scope.launch {
        try {
            val found = JellyfinClient.answering(addresses, AppModel.deviceID)
            if (authSerial != serial) return@launch   // Back or another row meanwhile
            if (found == null) {
                authError = "Nothing answered at ${url.host}${if (url.port == -1) "" else ":${url.port}"}. Check the address, and that the server is on." +
                    if (url.protocol == "https") " Over https, its certificate must be one this device trusts." else ""
                return@launch
            }
            val password = emby || JellyfinClient.quickConnectIsOff(found, AppModel.deviceID)
            if (authSerial != serial) return@launch
            address = found
            go(if (password) Screen.login else Screen.link)
        } finally { if (authSerial == serial) authBusy = false }
    }
}

/** UDP-broadcast for servers of `serviceKind` while the address screen has nothing to list (go(Screen.address) calls this). */
fun AppModel.startDiscovery() {
    discovering = true
    scope.launch {
        val found = LocalDiscovery.find(serviceKind)
        discovering = false
        if (screen != Screen.address || foundServers.isNotEmpty()) return@launch
        foundServers = found
        if (focusIndex > 0) focusIndex = continueIndex   // already on Continue → stay on Continue as rows appear
    }
}

/** Trim, prepend http:// when there is no scheme, drop a trailing slash. */
fun AppModel.Companion.normalized(s: String): String {
    var a = s.trim()
    if (a.isNotEmpty() && !a.contains("://")) a = "http://$a"
    while (a.endsWith("/")) a = a.dropLast(1)
    return a
}

/**
 * The account's server a typed (or LAN-spotted) Plex address names, or null with `authError` set. No token goes to the
 * address itself: `PlexAuth.server(at)` finds the server on the account and links to an address plex.tv lists. A result
 * that lands after the viewer moved on (`authSerial`, or another service or sign-in) is dropped.
 */
private suspend fun AppModel.plexServer(url: String, account: String, serial: Int): PlexServer? {
    fun current() = authSerial == serial && serviceKind == ServerKind.plex && pendingToken == account
    return try {
        PlexAuth.server(url, account, AppModel.deviceID).takeIf { current() }
    } catch (e: CancellationException) { throw e
    } catch (e: Exception) {
        if (!current()) return null
        val host = hostOf(url) ?: "that address"
        authError = when (e) {
            is PlexAuth.AddressError.noServer -> "No Plex server answered at $host. Check the address."
            is PlexAuth.AddressError.notOnAccount -> "$host is a Plex server, but not one on this Plex account."
            is PlexAuth.AddressError.unreachable ->
                "That’s your server, but no address Plex lists for it answered. On a VPN or proxy? Add it to the server’s Custom server access URLs."
            is MediaServerError.unauthorized -> { pendingToken = null; "Plex didn’t accept this sign-in. Sign in again." }
            else -> errorText(e)
        }
        null
    }
}

/** A server of the Plex account picked on the list: straight on when it answered. A silent one is asked again first, by
 *  itself, at the addresses plex.tv has for it now (it may have come up at a new one). Its row keeps the answer, for a
 *  viewer who comes back to the list from Libraries. */
private fun AppModel.pickPlex(s: PlexServer) {
    if (!s.answers && authBusy && address == s.baseURL) return   // being asked already; another row takes over
    address = s.baseURL; authError = null   // the check mark follows the pick
    if (s.answers) { connectPlex(s); return }
    val account = pendingToken ?: run { go(Screen.login); return }
    authBusy = true; authSerial += 1
    val serial = authSerial
    scope.launch {
        try {
            val found = PlexAuth.servers(account, AppModel.deviceID, only = s.id).firstOrNull()
            if (authSerial != serial) return@launch   // moved on while it was asked
            if (found == null) { authError = noAnswer(listOf(s)); return@launch }
            foundServers = foundServers.map { if (it.id == s.id) found else it }
            address = found.baseURL
            connectPlex(found, account = account)
        } catch (e: CancellationException) { throw e
        } catch (e: Exception) { if (authSerial == serial) authError = errorText(e)
        } finally { if (authSerial == serial) authBusy = false }
    }
}

/** What the list says when none of `servers` answered: selecting one asks it again (`pickPlex`). */
private fun noAnswer(servers: List<PlexServer>): String =
    if (servers.size == 1) "${servers[0].name} didn’t answer. Check that it’s on, then select it to try again."
    else "None of your servers answered. Check that one is on, then select it to try again."

/** `account`: the plex.tv account token, kept so a server that moves (new LAN or public address) can be found again. */
private fun AppModel.connectPlex(s: PlexServer, account: String? = null) {
    (account ?: pendingToken)?.let { Keychain.set(it, "plexAccount") }
    connect(PlexClient(s.baseURL, s.accessToken, clientID = AppModel.deviceID, serverName = s.name,
                       relay = s.addresses.firstOrNull { it.url == s.baseURL }?.relay == true),
        ServerConfig(ServerKind.plex, s.baseURL, s.name, addresses = s.addresses.ifEmpty { null }, machineID = s.id), s.accessToken)
    go(Screen.libraries)
}

/** An Emby Connect server (`EmbyConnect.servers`): trade its access key for a sign-in, then pick libraries. */
private fun AppModel.connectEmby(s: PlexServer, connectUserID: String) {
    if (authBusy) return
    authBusy = true; authError = null; authSerial += 1
    val serial = authSerial
    scope.launch {
        try {
            val c = JellyfinClient.connectExchange(s, connectUserID, AppModel.deviceID)
            if (authSerial != serial) return@launch   // moved on meanwhile
            connect(c, ServerConfig(ServerKind.emby, c.baseURL, c.serverName, userID = c.userID), c.token)
            go(Screen.libraries)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            if (authSerial != serial) return@launch
            authError = "Couldn’t sign in to ${s.name}: ${errorText(e)}"
            if (screen == Screen.link) { linked = false; focusIndex = 0 }
        } finally { if (authSerial == serial) authBusy = false }
    }
}

// MARK: Link (Plex PIN / Emby PIN / Jellyfin Quick Connect)

fun AppModel.startLink() {
    linkTask?.cancel()
    linked = false; linkCode = null; authError = null
    linkTask = scope.launch { runLink() }
}

/** The link page's buttons; the screen, the remote and TalkBack all read these. The other way in comes last. Before it,
 *  after a failure, Try again (not when the account has no server, `linked` still: the line says what to do), or off TV,
 *  while a code waits, the page to type it on, in this device's own browser. */
val AppModel.linkActions: List<AppModel.InfoAction>
    get() {
        val other = if (linksAccount) AppModel.InfoAction("Type a server address instead") { go(Screen.address) }
            else AppModel.InfoAction("Sign in with a password instead") { go(Screen.login) }
        if (authError != null && !linked) return listOf(AppModel.InfoAction("Try again") { startLink() }, other)
        if (!Platform.isTV && linksAccount && waitingCode != null) return listOf(AppModel.InfoAction("Open $linkPage") {
            copyCode()
            val page = Intent(Intent.ACTION_VIEW, Uri.parse("https://$linkPage")).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            runCatching { context.startActivity(page) }   // throws where there is no browser; any other device's will do
        }, other)
        return listOf(other)
    }

/** The button that opens the code's page does this first; so does a tap on the code itself. */
fun AppModel.copyCode() {
    val code = waitingCode ?: return
    context.getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText("Code", code))
    toast("Code copied")
}

/** Nothing is asked while the app is away (`backgrounded`): see core `approvedCode`. */
private suspend fun AppModel.runLink() {
    val id = AppModel.deviceID
    try {
        if (serviceKind == ServerKind.plex) {
            val token = approvedCode(request = { PlexAuth.requestPIN(id) }, show = { linkCode = it.code }) {
                if (backgrounded) null else PlexAuth.pollPIN(it, id)
            }
            linked = true
            val servers = PlexAuth.allServers(token, id)
            currentCoroutineContext().ensureActive()
            when {
                servers.isEmpty() -> authError = "This Plex account has no Plex Media Server, and Rerun Guide plays the movies and shows on your server. To look around without one, go back and choose Sample station."   // `linked` stays: no Try again (`linkActions`)
                servers.size == 1 && servers[0].answers -> connectPlex(servers[0], account = token)
                else -> listServers(servers, account = token)   // two or more even when one answers: it may not be the one the viewer means
            }
        } else if (serviceKind == ServerKind.emby) {
            val account = approvedCode(request = { EmbyConnect.requestPIN(id) }, show = { linkCode = it.code }) {
                if (backgrounded) null else EmbyConnect.pollPIN(it)
            }
            linked = true
            val servers = EmbyConnect.servers(account)
            currentCoroutineContext().ensureActive()
            when (servers.size) {
                0 -> throw MediaServerError.refused("No server is linked to that Emby Connect account. In your server’s dashboard, add your Emby Connect email to a user, then try again.")
                1 -> connectEmby(servers[0], account.userID)
                else -> listServers(servers, account = account.userID)
            }
        } else {
            val url = address
            if (hostOf(url) == null) throw MediaServerError.invalidResponse("bad server address")
            val qc = approvedCode(request = { JellyfinClient.quickConnectStart(url, id) }, show = { linkCode = it.code }) { s ->
                s.takeIf { !backgrounded && JellyfinClient.quickConnectIsApproved(it.baseURL, it.secret, id) }
            }
            linked = true
            val client = JellyfinClient.loginWithQuickConnect(qc.baseURL, qc.secret, id)
            currentCoroutineContext().ensureActive()
            connect(client, ServerConfig(ServerKind.jellyfin, client.baseURL, client.serverName, userID = client.userID), client.token)
            go(Screen.libraries)
        }
    } catch (e: Exception) {
        if (e is CancellationException || !currentCoroutineContext().isActive || screen != Screen.link) return
        linked = false; authError = errorText(e); focusIndex = 0
    }
}

/** The account's servers to pick from, on the address screen. The first that answers is the pick and has the focus (not
 *  the address field); when none does, the first of all, under the line that says so. */
private fun AppModel.listServers(servers: List<PlexServer>, account: String) {
    val i = servers.indexOfFirst { it.answers }
    foundServers = servers; pendingToken = account; address = servers[maxOf(i, 0)].baseURL
    go(Screen.address); focusIndex = maxOf(i, 0) + 1
    if (i < 0) authError = noAnswer(servers)
}

fun AppModel.pressLink(cmd: RemoteCommand) {
    val acts = linkActions
    if (step(cmd, count = acts.size, horizontal = true)) return
    if (cmd == RemoteCommand.select) acts[minOf(focusIndex, acts.size - 1)].run()
    else if (cmd == RemoteCommand.back) {
        go(if (linksAccount) Screen.welcome else Screen.address)
        focusIndex = if (linksAccount) (if (serviceKind == ServerKind.plex) 0 else 2) else continueIndex
    }
}

// MARK: Login (plex.tv / Jellyfin / Emby password)

fun AppModel.pressLogin(cmd: RemoteCommand) {
    if (step(cmd, count = 3)) return
    if (cmd == RemoteCommand.back) { go(Screen.address); focusIndex = continueIndex; return }
    if (cmd != RemoteCommand.select || authBusy) return
    when (focusIndex) {
        0 -> editingField = "user"
        1 -> editingField = "pass"
        else -> signIn()
    }
}

private fun AppModel.signIn() {
    authBusy = true; authError = null; authSerial += 1
    val serial = authSerial; val kind = serviceKind
    scope.launch {
        try {
            if (kind == ServerKind.plex) {
                val token = try { PlexAuth.signIn(username, password, AppModel.deviceID) }
                catch (e: MediaServerError.unauthorized) {
                    // plex.tv answers 401 both for bad credentials and for a missing 2FA code.
                    if (authSerial != serial) return@launch
                    authError = "Wrong email or password. Two-factor on? Type your password followed by the 6-digit code."; return@launch
                }
                if (authSerial != serial) return@launch   // moved on while plex.tv answered
                pendingToken = token
                if (hostOf(address) == null) { go(Screen.address); return@launch }
                plexServer(address, token, serial)?.let { connectPlex(it, account = token) }
            } else {
                if (hostOf(address) == null) throw MediaServerError.invalidResponse("bad server address")
                val c = JellyfinClient.login(address, username, password, AppModel.deviceID, kind)
                if (authSerial != serial) return@launch   // moved on while the server answered
                connect(c, ServerConfig(kind, c.baseURL, c.serverName, userID = c.userID), c.token)
                go(Screen.libraries)
            }
        } catch (e: CancellationException) { throw e }
        catch (e: Exception) { if (authSerial == serial) authError = errorText(e) }
        finally { if (authSerial == serial) authBusy = false }
    }
}

// MARK: Libraries

/** Fetch the server's libraries into `librarySections`; the saved choice is preselected, else movies/shows default to
 *  On (a re-pick from Settings with nothing saved means "every library"). The view calls this on appear
 *  (`LaunchedEffect(Unit) { model.fetchLibraries() }`). */
/** What the Libraries rows show for `sections` before the viewer changes any: the saved choice, else movies and shows
 *  (every library on a Settings re-pick, where nothing saved means every library). */
private fun AppModel.libraryPicks(sections: List<LibrarySection>): Set<String> = persisted.selectedLibraryIDs?.toSet()
    ?: sections.filter { librariesOrigin == Screen.settings || it.kind != LibrarySection.Kind.other }.map { it.id }.toSet()

suspend fun AppModel.fetchLibraries() {
    authBusy = true; authError = null
    // The rows show what Continue builds until the list lands (a failed load keeps the saved choice; nothing saved: all).
    librarySelection = libraryPicks(librarySections)
    val serial = authSerial   // a refetch can run outside the screen's own effect: what lands after the viewer left is dropped
    try {   // finally: leaving the screen cancels this, and a stuck authBusy would block sign-in
        // The LAN address may answer now that the device is on the server's network. The pick outlives a Back: it may be
        // the one that revives a plain-http link's client (and runs the launch's held loads).
        if (!Platform.isTV) scope.launch { pickPlexAddress() }.join()
        if (authSerial != serial) return
        // Dropped (away during the pick, or no address checks out here): say so, not "No libraries reported".
        val server = server ?: run { authError = "Could not connect to the server."; return }
        val sections = server.libraries().filter { it.itemCount != 0 }   // empty (Emby's Collections, Playlists): nothing to schedule; unknown counts stay
        if (authSerial != serial) return
        librarySections = sections
        librarySelection = libraryPicks(sections)
    } catch (e: CancellationException) { throw e }
    catch (e: Exception) { if (authSerial == serial) authError = errorText(e) }
    finally { if (authSerial == serial) authBusy = false }
}

/** Back: Settings re-pick → Settings (saved choice untouched); a Plex or Emby account link with its servers still in memory
 *  → the server list (no new PIN); otherwise Welcome is the signed-out state, as in the prototype's k_libraries. */
fun AppModel.pressLibraries(cmd: RemoteCommand) {
    val n = librarySections.size
    if (step(cmd, count = n + 1)) return
    if (cmd == RemoteCommand.back) {
        if (librariesOrigin == Screen.settings) { librariesOrigin = null; go(Screen.settings) }
        else if (linksAccount && pendingToken != null && foundServers.isNotEmpty()) {   // back to the account's server list
            val token = pendingToken; val rows = foundServers
            signOut(); pendingToken = token; foundServers = rows; go(Screen.address); focusIndex = continueIndex
        }
        else signOut()
        return
    }
    // Its list and picks aren't in yet: nothing to save. No client (dropped, or unchecked on this network): Select checks
    // again (the spinner, then the list or the line). A list that failed to load keeps the saved choice: Continue builds
    // that, rows don't toggle.
    if (cmd != RemoteCommand.select || authBusy) return
    if (server == null) {
        // Its list never landed: fetch it again (busy at once: one fetch). A landed list lacks only the client (dropped on
        // the way out, or by a network change): check the address, busy meanwhile, keeping the list and its unsaved picks.
        if (authError != null) scope.launch(start = CoroutineStart.UNDISPATCHED) { fetchLibraries() }
        else {
            authBusy = true; val serial = authSerial
            scope.launch {
                val mine = pickGen + 1   // pickPlexAddress bumps it before its first suspension
                try { pickPlexAddress() } finally { if (authSerial == serial) authBusy = false }
                // Nothing checks out here: say so, rows showing what Continue builds. Not when a newer pick took over or the
                // app left meanwhile (refused): that pick, or the way back's, decides.
                if (authSerial == serial && server == null && pickGen <= mine && !backgrounded) {
                    librarySelection = libraryPicks(librarySections); authError = "Could not connect to the server."
                }
            }
        }
        return
    }
    if (authError != null) { if (focusIndex >= n) go(Screen.building); return }
    if (focusIndex < n) {
        val id = librarySections[focusIndex].id
        librarySelection = if (id in librarySelection) librarySelection - id else librarySelection + id
    } else {
        persisted = persisted.copy(selectedLibraryIDs = if (librarySelection.size == n) null else librarySelection.toList()); save()
        go(Screen.building)
    }
}

// MARK: Building

/** Kept in `loadTask` so Back can cancel the server round trips. An empty result is not an error: the view reads
 *  `buildDone && channels.isEmpty()` and offers "Pick other libraries"; `libraryError` means the load threw (Retry). */
fun AppModel.startBuild() {
    builtCount = 0; libraryError = null; libraryLoading = true
    loadTask?.cancel()
    loadTask = scope.launch {
        try { loadLibrary(force = true) }   // a changed selection must be fetched, however fresh the cache is
        catch (e: CancellationException) { libraryError = null; throw e }   // Back: the cancelled request is not a server error
        if (screen != Screen.building) return@launch
        reveal()
    }
}

/** One tile every 170 ms until every channel is on the board (the screen animates each step in, easeOut 0.3 s).
 *  Paced by the clock from the first step, not by counting ticks: a slow device whose frames stretch each `delay`
 *  (the TV emulator ran ~0.6 s a tile) adds the steps it missed, so the board still finishes when tvOS's does. */
private fun AppModel.reveal(start: Long = System.nanoTime()) {
    if (screen != Screen.building || builtCount >= channels.size) return
    val per = maxOf(1, channels.size / 24)   // ≤ ~4 s however big the lineup
    val due = ((System.nanoTime() - start) / 170_000_000L).toInt() + 1
    // Catch-up never passes the count tvOS's += per ends on, or the board scrolls (rows) past its last tile.
    builtCount = minOf((channels.size + per - 1) / per * per, maxOf(builtCount + per, due * per))
    later("build", seconds = 0.17) { reveal(start) }
}

fun AppModel.pressBuilding(cmd: RemoteCommand) {
    if (cmd == RemoteCommand.back) {
        loadTask?.cancel(); cancelTimer("build")
        if (librariesOrigin == Screen.settings) { librariesOrigin = null; go(Screen.settings) } else go(Screen.libraries)
        return
    }
    if (cmd != RemoteCommand.select) return
    if (libraryError != null) { startBuild(); return }
    if (!buildDone) return
    if (channels.isEmpty()) { go(Screen.libraries); return }
    librariesOrigin = null
    guideReset(); go(Screen.guide)
    toast(if (Platform.isTV) "We’re live. Press any arrow to start flipping." else "We’re live. ${Platform.verb} a program to start flipping.")
}
