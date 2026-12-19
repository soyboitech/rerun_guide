// Port of android/core MediaServer.kt. `fetch` replaces HttpURLConnection: it follows redirects itself (301/302/303 turn
// a POST into a GET, 307/308 keep it, as URLSession does), so Kotlin's redirect loop is gone.
import type { ChannelBuilder } from './GuideGenerator'
import { MediaItem, LibrarySection, MediaTrack, PlaybackSource, ServerKind, TrackSelection } from './Models'

/**
 * What the servers' device lists call this client: X-Plex-Platform / X-Plex-Device, the MediaBrowser `Device`, and
 * which codecs to ask for. `Platform.init()` sets them per TV (MainActivity does it on Android).
 */
export const ClientDevice = {
  platform: 'Android',
  device: 'Android',
  /** What this device's decoders play: the servers transcode everything else. */
  videoCodecs: 'h264,hevc',
  audioCodecs: 'aac,ac3,eac3',
  /** Direct play may also carry lossless audio in mp4. */
  directPlayAudioCodecs: 'aac,ac3,eac3,alac,flac',
  /** The app's version for X-Plex-Version and the MediaBrowser `Version`, so a server's device list shows the build
   *  that is really talking to it. "1.0" until `Platform.init()` sets appinfo.json's. */
  version: '1.0',
}

/** A progress report (`MediaServer.report`): the program started, is at a place playing or paused, or was left. */
export type PlaybackReport = 'start' | 'playing' | 'paused' | 'stop'

/**
 * Every backend (Plex, Emby, Jellyfin, demo) implements this. The guide and player only ever see this interface.
 * A Kotlin interface with default methods, so an abstract class here: backends `extends MediaServer`.
 */
export abstract class MediaServer {
  abstract readonly kind: ServerKind
  /** Human name shown in Settings ("Living Room", "Basement"); Kotlin's default is `kind.displayName`, every backend sets its own. */
  abstract readonly serverName: string
  /** Libraries/sections the user can put on the air. */
  async libraries(): Promise<LibrarySection[]> { return [] }
  /** Every movie and episode in `sections` (null = every library). Called at launch and on "Rebuild"; the app caches it. */
  abstract libraryItems(sections: readonly LibrarySection[] | null): Promise<MediaItem[]>
  /**
   * The newest items in `sections` (null = every library) by date added: at most `limit` movies and `limit` episodes per
   * library, cheap enough to ask every time the app opens. Feeds the "what's new" channels between full loads.
   */
  async recentlyAdded(sections: readonly LibrarySection[] | null, limit: number): Promise<MediaItem[]> { return [] }
  /**
   * Stream URL for `item`, starting `startingAt` seconds in (the guide joins shows mid-stream).
   * `session` is a caller-chosen label ("preview", "watch") so a backend keeps one server-side stream per purpose.
   * Default `tracks` = server-default tracks (the guide preview, trailers).
   */
  abstract playbackSource(item: MediaItem, startingAt: number, session: string, tracks?: TrackSelection): Promise<PlaybackSource>
  /** Audio and subtitle tracks of `item`, for the picker. Empty when the backend can't say. */
  async tracks(item: MediaItem): Promise<MediaTrack[]> { return [] }
  /** A trailer for `item` (local extra or remote trailer the server can stream), or null when it has none. */
  async trailer(item: MediaItem, session: string): Promise<PlaybackSource | null> { return null }
  /** Best-effort release of the server-side stream for `session`; no-op for backends without one. */
  async stopPlayback(session: string): Promise<void> {}
  /** Marks `item` (an episode itself, not its show) watched for the signed-in user, as the server's own "mark as
   *  watched" does. No-op for the demo. */
  async markWatched(item: MediaItem): Promise<void> {}
  /** Tells the server where the viewer is in `item`, as its own apps do, so its Continue Watching keeps the place
   *  (`AppModel` `reportTick`: a program started from its beginning). `session`: the stream's label, as in
   *  `playbackSource`. `subtitle`: the subtitle track on, null for none. Best effort, given up after 5 s. No-op for the
   *  demo. */
  async report(event: PlaybackReport, item: MediaItem, position: number, session: string, subtitle: string | null = null): Promise<void> {}
  /** Absolute, authenticated URL for a server-relative artwork path, or null. */
  abstract artworkURL(path: string | null | undefined): string | null
  /** The server's playlists or collections (`kind`; every other kind has none), for the New channel picker: each one's
   *  name, id and size. Where a server keeps collections by library, those of `sections` (null = every library). */
  async lists(kind: ChannelBuilder.CandidateKind, sections: readonly LibrarySection[] | null): Promise<ChannelBuilder.Candidate[]> { return [] }
  /** What a playlist or collection holds, in its order (`ChannelBuilder.listItems` finds it in the library). */
  async members(id: string, kind: ChannelBuilder.CandidateKind): Promise<ListMember[]> { return [] }
  /** Wide art for the preview window, falling back to the poster. */
  backdropURL(item: MediaItem): string | null { return this.artworkURL(item.backdropPath ?? item.artworkPath) }
  /**
   * Web: the WebVTT of subtitle track `trackID` of `itemID` when the app draws it over the picture itself (a text subtitle
   * on a server that serves one), else null and the stream burns it in. Answers after `tracks(item)`.
   */
  drawnSubtitleURL(itemID: string, trackID: string): string | null { return null }
  /** Web: a drawn subtitle or none leaves the stream as it is (Jellyfin/Emby ask for subtitle -1 either way), so switching
   *  between them needs no reload. */
  readonly drawsSubtitles: boolean = false
}

