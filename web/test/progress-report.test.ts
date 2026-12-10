/// <reference types="node" />
// ProgressReportTests (Swift and Kotlin): what each server's own apps send while a program plays, as a node:http stand-in
// on 127.0.0.1 receives it. Then the rule (`reportTick` and `endReport`, AppModel+Watch in Swift, which no Swift or
// Kotlin unit test can reach) and the player's load, which ends a report before it asks for the next stream. The demo
// lineup at a fixed clock, as in mark-watched.test.ts.
import assert from 'node:assert/strict'
import http from 'node:http'
import { AddressInfo } from 'node:net'
import { after, test } from 'node:test'
import { DemoMediaServer } from '../src/core/DemoServer'
import { ChannelBuilder } from '../src/core/GuideGenerator'
import { JellyfinClient } from '../src/core/JellyfinClient'
import type { PlaybackReport } from '../src/core/MediaServer'
import { MediaItem, PlaybackSource, ServerKind, TrackSelection } from '../src/core/Models'
import { PlexClient } from '../src/core/PlexClient'
import { AppModel } from '../src/app/AppModel'
import '../src/app/AppModelWatch'

if (!('navigator' in globalThis)) Object.defineProperty(globalThis, 'navigator', { configurable: true, value: { language: 'en-US' } })   // the subtitle on (Node 20 has none)
Object.defineProperty(globalThis, 'window', { configurable: true, value: {} })
Object.defineProperty(globalThis, 'localStorage', { configurable: true, value: { getItem: () => null, setItem() {}, removeItem() {} } })
Object.defineProperty(globalThis, 'document', { configurable: true, value: { createElement: () => ({}), head: { appendChild() {} } } })   // Anim adds its CSS as it loads
const { load, loadKey } = await import('../src/app/WatchScreen')   // after the stubs: Platform reads window as it loads

const film = new MediaItem({ id: 'm9', kind: 'movie', title: 'Film', runtime: 6000 })
/** PlaybackInfo as a server that transcodes answers it: one source, a play session, the account's two default streams. */
const playbackInfo = JSON.stringify({ PlaySessionId: 'ps1', MediaSources: [{ Id: 'src9', SupportsDirectPlay: false,
  TranscodingUrl: '/videos/m9/master.m3u8?a=1', DefaultAudioStreamIndex: 2, DefaultSubtitleStreamIndex: 4 }] })

interface Seen { readonly method: string; readonly url: string; readonly headers: http.IncomingHttpHeaders; readonly body: string }
/** The requests a stand-in received, with their bodies, while `block` ran against its address. */
async function received(block: (base: string) => Promise<void>): Promise<Seen[]> {
  const got: Seen[] = []
  const s = http.createServer((req, res) => {
    let body = ''
    req.on('data', c => { body += c })
    req.on('end', () => {
      got.push({ method: req.method!, url: req.url!, headers: req.headers, body })
      res.end(req.url!.indexOf('/PlaybackInfo') >= 0 ? playbackInfo : '{}')
    })
  })
  await new Promise<void>(resolve => s.listen(0, '127.0.0.1', resolve))
  try {
    await block(`http://127.0.0.1:${(s.address() as AddressInfo).port}`)
  } finally {
    s.close(); s.closeAllConnections()
  }
  return got
}

test('Plex: the timeline, under the stream’s own session', async () => {
  for (const [event, state] of [['start', 'playing'], ['playing', 'playing'], ['paused', 'paused'], ['stop', 'stopped']] as const) {
    const got = await received(base => new PlexClient(base, 'tok', 'dev').report(event, film, 61.5, 'watch'))
    assert.equal(got.length, 1, event)
    assert.equal(got[0].method, 'GET', event)
    const u = new URL(got[0].url, 'http://x')
    assert.equal(u.pathname, '/:/timeline', event)
    assert.deepEqual([...u.searchParams], [['ratingKey', 'm9'], ['key', '/library/metadata/m9'], ['identifier', 'com.plexapp.plugins.library'],
      ['state', state], ['time', '61500'], ['duration', '6000000']], event)
    assert.equal(got[0].headers['x-plex-session-identifier'], 'dev-watch', event)
    assert.equal(got[0].headers['x-plex-token'], 'tok', event)
  }
})

