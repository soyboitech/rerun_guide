/// <reference types="node" />
// ListChannelTests (Swift): channels from a server's playlists and collections. What a list airs (`listItems`, `resolve`
// with the table), the chips as they are saved, saved definitions read one at a time, and the server calls through a
// node:http stand-in. Then the New channel picker and a full load's read of the lists, which only this model runs
// without the app.
import assert from 'node:assert/strict'
import http from 'node:http'
import { AddressInfo } from 'node:net'
import { test } from 'node:test'
import { DemoMediaServer } from '../src/core/DemoServer'
import { ChannelBuilder } from '../src/core/GuideGenerator'
import { JellyfinClient } from '../src/core/JellyfinClient'
import { objects, stableSort } from '../src/core/Lang'
import { ListMember } from '../src/core/MediaServer'
import { ChannelDefinition, LenientDefinitions, LibrarySection, MediaItem, RuleChip, ServerKind } from '../src/core/Models'
import { PlexClient } from '../src/core/PlexClient'
import { AppModel, LibraryCache, Overlay, Persisted } from '../src/app/AppModel'
import '../src/app/AppModelOverlays'

const demo = DemoMediaServer.items
const playlist = (id: string, title: string) => new ChannelDefinition({ id: 'custom:l', number: 60, name: title, tag: 'Playlist',
  rule: [RuleChip.playlist(id, title)], order: 'inOrder', isCustom: true })

/** By id, a copy by its key, a show as its episodes in order (by title when its id is another library's), nothing
 *  unknown and nothing twice; In order keeps the list's order, and the rule's other chips still narrow it. */
test('list items and resolve', () => {
  const m1 = demo.find(it => it.id === 'm1')!, m3 = demo.find(it => it.id === 'm3')!
  const members = [
    ListMember.item(m3), ListMember.show('cds', 'Cul-de-Sac Confidential'),
    ListMember.item(new MediaItem({ id: 'elsewhere', kind: 'movie', title: m1.title, year: m1.year, runtime: 60 })),
    ListMember.item(new MediaItem({ id: 'nowhere', kind: 'movie', title: 'Not Here', year: 1999, runtime: 60 })),
    ListMember.item(m3), ListMember.show('another-library', 'Strip Mall Heroes')]
  const episodes = (show: string) => stableSort(demo.filter(it => it.seriesID === show), ChannelBuilder.episodeOrder).map(it => it.id)
  const ids = ChannelBuilder.listItems(members, demo)
  assert.deepEqual(ids, ['m3', ...episodes('cds'), 'm1', ...episodes('smh')])
  assert.deepEqual(ChannelBuilder.listItems(members, demo.slice().reverse()), ids)   // a show in episode order, however the library holds it
  const def = playlist('pl', 'Mix'), lists = new Map([['pl', ids]])
  assert.deepEqual(ChannelBuilder.resolve(def, demo, undefined, lists).map(it => it.id), ids)   // not re-sorted
  const films = def.copy({ rule: def.rule.concat(RuleChip.movies) })
  assert.deepEqual(ChannelBuilder.resolve(films, demo, undefined, lists).map(it => it.id), ['m3', 'm1'])
  assert.equal(ChannelBuilder.matches(RuleChip.playlist('pl', 'Mix'), m3), false)
  assert.equal(ChannelBuilder.channelsFrom([def], demo).length, 0)   // no row in the table: nothing to air
  assert.equal(ChannelBuilder.channelsFrom([def], demo, undefined, lists)[0]?.items.length, ids.length)
  // A title added since the last full load airs on a list made of it, as on Just Added; not on another custom channel.
  const added = new MediaItem({ id: 'new', kind: 'movie', title: 'New', year: 2026, runtime: 6000 })
  const mixed = ChannelBuilder.channels([def], demo, [added], undefined, new Map([['pl', ['new', ...ids]]]))
  assert.equal(mixed[0]?.items[0]?.id, 'new')
  const actor = new ChannelDefinition({ id: 'custom:a', number: 61, name: 'New', tag: 'Actor', rule: [RuleChip.movies], isCustom: true })
  assert.equal(ChannelBuilder.channels([actor], demo, [added])[0]?.items.some(it => it.id === 'new'), false)
})

/** The chips save as `series` does; saved definitions read one at a time skip one with a chip this build cannot read,
 *  where the plain array fails whole. */
