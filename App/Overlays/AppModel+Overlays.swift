import Foundation
import RerunGuideCore

/// Options menu, Program info sheet, New-channel picker (port of the prototype's k_options, k_info/infoActs, k_newch/createCh).
extension AppModel {
    // MARK: Options (k_options)

    enum OptionRow: CaseIterable { case profile, guide, movies, tv, favorites, search, goTo, channels, settings, theme }

    func pressOptions(_ cmd: RemoteCommand) {
        attractReset()   // a press restarts the countdown that closes top-level Options
        let rows = OptionRow.allCases
        if step(cmd, count: rows.count) { return }
        let row = rows[min(focusIndex, rows.count - 1)]
        if row == .theme, cmd == .left || cmd == .right { setTheme(cmd == .left ? .late : .midnight); return }
        if cmd == .back || cmd == .right { closeOverlay(); return }
        guard cmd == .select else { return }
        switch row {
        case .profile:
            go(.profiles)
            focusIndex = persisted.profiles.firstIndex { $0.id == persisted.currentProfileID } ?? 0
        case .guide: setGuideFilter(.all)
        case .movies: setGuideFilter(.movies)
        case .tv: setGuideFilter(.tv)
        case .favorites: setGuideFilter(.favorites)
        case .search: openSearch()
        case .goTo: editingField = "goto"   // a number pad: the number keys for remotes that have none (`goToChannel`)
        case .channels: go(.channels); channelColumn = 0   // always the list: Play may have left from the editor
        case .settings: go(.settings)
        case .theme: closeOverlay()   // Left/Right pick the theme; the center button confirms by closing the menu, never flips it again
        }
    }

    // MARK: Program info (infoActs / k_info)

    /// `widest`: the longest the label gets (Add to favorites turns into Remove from favorites), so a row sized for it
    /// never resizes when the button is pressed.
    struct InfoAction { let label: String; var widest: String? = nil; let run: @MainActor () -> Void }

    func infoActions(_ key: ProgramKey) -> [InfoAction] {
        guard let (ch, slot) = program(key) else { return [] }
        let st = status(slot, at: .now)
        let fromStart = InfoAction(label: st == .later ? "Watch now" : "Start from the beginning") { [self] in tune(ch.id, mode: .start, programStart: slot.start) }
        var acts: [InfoAction] = st == .live || st == .break
            ? [InfoAction(label: "Watch live") { [self] in tune(ch.id, mode: .live, force: true) }, fromStart]
            : [fromStart, InfoAction(label: "Watch channel \(ch.number) now") { [self] in tune(ch.id, mode: .live) }]
        let fav = isFavorite(ch.id)
        acts.append(InfoAction(label: fav ? "Remove from favorites" : "Add to favorites", widest: "Remove from favorites") { [self] in
            setFavorite(ch.id, !fav)
            toast(fav ? "Channel \(ch.number) is off your favorites." : "Channel \(ch.number), \(ch.name), is a favorite now.")
        })
        acts.append(InfoAction(label: "Edit channel") { [self] in
            go(.channels); channelSelection = ch.id; channelColumn = 1; channelFieldIndex = 0
        })
        // Opened from Search (over its page): the result can also become a channel.
        if screen == .search, let e = searchSelection { acts.append(InfoAction(label: "Make a channel") { [self] in makeChannel(e) }) }
        return acts
    }

    func pressInfo(_ cmd: RemoteCommand) {
        guard case .info(let key) = overlay else { return }
        let acts = infoActions(key)
        if step(cmd, count: acts.count, horizontal: true) { return }
        if cmd == .select, !acts.isEmpty { acts[min(focusIndex, acts.count - 1)].run() }
        else if cmd == .back { closeOverlay(); if screen == .watch { bannerLater() } }
    }

    // MARK: New channel (k_newch / createCh)

    func pressNewChannel(_ cmd: RemoteCommand) {
        let kinds = ChannelBuilder.CandidateKind.allCases
        let items = candidateCache
        let count = newChannelStep == 0 ? kinds.count : items.count
        if cmd == .up || cmd == .down {   // 3 per row
            let j = focusIndex + (cmd == .down ? 3 : -3)
            if (0..<count).contains(j) { focusIndex = j }
            return
        }
        if step(cmd, count: count, horizontal: true) { return }
        if cmd == .back {
            listAsk += 1; listAsking = false   // an answer still on its way is for a picker that has moved on
            if newChannelStep == 1 { newChannelStep = 0; focusIndex = newChannelType.flatMap { kinds.firstIndex(of: $0) } ?? 0 }
            else { candidateCache = []; closeOverlay() }
            return
        }
        guard cmd == .select, !listAsking else { return }   // one request at a time: a second OK must not make a second channel
        if newChannelStep == 0 {
            let kind = kinds[min(focusIndex, kinds.count - 1)]
            if kind.fromServer { askLists(kind); return }
            newChannelType = kind; candidateCache = ChannelBuilder.candidates(kind, in: library); newChannelStep = 1; focusIndex = 0
        }
        else if let kind = newChannelType, items.indices.contains(focusIndex) {
            if kind.fromServer { askMembers(kind, items[focusIndex]) } else { createChannel(kind, items[focusIndex]) }
        }
    }

