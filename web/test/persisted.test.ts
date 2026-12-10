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
    '"channelEdits":{},"customChannels":[],"listChannels":[],"guideFilter":"all","version":2}')
  assert.equal(new ServerConfig('jellyfin', 'http://h:8096', 'Den', 'u1').link, 'jellyfin|http://h:8096|u1')
})

/** A playlist or collection channel is saved under `listChannels`, so a build that cannot read its chip still reads the
 *  rest of the state; it comes back among the custom channels, one definition at a time. */
test('list channels: a key of their own, read leniently', () => {
  const plain = new ChannelDefinition({ id: 'custom:1', number: 50, name: 'Columbo', tag: 'Marathon',
    rule: [RuleChip.series('s1', 'Columbo')], order: 'inOrder', isCustom: true })
  const listed = new ChannelDefinition({ id: 'custom:2', number: 51, name: 'Bond', tag: 'Playlist',
    rule: [RuleChip.playlist('p1', 'Bond')], order: 'inOrder', isCustom: true })
  const pixar = new ChannelDefinition({ id: 'custom:3', number: 52, name: 'Pixar', tag: 'Collection',
    rule: [RuleChip.collection('c1', 'Pixar')], order: 'inOrder', isCustom: true })
  const p = Persisted.make({ customChannels: [plain, listed, pixar] })
  const o = JSON.parse(JSON.stringify(Persisted.toJson(p)))
  assert.deepEqual([o.customChannels.map((d: { id: string }) => d.id), o.listChannels.map((d: { id: string }) => d.id)],
    [['custom:1'], ['custom:2', 'custom:3']])
  assert.deepEqual(decode(p), p)
  // A chip from a newer build leaves out that channel; a listChannels that is no array, none of them. Never the rest.
  o.listChannels.push({ ...o.listChannels[0], id: 'custom:4', rule: [{ teleport: {} }] })
  assert.deepEqual(Persisted.fromJson(o).customChannels, [plain, listed, pixar])
  assert.deepEqual(Persisted.fromJson({ ...o, listChannels: 'x' }).customChannels, [plain])
})

/** A list channel airs its row of the model's table (`lists`): when it is made, after a rename, and in a full resolve.
 *  Web only, as below. */
test('a list channel airs its row of the table', () => {
  const m = new AppModel()
  m.later = () => {}
  m.library = DemoMediaServer.items
  m.lists = new Map([['pl', ['m3', 'm1']]])
  const d = new ChannelDefinition({ id: 'custom:l', number: 60, name: 'Mix', tag: 'Playlist',
    rule: [RuleChip.playlist('pl', 'Mix')], order: 'inOrder', isCustom: true })
  m.addCustomChannel(d)
  assert.deepEqual(m.channel(d.id)?.items.map(it => it.id), ['m3', 'm1'])
  m.updateChannel(d.id, c => c.copy({ name: 'Two' }))
  assert.deepEqual([m.channel(d.id)?.name, m.channel(d.id)?.items.map(it => it.id)], ['Two', ['m3', 'm1']])
  const aired = (lists?: ReadonlyMap<string, readonly string[]>) =>
    AppModel.resolve(m.library, [], new Map(), [d], lists).channels.find(c => c.id === d.id)?.items.map(it => it.id)
  assert.deepEqual(aired(m.lists), ['m3', 'm1'])
  assert.equal(aired(), undefined)   // no row: nothing to air, so no channel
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