test('chips and lenient definitions', () => {
  const chips = [RuleChip.playlist('p1', 'Bond'), RuleChip.collection('c1', 'Pixar')]
  const json = JSON.stringify(chips.map(RuleChip.toJson))
  assert.equal(json, '[{"playlist":{"id":"p1","title":"Bond"}},{"collection":{"id":"c1","title":"Pixar"}}]')
  assert.deepEqual(objects(JSON.parse(json)).map(RuleChip.fromJson), chips)
  assert.deepEqual(chips.map(RuleChip.label), ['Playlist: Bond', 'Collection: Pixar'])
  const a = new ChannelDefinition({ id: 'custom:a', number: 50, name: 'Bond', tag: 'Playlist', rule: [chips[0]], order: 'inOrder', isCustom: true })
  const b = new ChannelDefinition({ id: 'custom:b', number: 51, name: 'Pixar', tag: 'Collection', rule: [chips[1]], order: 'inOrder', isCustom: true })
  assert.deepEqual([a.listID, b.listID], ['p1', 'c1'])
  const saved = JSON.parse(JSON.stringify([a, a, b].map(d => d.toJson())))
  saved[1].rule = [{ teleport: {} }]   // a chip from a newer build
  assert.deepEqual(LenientDefinitions.fromJson(saved), [a, b])
  assert.throws(() => objects(saved).map(ChannelDefinition.fromJson))
})

/** `block` against a stand-in that answers `routes` by path, or by "path#start" for a Plex page; `query()` is the query
 *  of the last request it received. */
async function served(routes: Record<string, string>, block: (base: string, query: () => string) => Promise<void>): Promise<void> {
  const queries: string[] = []
  const s = http.createServer((req, res) => {
    const u = new URL(req.url ?? '/', 'http://x')
    queries.push(u.search)
    res.end(routes[`${u.pathname}#${req.headers['x-plex-container-start']}`] ?? routes[u.pathname] ?? '{}')
  })
  await new Promise<void>(resolve => s.listen(0, '127.0.0.1', resolve))
  try { await block(`http://127.0.0.1:${(s.address() as AddressInfo).port}`, () => queries[queries.length - 1] ?? '') }
  finally { s.close(); s.closeAllConnections() }
}

const films = (from: number, to: number) => Array.from({ length: to - from }, (_, i) =>
  `{"ratingKey":"f${from + i}","type":"movie","title":"F${from + i}","year":1990,"duration":6000000}`).join(',')

/** Plex: the video playlists and a library's collections, and what one holds, page after page from where the last one
 *  ended (a page may come back short before the end): with `totalSize` until it is reached, without it until a page
 *  comes back empty. A show is a show; a season is left out. */
test('Plex playlists and collections', async () => {
  const routes = {
    '/playlists': '{"MediaContainer":{"size":1,"Metadata":[{"ratingKey":"7","title":"Bond","type":"playlist","leafCount":501}]}}',
    '/playlists#1': '{"MediaContainer":{"size":0}}',
    '/library/sections/1/collections': `{"MediaContainer":{"size":2,"totalSize":2,"Metadata":[{"ratingKey":"9","title":"Pixar","childCount":12},
      {"ratingKey":"10","title":"Empty","childCount":0}]}}`,
    '/playlists/7/items#0': `{"MediaContainer":{"size":500,"totalSize":801,"Metadata":[${films(0, 500)}]}}`,
    '/playlists/7/items#500': `{"MediaContainer":{"size":200,"totalSize":801,"Metadata":[${films(500, 700)}]}}`,
    '/playlists/7/items#700': `{"MediaContainer":{"size":101,"totalSize":801,"Metadata":[${films(700, 800)},{"ratingKey":"e1","type":"episode",
      "title":"Pilot","grandparentTitle":"Show","grandparentRatingKey":"s1","parentIndex":1,"index":1,"duration":1320000}]}}`,
    '/library/collections/9/children#0': `{"MediaContainer":{"size":500,"Metadata":[${films(1000, 1500)}]}}`,
    '/library/collections/9/children#500': `{"MediaContainer":{"size":300,"Metadata":[${films(1500, 1800)}]}}`,
    '/library/collections/9/children#800': `{"MediaContainer":{"size":2,"Metadata":[{"ratingKey":"s1","type":"show","title":"Show"},
      {"ratingKey":"x","type":"season","title":"Season 1"}]}}`,
    '/library/collections/9/children#802': '{"MediaContainer":{"size":0,"Metadata":[]}}',
  }
  await served(routes, async (base, query) => {
    const plex = new PlexClient(base, 'tok', 'dev')
    const found = await plex.lists('playlist', null)
    assert.deepEqual(found, [{ name: 'Bond', id: '7', count: 501 }])
    assert.ok(query().includes('playlistType=video'), query())
    const collections = await plex.lists('collection', [{ id: '1', title: 'Films', kind: 'movies' }])
    assert.deepEqual(collections.map(c => c.count), [12, 0])
    const items = await plex.members('7', 'playlist')
    assert.equal(items.length, 801)
    const first = items[0], f600 = items[600], pilot = items[800]
    assert.ok(first.kind === 'item' && f600.kind === 'item' && pilot.kind === 'item')
    assert.deepEqual([first.item.id, f600.item.id, pilot.item.id, pilot.item.seriesTitle], ['f0', 'f600', 'e1', 'Show'])
    const collection = await plex.members('9', 'collection')
    assert.equal(collection.length, 801)   // 800 films and the show; the season is left out
    assert.deepEqual(collection[800], ListMember.show('s1', 'Show'))
    assert.deepEqual(await plex.lists('director', null), [])
  })
})

