/// <reference types="node" />
// core/Models.ts: the Swift parity values it owns (FNV-1a), the persisted JSON shapes, Swift string order, and
// TrackSelectionTests.kt.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import http from 'node:http'
import { AddressInfo } from 'node:net'
import { test } from 'node:test'
import {
  Channel, ChannelDefinition, LibrarySection, MediaItem, MediaTrack, PlayOrder, RuleChip, Slot, StableHash, TrackSelection,
  isO3Language, swiftCompare,
} from '../src/core/Models'
import { HTTP, URLRequest, percentEncode, queryString } from '../src/core/MediaServer'

// Read in place, never copied (README: android/core's ParityTest uses the same file). Same depth from test/ and .test-build/.
const fixture = JSON.parse(readFileSync(new URL('../../android/core/src/test/resources/parity-fixture.json', import.meta.url), 'utf8'))

test('FNV-1a matches the Swift fixture', () => {
  const cases: { s: string; h: string }[] = fixture.fnv1a
  assert.equal(cases.length, 5)
  for (const c of cases) assert.equal(StableHash.fnv1a(c.s).toString(), c.h, JSON.stringify(c.s))
  const def = new ChannelDefinition({ id: 'genre:Comedy:tv', number: 2, name: 'N', tag: 'T', rule: [] })
  assert.equal(def.hue, Number(BigInt(cases[2].h) % BigInt(360)))
})

test('swiftCompare is NFC, then code point order', () => {
  // U+FFFD < U+1F600 by code point; JS `<` compares UTF-16 units and says the opposite (0xD83D < 0xFFFD).
  assert.equal(swiftCompare('�', '\u{1F600}'), -1)
  assert.ok('\u{1F600}' < '�')
  assert.equal(swiftCompare('\u{1F600}', '�'), 1)
  assert.equal(swiftCompare('é', 'é'), 0)
  assert.equal(swiftCompare('a', 'ab'), -1)
  assert.equal(swiftCompare('B', 'a'), -1)
  assert.equal(swiftCompare('same', 'same'), 0)
})

test('persisted JSON round trips, missing keys take the defaults', () => {
  const def = new ChannelDefinition({
    id: 'c', number: 7, name: 'N', tag: 'T', order: 'newestFirst', trailerBreaks: false, isCustom: true, tuneMode: 'start',
    rule: [RuleChip.genre('G'), RuleChip.years(1900, 1969), RuleChip.director('D'), RuleChip.actor('A'), RuleChip.series('s', 'S'),
      RuleChip.year(1985), RuleChip.movies, RuleChip.tv, RuleChip.addedWithin(60), RuleChip.anyGenre(['x', 'y']), RuleChip.keywords(['k'])],
  })
  const json = JSON.stringify(def.toJson())
  assert.deepEqual(ChannelDefinition.fromJson(JSON.parse(json)), def)
  assert.equal(json, '{"id":"c","number":7,"name":"N","tag":"T","rule":[{"genre":{"_0":"G"}},{"years":{"_0":1900,"_1":1969}},' +
    '{"director":{"_0":"D"}},{"actor":{"_0":"A"}},{"series":{"id":"s","title":"S"}},{"year":{"_0":1985}},{"movies":{}},{"tv":{}},' +
    '{"addedWithin":{"days":60}},{"anyGenre":{"_0":["x","y"]}},{"keywords":{"_0":["k"]}}],"order":"Newest first",' +
    '"trailerBreaks":false,"isCustom":true,"tuneMode":"start"}')
  assert.deepEqual(ChannelDefinition.fromJson({ id: 'c' }), new ChannelDefinition({ id: 'c', number: 0, name: '', tag: '', rule: [] }))
  assert.throws(() => RuleChip.fromJson({ genre: { _0: 'a' }, tv: {} }))

  const full = new MediaItem({
    id: 'e1', kind: 'episode', title: 'Pilot', seriesTitle: 'Show', seriesID: 's1', season: 1, episode: 2, year: 1986,
    genres: ['Comedy'], runtime: 1320.5, artworkPath: '/a', backdropPath: '/b', overview: 'O', contentRating: 'TV-PG',
    directors: ['D'], actors: ['A', 'B'], libraryID: 'l', addedAt: 1792897200.25,
  })
  for (const m of [full, ...Channel.scrambled.items]) assert.deepEqual(MediaItem.fromJson(JSON.parse(JSON.stringify(m.toJson()))), m)
  assert.equal(JSON.stringify(Channel.scrambled.items[0].toJson()), '{"id":"scrambled-0","kind":"movie","title":"Late Night Feature",' +
    '"year":1986,"genres":[],"runtime":3600,"overview":"Nothing comes in clearly on 99.","contentRating":"NR",' +
    '"directors":[],"actors":[],"watched":false,"favorite":false}')

  const t = new TrackSelection('2', TrackSelection.Subtitle.track('5'))
  assert.deepEqual(TrackSelection.fromJson(JSON.parse(JSON.stringify(t.toJson()))), t)
  assert.equal(JSON.stringify(new TrackSelection().toJson()), '{"subtitle":"auto"}')
  assert.deepEqual(TrackSelection.fromJson(new TrackSelection().toJson()), new TrackSelection())
  assert.ok(new TrackSelection().isDefault)

  const s: LibrarySection = { id: '1', title: 'Movies', kind: 'movies', itemCount: 3 }
  assert.deepEqual(LibrarySection.fromJson(JSON.parse(JSON.stringify(LibrarySection.toJson(s)))), s)
})

