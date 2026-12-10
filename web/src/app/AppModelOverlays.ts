// Port of android/app AppModelOverlays.kt: Options menu, Program info sheet, New-channel picker (the prototype's
// k_options, k_info/infoActs, k_newch/createCh). `AppModel.OptionRow` and `AppModel.InfoAction` are declared with
// AppModel (AppModel.ts), as in Kotlin, where extensions can't add nested types.
import { ChannelBuilder } from '../core/GuideGenerator'
import { uuid } from '../core/Lang'
import { ChannelDefinition, RuleChip } from '../core/Models'
import { now } from '../core/Time'
import { AppModel, ListCache } from './AppModel'
import type { ProgramKey } from './AppModel'
import type { RemoteCommand } from './Remote'

declare module './AppModel' {
  interface AppModel {
    pressOptions(cmd: RemoteCommand): void
    infoActions(key: ProgramKey): AppModel.InfoAction[]
    pressInfo(cmd: RemoteCommand): void
    pressNewChannel(cmd: RemoteCommand): void
    createChannel(kind: ChannelBuilder.CandidateKind, c: ChannelBuilder.Candidate): void
  }
}

// MARK: Options (k_options)

AppModel.prototype.pressOptions = function (this: AppModel, cmd: RemoteCommand) {
  const rows = AppModel.OptionRow.entries
  if (this.step(cmd, rows.length)) return
  const row = rows[Math.min(this.focusIndex, rows.length - 1)]
  if (row === 'theme' && (cmd === 'left' || cmd === 'right')) {
    this.setTheme(cmd === 'left' ? 'LATE' : 'MIDNIGHT'); return
  }
  if (cmd === 'back' || cmd === 'right') { this.closeOverlay(); return }
  if (cmd !== 'select') return
  switch (row) {
    case 'profile':
      this.go('profiles')
      this.focusIndex = Math.max(0, this.persisted.profiles.findIndex(p => p.id === this.persisted.currentProfileID))
      break
    case 'guide': this.setGuideFilter('all'); break
    case 'movies': this.setGuideFilter('movies'); break
    case 'tv': this.setGuideFilter('tv'); break
    case 'favorites': this.setGuideFilter('favorites'); break
    case 'search': this.openSearch(); break
    case 'goTo': this.editingField = 'goto'; break   // over Options: a cancel leaves it open (commit: goToChannel)
    case 'channels': this.go('channels'); this.channelColumn = 0; break   // always the list: Play may have left from the editor
    case 'settings': this.go('settings'); break
    case 'theme': this.closeOverlay(); break   // Left/Right pick the theme; the center button confirms by closing the menu, never flips it again
  }
}

// MARK: Program info (infoActs / k_info)

AppModel.prototype.infoActions = function (this: AppModel, key: ProgramKey): AppModel.InfoAction[] {
  const pr = this.program(key)
  if (pr == null) return []
  const ch = pr.channel, slot = pr.slot
  const st = this.status(slot, now())
  const fromStart = new AppModel.InfoAction(st === 'later' ? 'Watch now' : 'Start from the beginning', () => this.tune(ch.id, 'start', slot.start))
  const acts = st === 'live' || st === 'break'
    ? [new AppModel.InfoAction('Watch live', () => this.tune(ch.id, 'live', null, true)), fromStart]
    : [fromStart, new AppModel.InfoAction(`Watch channel ${ch.number} now`, () => this.tune(ch.id, 'live'))]
  const fav = this.isFavorite(ch.id)
  acts.push(new AppModel.InfoAction(fav ? 'Remove from favorites' : 'Add to favorites', () => {
    this.setFavorite(ch.id, !fav)
    this.toast(fav ? `Channel ${ch.number} is off your favorites.` : `Channel ${ch.number}, ${ch.name}, is a favorite now.`)
  }, 'Remove from favorites'))
  acts.push(new AppModel.InfoAction('Edit channel', () => {
    this.go('channels'); this.channelSelection = ch.id; this.channelColumn = 1; this.channelFieldIndex = 0
  }))
  // Opened from Search (over its page): the result can also become a channel.
  const e = this.searchSelection
  if (this.screen === 'search' && e != null) acts.push(new AppModel.InfoAction('Make a channel', () => this.makeChannel(e)))
  return acts
}

AppModel.prototype.pressInfo = function (this: AppModel, cmd: RemoteCommand) {
  const o = this.overlay
  if (o == null || o.kind !== 'info') return
  const acts = this.infoActions(o.key)
  if (this.step(cmd, acts.length, true)) return
  if (cmd === 'select' && acts.length > 0) acts[Math.min(this.focusIndex, acts.length - 1)].run()
  else if (cmd === 'back') { this.closeOverlay(); if (this.screen === 'watch') this.bannerLater() }
}

// MARK: New channel (k_newch / createCh)

