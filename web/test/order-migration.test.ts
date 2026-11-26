/// <reference types="node" />
// Port of android/core OrderMigrationTests.kt, with the app's ChannelEdit and Persisted JSON, plus Persisted.load on a
// stand-in localStorage: an older build's state is migrated once and saved at version 2.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { OrderMigration } from '../src/core/OrderMigration'
import { ChannelEdit, Persisted } from '../src/app/AppModel'

const store = new Map<string, string>()
Object.defineProperty(globalThis, 'localStorage', { configurable: true, value: {
  getItem: (k: string) => store.get(k) ?? null,
  setItem: (k: string, v: string) => { store.set(k, v) },
  removeItem: (k: string) => { store.delete(k) },
} })

/** An older build saved the order with every edit: a rename's Shuffle goes, so a one-show channel is In order again.
 *  The viewer's In order or Newest first stays, and so does a Shuffle where it wasn't the default (a marathon, New
 *  Releases). Saved and read back, the result is the same and migrates no further. */
test('version 1 drops the Shuffles saved by default', () => {
  const edits = new Map([
    ['genre:Drama:tv', ChannelEdit.make({ name: 'Night Shift', order: 'shuffle' })],   // renamed only
    ['lead:just-added-tv', ChannelEdit.make({ name: 'Fresh', order: 'shuffle' })],
    ['genre:Comedy:tv', ChannelEdit.make({ order: 'inOrder' })],
    ['director:Ann Lee', ChannelEdit.make({ order: 'newestFirst' })],
    ['series:s1', ChannelEdit.make({ name: 'Columbo', order: 'shuffle' })],
    ['lead:new-movies', ChannelEdit.make({ order: 'shuffle' })],
  ])
  const want = new Map([
    ['genre:Drama:tv', ChannelEdit.make({ name: 'Night Shift' })],
    ['lead:just-added-tv', ChannelEdit.make({ name: 'Fresh' })],
    ['genre:Comedy:tv', ChannelEdit.make({ order: 'inOrder' })],
    ['director:Ann Lee', ChannelEdit.make({ order: 'newestFirst' })],
    ['series:s1', ChannelEdit.make({ name: 'Columbo', order: 'shuffle' })],
    ['lead:new-movies', ChannelEdit.make({ order: 'shuffle' })],
  ])
  assert.equal(OrderMigration.migrate(1, edits), true)
  assert.deepEqual(edits, want)
  const saved = JSON.parse(JSON.stringify(Persisted.toJson(Persisted.make({ channelEdits: edits }))))
  const back = new Map(Persisted.fromJson(saved).channelEdits)
  assert.deepEqual(back, want)
  assert.equal(OrderMigration.migrate(OrderMigration.version, back), false)
  assert.deepEqual(back, want)
})

/** Version 2 saves the order only once the viewer sets it: its Shuffle stays. */
test('version 2 is untouched', () => {
  const edits = new Map([['genre:Drama:tv', ChannelEdit.make({ name: 'Night Shift', order: 'shuffle' })]])
  assert.equal(OrderMigration.migrate(2, edits), false)
  assert.deepEqual(edits, new Map([['genre:Drama:tv', ChannelEdit.make({ name: 'Night Shift', order: 'shuffle' })]]))
})

test('Persisted.load migrates an older build\'s state and saves it at version 2 at once', () => {
  store.set('persisted', JSON.stringify({ currentProfileID: 'p1', channelEdits: {
    'genre:Drama:tv': { name: 'Night Shift', number: 7, order: 'Shuffle', tuneMode: 'live', trailerBreaks: true },
    'series:s1': { name: 'Columbo', number: 9, order: 'Shuffle', tuneMode: 'live', trailerBreaks: true },
  } }))
  const p = Persisted.load()
  assert.deepEqual([p.version, p.channelEdits.get('genre:Drama:tv'), p.channelEdits.get('series:s1')!.order],
    [2, ChannelEdit.make({ name: 'Night Shift', number: 7, tuneMode: 'live', trailerBreaks: true }), 'shuffle'])
  const saved = JSON.parse(store.get('persisted')!)
  assert.equal(saved.version, 2)
  assert.deepEqual(Persisted.fromJson(saved), p)
  assert.deepEqual(Persisted.load(), p)
})