test('MediaItem text, Slot and channel 99', () => {
  const ep = new MediaItem({ id: 'e', kind: 'episode', title: 'Pilot', seriesTitle: 'Show', season: 5, episode: 9, year: 1986, runtime: 1500 })
  assert.equal(ep.displayTitle, 'Show')
  assert.equal(ep.infoLine, '“Pilot” · S5 E9 · 1986')
  const film = new MediaItem({ id: 'm', kind: 'movie', title: 'Film', year: 1981, contentRating: 'PG', runtime: 6959 })
  assert.equal(film.infoLine, '1981 · PG · 115 min')
  assert.equal(film.copy({ year: null }).subtitle, '')
  assert.equal(MediaItem.title('Watchmen', ' Directors Cut '), 'Watchmen (Directors Cut)')
  assert.equal(MediaItem.edition('Watchmen (2009) {edition-Directors Cut}.mkv'), 'Directors Cut')
  const slot = new Slot(film, 1800.9, 9000)
  assert.equal(slot.id, 'm@1800')
  assert.equal(slot.itemEnd, 1800.9 + 6959)
  const ch = Channel.scrambled
  assert.equal(ch, Channel.scrambled)
  assert.deepEqual([ch.id, ch.number, ch.name, ch.tag, ch.trailerBreaks, ch.order, ch.isMovies, ch.isScrambled, ch.items.length],
    ['scrambled', 99, 'Channel 99', 'Scrambled', false, 'shuffle', true, true, 6])
  assert.equal(PlayOrder.from('In order'), 'inOrder')
  assert.equal(RuleChip.label(RuleChip.years(1900, 1969)), 'Before 1970')
  assert.equal(RuleChip.label(RuleChip.keywords(['a', 'b', 'c', 'd', 'e'])), 'Mentions: a, b, c, d…')
})

test('language names and codes', () => {
  assert.equal(MediaTrack.languageName('spa'), 'Spanish')
  assert.equal(MediaTrack.languageName('fre'), 'French')
  assert.equal(MediaTrack.languageName('NOB'), 'Norwegian')
  assert.equal(MediaTrack.languageName('und'), null)
  assert.equal(MediaTrack.languageName('xyz'), 'xyz')
  assert.equal(isO3Language('en-US'), 'eng')
  assert.equal(isO3Language('nb'), 'nob')
})

test('percent-encoding as Kotlin URLEncoder + fixes', () => {
  assert.equal(percentEncode("a b+c*~'é"), 'a%20b%2Bc%2A~%27%C3%A9')
  assert.equal(percentEncode('x\ud800'), 'x%3F')
  assert.equal(queryString([['k', 'v w'], ['X-Plex-Token', 'a/b']]), '?k=v%20w&X-Plex-Token=a%2Fb')
  assert.equal(queryString([]), '')
})