    /// Starts a server request for the picker, with a toast while it is out; returns its count.
    private func beginListAsk(_ wait: String) -> Int { listAsk += 1; listAsking = true; toast(wait); return listAsk }
    /// The request `ask` came back: true when its answer may still be shown.
    private func endListAsk(_ ask: Int) -> Bool {
        guard ask == listAsk else { return false }   // Back, or the picker opened again: the flag is no longer this request's
        listAsking = false
        return overlay == .newChannel   // closed meanwhile (a swipe, `go`, `tune`): the answer goes nowhere
    }

    /// Playlist or Collection: the server lists them; the cards appear when it answers.
    private func askLists(_ kind: ChannelBuilder.CandidateKind) {
        guard let server else { toast("Could not connect to the server."); return }   // dropped (`pickPlexAddress`)
        let ask = beginListAsk("Asking your server for its \(kind == .playlist ? "playlists" : "collections")…")
        let sections = persisted.selectedLibraryIDs.flatMap { ids in librarySections.isEmpty ? nil : librarySections.filter { ids.contains($0.id) } }
        Task {
            do {
                let found = try await server.lists(kind, in: sections)
                guard endListAsk(ask) else { return }
                guard !found.isEmpty else { toast("There are no \(kind == .playlist ? "playlists" : "collections") to pick from."); return }
                if toast?.message.hasPrefix("Asking your server") == true { toast = nil }
                newChannelType = kind; candidateCache = found; newChannelStep = 1; focusIndex = 0
            } catch {
                guard endListAsk(ask) else { return }
                toast(serverFailed(error))
            }
        }
    }

    /// A playlist or collection picked: what it holds becomes its row in `lists` before the channel is made, since
    /// `addCustomChannel` resolves the channel at once, with the titles added since the last full load too. Nothing of it
    /// can air: a toast and no channel (an empty channel is left out of Channels, so it could never be deleted).
    private func askMembers(_ kind: ChannelBuilder.CandidateKind, _ c: ChannelBuilder.Candidate) {
        guard let id = c.id else { return }
        if let on = channels.first(where: { !$0.isCustom && $0.definition.listID == id }) { toast("\(c.name) is already on channel \(on.number)."); return }
        guard let server else { toast("Could not connect to the server."); return }
        let ask = beginListAsk("Getting \(c.name)…")
        Task {
            do {
                let members = try await server.members(of: id, kind)
                let ids = await Self.listed([id: members], in: library + freshItems)[id] ?? []
                guard endListAsk(ask) else { return }
                guard !ids.isEmpty else { toast("Nothing in \(c.name) is in the libraries on the air."); return }
                lists[id] = ids; ListCache.save(lists, auto: autoLists, link: persisted.serverConfig?.link ?? "")
                createChannel(kind, c)
            } catch {
                guard endListAsk(ask) else { return }
                toast(serverFailed(error))
            }
        }
    }

    func createChannel(_ kind: ChannelBuilder.CandidateKind, _ c: ChannelBuilder.Candidate) {
        let n = nextFreeNumber
        let chip: RuleChip = switch kind {
        case .director: .director(c.name)
        case .actor: .actor(c.name)
        case .series: .series(id: c.id ?? c.name, title: c.name)
        case .playlist: .playlist(id: c.id ?? c.name, title: c.name)
        case .collection: .collection(id: c.id ?? c.name, title: c.name)
        }
        let d = ChannelDefinition(id: "custom:" + UUID().uuidString, number: n, name: c.name,
                                  tag: kind == .series ? "Marathon" : kind.rawValue, rule: [chip],
                                  order: kind == .director || kind == .actor ? .shuffle : .inOrder, trailerBreaks: true, isCustom: true)
        addCustomChannel(d)
        overlay = nil; focusIndex = 0   // the candidates stay: the portrait sheet still shows them as it slides away
        channelSelection = d.id; channelColumn = 1; channelFieldIndex = 0
        toast("Channel \(n), \(c.name), just signed on.")
    }
}
