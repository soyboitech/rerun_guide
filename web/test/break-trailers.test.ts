/// <reference types="node" />
// The films a break tries in turn (AppModel.breakTrailerCandidates): the pick the guide preview names, then up to three
// more. On a film channel they follow it among the channel's films. On a channel without films of its own they come
// from the library, a quarter of it apart, and after a kids' program only from its films for kids, so a pick with no
// trailer no longer leaves the break to the station card. The guide's preview (GuideInfo, which no Swift or Kotlin unit
// test can reach) says Station break when a break has no film to try. The demo lineup at fixed clocks.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { DemoMediaServer } from '../src/core/DemoServer'
import { ChannelBuilder } from '../src/core/GuideGenerator'
import { MediaItem, Slot, StableHash } from '../src/core/Models'
import { AppModel } from '../src/app/AppModel'
import '../src/app/AppModelGuide'
import '../src/app/AppModelWatch'

Object.defineProperty(globalThis, 'window', { configurable: true, value: {} })
Object.defineProperty(globalThis, 'localStorage', { configurable: true, value: { getItem: () => null, setItem() {}, removeItem() {} } })
Object.defineProperty(globalThis, 'document', { configurable: true, value: { createElement: () => ({}), head: { appendChild() {} } } })   // Anim adds its CSS as it loads
const { GuideInfo } = await import('../src/app/GuideScreen')   // after the stubs: Platform reads window as it loads

const items = DemoMediaServer.items
const lineup = ChannelBuilder.channelsOf(items)
const T = new Date(2026, 9, 28, 22, 40).getTime() / 1000
const shows = lineup.find(ch => ch.items.length > 0 && !ch.items.some(it => it.kind === 'movie'))!
const own = lineup.find(ch => !ch.definition.rule.some(c => c.kind === 'holiday') && ch.items.filter(it => it.kind === 'movie').length >= 5)!

function model(library: readonly MediaItem[] = items): AppModel {
  const m = new AppModel()
  m.later = () => {}
  m.library = library
  m.channels = lineup
  return m
}

/** What the tries should be: from the pick's place in `pool`, `step` apart. */
function expected(ch: { id: string }, s: Slot, pool: readonly MediaItem[], step: number): string[] {
  const i = Number(StableHash.fnv1a(`${ch.id}|${Math.floor(s.start)}`) % BigInt(pool.length))
  return [0, 1, 2, 3].map(j => pool[(i + j * step) % pool.length].id)
}

test('a break tries its pick, then three more: a quarter of the library apart on a channel without films', () => {
  const m = model()
  assert.ok(shows != null && own != null)
  for (const ch of [shows, own]) {
    const firsts = new Set<string>()
    for (let k = 0; k < 6; k++) {   // six breaks, three hours apart
      const s = m.slotOnAir(ch, T + k * 3 * 3600)!
      const tries = m.breakTrailerCandidates(ch, s)
      assert.equal(tries[0], m.breakTrailerCandidate(ch, s))   // the preview's film
      if (ch === shows) {   // the demo's programs are not for kids, so every film
        const films = items.filter(it => it.kind === 'movie' && it.id !== s.item.id)
        assert.ok(films.length >= 8)
        assert.deepEqual(tries.map(f => f.id), expected(ch, s, films, Math.floor(films.length / 4)))
      } else {
        assert.deepEqual(tries.map(f => f.id), expected(ch, s, m.breakFilms(ch, s), 1))   // the channel's films after the pick
      }
      assert.ok(tries.every(f => f.kind === 'movie' && f.id !== s.item.id))
      firsts.add(tries[0].id)
    }
    assert.ok(firsts.size > 1)   // a different film from break to break
  }
})

test('a film the pool holds twice is tried once', () => {
  const m = model()
  const s = m.slotOnAir(own, T)!
  const films = m.breakFilms(own, s)
  m.breakFilms = () => films.flatMap(f => [f, f])   // the holiday channel's pool: a film airing twice that day
  const tries = m.breakTrailerCandidates(own, s)
  assert.equal(new Set(tries.map(f => f.id)).size, 4)
  assert.equal(tries.length, 4)
})

