/// <reference types="node" />
// A held Up or Down (RemoteCapture's onHeld): the press acts at once as always, and the TV's own repeats, flagged
// `repeat` or not, add a page 500 ms after the press and then one every 400 ms. Only the arrows page.
import assert from 'node:assert/strict'
import { after, test } from 'node:test'

Object.defineProperty(globalThis, 'window', { configurable: true, value: {} })
const { RemoteCapture } = await import('../src/app/Remote')   // after the stub: Platform reads window as it loads

const realNow = Date.now
let clock = 0
Date.now = () => clock
after(() => { Date.now = realNow })

const up = 38, down = 40, left = 37, enter = 13, channelUp = 427

/** A capture logging `command@ms` and `page command@ms`; `player`: on the player (CH+ / CH- are Up / Down there). */
function capture(o: { active?: () => boolean; player?: boolean } = {}) {
  const log: string[] = []
  const r = new RemoteCapture(o.active ?? (() => true), () => false, c => log.push(`${c}@${clock}`), d => log.push(`${d}@${clock}`),
    () => (o.player ? false : null), () => {}, c => log.push(`page ${c}@${clock}`))
  const key = (type: 'keydown' | 'keyup', keyCode: number, at: number, repeat = false) => {
    clock = at
    r.dispatchKeyEvent({ type, keyCode, repeat, ctrlKey: false, altKey: false, metaKey: false, preventDefault() {} } as unknown as KeyboardEvent)
  }
  /** `keyCode` down at `from`, a repeat every `every` ms (flagged or not) through `to`. */
  const hold = (keyCode: number, from: number, to: number, flagged: boolean, every = 30) => {
    key('keydown', keyCode, from)
    for (let t = from + every; t <= to; t += every) key('keydown', keyCode, t, flagged)
  }
  return { r, log, key, hold }
}

test('held, Down acts at once, pages at the first repeat 500 ms on, then every 400 ms, flagged repeats or not', () => {
  for (const flagged of [true, false]) {
    const { log, key, hold } = capture()
    hold(down, 0, 1350, flagged)
    key('keyup', down, 1360)
    assert.deepEqual(log, ['down@0', 'page down@510', 'page down@930', 'page down@1350'], `flagged ${flagged}`)
  }
  const { log, hold } = capture()
  hold(up, 0, 1000, true, 1)   // a repeat every millisecond: still one page per 400 ms
  assert.deepEqual(log, ['up@0', 'page up@500', 'page up@900'])
})

test('the hold ends on its key-up, on any other key, while a text field has the keys, and on a blur', () => {
  const released = capture()
  released.hold(down, 0, 450, true); released.key('keyup', down, 460)
  released.hold(down, 600, 1080, true)   // a new press: its own 500 ms
  assert.deepEqual(released.log, ['down@0', 'down@600'])

  const other = capture()
  other.hold(down, 0, 300, true)
  other.key('keydown', left, 310)
  for (let t = 330; t <= 1300; t += 30) other.key('keydown', down, t, true)   // Down's repeats run on
  assert.deepEqual(other.log, ['down@0', 'left@310'])

  const lost = capture()   // Left's key-up went elsewhere: its next key-down within 1 s is swallowed as a repeat
  lost.key('keydown', left, 0)
  lost.hold(down, 100, 400, true)
  lost.key('keydown', left, 450)
  for (let t = 480; t <= 1300; t += 30) lost.key('keydown', down, t, true)
  assert.deepEqual(lost.log, ['left@0', 'down@100'])

  let active = true
  const field = capture({ active: () => active })
  field.hold(down, 0, 300, false)
  active = false; for (let t = 330; t <= 600; t += 30) field.key('keydown', down, t)
  active = true; for (let t = 630; t <= 1300; t += 30) field.key('keydown', down, t)   // the field closed: still over
  assert.deepEqual(field.log, ['down@0'])

  const blurred = capture()
  blurred.hold(down, 0, 300, true)
  blurred.r.reset()
  for (let t = 330; t <= 1300; t += 30) blurred.key('keydown', down, t, true)
  assert.deepEqual(blurred.log, ['down@0'])
})

test('only the arrows page: Left, OK and the player\'s CH+ stay one command per press', () => {
  const { log, hold } = capture({ player: true })
  hold(left, 0, 1300, true)
  hold(enter, 2000, 3300, false)
  hold(channelUp, 4000, 5300, true)
  assert.deepEqual(log, ['left@0', 'select@2000', 'up@4000'])
})

test('a key-down 1 s after the last (its key-up went elsewhere) is a new press, and holds again from there', () => {
  const { log, key, hold } = capture()
  key('keydown', down, 0)
  hold(down, 1200, 1750, false)
  assert.deepEqual(log, ['down@0', 'down@1200', 'page down@1710'])
})