AppModel.prototype.pressNewChannel = function (this: AppModel, cmd: RemoteCommand) {
  const kinds = ChannelBuilder.CandidateKind.entries
  const items = this.candidateCache
  const count = this.newChannelStep === 0 ? kinds.length : items.length
  if (cmd === 'up' || cmd === 'down') {   // 3 per row
    const j = this.focusIndex + (cmd === 'down' ? 3 : -3)
    if (j >= 0 && j < count) this.focusIndex = j
    return
  }
  if (this.step(cmd, count, true)) return
  if (cmd === 'back') {
    this.listAsk += 1; this.listAsking = false   // an answer still on its way is for a picker that has moved on
    if (this.newChannelStep === 1) {
      this.newChannelStep = 0
      const t = this.newChannelType
      this.focusIndex = t != null ? Math.max(0, kinds.indexOf(t)) : 0
    } else { this.candidateCache = []; this.closeOverlay() }
    return
  }
  if (cmd !== 'select' || this.listAsking) return   // one request at a time: a second OK must not make a second channel
  if (this.newChannelStep === 0) {
    const kind = kinds[Math.min(this.focusIndex, kinds.length - 1)]
    if (ChannelBuilder.CandidateKind.fromServer(kind)) { askLists(this, kind); return }
    this.newChannelType = kind; this.candidateCache = ChannelBuilder.candidates(kind, this.library); this.newChannelStep = 1; this.focusIndex = 0
  } else {
    const kind = this.newChannelType
    if (kind != null && this.focusIndex >= 0 && this.focusIndex < items.length) {
      if (ChannelBuilder.CandidateKind.fromServer(kind)) askMembers(this, kind, items[this.focusIndex])
      else this.createChannel(kind, items[this.focusIndex])
    }
  }
}

/** Starts a server request for the picker, with a toast while it is out; returns its count. */
function beginListAsk(m: AppModel, wait: string): number {
  m.listAsk += 1; m.listAsking = true; m.toast(wait); return m.listAsk
}
/** The request `ask` came back: true when its answer may still be shown. */
function endListAsk(m: AppModel, ask: number): boolean {
  if (ask !== m.listAsk) return false   // Back, or the picker opened again: the flag is no longer this request's
  m.listAsking = false
  return m.overlay?.kind === 'newChannel'   // closed meanwhile (`go`, `tune`): the answer goes nowhere
}

/** Playlist or Collection: the server lists them; the cards appear when it answers. */
function askLists(m: AppModel, kind: ChannelBuilder.CandidateKind) {
  const server = m.server
  if (server == null) { m.toast('Could not connect to the server.'); return }
  const what = kind === 'playlist' ? 'playlists' : 'collections'
  const ask = beginListAsk(m, `Asking your server for its ${what}…`)
  const ids = m.persisted.selectedLibraryIDs
  const sections = ids == null || m.librarySections.length === 0 ? null : m.librarySections.filter(s => ids.indexOf(s.id) >= 0)
  void (async () => {
    try {
      const found = await server.lists(kind, sections)
      if (!endListAsk(m, ask)) return
      if (found.length === 0) { m.toast(`There are no ${what} to pick from.`); return }
      if (m.currentToast?.message.startsWith('Asking your server') === true) m.currentToast = null
      m.newChannelType = kind; m.candidateCache = found; m.newChannelStep = 1; m.focusIndex = 0
    } catch (e) {
      if (!endListAsk(m, ask)) return
      m.toast(m.serverFailed(e))
    }
  })()
}

/** A playlist or collection picked: what it holds becomes its row in `lists` before the channel is made, since
 *  `addCustomChannel` resolves the channel at once, with the titles added since the last full load too. Nothing of it
 *  can air: a toast and no channel (an empty channel is left out of Channels, so it could never be deleted). */
function askMembers(m: AppModel, kind: ChannelBuilder.CandidateKind, c: ChannelBuilder.Candidate) {
  const server = m.server, id = c.id
  if (id == null) return
  if (server == null) { m.toast('Could not connect to the server.'); return }
  const ask = beginListAsk(m, `Getting ${c.name}…`)
  void (async () => {
    try {
      const members = await server.members(id, kind)
      const ids = ChannelBuilder.listItems(members, m.library.concat(m.freshItems))
      if (!endListAsk(m, ask)) return
      if (ids.length === 0) { m.toast(`Nothing in ${c.name} is in the libraries on the air.`); return }
      m.lists = new Map(m.lists).set(id, ids)
      void ListCache.save(m.lists, m.persisted.serverConfig?.link ?? '')
      m.createChannel(kind, c)
    } catch (e) {
      if (!endListAsk(m, ask)) return
      m.toast(m.serverFailed(e))
    }
  })()
}

AppModel.prototype.createChannel = function (this: AppModel, kind: ChannelBuilder.CandidateKind, c: ChannelBuilder.Candidate) {
  const n = this.nextFreeNumber
  const chip = kind === 'director' ? RuleChip.director(c.name)
    : kind === 'actor' ? RuleChip.actor(c.name)
    : kind === 'playlist' ? RuleChip.playlist(c.id ?? c.name, c.name)
    : kind === 'collection' ? RuleChip.collection(c.id ?? c.name, c.name)
    : RuleChip.series(c.id ?? c.name, c.name)
  const d = new ChannelDefinition({
    id: 'custom:' + uuid(), number: n, name: c.name,
    tag: kind === 'series' ? 'Marathon' : ChannelBuilder.CandidateKind.rawValue(kind), rule: [chip],
    order: kind === 'director' || kind === 'actor' ? 'shuffle' : 'inOrder', trailerBreaks: true, isCustom: true,
  })
  this.addCustomChannel(d)
  this.candidateCache = []; this.overlay = null; this.focusIndex = 0
  this.channelSelection = d.id; this.channelColumn = 1; this.channelFieldIndex = 0
  this.toast(`Channel ${n}, ${c.name}, just signed on.`)
}