/** Emby and Jellyfin: playlists (not a music one) and collections, and what one holds in the list's own order (no sort,
 *  no `Recursive`): films and episodes as items, a show as a show, anything else left out. */
test('Jellyfin and Emby playlists and collections', async () => {
  const lists = `{"TotalRecordCount":2,"Items":[{"Id":"p1","Name":"Bond","Type":"Playlist","MediaType":"Video","ChildCount":3},
    {"Id":"p2","Name":"Songs","Type":"Playlist","MediaType":"Audio","ChildCount":9}]}`
  const members = `{"TotalRecordCount":4,"Items":[{"Id":"m2","Name":"B","Type":"Movie","ProductionYear":1990,"RunTimeTicks":60000000000},
    {"Id":"e1","Name":"Pilot","Type":"Episode","SeriesId":"s1","SeriesName":"Show","ParentIndexNumber":1,"IndexNumber":1,"RunTimeTicks":13200000000},
    {"Id":"s1","Name":"Show","Type":"Series"},{"Id":"x","Name":"Season 1","Type":"Season"}]}`
  const ids = (m: ListMember[]) => m.map(it => it.kind === 'item' ? it.item.id : `show ${it.id}`)
  for (const kind of ['jellyfin', 'emby'] as ServerKind[]) {
    const routes: Record<string, string> = { '/Users/u1/Items': lists, '/Playlists/p1/Items': members }
    await served(routes, async (base, query) => {
      const jf = new JellyfinClient(base, 'tok', 'u1', 'dev', kind)
      assert.deepEqual(await jf.lists('playlist', null), [{ name: 'Bond', id: 'p1', count: 3 }], kind)
      assert.ok(query().includes('IncludeItemTypes=Playlist') && query().includes('ChildCount'), query())
      await jf.lists('collection', null)
      assert.ok(query().includes('IncludeItemTypes=BoxSet'), query())
      assert.deepEqual(ids(await jf.members('p1', 'playlist')), ['m2', 'e1', 'show s1'], kind)
      assert.ok(query().includes('UserId=u1') && !query().includes('SortBy') && query().includes('ProductionYear'), query())
      routes['/Users/u1/Items'] = members
      assert.deepEqual(ids(await jf.members('c1', 'collection')), ['m2', 'e1', 'show s1'], kind)
      assert.ok(query().includes('ParentId=c1') && !query().includes('Recursive') && !query().includes('SortBy'), query())
    })
  }
})

/** Web only (the Swift and Kotlin models need the app): Playlist asks the server, with a toast while it does and a second
 *  OK waiting; the card picked becomes a channel of what it holds, In order, its row in `lists`. A list with nothing on
 *  the air makes none, and Back drops an answer still on its way. */
