/// <reference types="node" />
// The held guide's Left / Right paging, and the guide parked with its window paged ahead (Swift AppModel+Guide and
// AppModel.guidePark, which no Swift or Kotlin unit test can reach: their models need the app). The demo lineup at a
// fixed clock (npm test pins Los Angeles time).
import assert from 'node:assert/strict'
import { after, test } from 'node:test'
import { DemoMediaServer } from '../src/core/DemoServer'
import { ChannelBuilder } from '../src/core/GuideGenerator'
import { AppModel, ProgramKey } from '../src/app/AppModel'
import '../src/app/AppModelGuide'
import '../src/app/AppModelWatch'

const realNow = Date.now
const t = new Date(2026, 9, 28, 22, 40).getTime() / 1000   // 10:40 PM: window 0 is 10:30 PM to 12:00 AM
Date.now = () => t * 1000
after(() => { Date.now = realNow })
const lineup = ChannelBuilder.channelsOf(DemoMediaServer.items)

/** The guide held on channel `i`'s program on now, at window 0, as a tap on its cell leaves it. */
function held(i: number): AppModel {
  const m = new AppModel()
  m.later = () => {}   // no idle or attract timers
  m.channels = lineup
  m.screen = 'guide'
  const ch = m.visibleChannels[i]
  m.remoteHeld = true; m.guideScroll.row = i; m.guideScroll.focusTime = t
  m.focused = m.cellAt(ch, t, m.windowStart(t, 0))
  return m
}

const span = (m: AppModel) => m.program(m.focused!)!.slot

test('Left pages back to where the program starts: back on the program on now, the window is the live one again', () => {
  let paged = 0
  for (let i = 0; i < lineup.length; i++) {
    const m = held(i), start = m.focused!
    let moves = 0
    for (let r = 0; r < 8; r++) {
      const was = m.focused
      m.press('right')
      if (!ProgramKey.eq(was, m.focused)) moves++
      // Right shows the start of the program it focuses
      assert.ok(span(m).start < m.windowStart(t) + AppModel.windowSpan, `${lineup[i].name}: start in view`)
    }
    if (m.windowOffset === 0) continue
    paged++
    for (let l = 0; l < moves; l++) m.press('left')
    assert.equal(m.overlay, null, `${lineup[i].name}: Left opened Options`)
    assert.ok(ProgramKey.eq(m.focused, start), `${lineup[i].name}: back on the program on now`)
    assert.equal(m.windowOffset, 0, `${lineup[i].name}: back in the live window`)
  }
  assert.ok(paged > 0)
})

test('leaving a guide paged ahead brings its focus into the first window, as letting go does', () => {
  let far = 0
  for (const leave of [(m: AppModel) => m.go('settings'), (m: AppModel) => m.guideRelease()]) {
    for (let i = 0; i < lineup.length; i++) {
      const m = held(i)
      for (let r = 0; r < 8 && span(m).start < m.windowStart(t, 0) + AppModel.windowSpan; r++) m.press('right')
      if (span(m).start < m.windowStart(t, 0) + AppModel.windowSpan) continue
      far++
      leave(m)
      const ws0 = m.windowStart(t, 0), s = span(m)
      assert.equal(m.remoteHeld, false)
      assert.equal(m.windowOffset, 0)
      assert.ok(s.start < ws0 + AppModel.windowSpan && s.end > ws0, `${lineup[i].name}: focus in the first window`)
      assert.ok(ProgramKey.eq(m.guideKey(t), m.cellAt(lineup[i], t, ws0)), `${lineup[i].name}: what's on now on that channel`)
    }
  }
  assert.ok(far > 0)
})

test('Up onto the program on now in a window paged ahead: Left brings back the live window, the next Left opens Options', () => {
  const m = held(lineup.findIndex(c => c.number === 18))
  for (const c of ['right', 'up', 'left', 'up'] as const) m.press(c)   // ends on Len Okonkwo's 8 PM film, window at 11:00 PM
  assert.ok(m.windowOffset > 0 && span(m).start <= m.windowStart(t, 0), 'on now, paged ahead')
  m.press('left')
  const first = { overlay: m.overlay, offset: m.windowOffset }
  m.press('left')
  assert.deepEqual(first, { overlay: null, offset: 0 }, 'the first Left brings back the live window')
  assert.equal(m.overlay?.kind, 'options')
})

