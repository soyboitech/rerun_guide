/// <reference types="node" />
// The break trailer on screen in the player's spoken line (Accessibility, which no Swift or Kotlin unit test can reach):
// after the sleep timer and before the break's own hints, its year when known, and gone with a channel change at once.
// The demo lineup at a fixed clock (npm test pins Los Angeles time), as in go-to-channel.
import assert from 'node:assert/strict'
import { after, test } from 'node:test'
import { DemoMediaServer } from '../src/core/DemoServer'
import { ChannelBuilder } from '../src/core/GuideGenerator'
import { MediaItem } from '../src/core/Models'
import { AppModel } from '../src/app/AppModel'
import '../src/app/AppModelGuide'
import '../src/app/AppModelWatch'

Object.defineProperty(globalThis, 'window', { configurable: true, value: {} })
Object.defineProperty(globalThis, 'localStorage', { configurable: true, value: { getItem: () => null, setItem() {}, removeItem() {} } })
if (!('navigator' in globalThis)) Object.defineProperty(globalThis, 'navigator', { configurable: true, value: { language: 'en-US' } })   // the banner's track lists read it (Node 20 has none)
const { Platform } = await import('../src/app/Platform')   // after the stubs: Platform reads window as it loads
await import('../src/app/Accessibility')

const realNow = Date.now
const T = new Date(2026, 9, 28, 22, 40).getTime() / 1000
Date.now = () => T * 1000
after(() => { Date.now = realNow })
const lineup = ChannelBuilder.channelsOf(DemoMediaServer.items)

test('a break names the trailer on screen, with its year when known; a tune clears it', () => {
  const m = new AppModel()
  m.later = () => {}
  m.channels = lineup
  const { ch, s } = lineup.map(ch => ({ ch, s: m.slotOnAir(ch, T)! })).find(({ s }) => s.end - s.itemEnd >= 30)!
  const at = Math.ceil(s.itemEnd) + 5
  Date.now = () => at * 1000
  m.tune(ch.id, 'live'); m.setSleep(30)
  const next = m.watchInfo()?.next
  assert.ok(m.watchInfo()?.isBreak === true && next != null)
  const hints = `. ${Platform.select} watches ${next.item.displayTitle} now`
  assert.ok(m.accessibilityDescription.includes(`, Sleep timer, 30 minutes left${hints}`))   // none on screen: none named
  const film = new MediaItem({ id: 'trailer', kind: 'movie', title: 'Die Hard', year: 1988, runtime: 132 * 60 })
  m.trailerOnAir = film
  assert.ok(m.accessibilityDescription.includes(`, Sleep timer, 30 minutes left. Trailer for Die Hard, 1988${hints}`))
  m.trailerOnAir = film.copy({ year: null })
  assert.ok(m.accessibilityDescription.includes(`left. Trailer for Die Hard${hints}`))
  m.tune(ch.id, 'live')
  assert.equal(m.trailerOnAir, null)
  Date.now = () => (s.start + 60) * 1000   // the program itself: no trailer named, even one left set
  m.tune(ch.id, 'live'); m.trailerOnAir = film
  assert.ok(m.watchInfo()?.isBreak === false && !m.accessibilityDescription.includes('Trailer for'))
})