test('New channel › Playlist', async () => {
  class Server extends DemoMediaServer {
    async lists(kind: ChannelBuilder.CandidateKind): Promise<ChannelBuilder.Candidate[]> {
      return kind === 'playlist' ? [{ name: 'Mix', id: 'pl', count: 2 }, { name: 'Elsewhere', id: 'gone', count: 1 }] : []
    }
    async members(id: string): Promise<ListMember[]> {
      return id === 'pl' ? ['m3', 'm1'].map(i => ListMember.item(demo.find(it => it.id === i)!)) : []
    }
  }
  const tick = () => new Promise(resolve => setImmediate(resolve))
  const m = new AppModel()
  m.later = () => {}
  m.server = new Server()
  m.library = demo
  const toast = () => m.currentToast?.message ?? null
  const open = (kind: ChannelBuilder.CandidateKind) => {
    m.overlay = Overlay.newChannel; m.newChannelStep = 0; m.newChannelType = null
    m.focusIndex = ChannelBuilder.CandidateKind.entries.indexOf(kind)
  }

  open('collection'); m.press('select')
  await tick()
  assert.equal(toast(), 'There are no collections to pick from.')
  assert.equal(m.newChannelStep, 0)

  open('playlist'); m.press('select')
  assert.equal(toast(), 'Asking your server for its playlists…')
  m.press('select')   // waits: one request at a time
  await tick()
  assert.equal(toast(), null)
  assert.deepEqual([m.newChannelStep, m.newChannelType, m.candidateCache.map(c => c.name)], [1, 'playlist', ['Mix', 'Elsewhere']])

  m.focusIndex = 1; m.press('select')
  await tick()
  assert.equal(toast(), 'Nothing in Elsewhere is in the libraries on the air.')
  assert.equal(m.persisted.customChannels.length, 0)

  m.focusIndex = 0; m.press('select')
  assert.equal(toast(), 'Getting Mix…')
  await tick()
  const d = m.persisted.customChannels[0]
  assert.deepEqual([d.name, d.tag, d.order, d.rule], ['Mix', 'Playlist', 'inOrder', [RuleChip.playlist('pl', 'Mix')]])
  assert.deepEqual(m.lists.get('pl'), ['m3', 'm1'])
  assert.deepEqual(m.channel(d.id)?.items.map(it => it.id), ['m3', 'm1'])
  assert.equal(m.overlay, null)

  open('playlist'); m.press('select')
  m.press('back')   // closes the picker before the server answers
  await tick()
  assert.deepEqual([m.overlay, m.newChannelStep, m.listAsking], [null, 0, false])
})

/** Web only, as above: a full load reads a list only when the server lists its id (asked once per kind, in the load's
 *  libraries): a channel made on another server keeps that server's id. One not read, or whose kind could not be listed,
 *  keeps its row or gets an empty one, so the next load within six hours keeps the cache (`listMissing`). */
test('a full load reads only the lists the server lists', async () => {
  class Server extends DemoMediaServer {
    asked: string[] = []
    loads = 0
    async libraries(): Promise<LibrarySection[]> { this.loads++; return super.libraries() }
    async lists(kind: ChannelBuilder.CandidateKind, sections: readonly LibrarySection[] | null): Promise<ChannelBuilder.Candidate[]> {
      this.asked.push(`${kind} in ${sections?.map(s => s.id).join()}`)
      if (kind === 'collection') throw new Error('down')
      return [{ name: 'Mix', id: 'pl', count: 2 }]
    }
    async members(id: string): Promise<ListMember[]> {
      this.asked.push(`members of ${id}`)
      return id === 'pl' ? ['m3', 'm1'].map(i => ListMember.item(demo.find(it => it.id === i)!)) : []
    }
  }
  const channel = (n: number, chip: RuleChip) => new ChannelDefinition({ id: `custom:${n}`, number: n, name: `${n}`, tag: 'List',
    rule: [chip], order: 'inOrder', isCustom: true })
  const m = new AppModel()
  m.later = () => {}
  const server = new Server()
  m.server = server
  m.persisted = Persisted.make({ selectedLibraryIDs: ['demo-movies'], customChannels: [channel(60, RuleChip.playlist('pl', 'Mix')),
    channel(61, RuleChip.playlist('elsewhere', 'Den')), channel(62, RuleChip.collection('c1', 'Pixar'))] })
  m.lists = new Map([['c1', ['m2']]])
  await m.loadLibrary()
  assert.deepEqual(server.asked, ['playlist in demo-movies', 'members of pl', 'collection in demo-movies'])
  assert.deepEqual([...m.lists], [['c1', ['m2']], ['pl', ['m3', 'm1']], ['elsewhere', []]])
  // Every list channel has a row: a load with the cache a minute old stays with it.
  const age = Object.getOwnPropertyDescriptor(LibraryCache, 'age')!
  Object.defineProperty(LibraryCache, 'age', { configurable: true, get: () => 60 })
  try {
    await m.loadLibrary()
    assert.equal(server.loads, 1)
  } finally {
    Object.defineProperty(LibraryCache, 'age', age)
  }
})