test('the timeout is a wait for the next bytes, not for the whole body (HttpURLConnection read timeout)', async () => {
  // Sends "[1,2,3,4]" a byte every 100 ms after a 100 ms wait, or stalls 1.5 s before its fourth.
  const s = http.createServer((req, res) => {
    const gaps = req.url === '/stall' ? [100, 100, 100, 1500] : [100]
    const body = '[1,2,3,4]'.split('')
    let n = 0
    const send = () => n < body.length ? setTimeout(() => { res.write(body[n++]); send() }, gaps[Math.min(n, gaps.length - 1)]) : res.end()
    res.writeHead(200, { 'Content-Type': 'application/json' })
    res.flushHeaders()
    send()
  })
  await new Promise<void>(resolve => s.listen(0, '127.0.0.1', resolve))
  const base = `http://127.0.0.1:${(s.address() as AddressInfo).port}`
  try {
    // ~1 s in all, never 500 ms without a byte.
    assert.deepEqual(await HTTP.json(new URLRequest(`${base}/trickle`, 0.5), o => o), [1, 2, 3, 4])
    await assert.rejects(HTTP.data(new URLRequest(`${base}/stall`, 0.5)), (e: Error) => e.name === 'TimeoutError')
  } finally {
    s.closeAllConnections()
    s.close()
  }
})

// TrackSelectionTests.kt (all but testOnlyAnHlsRenditionRidesInThePlaylist, which is JellyfinClient's).
const audio = (id: string, language: string | null, title: string): MediaTrack => ({ id, kind: 'audio', language, title })
const sub = (id: string, language: string | null, title: string, isDefault = false, isForced = false): MediaTrack =>
  ({ id, kind: 'subtitle', language, title, isDefault, isForced })
const tracks = [
  audio('1', 'eng', 'English'),
  sub('2', 'fre', 'French (Forced SUBRIP)', false, true),
  sub('3', 'eng', 'English (Default Forced SUBRIP)', true, true),
  sub('4', 'eng', 'English (SUBRIP)'),
]
const pick = (t: MediaTrack[], server: 'plex' | 'emby' | 'jellyfin' | null, mode = 'forced', lang = 'eng') =>
  TrackSelection.preferred(t, server, null, mode, lang).subtitle
const track = (id: string) => TrackSelection.Subtitle.track(id)
const off = TrackSelection.Subtitle.off
const auto = TrackSelection.Subtitle.auto

test('forced only picks the forced track on Emby and Jellyfin', () => {
  assert.deepEqual(pick(tracks, 'emby'), track('3'))
  assert.deepEqual(pick(tracks, 'jellyfin'), track('3'))
  assert.deepEqual(pick(tracks, 'emby', 'forced', 'spa'), track('3'))   // English audio
  assert.deepEqual(TrackSelection.preferred(tracks, 'emby', null, 'forced', 'spa', ['fra']).subtitle, track('2'))
  assert.deepEqual(pick([tracks[1], tracks[2]], 'emby', 'forced', 'spa'), off)   // no audio track to go by
  assert.deepEqual(pick([audio('1', 'spa', 'Spanish'), ...tracks.slice(1)], 'emby', 'forced', 'spa'), off)
  assert.deepEqual(pick([tracks[0], tracks[3]], 'emby'), off)   // no forced track: none
})

/** Foreign language: full subtitles in a language of the viewer's while the audio that will play is in another one,
 *  else Forced only. */