/** One entry of a playlist or collection as the server lists it: a film or an episode, or a whole show (a Plex collection
 *  can hold shows). */
export type ListMember = { readonly kind: 'item'; readonly item: MediaItem } | { readonly kind: 'show'; readonly id: string; readonly title: string }
export const ListMember = {
  item: (item: MediaItem): ListMember => ({ kind: 'item', item }),
  show: (id: string, title: string): ListMember => ({ kind: 'show', id, title }),
}

/** Kotlin's sealed MediaServerError: `throw MediaServerError.http(code, body)`, `e instanceof MediaServerError && e.kind === 'http'`. */
export class MediaServerError extends Error {
  private constructor(
    readonly kind: 'unauthorized' | 'http' | 'invalidResponse' | 'notFound' | 'refused',
    readonly errorDescription: string,
    /** http */ readonly code = 0,
    /** http */ readonly body = '',
    /** invalidResponse */ readonly why = '',
    /** notFound */ readonly what = '',
  ) {
    super(errorDescription)
    this.name = 'MediaServerError'
  }
  static unauthorized() { return new MediaServerError('unauthorized', 'Not authorized. Sign in again.') }
  static http(code: number, body: string) { return new MediaServerError('http', `Server returned ${code}`, code, body) }
  static invalidResponse(why: string) { return new MediaServerError('invalidResponse', `Unexpected response: ${why}`, 0, '', why) }
  static notFound(what: string) { return new MediaServerError('notFound', `Not found: ${what}`, 0, '', '', what) }
  /** The server answered and said no (an account's limits, no stream for this device). The sentence is written for the
   *  viewer and is the whole message. */
  static refused(why: string) { return new MediaServerError('refused', why) }
}

/** `URLRequest`, as much of it as the clients use. */
export class URLRequest {
  httpMethod = 'GET'
  httpBody: string | null = null
  readonly headers: { [field: string]: string } = {}
  /** Web: cancels the request, as cancelling the coroutine does in Kotlin (`runCatchingNonCancel` rethrows it). */
  signal: AbortSignal | null = null
  /** false: a redirect fails the request, for a question only the asked address may answer (Kotlin's field; Swift
   *  passes `redirects: false` to `HTTP.json`). */
  followsRedirects = true

  constructor(public url: string, public timeoutInterval = 60) {}

  setValue(value: string | null, forHTTPHeaderField: string) {
    if (value == null) delete this.headers[forHTTPHeaderField]
    else this.headers[forHTTPHeaderField] = value
  }
}

function timeoutError(): Error {
  const e = new Error('The request timed out.')
  e.name = 'TimeoutError'   // an IOException in Kotlin: `runCatchingNonCancel` swallows it, unlike a cancel
  return e
}

/** One ask of a sign-in poll, which goes on for minutes: a request that got no answer (a Wi-Fi blip) or that the server was
 *  too busy for is null, "not yet", so the code on screen stays good. Anything else the server said, an expired code
 *  included, is thrown. */
export async function pollAnswer<T>(ask: () => Promise<T | null>): Promise<T | null> {
  try {
    return await ask()
  } catch (e) {
    if (e instanceof TypeError || (e instanceof Error && e.name === 'TimeoutError')) return null   // how `fetch` and `HTTP.data` say "no answer"
    if (e instanceof MediaServerError && e.kind === 'http' && (e.code === 429 || e.code >= 500)) return null
    throw e
  }
}