test('Jellyfin and Emby: the reports name the stream, its play session only while it runs, and the subtitle on', async () => {
  for (const kind of ['jellyfin', 'emby'] as const) {
    const got = await received(async base => {
      const jf = new JellyfinClient(base, 'tok', 'u1', 'dev', kind)
      await jf.playbackSource(film, 0, 'watch')
      await jf.report('start', film, 61.5, 'watch')
      await jf.report('playing', film, 71.5, 'watch', '5')   // a text subtitle the app draws: its stream was asked for -1
      await jf.report('stop', film, 75, 'watch')   // its play session still held (a skip to live plays on): named, it would end the stream
      await jf.stopPlayback('watch')   // a reload or Home: the reports go on without the play session
      await jf.report('paused', film, 75, 'watch')
    })
    const reports = got.filter(r => r.url.startsWith('/Sessions/Playing'))
    assert.deepEqual(reports.map(r => `${r.method} ${r.url}`),
      ['POST /Sessions/Playing', 'POST /Sessions/Playing/Progress', 'POST /Sessions/Playing/Stopped', 'POST /Sessions/Playing/Progress'], kind)
    const [start, playing, stop, paused] = reports.map(r => JSON.parse(r.body))
    for (const o of [start, playing, stop, paused]) assert.deepEqual([o.ItemId, o.MediaSourceId], ['m9', 'src9'], kind)
    assert.deepEqual([start, stop].map(o => o.PositionTicks), [615_000_000, 750_000_000], kind)
    assert.deepEqual([start, playing, stop, paused].map(o => o.PlaySessionId), ['ps1', 'ps1', undefined, undefined], kind)
    assert.deepEqual([start, playing, stop, paused].map(o => [o.AudioStreamIndex, o.SubtitleStreamIndex]),
      [[2, -1], [2, 5], [undefined, undefined], [2, -1]], kind)
    assert.deepEqual([start, playing, stop, paused].map(o => [o.IsPaused, o.EventName]),
      [[undefined, undefined], [false, 'TimeUpdate'], [undefined, undefined], [true, 'Pause']], kind)
  }
})

test('an audio pick is the stream’s own in its reports', async () => {
  const got = await received(async base => {
    const jf = new JellyfinClient(base, 'tok', 'u1', 'dev', 'jellyfin')
    await jf.playbackSource(film, 0, 'watch', new TrackSelection('3'))
    await jf.report('start', film, 61.5, 'watch')
  })
  assert.equal(JSON.parse(got.find(r => r.url === '/Sessions/Playing')!.body).AudioStreamIndex, 3)
})

test('the demo asks nothing', async () => {
  const real = globalThis.fetch
  let n = 0
  globalThis.fetch = (input, init) => { n++; return real(input, init) }
  try { await new DemoMediaServer().report('start', film, 61.5, 'watch') } finally { globalThis.fetch = real }
  assert.equal(n, 0)
})

// MARK: - The rule

const realNow = Date.now
after(() => { Date.now = realNow })
/** tune, skip and togglePause read the clock (epoch seconds); watchTick is handed it. */
const setClock = (at: number) => { Date.now = () => at * 1000 }
const loadedAt = DemoMediaServer.items.find(i => i.id === 'm1')!.addedAt! + 6 * 86_400 + 1   // as in mark-watched.test.ts
const lineup = ChannelBuilder.channelsFrom(ChannelBuilder.automaticChannels(DemoMediaServer.items, 4, 24, 12, loadedAt), DemoMediaServer.items, loadedAt)
const T = new Date(2026, 9, 28, 22, 40).getTime() / 1000

/** A Plex server as far as the model can tell, that logs what it gets in order: each report as it lands (after
 *  `delay(event)` ms), with its place in whole seconds, the marks, and the player's requests. */
class Spy extends DemoMediaServer {
  constructor(readonly kind: ServerKind = 'plex') { super() }
  readonly log: string[] = []
  delay: (event: PlaybackReport) => number = () => 0
  async report(event: PlaybackReport, item: MediaItem, position: number): Promise<void> {
    const ms = this.delay(event)
    if (ms > 0) await new Promise(resolve => setTimeout(resolve, ms))
    this.log.push(`${event} ${item.id} ${Math.round(position)}`)
  }
  async markWatched(item: MediaItem): Promise<void> { this.log.push(`mark ${item.id}`) }
  async tracks(item: MediaItem): Promise<[]> { this.log.push(`tracks ${item.id}`); return [] }
  async playbackSource(item: MediaItem): Promise<PlaybackSource> { this.log.push(`stream ${item.id}`); return { url: 'about:blank', startsAtOffset: false } }
}