test('foreign language', () => {
  const ja: MediaTrack = { ...audio('a1', 'jpn', 'Japanese'), isDefault: true }
  const en = audio('a2', 'eng', 'English')
  const enServed: MediaTrack = { ...en, isSelected: true }
  const sdh: MediaTrack = { ...sub('s1', 'eng', 'English (SDH)'), isHearingImpaired: true }
  const full = sub('s2', 'eng', 'English')
  const forcedEn = sub('s3', 'eng', 'English (Forced)', false, true)
  const fr = sub('s4', 'fre', 'French')
  const foreign = (t: MediaTrack[], server: 'plex' | 'emby' | 'jellyfin' = 'emby', device = ['eng'], picked: string | null = null, captions = false) =>
    TrackSelection.preferred(t, server, null, 'foreign', 'eng', device, captions, false, picked)
  // Japanese audio: the full English track, the SDH one only when it is all there is.
  assert.deepEqual(foreign([ja, sdh, full, forcedEn]).subtitle, track('s2'))
  assert.deepEqual(foreign([ja, sdh, forcedEn]).subtitle, track('s1'))
  // None in the subtitle language: the device's next language that has one.
  assert.deepEqual(foreign([ja, fr], 'emby', ['deu', 'fra']).subtitle, track('s4'))
  // None in any of them: Forced only (Emby: a forced track in a language of the viewer's, else none; Plex: the server's).
  assert.deepEqual(foreign([ja, fr, forcedEn]).subtitle, track('s3'))
  assert.deepEqual(foreign([ja, fr]).subtitle, off)
  assert.deepEqual(foreign([ja, fr], 'plex').subtitle, auto)
  // Audio in one of the device's languages: Forced only. The Audio language setting is a taste, not a language understood.
  assert.deepEqual(foreign([ja, full], 'emby', ['eng', 'jpn']).subtitle, off)
  assert.deepEqual(TrackSelection.preferred([ja, full], 'emby', 'jpn', 'foreign', 'eng', ['eng']).subtitle, track('s2'))
  // A language the server doesn't know: Forced only.
  assert.deepEqual(foreign([audio('a3', 'und', 'Unknown'), full]).subtitle, off)
  // What will play decides: Plex's selected track over the default, the banner's pick over both.
  assert.deepEqual(foreign([ja, enServed, full], 'plex').subtitle, auto)
  const picked = foreign([ja, enServed, full], 'plex', ['eng'], 'a1')
  assert.deepEqual([picked.subtitle, picked.audioID], [track('s2'), 'a1'])
  // Emby and Jellyfin: the account's own track, when it isn't the file's default, is asked for by name.
  assert.equal(foreign([ja, enServed, full], 'jellyfin').audioID, 'a2')
  assert.equal(foreign([ja, full], 'jellyfin').audioID, null)
  assert.equal(foreign([ja, enServed, full], 'plex').audioID, null)
  // Also when the Audio language setting finds no track of its own.
  assert.equal(TrackSelection.preferred([ja, enServed, full], 'jellyfin', 'fre', 'foreign', 'eng', ['eng']).audioID, 'a2')
  // On too: the device's next language before any other full track.
  assert.deepEqual(TrackSelection.preferred([en, fr, full], 'emby', null, 'on', 'deu', ['deu', 'eng']).subtitle, track('s2'))
  // Forced only looks through every device language, in order; captions still win over any mode.
  const forcedFr = sub('s5', 'fre', 'French (Forced)', false, true)
  assert.deepEqual(TrackSelection.preferred([en, forcedFr], 'emby', null, 'forced', 'spa', ['deu', 'fra']).subtitle, track('s5'))
  assert.deepEqual(foreign([en, sdh, full], 'emby', ['eng'], null, true).subtitle, track('s1'))
})

test('bibliographic and terminology codes match', () => {
  assert.deepEqual(pick(tracks, 'emby', 'forced', 'fra'), track('2'))
  const ger = [audio('1', 'ger', 'Deutsch'), sub('2', 'ger', 'Deutsch'), sub('3', 'eng', 'English')]
  assert.deepEqual(pick(ger, 'emby', 'on', 'deu'), track('2'))
  assert.equal(TrackSelection.preferred(ger, 'emby', 'deu', 'off', 'eng').audioID, '1')
  assert.ok(MediaTrack.sameLanguage('CHI', 'zho'))
  assert.ok(MediaTrack.sameLanguage('nob', 'nor'))
  assert.ok(MediaTrack.sameLanguage('NNO', 'nor'))
  assert.ok(!MediaTrack.sameLanguage(null, null))
  assert.ok(!MediaTrack.sameLanguage('und', 'und'))
})

