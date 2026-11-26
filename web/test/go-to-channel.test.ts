/// <reference types="node" />
// A channel named outside the number keys (Swift AppModel, which no Swift or Kotlin unit test can reach): Options › Go to
// channel hands its digits to the number box, Play/Pause on Channels watches the selected channel, and a held Up / Down
// pages the Channels list and nothing but it and the guide. The demo lineup at a fixed clock (npm test pins Los Angeles time).
import assert from 'node:assert/strict'
import { after, test } from 'node:test'
import { DemoMediaServer } from '../src/core/DemoServer'
import { ChannelBuilder } from '../src/core/GuideGenerator'
import { AppModel } from '../src/app/AppModel'
import '../src/app/AppModelGuide'
import '../src/app/AppModelOverlays'
import '../src/app/AppModelWatch'

Object.defineProperty(globalThis, 'window', { configurable: true, value: {} })
Object.defineProperty(globalThis, 'localStorage', { configurable: true, value: { getItem: () => null, setItem() {}, removeItem() {} } })
await import('../src/app/AppModelSettings')   // after the stubs: Platform reads window as it loads
await import('../src/app/Accessibility')

const realNow = Date.now
const t = new Date(2026, 9, 28, 22, 40).getTime() / 1000
Date.now = () => t * 1000
after(() => { Date.now = realNow })
const lineup = ChannelBuilder.channelsOf(DemoMediaServer.items)
const rows = AppModel.OptionRow.entries

/** The drifting guide with Options open on Go to channel and its field up, as Select on that row leaves it. */
function goTo(): AppModel {
  const m = new AppModel()
  m.later = () => {}
  m.channels = lineup
  m.screen = 'guide'
  m.openOptions()
  m.focusIndex = rows.indexOf('goTo'); m.press('select')
  return m
}

const watching = (m: AppModel, id: string) => {
  assert.equal(m.screen, 'watch'); assert.equal(m.playback!.channelID, id); assert.equal(m.playback!.mode, 'live')
  assert.equal(m.bannerVisible, m.watchInfo()?.isBreak !== true)   // a channel was named: its banner, unless a break's card
}

test('Go to channel: the row after Search, opening a numeric field over Options, and its spoken label', () => {
  assert.equal(rows.indexOf('goTo'), rows.indexOf('search') + 1)
  assert.equal(rows.indexOf('favorites'), 4)   // Down three times from Guide, as favorites.test.ts and the Samsung notes do
  const m = goTo()
  assert.equal(m.editingField, 'goto'); assert.equal(m.overlay?.kind, 'options')
  assert.equal(m.accessibilityDescription, 'Options. Go to channel, type a channel number')
})

test('its digits tune as the number keys do; none leave Options open', () => {
  const ch = lineup[3]
  const m = goTo()
  m.goToChannel(` ${ch.number}.`)   // digits only
  assert.equal(m.editingField, null); assert.equal(m.overlay, null); assert.equal(m.channelEntry, null)
  watching(m, ch.id)

  for (const typed of ['', 'abc']) {
    const e = goTo()
    e.goToChannel(typed)
    assert.equal(e.editingField, null); assert.equal(e.overlay?.kind, 'options'); assert.equal(e.screen, 'guide'); assert.equal(e.channelEntry, null)
  }
})

test('a number with no channel, or a hidden one, says so in the number box with Options closed', () => {
  let free = 1
  while (lineup.some(c => c.number === free)) free++
  const hidden = lineup[5]
  for (const [typed, digits] of [[String(free), String(free)], [`${hidden.number}`, `${hidden.number}`], ['1234', '123']]) {
    const m = goTo()
    m.setHidden(hidden.id, true)
    m.goToChannel(typed)
    assert.equal(m.editingField, null); assert.equal(m.overlay, null); assert.equal(m.screen, 'guide')
    assert.deepEqual(m.channelEntry, { digits, missing: true }, typed)
  }
})

test('Play/Pause on Channels watches the selected channel from the list or the editor, a hidden one too; not New channel', () => {
  for (const column of [0, 1]) {
    for (const ch of [lineup[2], lineup[6]]) {
      const m = goTo(); m.editingField = null
      m.setHidden(lineup[6].id, true)
      m.go('channels'); m.channelSelection = ch.id; m.channelColumn = column; m.channelFieldIndex = 3
      assert.ok(m.accessibilityDescription.endsWith('. Play Pause watches it'))
      m.press('play')
      watching(m, ch.id)
      if (m.bannerVisible) m.press('back')   // Back hides the banner first
      m.press('back')
      assert.equal(m.screen, 'guide'); assert.equal(m.overlay, null)
    }
  }
  const m = goTo(); m.editingField = null
  m.go('channels')   // on New channel
  m.press('play')
  assert.equal(m.screen, 'channels'); assert.equal(m.playback, null); assert.equal(m.overlay, null)
  assert.ok(!m.accessibilityDescription.includes('Play Pause'))
})

test('Options › Channels opens on the list, even after Play left from the editor', () => {
  const ch = lineup[2]
  const m = goTo(); m.editingField = null
  m.go('channels'); m.channelSelection = ch.id
  m.press('right'); assert.equal(m.channelColumn, 1)   // the editor's fields
  m.press('play')
  watching(m, ch.id)
  if (m.bannerVisible) m.press('back')
  m.press('back'); m.press('left')   // the guide, drifting: Left opens Options
  m.focusIndex = rows.indexOf('channels'); m.press('select')
  assert.equal(m.screen, 'channels'); assert.equal(m.channelColumn, 0)
  m.press('down')
  assert.deepEqual([m.channelSelection, m.channelFieldIndex], [lineup[3].id, 0])   // Down moves the list, not a field
})

test('a held Up / Down pages the Channels list 7 rows, clamped, and nothing but it and the guide', () => {
  const m = goTo(); m.editingField = null
  m.go('channels')   // New channel, row 0
  m.page('down'); assert.equal(m.channelIndex, 7)
  m.page('down'); assert.equal(m.channelIndex, 14)
  for (let i = 0; i < 4; i++) m.page('down')
  assert.equal(m.channelIndex, lineup.length)   // the last channel, no wrap
  m.page('up'); assert.equal(m.channelIndex, lineup.length - 7)
  m.channelSelection = lineup[2].id; m.page('up')
  assert.equal(m.channelSelection, null)   // stops at New channel
  m.channelSelection = lineup[0].id; m.channelColumn = 1; m.channelFieldIndex = 2
  m.page('down')
  assert.deepEqual([m.channelSelection, m.channelFieldIndex], [lineup[0].id, 2])   // never the editor's fields

  m.tune(lineup[0].id, 'live'); m.page('down')
  assert.equal(m.playback!.channelID, lineup[0].id)   // the player's Up / Down change channels: no page
  m.go('settings'); m.focusIndex = 2; m.page('down')
  assert.equal(m.focusIndex, 2)
  m.go('guide'); m.openOptions(); m.page('down')
  assert.equal(m.focusIndex, 1)
})
