/// <reference types="node" />
// Port of RefusalTests.swift: a server's "no" to a stream reaches the viewer as one plain sentence (Plex's /decision
// codes, Emby and Jellyfin's PlaybackInfo ErrorCode), and a Plex Relay link asks for a stream the relay can carry. The
// servers are node:http stand-ins on 127.0.0.1.
import assert from 'node:assert/strict'
import http from 'node:http'
import { AddressInfo } from 'node:net'
import { test } from 'node:test'
import { JellyfinClient } from '../src/core/JellyfinClient'
import { MediaServerError } from '../src/core/MediaServer'
import { MediaItem } from '../src/core/Models'
import { PlexClient } from '../src/core/PlexClient'

const item = new MediaItem({ id: '7', kind: 'movie', title: 'Night Shift', runtime: 5400 })

/** A stand-in answering `routes` by path (status 200 unless a route gives one; 404 for any other path), the requests
 *  it got in `seen`, while `block` runs against its address. */
async function serving(routes: { [path: string]: string | [number, string] }, seen: http.IncomingMessage[],
                       block: (base: string) => Promise<void>): Promise<void> {
  const s = http.createServer((req, res) => {
    seen.push(req)
    const r = routes[new URL(req.url!, 'http://x').pathname]
    if (r == null) { res.writeHead(404); res.end(); return }
    const [status, body] = typeof r === 'string' ? [200, r] : r
    res.writeHead(status, { 'Content-Type': 'application/json' }); res.end(body)
  })
  await new Promise<void>(resolve => s.listen(0, '127.0.0.1', resolve))
  try {
    await block(`http://127.0.0.1:${(s.address() as AddressInfo).port}`)
  } finally {
    s.close(); s.closeAllConnections()
  }
}

const refusedWith = (why: string) => (e: unknown) =>
  e instanceof MediaServerError && e.kind === 'refused' && e.message === why

test('Plex decision codes', () => {
  assert.equal(PlexClient.refusal(2013, null), 'This Plex server won’t stream to this account away from home.')
  assert.equal(PlexClient.refusal(2000, null), 'The server can’t play or convert this program for this device.')
  assert.equal(PlexClient.refusal(1001, 4005), 'The server can’t play or convert this program for this device.')
  // Anything else goes ahead to start.m3u8: direct play or conversion OK, another trouble, no decision read.
  assert.equal(PlexClient.refusal(1000, 1000), null)
  assert.equal(PlexClient.refusal(1001, 1001), null)
  assert.equal(PlexClient.refusal(2001, null), null)
  assert.equal(PlexClient.refusal(null, null), null)
})

test('Emby and Jellyfin error codes', () => {
  assert.equal(JellyfinClient.refusal('NotAllowed'), 'The server doesn’t let this account play this program.')
  assert.equal(JellyfinClient.refusal('RateLimitExceeded'), 'The server is at its stream limit. Try again in a moment.')
  assert.equal(JellyfinClient.refusal('NoCompatibleStream'), 'The server has no stream this device can play.')
  assert.equal(JellyfinClient.refusal(null), null)
  assert.equal(JellyfinClient.refusal('SomethingNew'), null)
})

/** The load ends with the sentence alone, its whole error text, also when it comes with an error status; a decision
 *  that refuses nothing still plays. Web: the decision asks with Accept alone, no X-Plex header, so a TV's browser
 *  sends it as a simple GET (no preflight). */
test('a Plex load stops at a refusal', async () => {
  const decision = '/video/:/transcode/universal/decision'
  const routes: { [path: string]: string | [number, string] } = {
    [decision]: '{"MediaContainer":{"generalDecisionCode":2013,"generalDecisionText":"No."}}',
  }
  const seen: http.IncomingMessage[] = []
  await serving(routes, seen, async base => {
    const plex = new PlexClient(base, 't', 'test')
    const why = 'This Plex server won’t stream to this account away from home.'
    await assert.rejects(plex.playbackSource(item, 0, 'watch'), refusedWith(why))
    const asked = seen[seen.length - 1]
    assert.equal(asked.headers.accept, 'application/json')
    assert.deepEqual(Object.keys(asked.headers).filter(h => h.startsWith('x-plex')), [])
    routes[decision] = [400, '{"MediaContainer":{"generalDecisionCode":2013}}']
    await assert.rejects(plex.playbackSource(item, 0, 'watch'), refusedWith(why))
    routes[decision] = '{"MediaContainer":{"generalDecisionCode":1001}}'
    assert.equal(new URL((await plex.playbackSource(item, 0, 'watch')).url).pathname, '/video/:/transcode/universal/start.m3u8')
  })
})

test('a Jellyfin load stops at a refusal', async () => {
  await serving({ '/Items/7/PlaybackInfo': '{"ErrorCode":"RateLimitExceeded"}' }, [], async base => {   // no MediaSources: it still decodes
    const jf = new JellyfinClient(base, 't', 'u', 'd', 'jellyfin')
    await assert.rejects(jf.playbackSource(item, 0, 'watch'), refusedWith('The server is at its stream limit. Try again in a moment.'))
  })
})

/** Plex Relay: at most 1.5 Mbps at 480p whatever Settings says, the preview included. Off the relay, as before. */
test('the relay caps the stream', () => {
  const cap = (kbps: number, relay: boolean, session = 'watch') =>
    PlexClient.capQuery(kbps, session, relay).map(([k, v]) => `${k}=${v}`).join('&')
  assert.equal(cap(0, true), 'maxVideoBitrate=1500&videoResolution=720x480')
  assert.equal(cap(20000, true), 'maxVideoBitrate=1500&videoResolution=720x480')
  assert.equal(cap(0, true, 'preview'), 'maxVideoBitrate=1500&videoResolution=720x480')
  assert.equal(cap(0, false), '')
  assert.equal(cap(8000, false), 'maxVideoBitrate=8000&videoResolution=1920x1080')
  assert.equal(cap(2000, false), 'maxVideoBitrate=2000&videoResolution=1280x720')
  assert.equal(cap(0, false, 'preview'), 'maxVideoBitrate=4000&videoResolution=1280x720')
})