test('a forced track without a language never counts', () => {
  assert.deepEqual(pick([tracks[0], sub('2', null, 'Forced', false, true)], 'emby'), off)
})

test('forced only stays with the server on Plex', () => {
  assert.deepEqual(pick(tracks, 'plex'), auto)
  assert.deepEqual(pick(tracks, null), auto)
})

test('on and off', () => {
  assert.deepEqual(pick(tracks, 'emby', 'on'), track('4'))
  assert.deepEqual(pick(tracks, 'plex', 'on'), track('4'))
  assert.deepEqual(pick(tracks, 'emby', 'off'), off)
  assert.deepEqual(pick(tracks.slice(0, 1), 'emby', 'on'), auto)
  assert.equal(TrackSelection.preferred(tracks, 'emby', 'eng', 'off', 'eng').audioID, '1')
})

/** The device's closed captions on: subtitles on whatever the mode, Plex too, with an SDH track first in the subtitle
 *  language (the server's flag, or "SDH" as a word in its title). */
test('captions turn subtitles on, SDH first', () => {
  const sdh = MediaTrack.make({ id: '5', kind: 'subtitle', language: 'eng', title: 'English (SDH SUBRIP)' })
  const flagged = MediaTrack.make({ id: '6', kind: 'subtitle', language: 'eng', title: 'English CC', isHearingImpaired: true })
  const cc = (t: MediaTrack[], server: 'plex' | 'emby', mode: string, captions: boolean) =>
    TrackSelection.preferred(t, server, null, mode, 'eng', [], captions).subtitle
  assert.deepEqual(cc([...tracks, sdh, flagged], 'emby', 'off', true), track('5'))
  assert.deepEqual(cc([...tracks, sdh, flagged], 'plex', 'forced', true), track('5'))
  assert.deepEqual(cc([...tracks, flagged], 'emby', 'off', true), track('6'))
  assert.deepEqual(cc(tracks, 'emby', 'off', true), track('4'))   // no SDH track: the first full one
  assert.deepEqual(cc([...tracks, sdh], 'emby', 'on', false), track('4'))   // without captions, as before
  assert.deepEqual(cc([...tracks, sdh], 'emby', 'off', false), off)
  assert.equal(sdh.isHearingImpaired, true)
  assert.equal(MediaTrack.make({ id: '7', kind: 'subtitle', language: 'eng', title: 'English (SDHC rip)' }).isHearingImpaired, false)
})

/** Audio in the chosen language is a main track, the server's default first, never a commentary or a description. The
 *  device asking for audio descriptions takes a description track first, in the chosen language or else the language
 *  of the program's default track. */
test('audio skips commentary and takes descriptions when asked', () => {
  const a: MediaTrack[] = [
    audio('1', 'eng', 'Commentary with the director'),
    { ...audio('2', 'eng', 'English (AC3 5.1)'), isDefault: true },
    audio('3', 'eng', 'English Descriptive Audio'),
    audio('4', 'spa', 'Spanish'),
    audio('5', 'spa', 'Spanish (DVS)'),
  ]
  const spoken = (t: MediaTrack[], lang: string | null, description = false) =>
    TrackSelection.preferred(t, 'plex', lang, 'off', 'eng', [], false, description).audioID
  assert.equal(spoken(a, 'eng'), '2')
  assert.equal(spoken(a, 'spa'), '4')
  const twoMain = [audio('8', 'eng', 'English (AAC Stereo)'), { ...audio('9', 'eng', 'English (AC3 5.1)'), isDefault: true }]
  assert.equal(spoken(twoMain, 'eng'), '9')   // two main tracks: the server's default, not the first
  assert.equal(spoken(a, null), null)   // no language chosen: the server's default
  assert.equal(spoken([a[0], a[2], a[3]], 'eng'), null)   // only a commentary and a description: the server's default
  assert.equal(spoken(a, 'eng', true), '3')
  assert.equal(spoken(a, 'spa', true), '5')
  assert.equal(spoken(a, null, true), '3')   // the default track's language
  assert.equal(spoken(a.slice(0, 2), 'eng', true), '2')   // none: the main track
  assert.equal(spoken(a, 'ger', true), null)
})
