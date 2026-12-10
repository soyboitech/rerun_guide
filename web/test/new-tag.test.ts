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

/** Stars in half steps, floor(rating + 0.5) in every port; the cast line names the first three. */
test('stars and cast', () => {
  const film = (rating: number | null, actors: string[] = []) =>
    new MediaItem({ id: 'f', kind: 'movie', title: 'F', year: 1999, runtime: 5820, actors, rating })
  assert.deepEqual([8.5, 6.5, 0.4, 9.75, 10, 11, Infinity, NaN, 1e19].map(r => film(r).halfStars), [9, 7, null, 10, 10, 10, 10, null, 10])
  assert.equal(film(null).halfStars, null)
  assert.deepEqual([6.5, 2, 1, 3, 4].map(r => film(r).spokenStars),
    ['3 and a half stars', '1 star', 'Half a star', '1 and a half stars', '2 stars'])
  assert.equal(film(null, ['A', 'B', 'C', 'D']).castLine, 'With A, B, C')
  assert.equal(film(null, ['A']).castLine, 'With A')
  assert.equal(film(null).castLine, null)
  // The library cache keeps both, and a cache from before the favorite is unreadable (refetched).
  const back = MediaItem.fromJson(film(6.5).toJson())
  assert.deepEqual([back.rating, back.favorite], [6.5, false])
  assert.throws(() => MediaItem.fromJson({ ...film(6.5).toJson(), favorite: undefined }))
})
