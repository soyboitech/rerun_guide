package com.rerunguide.app

import com.rerunguide.core.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import java.time.Instant
import java.util.UUID

/* Options menu, Program info sheet, New-channel picker (port of the prototype's k_options, k_info/infoActs, k_newch/createCh).
 * `AppModel.OptionRow` and `AppModel.InfoAction` are declared inside AppModel (AppModel.kt): Kotlin extensions can't
 * add nested types. */

// MARK: Options (k_options)

fun AppModel.pressOptions(cmd: RemoteCommand) {
    val rows = AppModel.OptionRow.entries
    if (step(cmd, count = rows.size)) return
    val row = rows[minOf(focusIndex, rows.size - 1)]
    if (row == AppModel.OptionRow.theme && (cmd == RemoteCommand.left || cmd == RemoteCommand.right)) {
        setTheme(if (cmd == RemoteCommand.left) ThemeID.LATE else ThemeID.MIDNIGHT); return
    }
    if (cmd == RemoteCommand.back || cmd == RemoteCommand.right) { closeOverlay(); return }
    if (cmd != RemoteCommand.select) return
    when (row) {
        AppModel.OptionRow.profile -> {
            go(Screen.profiles)
            focusIndex = persisted.profiles.indexOfFirst { it.id == persisted.currentProfileID }.let { if (it < 0) 0 else it }
        }
        AppModel.OptionRow.guide -> setGuideFilter(GuideFilter.all)
        AppModel.OptionRow.movies -> setGuideFilter(GuideFilter.movies)
        AppModel.OptionRow.tv -> setGuideFilter(GuideFilter.tv)
        AppModel.OptionRow.favorites -> setGuideFilter(GuideFilter.favorites)
        AppModel.OptionRow.search -> openSearch()
        AppModel.OptionRow.goTo -> editingField = "goto"   // a number pad: the number keys for remotes that have none (`goToChannel`)
        AppModel.OptionRow.channels -> { go(Screen.channels); channelColumn = 0 }   // always the list: Play may have left from the editor
        AppModel.OptionRow.settings -> go(Screen.settings)
        AppModel.OptionRow.theme -> closeOverlay()   // Left/Right pick the theme; the center button confirms by closing the menu, never flips it again
    }
}

// MARK: Program info (infoActs / k_info)

fun AppModel.infoActions(key: ProgramKey): List<AppModel.InfoAction> {
    val (ch, slot) = program(key) ?: return emptyList()
    val st = status(slot, Instant.now())
    val fromStart = AppModel.InfoAction(if (st == ProgramStatus.later) "Watch now" else "Start from the beginning") { tune(ch.id, Playback.Mode.start, programStart = slot.start) }
    val acts = if (st == ProgramStatus.live || st == ProgramStatus.`break`)
        mutableListOf(AppModel.InfoAction("Watch live") { tune(ch.id, Playback.Mode.live, force = true) }, fromStart)
    else mutableListOf(fromStart, AppModel.InfoAction("Watch channel ${ch.number} now") { tune(ch.id, Playback.Mode.live) })
    val fav = isFavorite(ch.id)
    acts += AppModel.InfoAction(if (fav) "Remove from favorites" else "Add to favorites", widest = "Remove from favorites") {
        setFavorite(ch.id, !fav)
        toast(if (fav) "Channel ${ch.number} is off your favorites." else "Channel ${ch.number}, ${ch.name}, is a favorite now.")
    }
    acts += AppModel.InfoAction("Edit channel") {
        go(Screen.channels); channelSelection = ch.id; channelColumn = 1; channelFieldIndex = 0
    }
    // Opened from Search (over its page): the result can also become a channel.
    val e = searchSelection
    if (screen == Screen.search && e != null) acts += AppModel.InfoAction("Make a channel") { makeChannel(e) }
    return acts
}

fun AppModel.pressInfo(cmd: RemoteCommand) {
    val key = (overlay as? Overlay.info)?.key ?: return
    val acts = infoActions(key)
    if (step(cmd, count = acts.size, horizontal = true)) return
    if (cmd == RemoteCommand.select && acts.isNotEmpty()) acts[minOf(focusIndex, acts.size - 1)].run()
    else if (cmd == RemoteCommand.back) { closeOverlay(); if (screen == Screen.watch) bannerLater() }
}

// MARK: New channel (k_newch / createCh)

fun AppModel.pressNewChannel(cmd: RemoteCommand) {
    val kinds = ChannelBuilder.CandidateKind.entries
    val items = candidateCache
    val count = if (newChannelStep == 0) kinds.size else items.size
    if (cmd == RemoteCommand.up || cmd == RemoteCommand.down) {   // 3 per row
        val j = focusIndex + (if (cmd == RemoteCommand.down) 3 else -3)
        if (j in 0 until count) focusIndex = j
        return
    }
    if (step(cmd, count = count, horizontal = true)) return
    if (cmd == RemoteCommand.back) {
        listAsk += 1; listAsking = false   // an answer still on its way is for a picker that has moved on
        if (newChannelStep == 1) { newChannelStep = 0; focusIndex = newChannelType?.let { kinds.indexOf(it).takeIf { i -> i >= 0 } } ?: 0 }
        else { candidateCache = emptyList(); closeOverlay() }
        return
    }
    if (cmd != RemoteCommand.select || listAsking) return   // one request at a time: a second OK must not make a second channel
    if (newChannelStep == 0) {
        val kind = kinds[minOf(focusIndex, kinds.size - 1)]
        if (kind.fromServer) { askLists(kind); return }
        newChannelType = kind; candidateCache = ChannelBuilder.candidates(kind, library); newChannelStep = 1; focusIndex = 0
    } else {
        val kind = newChannelType
        if (kind != null && focusIndex in items.indices) {
            if (kind.fromServer) askMembers(kind, items[focusIndex]) else createChannel(kind, items[focusIndex])
        }
    }
}

