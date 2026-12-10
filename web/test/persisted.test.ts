/// <reference types="node" />
// Port of android/app PersistedTest.kt: the saved state survives a round trip, and an older build's file keeps the
// defaults for keys it lacks (a throw there would wipe every profile and the server link).
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { DemoMediaServer } from '../src/core/DemoServer'
import { ChannelDefinition, RuleChip } from '../src/core/Models'
import { PlexAddress } from '../src/core/PlexClient'
import { AppModel, ChannelEdit, Persisted, Profile, ServerConfig, Settings } from '../src/app/AppModel'

const decode = (p: Persisted) => Persisted.fromJson(JSON.parse(JSON.stringify(Persisted.toJson(p))))

test('round trip and missing keys', () => {
  const p = Persisted.make({
    profiles: [new Profile('p1', 'You', '#f0a33a', 'MIDNIGHT', new Set(['genre:Sitcom']), new Set(['series:s1']))],
    settings: Settings.make({ crtLines: false, subtitleLanguage: 'spa', tuneMode: 'start', matchContent: true, autoOff: false }),
    channelEdits: new Map([['genre:Horror', ChannelEdit.make({ name: 'Shock', order: 'inOrder', trailerBreaks: false })]]),
    customChannels: [new ChannelDefinition({ id: 'custom:1', number: 50, name: 'Columbo', tag: 'Marathon',
      rule: [RuleChip.series('s1', 'Columbo')], order: 'inOrder', isCustom: true })],
    selectedLibraryIDs: ['1', '2'],
    serverConfig: new ServerConfig('plex', 'http://10.0.0.2:32400', 'Den', null,
      [PlexAddress.fromJson({ url: 'http://10.0.0.2:32400', local: true })], 'm'),
    lastChannelID: 'genre:Horror',
    guideFilter: 'favorites',
  })
  assert.deepEqual(decode(p), p)

  // An older build's file has no version (OrderMigration): 1.
  const old = Persisted.fromJson(JSON.parse('{"currentProfileID":"p1","settings":{"crtLines":false,"subtitleMode":"auto"}}'))
  assert.deepEqual(old.settings, Settings.make({ crtLines: false }))   // "auto" was the old name of "forced"
  assert.equal(old.settings.autoOff, true)   // saved before Auto off: on
  assert.deepEqual(old, Persisted.make({ settings: Settings.make({ crtLines: false }), version: 1 }))
  // A 1.0.4 profile, saved before favorites: none starred, nothing else lost.
  const v104 = '{"profiles":[{"id":"p1","name":"You","colorHex":"#f0a33a","theme":"late","hiddenChannelIDs":[]}],"currentProfileID":"p1"}'
  assert.deepEqual(Persisted.fromJson(JSON.parse(v104)), Persisted.make({ version: 1 }))
})

test('the JSON is the Kotlin toJson shape: same keys in the same order, nulls left out', () => {
  assert.equal(JSON.stringify(Persisted.toJson(Persisted.make())),
    '{"profiles":[{"id":"p1","name":"You","colorHex":"#f0a33a","theme":"late","hiddenChannelIDs":[],"favoriteChannelIDs":[]}],"currentProfileID":"p1",' +
    '"settings":{"crtLines":true,"autoScroll":true,"idleSeconds":8,"tuneMode":"live","trailerBreaks":true,"maxBitrateKbps":0,' +
    '"stationIdents":true,"attractMinutes":3,"subtitleMode":"forced","screensaver":"wall","houseSpots":true,"matchContent":false,' +
    '"autoOff":true},' +
    '"channelEdits":{},"customChannels":[],"guideFilter":"all","version":2}')
  assert.equal(new ServerConfig('jellyfin', 'http://h:8096', 'Den', 'u1').link, 'jellyfin|http://h:8096|u1')
})

test('a corrupt profile or an unknown enum name starts over, as Kotlin does', () => {
  assert.throws(() => Persisted.fromJson({ profiles: [{ id: 'p1' }] }))
  assert.throws(() => Persisted.fromJson({ guideFilter: 'sports' }))
  assert.throws(() => Persisted.fromJson({ settings: { tuneMode: 'later' } }))
})

/** The channels at the end of the automatic lineup (the holiday channel, then both Viewer’s Choice channels) step past
 *  custom channels and past each other, as the lineup steps past 99: no two channels share a number. Web only, as below. */
test('the last automatic channels step past custom channels and each other', () => {
  const lib = DemoMediaServer.items.map(m => ['m1', 'm2', 'm3', 'm4'].includes(m.id) || m.seriesID === 'smh' ? m.copy({ favorite: true }) : m)
  const auto = AppModel.resolve(lib, [], new Map(), []).auto
  const tail = ['holiday', 'favorites:movies', 'favorites:tv'].map(id => auto.find(d => d.id === id)!.number)
  const custom = tail.map((n, i) => new ChannelDefinition({ id: `custom:${i}`, number: n, name: `C${i}`, tag: 'Director',
    rule: [RuleChip.director('Marguerite Vole')], isCustom: true }))
  const numbers = AppModel.resolve(lib, [], new Map(), custom).channels.map(c => c.number)
  assert.equal(numbers.length, auto.length + custom.length + 1)   // nothing dropped; channel 99 rides along
  assert.equal(new Set(numbers).size, numbers.length)
})

/** An edit saves the order only once the viewer sets it, so a rename leaves an automatic channel's own order (In order
 *  for one show), and the viewer's Shuffle outlasts a later rename. Web only: the Swift and Kotlin models need the app. */
test('an edit saves the order only once the viewer sets it', () => {
  const m = new AppModel()
  m.later = () => {}
  m.library = DemoMediaServer.items
  m.channels = AppModel.resolve(m.library, [], new Map(), []).channels
  const id = 'genre:Drama:tv'   // Precinct 9 alone
  m.updateChannel(id, d => d.copy({ name: 'Night Shift' }))
  assert.deepEqual([m.persisted.channelEdits.get(id)!.name, m.persisted.channelEdits.get(id)!.order, m.channel(id)!.order], ['Night Shift', null, 'inOrder'])
  m.updateChannel(id, d => d.copy({ order: 'shuffle' }))
  m.updateChannel(id, d => d.copy({ name: 'Precinct' }))
  assert.equal(m.persisted.channelEdits.get(id)!.order, 'shuffle')
  assert.equal(AppModel.resolve(m.library, [], m.persisted.channelEdits, []).channels.find(c => c.id === id)!.order, 'shuffle')
})