/** Minimal shared HTTP helper. Throws `MediaServerError` on non-2xx. */
export const HTTP = {
  /**
   * The response body as text. `timeoutInterval` is the longest wait for the answer or its next bytes (HttpURLConnection's
   * read timeout, URLRequest's), so a big library page on a slow link keeps loading while bytes arrive. Cookies are never sent.
   */
  async data(request: URLRequest): Promise<string> {
    const outer = request.signal
    if (outer?.aborted) throw abortError()
    const ctrl = new AbortController()
    const cancel = () => ctrl.abort()
    outer?.addEventListener('abort', cancel)
    let timedOut = false
    let timer: ReturnType<typeof setTimeout> | undefined
    const arm = () => {
      clearTimeout(timer)
      timer = setTimeout(() => { timedOut = true; ctrl.abort() }, request.timeoutInterval * 1000)
    }
    arm()
    try {
      const r = await fetch(request.url, {
        method: request.httpMethod, headers: request.headers, body: request.httpBody ?? undefined,
        credentials: 'omit', redirect: request.followsRedirects ? 'follow' : 'error', signal: ctrl.signal,
      })
      // An answer from http to an https request: a redirect took the request down, and the token (or the password)
      // with it, in the clear. Swift and Kotlin stop at such a redirect ("insecure redirect"). Not a TypeError: that
      // reads as "never reached the server" here, and the Plex address probe answers one by asking again with the token.
      // ponytail: fetch follows a redirect before the page sees it, so that first request has gone out by now, and only
      // the last hop is seen; refusing the answer stops the requests after it. A page cannot see where a redirect
      // points before following it (redirect: 'manual' hides it).
      if (/^https:/i.test(request.url) && /^http:/i.test(r.url)) throw new Error('insecure redirect')
      arm()
      const body = await readText(r, arm)
      if (!r.ok) {
        // 401 only: a 403 refuses a good token (a Jellyfin access schedule, remote access off, a proxy's block), and
        // `unauthorized` signs the device out and drops its link. Emby's parental controls refuse with a 401 of
        // their own, marked X-Application-Error-Code: ParentalControl.
        // ponytail: fetch hides that header unless the server exposes it to CORS, and Emby does not seem to: on a TV
        // the marked 401 still signs out. Asking again by XMLHttpRequest on a 401 may see it; check on a TV first.
        if (r.status === 401 && r.headers.get('X-Application-Error-Code') !== 'ParentalControl') throw MediaServerError.unauthorized()
        throw MediaServerError.http(r.status, body)
      }
      return body
    } catch (e) {
      throw timedOut ? timeoutError() : e
    } finally {
      clearTimeout(timer)
      outer?.removeEventListener('abort', cancel)
    }
  },

  /**
   * The response parsed with `JSON.parse`, handed to `decode`. A parse failure or a decode failure (missing key, wrong
   * type) is `invalidResponse`, as Swift's Decodable failures are; the message never quotes the body.
   */
  async json<T>(request: URLRequest, decode: (json: unknown) => T): Promise<T> {
    let text = await HTTP.data(request)
    if (text.charCodeAt(0) === 0xfeff) text = text.slice(1)
    try {
      return decode(JSON.parse(text))
    } catch (e) {
      if (e instanceof MediaServerError || isCancellation(e)) throw e
      throw MediaServerError.invalidResponse(e instanceof Error ? e.name : 'Error')
    }
  },
}

/** `r.text()` (UTF-8, a leading BOM dropped), calling `progress` as each chunk arrives. */
async function readText(r: Response, progress: () => void): Promise<string> {
  const reader = r.body?.getReader()
  if (!reader) return r.text()
  const utf8 = new TextDecoder()
  let s = ''
  for (;;) {
    const { done, value } = await reader.read()
    if (done) return s + utf8.decode()
    progress()
    s += utf8.decode(value, { stream: true })
  }
}

function abortError(): Error {
  const e = new Error('The operation was aborted.')
  e.name = 'AbortError'
  return e
}

/** An aborted `fetch` (our `URLRequest.signal`): Kotlin's CancellationException. */
export function isCancellation(e: unknown): boolean {
  return typeof e === 'object' && e !== null && (e as { name?: unknown }).name === 'AbortError'
}

/** Swift `try?` for async calls that must still honour cancellation. */
export async function runCatchingNonCancel<T>(block: () => Promise<T>): Promise<T | null> {
  try {
    return await block()
  } catch (e) {
    if (isCancellation(e)) throw e
    return null
  }
}

/** `URLComponents.queryItems` → "?a=1&b=2", every reserved character percent-encoded (servers decode either way). */
export function queryString(query: readonly (readonly [string, string])[]): string {
  return query.length === 0 ? '' : '?' + query.map(([k, v]) => `${percentEncode(k)}=${percentEncode(v)}`).join('&')
}

/**
 * RFC 3986 unreserved characters stay; everything else is %XX of its UTF-8 bytes, uppercase. A lone surrogate becomes
 * "%3F" ("?"), as Java's URLEncoder writes it, instead of `encodeURIComponent`'s URIError.
 */
export function percentEncode(s: string): string {
  return encodeURIComponent(s.replace(/[\ud800-\udbff](?![\udc00-\udfff])|(?<![\ud800-\udbff])[\udc00-\udfff]/g, '?'))
    .replace(/[!'()*]/g, c => '%' + c.charCodeAt(0).toString(16).toUpperCase())
}