/** Starts a server request for the picker, with a toast while it is out; returns its count. */
private fun AppModel.beginListAsk(wait: String): Int { listAsk += 1; listAsking = true; toast(wait); return listAsk }
/** The request `ask` came back: true when its answer may still be shown. */
private fun AppModel.endListAsk(ask: Int): Boolean {
    if (ask != listAsk) return false   // Back, or the picker opened again: the flag is no longer this request's
    listAsking = false
    return overlay == Overlay.newChannel   // closed meanwhile (a tap on the scrim, `go`, `tune`): the answer goes nowhere
}

/** Playlist or Collection: the server lists them; the cards appear when it answers. */
private fun AppModel.askLists(kind: ChannelBuilder.CandidateKind) {
    val server = server ?: run { toast("Could not connect to the server."); return }   // dropped (`pickPlexAddress`)
    val ask = beginListAsk("Asking your server for its ${if (kind == ChannelBuilder.CandidateKind.playlist) "playlists" else "collections"}…")
    val sections = persisted.selectedLibraryIDs?.let { ids -> if (librarySections.isEmpty()) null else librarySections.filter { it.id in ids } }
    scope.launch {
        try {
            val found = server.lists(kind, sections)
            if (!endListAsk(ask)) return@launch
            if (found.isEmpty()) { toast("There are no ${if (kind == ChannelBuilder.CandidateKind.playlist) "playlists" else "collections"} to pick from."); return@launch }
            if (toast?.message?.startsWith("Asking your server") == true) toast = null
            newChannelType = kind; candidateCache = found; newChannelStep = 1; focusIndex = 0
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            if (!endListAsk(ask)) return@launch
            toast(serverFailed(e))
        }
    }
}

/** A playlist or collection picked: what it holds becomes its row in `lists` before the channel is made, since
 *  `addCustomChannel` resolves the channel at once, with the titles added since the last full load too. Nothing of it
 *  can air: a toast and no channel (an empty channel is left out of Channels, so it could never be deleted). */
private fun AppModel.askMembers(kind: ChannelBuilder.CandidateKind, c: ChannelBuilder.Candidate) {
    val id = c.id ?: return
    channels.firstOrNull { !it.isCustom && it.definition.listID == id }?.let { toast("${c.name} is already on channel ${it.number}."); return }
    val server = server ?: run { toast("Could not connect to the server."); return }
    val ask = beginListAsk("Getting ${c.name}…")
    scope.launch {
        try {
            val members = server.members(id, kind)
            val ids = AppModel.listed(mapOf(id to members), library + freshItems).getValue(id)
            if (!endListAsk(ask)) return@launch
            if (ids.isEmpty()) { toast("Nothing in ${c.name} is in the libraries on the air."); return@launch }
            lists = lists + (id to ids); ListCache.save(lists, autoLists, persisted.serverConfig?.link ?: "")
            createChannel(kind, c)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            if (!endListAsk(ask)) return@launch
            toast(serverFailed(e))
        }
    }
}

fun AppModel.createChannel(kind: ChannelBuilder.CandidateKind, c: ChannelBuilder.Candidate) {
    val n = nextFreeNumber
    val chip: RuleChip = when (kind) {
        ChannelBuilder.CandidateKind.director -> RuleChip.director(c.name)
        ChannelBuilder.CandidateKind.actor -> RuleChip.actor(c.name)
        ChannelBuilder.CandidateKind.series -> RuleChip.series(id = c.id ?: c.name, title = c.name)
        ChannelBuilder.CandidateKind.playlist -> RuleChip.playlist(id = c.id ?: c.name, title = c.name)
        ChannelBuilder.CandidateKind.collection -> RuleChip.collection(id = c.id ?: c.name, title = c.name)
    }
    val d = ChannelDefinition(id = "custom:" + UUID.randomUUID().toString().uppercase(), number = n, name = c.name,
        tag = if (kind == ChannelBuilder.CandidateKind.series) "Marathon" else kind.rawValue, rule = listOf(chip),
        order = if (kind == ChannelBuilder.CandidateKind.director || kind == ChannelBuilder.CandidateKind.actor) PlayOrder.shuffle else PlayOrder.inOrder,
        trailerBreaks = true, isCustom = true)
    addCustomChannel(d)
    overlay = null; focusIndex = 0   // the candidates stay, as in Swift (whose portrait sheet still shows them as it slides away)
    channelSelection = d.id; channelColumn = 1; channelFieldIndex = 0
    toast("Channel $n, ${c.name}, just signed on.")
}
