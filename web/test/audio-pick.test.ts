/// <reference types="node" />
// An Audio pick in the banner takes the subtitle with it (AppModelWatch `setTracks`, which no Swift or Kotlin unit test
// can reach: their models need the app). Under Foreign language the dub turns the Settings' subtitle off and the
// original brings it back; a subtitle set by hand, or the retry's Off, stays through any number of Audio picks. On Plex
// the dub gives Off, not "whatever the film has selected", which is the track being left. The demo lineup at a fixed
// clock, as in caught-up, with real clients that are never asked anything.
import assert from 'node:assert/strict'
import { after, test } from 'node:test'
import { DemoMediaServer } from '../src/core/DemoServer'
import { ChannelBuilder } from '../src/core/GuideGenerator'
import { JellyfinClient } from '../src/core/JellyfinClient'
import { MediaTrack, TrackSelection } from '../src/core/Models'
import { PlexClient } from '../src/core/PlexClient'
import { AppModel } from '../src/app/AppModel'
import '../src/app/AppModelGuide'
import '../src/app/AppModelWatch'

const realNow = Date.now
if (!('navigator' in globalThis)) Object.defineProperty(globalThis, 'navigator', { configurable: true, value: { language: 'en-US' } })   // the device language (Node 20 has none)
after(() => { Date.now = realNow })
const T = new Date(2026, 9, 28, 22, 40).getTime() / 1000
const lineup = ChannelBuilder.channelsFrom(ChannelBuilder.automaticChannels(DemoMediaServer.items, 4, 24, 12, T), DemoMediaServer.items, T)

const ja: MediaTrack = { id: 'a1', kind: 'audio', language: 'jpn', title: 'Japanese', isDefault: true }
const dub: MediaTrack = { id: 'a2', kind: 'audio', language: 'eng', title: 'English' }
const en: MediaTrack = { id: 's1', kind: 'subtitle', language: 'eng', title: 'English' }
const fr: MediaTrack = { id: 's2', kind: 'subtitle', language: 'fre', title: 'French' }

/** A program on the air under Foreign language, its film in Japanese with an English dub. */
function setup(server: 'plex' | 'jellyfin') {
  Date.now = () => T * 1000
  const m = new AppModel()
  m.later = () => {}   // no banner or toast timers
  m.channels = lineup
  m.persisted = { ...m.persisted, settings: { ...m.persisted.settings, subtitleMode: 'foreign', subtitleLanguage: 'eng' } }
  m.server = server === 'plex' ? new PlexClient('http://127.0.0.1:9', 't', 'd') : new JellyfinClient('http://127.0.0.1:9', 't', 'u', 'd', 'jellyfin')
  m.tune(lineup.find(c => !c.isScrambled)!.id, 'live')
  m.playbackTracks = [ja, dub, en, fr]
  return m
}
/** OK on the row `label` of the banner's list `kind`. */
function choose(m: AppModel, kind: MediaTrack.Kind, label: string) {
  const i = m.trackChoices(kind).findIndex(c => c.label === label)
  assert.ok(i >= 0, label)
  m.trackMenu = { kind, focus: i }; m.pressTrackMenu('select')
}
const now = (m: AppModel) => { const s = m.trackSelection(m.playbackTracks, m.watchInfo()!.slot.item.id); return [s.audioID, s.subtitle] }
const track = TrackSelection.Subtitle.track, off = TrackSelection.Subtitle.off

test('Jellyfin: the dub turns the Settings subtitle off, the original brings it back', () => {
  const m = setup('jellyfin')
  assert.deepEqual(now(m), [null, track('s1')])
  choose(m, 'audio', 'English'); assert.deepEqual(now(m), ['a2', off])
  choose(m, 'audio', 'Japanese'); assert.deepEqual(now(m), ['a1', track('s1')])
})

test("Jellyfin: the retry's Off and a subtitle picked by hand outlast Audio picks", () => {
  const m = setup('jellyfin')
  m.dropSubtitles(m.watchInfo()!.slot.item.id)
  choose(m, 'audio', 'English'); choose(m, 'audio', 'Japanese'); assert.deepEqual(now(m), ['a1', off])
  const n = setup('jellyfin')
  choose(n, 'subtitle', 'French')
  choose(n, 'audio', 'English'); assert.deepEqual(now(n), ['a2', track('s2')])
  choose(n, 'audio', 'Japanese'); assert.deepEqual(now(n), ['a1', track('s2')])
})

test('Plex: the dub gives Off, the original the track again', () => {
  const m = setup('plex')
  assert.deepEqual(now(m), [null, track('s1')])
  choose(m, 'audio', 'English'); assert.deepEqual(now(m), ['a2', off])
  choose(m, 'audio', 'Japanese'); assert.deepEqual(now(m), ['a1', track('s1')])
})
