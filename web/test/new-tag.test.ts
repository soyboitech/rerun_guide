/// <reference types="node" />
// Port of NewTagTests.swift: the guide's NEW tag, added in the last 14 days and not watched yet.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { MediaItem } from '../src/core/Models'

const now = 2_000_000_000
const item = (daysAgo: number | null, watched = false) => new MediaItem({
  id: '1', kind: 'movie', title: 'Night Shift', year: 1982, runtime: 6360,
  addedAt: daysAgo == null ? null : now - daysAgo * 86_400, watched,
})

test('new is recent and unwatched', () => {
  assert.equal(item(0).isNew(now), true)
  assert.equal(item(13.9).isNew(now), true)
  assert.equal(item(14.1).isNew(now), false)
  assert.equal(item(1, true).isNew(now), false)
  assert.equal(item(null).isNew(now), false)   // the server never said when
})

test('the tag goes in front of the line', () => {
  assert.equal(item(1).withNewTag('1982 · 106 min', now), 'NEW · 1982 · 106 min')
  assert.equal(item(1).withNewTag('', now), 'NEW')
  assert.equal(item(30).withNewTag('1982 · 106 min', now), '1982 · 106 min')
})