test('Right pages up to 24 hours ahead and no further', () => {
  let reached = 0
  for (let i = 0; i < lineup.length; i++) {
    const m = held(i)
    for (let r = 0; r < 100; r++) m.press('right')
    assert.ok(m.windowOffset <= AppModel.maxWindowOffset)
    assert.ok(span(m).start < m.windowStart(t, 0) + 24 * 3600, `${lineup[i].name}: starts within 24 hours`)
    if (m.windowOffset > 21) reached++   // past the old 12-hour reach
  }
  assert.ok(reached > 0)
})

test('the attract countdown starts when the lineup lands under the guide\'s loader', () => {
  const m = new AppModel(), timers: string[] = []
  m.later = (name: string) => { timers.push(name) }
  m.screen = 'guide'
  m.guideAppeared()   // the loader: no channels yet
  assert.equal(timers.indexOf('attract'), -1)
  m.channels = lineup; m.holdForLaunch()   // as rebuildChannelsAsync does
  assert.notEqual(timers.indexOf('attract'), -1)
})

// MARK: A held Up / Down (page, RemoteCapture's onHeld)

/** Midnight Movie: pitch 108 and viewport 432 (Late Show 100 / 424), four rows in view in both. */
const midnight = (m: AppModel) => { m.persisted = { ...m.persisted, profiles: m.persisted.profiles.map(p => p.copy({ theme: 'MIDNIGHT' })) } }

test('a page moves three rows (four in view, less one) where three presses would, keeping the time column and wrapping', () => {
  const n = lineup.length
  for (const theme of [(m: AppModel) => m, midnight]) {
    for (const cmd of ['down', 'up'] as const) {
      for (let i = 0; i < n; i++) {
        const m = held(i), twin = held(i), timers: string[] = []
        theme(m); theme(twin)
        assert.equal(Math.floor(m.gridHeight / m.rowPitch), 4)
        m.press('right'); twin.press('right')   // off the first column, which the page must keep
        const focusTime = m.guideScroll.focusTime
        m.later = (key: string) => { timers.push(key) }
        m.page(cmd)
        for (let k = 0; k < 3; k++) twin.press(cmd)
        const row = i + (cmd === 'down' ? 3 : -3)
        assert.equal(m.guideScroll.row, row)
        assert.equal(m.focused!.channelID, lineup[((row % n) + n) % n].id, `${lineup[i].name} ${cmd}: the lineup wraps`)
        assert.ok(ProgramKey.eq(m.focused, twin.focused), `${lineup[i].name} ${cmd}: the cell three presses reach`)
        assert.equal(m.guideScroll.focusTime, focusTime)
        assert.equal(m.guideScroll.pos, (row - 1) * m.rowPitch)
        assert.equal(m.guideScroll.cut, true)   // the grid cuts there (a press glides)
        assert.equal(twin.guideScroll.cut, false)
        assert.deepEqual(timers, ['idle'])     // the idle timer starts again
        m.press(cmd)
        assert.equal(m.guideScroll.cut, false)   // and the next press glides again
      }
    }
  }
})

test('no page on a drifting guide, in attract mode, under an overlay, or when the lineup fits in view', () => {
  const still = (m: AppModel, why: string) => {
    const was = { row: m.guideScroll.row, focused: m.focused, held: m.remoteHeld, overlay: m.overlay, focusIndex: m.focusIndex }
    m.page('down')
    assert.deepEqual({ row: m.guideScroll.row, focused: m.focused, held: m.remoteHeld, overlay: m.overlay, focusIndex: m.focusIndex }, was, why)
    assert.equal(m.guideScroll.cut, false, why)
  }
  const drifting = held(2); drifting.remoteHeld = false
  still(drifting, 'drifting')
  const asleep = held(2); asleep.remoteHeld = false; asleep.attracting = true
  asleep.press('down')   // only wakes the screen: the guide is not held
  still(asleep, 'a press that woke attract mode')
  const menu = held(2); menu.openOptions()
  still(menu, 'under Options')
  const few = held(1); few.channels = lineup.slice(0, 4)
  still(few, 'four channels, all in view')
  few.channels = lineup.slice(0, 5); few.page('down')
  assert.equal(few.focused!.channelID, lineup[4].id)   // five: one is out of view
})

test('a hold whose press grabbed the drifting guide pages on from the grabbed focus', () => {
  const m = held(0); m.remoteHeld = false; m.focused = null
  m.press('down')   // the grab: no row moved yet
  assert.ok(m.remoteHeld)
  const row = m.guideScroll.row
  m.page('down')
  assert.equal(m.guideScroll.row, row + 3)
  assert.equal(m.focused!.channelID, m.rowChannel(row + 3)!.id)
})