test("after a kids' program a break without films trails only films for kids", () => {
  const ep = items.find(it => it.kind === 'episode')!
  const kidsShow = ep.copy({ genres: ['Animation'], contentRating: 'TV-Y7' })

  // Without a film for kids the break keeps to the station card.
  assert.deepEqual(model().breakTrailerCandidates(shows, new Slot(kidsShow, T, T + ep.runtime)), [])

  // Every other film made one for kids, each way in turn: tagged Family or Kids, rated G or TV-Y7, a cartoon rated PG,
  // tagged Family and rated 6 in Germany. Not for kids: a cartoon rated PG in Britain, one unrated, films tagged Family
  // but rated R, PG-13, TV-MA, 15 or 12A in Britain. The episodes are made a kids' show's: no break trails them.
  const ways = [{ genres: ['Comedy', 'Family'], contentRating: 'PG' }, { genres: ['Kids'], contentRating: 'PG' },
    { genres: ['Drama'], contentRating: 'G' }, { genres: ['Animation'], contentRating: 'PG' },
    { genres: ['Drama'], contentRating: 'TV-Y7' }, { genres: ['Family'], contentRating: 'de/6' }]
  let n = 0
  const library = items.map(it => {
    if (it.kind !== 'movie') return it.copy({ genres: ['Children'], contentRating: 'TV-Y' })
    const k = n++
    return k % 2 === 0 ? it.copy(ways[k / 2 % ways.length])
      : k === 1 ? it.copy({ genres: ['Animation'], contentRating: 'gb/PG' })
      : k === 3 ? it.copy({ genres: ['Animation'], contentRating: null })
      : k === 5 ? it.copy({ genres: ['Animation', 'Family'], contentRating: 'R' })
      : k === 7 ? it.copy({ genres: ['Family'], contentRating: 'PG-13' })
      : k === 9 ? it.copy({ genres: ['Drama', 'Family'], contentRating: 'gb/15' })
      : k === 11 ? it.copy({ genres: ['Family'], contentRating: 'TV-MA' })
      : k === 13 ? it.copy({ genres: ['Family'], contentRating: 'gb/12A' })
      : it
  })
  const films = library.filter(it => it.kind === 'movie')
  const kids = films.filter((_, k) => k % 2 === 0)
  assert.equal(kids.length, 10)
  const m = model(library)
  // Each way a program counts as for kids, in any letter case: tagged Children or Kids, or rated TV-Y, TV-Y7 or TV-Y7-FV.
  for (const program of [kidsShow, ep.copy({ genres: ['Children'] }), ep.copy({ genres: ['kids'] }), ep.copy({ contentRating: 'TV-Y' }),
    ep.copy({ contentRating: 'tv-y7-fv' })]) {
    for (let k = 0; k < 6; k++) {   // six breaks, three hours apart
      const s = new Slot(program, T + k * 3 * 3600, T + k * 3 * 3600 + ep.runtime)
      const tries = m.breakTrailerCandidates(shows, s)
      assert.equal(tries[0], m.breakTrailerCandidate(shows, s))
      assert.deepEqual(tries.map(f => f.id), expected(shows, s, kids, 2), `${program.genres} ${program.contentRating}`)   // ten films, two apart
    }
  }

  // A grown-up program draws on every film, the sitcoms the guide's kids' rule takes in too: TV-G, tagged Family, a
  // TV-PG cartoon.
  for (const program of [ep, ep.copy({ contentRating: 'TV-G' }), ep.copy({ genres: ['Comedy', 'Family'], contentRating: 'TV-14' }),
    ep.copy({ genres: ['Animation', 'Comedy'], contentRating: 'TV-PG' })]) {
    const s = new Slot(program, T, T + ep.runtime)
    assert.deepEqual(m.breakTrailerCandidates(shows, s).map(f => f.id), expected(shows, s, films, Math.floor(films.length / 4)))
  }
})

test('the film that just aired never trails itself', () => {
  // Four films: the one on the air leaves the other three, all of them whatever the hash, from the kids' films or not.
  for (const forKids of [true, false]) {
    const four = items.filter(it => it.kind !== 'movie' || ['m1', 'm2', 'm3', 'm4'].indexOf(it.id) >= 0)
      .map(it => forKids && it.kind === 'movie' ? it.copy({ genres: ['Children'], contentRating: 'G' }) : it)
    const aired = four.find(it => it.id === 'm1')!
    const tries = model(four).breakTrailerCandidates(shows, new Slot(aired, T, T + aired.runtime))
    assert.deepEqual(tries.map(f => f.id).sort(), ['m2', 'm3', 'm4'])
  }
})

test("the guide's preview says station break when a break will try no film", () => {
  // A kids' series on a channel without films: the demo has no film for kids; then one, with trailer breaks on and off.
  const kidsCh = shows.copy({ items: shows.items.map(e => e.copy({ genres: ['Children'], contentRating: 'TV-Y' })) })
  const film = items.find(it => it.kind === 'movie')!
  const withFilm = items.map(it => it === film ? it.copy({ genres: ['Family'], contentRating: 'G' }) : it)
  for (const [library, on, trailer] of [[items, true, false], [withFilm, true, true], [withFilm, false, false]] as const) {
    const ch = kidsCh.copy({ definition: kidsCh.definition.copy({ trailerBreaks: on }) })
    const m = model(library)
    m.channels = lineup.map(it => it.id === ch.id ? ch : it)
    let s = m.slotOnAir(ch, T)!
    for (let k = 1; k < 48 && s.end - s.itemEnd < 30; k++) s = m.slotOnAir(ch, T + k * 1800)!
    const gi = new GuideInfo(m, { channelID: ch.id, start: s.start }, { channel: ch, slot: s }, Math.ceil(s.itemEnd) + 5)
    assert.ok(gi.brk)
    assert.equal(gi.trailer?.id ?? null, trailer ? film.id : null)
    assert.equal(gi.pvKicker, trailer ? 'Coming attractions' : 'Station break')
    assert.ok(gi.statusText.startsWith(trailer ? 'Trailers until ' : 'Station break until '), gi.statusText)
    assert.ok(gi.pvSub.startsWith(trailer ? 'Trailer' : `Channel ${ch.number} · `), gi.pvSub)
  }
})

test('the demo names no trailer for a break: it has none, so its player shows the station card', () => {
  const m = model()
  m.server = new DemoMediaServer()
  for (const ch of [shows, own]) {
    let s = m.slotOnAir(ch, T)!
    for (let k = 1; k < 48 && s.end - s.itemEnd < 30; k++) s = m.slotOnAir(ch, T + k * 1800)!
    assert.deepEqual(m.breakTrailerCandidates(ch, s), [])
    const gi = new GuideInfo(m, { channelID: ch.id, start: s.start }, { channel: ch, slot: s }, Math.ceil(s.itemEnd) + 5)
    assert.ok(gi.brk)
    assert.equal(gi.pvKicker, 'Station break')
    assert.ok(gi.statusText.startsWith('Station break until '), gi.statusText)
  }
})
