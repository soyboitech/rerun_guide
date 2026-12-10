/// <reference types="node" />
// RatingsTests (Swift and Kotlin): ratings and favorites as the servers send them, from a node:http stand-in. One body
// answers every request to its path (the query aside), so it holds a show, a film and an episode at once.
import assert from 'node:assert/strict'
import http from 'node:http'
import { AddressInfo } from 'node:net'
import { test } from 'node:test'
import { JellyfinClient } from '../src/core/JellyfinClient'
import { LibrarySection, MediaItem, ServerKind } from '../src/core/Models'
import { PlexClient } from '../src/core/PlexClient'

const bodies: Record<string, string> = {
  // A rating sent as a string still counts; any other odd value is no rating, never a failed page.
  '/library/sections/1/all': `{"MediaContainer":{"size":5,"totalSize":5,"Metadata":[
    {"ratingKey":"s1","title":"Show","userRating":8},
    {"ratingKey":"m1","title":"Rated","duration":6000000,"audienceRating":7.9,"rating":6.1,"userRating":10},
    {"ratingKey":"m2","title":"Odd","duration":6000000,"audienceRating":"7.5","userRating":"Infinity"},
    {"ratingKey":"m3","title":"Critics","duration":6000000,"audienceRating":{"x":1},"rating":5,"userRating":7.9},
    {"ratingKey":"e1","title":"Pilot","duration":1320000,"audienceRating":8.2,"grandparentRatingKey":"s1","grandparentTitle":"Show"}]}}`,
  '/Users/u1/Items': `{"TotalRecordCount":4,"Items":[
    {"Id":"s1","Name":"Show","Type":"Series","UserData":{"IsFavorite":true}},
    {"Id":"m1","Name":"Rated","Type":"Movie","RunTimeTicks":60000000000,"CommunityRating":7.4,"UserData":{"IsFavorite":true}},
    {"Id":"m2","Name":"Odd","Type":"Movie","RunTimeTicks":60000000000,"CommunityRating":"8","UserData":{"Played":true}},
    {"Id":"e1","Name":"Pilot","Type":"Episode","SeriesId":"s1","SeriesName":"Show","RunTimeTicks":13200000000,"CommunityRating":9}]}`,
}

/** `block` against a stand-in that answers `bodies` by path; the query of every request it received. */
async function served(block: (base: string) => Promise<void>): Promise<string[]> {
  const queries: string[] = []
  const s = http.createServer((req, res) => {
    const u = new URL(req.url ?? '/', 'http://x')
    queries.push(u.search)
    res.end(bodies[u.pathname] ?? '{}')
  })
  await new Promise<void>(resolve => s.listen(0, '127.0.0.1', resolve))
  try { await block(`http://127.0.0.1:${(s.address() as AddressInfo).port}`) } finally { s.close(); s.closeAllConnections() }
  return queries
}

const section = (kind: LibrarySection.Kind): LibrarySection => ({ id: '1', title: 'Lib', kind })

test('Plex ratings and favorites', async () => {
  await served(async base => {
    const plex = new PlexClient(base, 'tok', 'dev')
    const films = await plex.libraryItems([section('movies')])
    assert.deepEqual(films.map(m => m.id), ['m1', 'm2', 'm3', 'e1'])   // as a film section reads them; the show has no duration
    assert.deepEqual(films.map(m => m.rating), [7.9, 7.5, 5, 8.2])   // m3: an odd audienceRating, so the critics' rating
    assert.deepEqual(films.map(m => m.favorite), [true, false, false, false])
    const pilot = (await plex.libraryItems([section('shows')])).find(m => m.id === 'e1')!
    assert.equal(pilot.favorite, true)   // the show is rated four stars
    assert.equal(pilot.rating, null)   // films only, though the episode has one
  })
})

test('Jellyfin and Emby ratings and favorites', async () => {
  for (const kind of ['jellyfin', 'emby'] as ServerKind[]) {
    let items: MediaItem[] = []
    const queries = await served(async base => {
      items = await new JellyfinClient(base, 'tok', 'u1', 'dev', kind).libraryItems([{ id: 'v1', title: 'All', kind: 'movies' }])
    })
    const item = (id: string) => items.find(m => m.id === id)!
    assert.deepEqual([item('m1').rating, item('m1').favorite], [7.4, true], kind)
    assert.deepEqual([item('m2').rating, item('m2').favorite], [8, false], kind)
    assert.deepEqual([item('e1').rating, item('e1').favorite], [null, true], kind)   // films only; its show is a favorite
    const movies = queries.filter(q => q.includes('IncludeItemTypes=Movie'))
    assert.ok(movies.length > 0 && movies.every(q => q.includes('CommunityRating')), kind)
  }
})