/** A model on the demo lineup with a spy for its server, and `s`, on air at T on a channel that isn't 99, started over a
 *  minute into it (at `t`): `at(p)` is when it is `p` seconds in, `five` its 5 %. */
function setup(kind: ServerKind = 'plex') {
  const m = new AppModel()
  m.later = () => {}   // no banner, toast or seek timers
  m.channels = lineup
  const spy = new Spy(kind)
  m.server = spy
  const ch = lineup.find(c => !c.isScrambled)!
  const s = m.slotOnAir(ch, T)!
  const t = s.start + 60
  setClock(t); m.tune(ch.id, 'start', s.start)
  const at = (p: number) => t + p
  const tick = (from: number, to: number) => { for (let p = from; p <= to; p++) m.watchTick(at(p)) }
  return { m, spy, ch, s, id: s.item.id, r: s.item.runtime, at, tick, five: Math.max(30, Math.ceil(0.05 * s.item.runtime)) }
}

test('nothing before 5 % of the program, then the start and a progress every 10 s while it plays', async () => {
  const { m, spy, id, tick, five } = setup()
  tick(0, five - 1); await m.reportTail
  assert.deepEqual(spy.log, [])
  tick(five, five + 20); await m.reportTail
  assert.deepEqual(spy.log, [`start ${id} ${five}`, `playing ${id} ${five + 10}`, `playing ${id} ${five + 20}`])
})

test('a pause and a play are reported at once, and nothing while paused', async () => {
  const { m, spy, id, at, tick, five } = setup()
  tick(five, five + 3)
  setClock(at(five + 3)); m.togglePause()
  tick(five + 3, five + 60)
  setClock(at(five + 60)); m.togglePause()
  m.watchTick(at(five + 60)); await m.reportTail
  assert.deepEqual(spy.log, [`start ${id} ${five}`, `paused ${id} ${five + 3}`, `playing ${id} ${five + 3}`])
})

test('Back to live on the same program ends the report, at the last place before it', async () => {
  const { m, spy, ch, s, id, at, five } = setup()
  spy.delay = e => e === 'start' ? 30 : 0   // a slow start: the stop still lands after it (the chain)
  m.watchTick(at(five))
  setClock(at(five + 1)); m.tune(ch.id, 'live', null, true)
  assert.equal(m.watchInfo()!.slot.id, s.id)
  m.watchTick(at(five + 2)); await m.reportTail
  assert.deepEqual(spy.log, [`start ${id} ${five}`, `stop ${id} ${five}`])
})

test('the 90 % mark ends nothing; left after it, the stop carries the whole length, which Plex counts by itself', async () => {
  for (const kind of ['plex', 'jellyfin'] as const) {
    const { m, spy, ch, id, r, at, five } = setup(kind)
    const ninety = Math.ceil(0.9 * r)
    m.watchTick(at(five)); await m.reportTail
    m.watchTick(at(ninety)); m.watchTick(at(ninety + 1)); await m.reportTail
    const mark = kind === 'plex' ? [] : [`mark ${id}`]   // Plex: the stop past 90 % counts the viewing, a mark would be a second
    assert.deepEqual(spy.log, [`start ${id} ${five}`, ...mark, `playing ${id} ${ninety}`], kind)
    setClock(at(ninety + 5)); m.tune(ch.id, 'live', null, true)
    m.watchTick(at(ninety + 6)); await m.reportTail
    assert.deepEqual(spy.log.slice(2 + mark.length), [`stop ${id} ${Math.round(r)}`], kind)
  }
})

test('Plex with no report on at 90 % (no server until then): the app marks it', async () => {
  const { m, spy, id, r, at, five } = setup()
  const server = m.server
  m.server = null
  m.watchTick(at(five)); m.watchTick(at(Math.ceil(0.5 * r)))
  m.server = server
  m.watchTick(at(Math.ceil(0.9 * r))); m.watchTick(at(Math.ceil(0.9 * r) + 20)); await m.reportTail
  assert.deepEqual(spy.log, [`mark ${id}`])   // and no report: it starts only from the beginning, which the mark ends
})

test('marked, then started over: its stop carries the whole length, and the new viewing has its own report, left at 40 %', async () => {
  const { m, spy, ch, s, id, r, at, five } = setup()   // Plex: no mark of the app's, so that first stop is the count
  const ninety = Math.ceil(0.9 * r), forty = Math.ceil(0.4 * r)
  m.watchTick(at(five)); m.watchTick(at(ninety))
  const again = at(ninety + 2)
  setClock(again); m.tune(ch.id, 'start', s.start)
  for (const p of [0, five, forty]) m.watchTick(again + p)
  setClock(again + forty); m.tune(ch.id, 'live', null, true)   // the clock is past its end by now: live is the next program
  m.watchTick(again + forty + 1); await m.reportTail
  assert.deepEqual(spy.log.filter(e => !e.startsWith('playing')),
    [`start ${id} ${five}`, `stop ${id} ${Math.round(r)}`, `start ${id} ${five}`, `stop ${id} ${forty}`])
})

test('a skip that catches up with live as the 90 % mark fires: the stop carries the whole length', async () => {
  const { m, spy, id, r, at, five } = setup()   // a minute behind the clock: six skips catch up
  const p = Math.ceil(0.9 * r) - 20
  m.watchTick(at(five)); m.watchTick(at(p))
  setClock(at(p)); for (let i = 0; i < 10 && m.playback!.mode === 'start'; i++) m.skip(10)
  m.watchTick(at(p + 1)); await m.reportTail   // live, 40 s past the mark: it fires, and the report ends, in this tick
  assert.deepEqual(spy.log, [`start ${id} ${five}`, `playing ${id} ${p}`, `stop ${id} ${Math.round(r)}`])
})

test('caught up with live, then a pause or a skip back: no second start for the same viewing', async () => {
  const { m, spy, id, at, tick, five } = setup('jellyfin')   // where a start counts a play
  m.watchTick(at(five))
  setClock(at(five)); for (let i = 0; i < 10 && m.playback!.mode === 'start'; i++) m.skip(10)
  m.watchTick(at(five + 1))
  setClock(at(five + 2)); m.togglePause(); tick(five + 2, five + 20)
  setClock(at(five + 20)); m.togglePause(); tick(five + 20, five + 40)
  setClock(at(five + 40)); m.skip(-10); tick(five + 40, five + 60); await m.reportTail
  assert.deepEqual(spy.log, [`start ${id} ${five}`, `stop ${id} ${five}`])
})

test('paused before 5 % and skipped past it: the start waits for Play', async () => {
  const { m, spy, id, at, tick, five } = setup()
  setClock(at(five - 5)); m.togglePause()
  m.skip(10); tick(five - 5, five + 20); await m.reportTail
  assert.deepEqual(spy.log, [])
  setClock(at(five + 20)); m.togglePause()
  m.watchTick(at(five + 20)); await m.reportTail
  assert.deepEqual(spy.log, [`start ${id} ${five + 5}`])
})

test('a skip ahead to the live edge ends the report', async () => {
  const { m, spy, id, at, five } = setup()
  m.watchTick(at(five))
  setClock(at(five)); for (let i = 0; i < 10 && m.playback!.mode === 'start'; i++) m.skip(10)   // a minute behind: six presses
  m.watchTick(at(five + 1)); await m.reportTail
  assert.deepEqual(spy.log, [`start ${id} ${five}`, `stop ${id} ${five}`])
})

test('Home: one paused report and none while away; on the way back the reports go on', async () => {
  const { m, spy, id, at, tick, five } = setup()
  tick(five, five + 5); await m.reportTail
  spy.delay = () => 30
  setClock(at(five + 5)); await m.enteredBackground()
  assert.deepEqual(spy.log, [`start ${id} ${five}`, `paused ${id} ${five + 5}`])   // landed by then: a TV may stop the app next
  for (let p = 0; p < 60; p++) m.watchTick(at(five + 6) + p)   // a ticker that runs while hidden
  await m.reportTail
  assert.deepEqual(spy.log, [`start ${id} ${five}`, `paused ${id} ${five + 5}`])
  m.playback = { ...m.playback!, paused: false }   // control: away, even playing, it reports nothing
  m.watchTick(at(five + 70)); await m.reportTail
  assert.equal(spy.log.length, 2)
  m.playback = { ...m.playback!, paused: true }
  const back = at(five + 300)
  setClock(back); m.returnedToForeground()
  m.watchTick(back); m.watchTick(back + 10); await m.reportTail
  assert.deepEqual(spy.log.slice(2), [`playing ${id} ${five + 5}`, `playing ${id} ${five + 15}`])
})

test('Home past the 90 % mark: the stop, at its whole length, and nothing on the way back', async () => {
  const { m, spy, id, r, at, five } = setup()
  const ninety = Math.ceil(0.9 * r)
  m.watchTick(at(five)); m.watchTick(at(ninety)); await m.reportTail
  setClock(at(ninety + 3)); await m.enteredBackground()
  setClock(at(ninety + 300)); m.returnedToForeground()
  m.watchTick(at(ninety + 300)); m.watchTick(at(ninety + 310)); await m.reportTail
  assert.deepEqual(spy.log, [`start ${id} ${five}`, `playing ${id} ${ninety}`, `stop ${id} ${Math.round(r)}`])
})

test('no tick since 30 %: the stop says where the program got to, its whole length in its break or caught up', async () => {
  for (const late of ['its break', 'the next program'] as const) {
    const { m, spy, s, id, r, at, five } = setup()
    const third = Math.ceil(0.3 * r)
    m.watchTick(at(five)); m.watchTick(at(third))
    const t = late === 'its break' ? at(r + 2) : s.end + 60
    setClock(t)
    assert.equal(m.watchInfo()!.isBreak, late === 'its break', late)
    m.watchTick(t); await m.reportTail
    assert.deepEqual(spy.log, [`start ${id} ${five}`, `playing ${id} ${third}`, `stop ${id} ${Math.round(r)}`], late)
  }
})

test('the player gone while its viewing goes on (Android: the activity made again): the stop, then a report of its own', async () => {
  const { m, spy, id, at, tick, five } = setup()
  tick(five, five + 5)
  setClock(at(five + 5)); m.endReport(true)
  m.watchTick(at(five + 6)); await m.reportTail
  assert.deepEqual(spy.log, [`start ${id} ${five}`, `stop ${id} ${five + 5}`, `start ${id} ${five + 6}`])
})

// MARK: - The player's load

const job = () => ({ active: true })
const box = () => ({ value: null, n: 0 })

test('the program’s end: one stop, from the load of its break', async () => {
  // Watch now on the next program: ahead of the clock, so its break isn't live too, and only being a break ends it.
  const { m, spy, ch, s } = setup()
  const next = m.slotOnAir(ch, s.end)!, t0 = s.start + 120
  setClock(t0); m.tune(ch.id, 'start', next.start)
  const id = next.item.id, r = next.item.runtime, five = Math.max(30, Math.ceil(0.05 * r))
  m.watchTick(t0 + five); await m.reportTail
  m.watchTick(t0 + Math.ceil(0.95 * r))
  setClock(t0 + r + 2)
  const info = m.watchInfo()!
  assert.ok(info.isBreak && !info.live)
  await load(m, box(), loadKey(m, info), false, job())   // no tick since: the load ends it
  assert.deepEqual(spy.log.filter(e => !e.startsWith('playing')), [`start ${id} ${five}`, `stop ${id} ${Math.round(r)}`])
})

test('a change of channel: the stop lands before the next program is asked for; a load cancelled meanwhile asks nothing', async () => {
  for (const cancel of [false, true]) {
    const { m, spy, ch, id, at, five } = setup()
    m.watchTick(at(five))
    await m.reportTail
    spy.delay = () => 30
    const on = (c: typeof ch) => { const sl = m.slotOnAir(c, at(five + 1))!; return at(five + 1) - sl.start < sl.item.runtime }
    const other = lineup.find(c => !c.isScrambled && c.id !== ch.id && on(c))!
    setClock(at(five + 1)); m.tune(other.id, 'live', null, true)
    const next = m.watchInfo()!
    assert.equal(next.isBreak, false)   // a program, so the load asks for its tracks and stream
    const j = job(), loading = load(m, box(), loadKey(m, next), false, j)
    if (cancel) j.active = false   // the next key change, while the stop is on its way
    await loading
    const asked = cancel ? [] : [`tracks ${next.slot.item.id}`, `stream ${next.slot.item.id}`]
    assert.deepEqual(spy.log, [`start ${id} ${five}`, `stop ${id} ${five}`, ...asked], `cancel ${cancel}`)
  }
})
