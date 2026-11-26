' Port of web/src/core/PlexClient.ts for ServerTask: plex.tv PIN and password sign-in, the account's servers and which of
' their addresses answers, the libraries, the items, and the universal transcoder's HLS. Results, not exceptions
' (Http.brs). A PlexServer row is {id, name, baseURL, accessToken, addresses: [{url, local}], owner (PlexServer_owner)}.
' Not on Roku yet: trailers, recently added.

function Plex_headers(token as Dynamic, clientID as String) as Object
    h = {}
    h["Accept"] = "application/json"
    h["X-Plex-Client-Identifier"] = clientID
    h["X-Plex-Product"] = "Rerun Guide"
    h["X-Plex-Version"] = "1.0"
    h["X-Plex-Platform"] = "Roku"
    h["X-Plex-Device"] = Http_deviceName()
    h["X-Plex-Device-Name"] = "Rerun Guide"
    if token <> invalid then h["X-Plex-Token"] = token
    return h
end function

' base + path (+ query), keeping a base's own path prefix and dropping its trailing slash.
function Plex_url(base as String, path as String, query = [] as Object) as String
    b = base
    while Right(b, 1) = "/"
        b = Left(b, Len(b) - 1)
    end while
    return b + path + Http_query(query)
end function

' ---- plex.tv ----

function Plex_signIn(username as String, password as String, clientID as String) as Object
    h = Plex_headers(invalid, clientID)
    h["Content-Type"] = "application/x-www-form-urlencoded"
    body = "login=" + Http_escape(username) + "&password=" + Http_escape(password)
    r = Http_json("POST", "https://plex.tv/api/v2/users/signin", h, body)
    if not r.ok then return r
    if r.value.authToken = invalid then return Http_fail("invalid", "The data couldn’t be read because it isn’t in the correct format.")
    return {ok: true, value: r.value.authToken}
end function

' A 4-character code for plex.tv/link: {id, code}.
function Plex_requestPIN(clientID as String) as Object
    r = Http_json("POST", "https://plex.tv/api/v2/pins", Plex_headers(invalid, clientID), "")
    if not r.ok then return r
    if r.value.id = invalid or r.value.code = invalid then return Http_fail("invalid", "The data couldn’t be read because it isn’t in the correct format.")
    return {ok: true, value: {id: r.value.id, code: r.value.code}}
end function

' The account token once the code has been typed; invalid until then.
function Plex_pollPIN(pin as Object, clientID as String) as Object
    r = Http_json("GET", "https://plex.tv/api/v2/pins/" + iStr(pin.id), Plex_headers(invalid, clientID))
    if not r.ok then
        if r.kind = "http" and r.code = 404 then return Http_fail("notFound", "Not found: PIN expired. Request a new code")
        return r
    end if
    return {ok: true, value: r.value.authToken}
end function

function Plex_resources(token as String, clientID as String) as Object
    return Http_json("GET", "https://plex.tv/api/v2/resources?includeHttps=1&includeRelay=1&includeIPv6=0", Plex_headers(token, clientID))
end function

function Plex_isServer(r as Object) as Boolean
    if r.provides = invalid then return false
    return contains(r.provides.Split(","), "server")
end function

' plex.tv's addresses for a server, best first: LAN before remote before relay, https before http; a LAN connection also
' gets its plain http://address:port unless the server requires secure connections.
function Plex_ranked(r as Object) as Object
    all = []
    conns = r.connections
    if type(conns) <> "roArray" then conns = []
    for each c in conns
        if c.uri <> invalid and Http_host(c.uri) <> invalid then all.Push({rank: Plex_priority(c) * 1000 + all.Count(), url: c.uri, local: isTrue(c.local)})
        if isTrue(c.local) and not isTrue(c.relay) and not isTrue(r.httpsRequired) and c.address <> invalid and c.port <> invalid then
            all.Push({rank: 1000 + all.Count(), url: "http://" + c.address + ":" + iStr(c.port), local: true})
        end if
    end for
    seen = newMap()
    out = []
    for each a in stableSort(all, Plex_byRank)
        if seen[a.url] = invalid then
            seen[a.url] = true
            out.Push({url: a.url, local: a.local})
        end if
    end for
    return out
end function

function Plex_byRank(a as Object, b as Object) as Integer
    return a.rank - b.rank
end function

function Plex_priority(c as Object) as Integer
    p = 1
    if isTrue(c.local) then
        p = 0
    else if isTrue(c.relay) then
        p = 2
    end if
    q = 1
    if c.protocol = "https" then q = 0
    return p * 2 + q
end function

' Whether plex.tv lists `at`'s host and port among the server's connections.
function Plex_lists(r as Object, at as String) as Boolean
    typed = Http_hostPort(at)
    if typed = invalid or type(r.connections) <> "roArray" then return false
    for each c in r.connections
        if Http_hostPort(c.uri) = typed then return true
        if c.address <> invalid and c.port <> invalid and Http_hostPort("http://" + c.address + ":" + iStr(c.port)) = typed then return true
    end for
    return false
end function

' Every address probed at once (GET /identity, no token); the best-ranked one that reports `machineID` wins, so a
' stranger's LAN at the same IP can't stand in for the server. invalid when none does within 4 s (2 s is plenty on a LAN).
function Plex_bestAddress(ranked as Object, machineID as String, clientID as String) as Dynamic
    port = CreateObject("roMessagePort")
    xfers = []
    for i = 0 to ranked.Count() - 1
        x = CreateObject("roUrlTransfer")
        x.SetMessagePort(port)
        x.SetUrl(Plex_url(ranked[i].url, "/identity"))
        if LCase(Left(ranked[i].url, 6)) = "https:" then
            x.SetCertificatesFile("common:/certs/ca-bundle.crt")
            x.InitClientCertificates()
        end if
        h = Plex_headers(invalid, clientID)
        for each k in h
            x.AddHeader(k, h[k])
        end for
        x.AsyncGetToString()
        xfers.Push(x)
    end for
    best = -1
    pendingN = ranked.Count()
    deadline = UpTime(0) + 4
    while pendingN > 0 and best <> 0
        ms = Int((deadline - UpTime(0)) * 1000)
        if ms <= 0 then exit while
        msg = Wait(ms, port)
        if msg = invalid then exit while
        if type(msg) = "roUrlEvent" then
            pendingN = pendingN - 1
            idx = -1
            for i = 0 to xfers.Count() - 1
                if xfers[i].GetIdentity() = msg.GetSourceIdentity() then idx = i
            end for
            if idx >= 0 and msg.GetResponseCode() = 200 then
                j = ParseJson(msg.GetString())
                if j <> invalid and j.MediaContainer <> invalid and j.MediaContainer.machineIdentifier = machineID then
                    if best < 0 or idx < best then best = idx
                end if
            end if
        end if
    end while
    for each x in xfers
        x.AsyncCancel()
    end for
    if best < 0 then return invalid
    return ranked[best].url
end function

' Every server on the account that answers. A shared server's own access token, never the account's.
function Plex_servers(token as String, clientID as String) as Object
    r = Plex_resources(token, clientID)
    if not r.ok then return r
    out = []
    if type(r.value) <> "roArray" then return {ok: true, value: out}
    for each res in r.value
        if Plex_isServer(res) and res.accessToken <> invalid and res.clientIdentifier <> invalid then
            addresses = Plex_ranked(res)
            uri = Plex_bestAddress(addresses, res.clientIdentifier, clientID)
            if uri <> invalid then
                name = res.name
                if name = invalid then name = "Plex"
                out.Push({id: res.clientIdentifier, name: name, baseURL: uri, accessToken: res.accessToken, addresses: addresses, owner: PlexServer_owner(res)})
            end if
        end if
    end for
    return {ok: true, value: out}
end function

' The account's server a typed address names: its /identity (asked without a token) gives the machine, plex.tv must
' list that machine on this account, and the link goes to whichever address plex.tv lists for it answers as that machine.
' Fails with kind "noServer", "notOnAccount" or "unreachable" (the web's AddressError).
function Plex_serverAt(at as String, token as String, clientID as String) as Object
    r = Http_json("GET", Plex_url(at, "/identity"), Plex_headers(invalid, clientID), invalid, 8)
    id = invalid
    if r.ok and r.value.MediaContainer <> invalid then id = r.value.MediaContainer.machineIdentifier
    if id = invalid then return Http_fail("noServer", "No Plex server answered there.")
    res = Plex_resources(token, clientID)
    if not res.ok then return res
    found = invalid
    if type(res.value) = "roArray" then
        for each x in res.value
            if Plex_isServer(x) and x.clientIdentifier = id then found = x
        end for
    end if
    if found = invalid or found.accessToken = invalid then return Http_fail("notOnAccount", "That server isn’t on this Plex account.")
    known = Plex_ranked(found)
    best = Plex_bestAddress(known, id, clientID)
    if best = invalid then return Http_fail("unreachable", "No address answered.")
    name = found.name
    if name = invalid then name = "Plex"
    return {ok: true, value: {id: id, name: name, baseURL: best, accessToken: found.accessToken, addresses: known, owner: PlexServer_owner(found)}}
end function

' ---- Plex Media Server ----

function Plex_get(s as Object, path as String, query = [] as Object, extra = invalid as Dynamic) as Object
    h = Plex_headers(s.token, s.deviceID)
    if extra <> invalid then h.Append(extra)
    return Http_json("GET", Plex_url(s.baseURL, path, query), h)
end function

function Plex_sections(s as Object) as Object
    r = Plex_get(s, "/library/sections")
    if not r.ok then return r
    dirs = []
    mc = r.value.MediaContainer
    if mc <> invalid and type(mc.Directory) = "roArray" then
        for each d in mc.Directory
            if d.key <> invalid and d.type <> invalid then dirs.Push(d)
        end for
    end if
    return {ok: true, value: dirs}
end function

' The server's libraries: [{id, title, kind, itemCount}]; counts (one zero-size page each) only when asked for.
function Plex_libraries(s as Object, withCounts as Boolean) as Object
    r = Plex_sections(s)
    if not r.ok then return r
    out = []
    for each d in r.value
        kind = "other"
        if d.type = "movie" then kind = "movies"
        if d.type = "show" then kind = "shows"
        count = invalid
        if withCounts then
            c = Plex_get(s, "/library/sections/" + d.key + "/all", [], {"X-Plex-Container-Start": "0", "X-Plex-Container-Size": "0"})
            if c.ok and c.value.MediaContainer <> invalid then count = c.value.MediaContainer.totalSize
        end if
        title = d.title
        if title = invalid then title = d.key
        out.Push({id: d.key, title: title, kind: kind, itemCount: count})
    end for
    return {ok: true, value: out}
end function

' The request for one page of a section's items of `type` (1 movie, 2 show, 4 episode), without the Media subtree.
function Plex_pageRequest(s as Object, key as String, typ as Integer, start as Integer) as Object
    h = Plex_headers(s.token, s.deviceID)
    h["X-Plex-Container-Start"] = iStr(start)
    h["X-Plex-Container-Size"] = "500"
    return {url: Plex_url(s.baseURL, "/library/sections/" + key + "/all", [["type", iStr(typ)], ["excludeElements", "Media"]]), headers: h}
end function

' A page's items and the section's total.
function Plex_page(j as Object) as Object
    mc = j.MediaContainer
    items = []
    total = 0
    if mc <> invalid then
        if type(mc.Metadata) = "roArray" then items = mc.Metadata
        if mc.totalSize <> invalid then total = mc.totalSize
    end if
    return {items: items, total: total}
end function

' Every item of `type` in a section, 500 at a time: page 0 learns the total, the rest load 4 at a time
' (Http_jsonPool), joined in page order. f(items, ctx) maps each page as it lands; invalid keeps the items as they are.
function Plex_all(s as Object, key as String, typ as Integer, f as Dynamic, ctx as Dynamic) as Object
    q = Plex_pageRequest(s, key, typ, 0)
    r = Http_json("GET", q.url, q.headers)
    if not r.ok then return r
    first = Plex_page(r.value)
    pager = {f: f, ctx: ctx}
    out = Plex_mapPage(first.items, pager)
    reqs = []
    start = 500
    total = first.total
    if total > 2000000 then total = 2000000   ' a bad server can't make it page without end
    while start < total and first.items.Count() > 0
        reqs.Push(Plex_pageRequest(s, key, typ, start))
        start = start + 500
    end while
    rest = Http_jsonPool(reqs, 4, Plex_pooledPage, pager)
    if not rest.ok then return rest
    for each items in rest.value
        out.Append(items)
    end for
    return {ok: true, value: out}
end function

' The pool's f: a page that landed, mapped.
function Plex_pooledPage(j as Object, pager as Object) as Object
    return Plex_mapPage(Plex_page(j).items, pager)
end function

function Plex_mapPage(items as Object, pager as Object) as Object
    if pager.f = invalid then return items
    f = pager.f
    return f(items, pager.ctx)
end function

function Plex_tags(o as Object, key as String) as Object
    out = []
    if type(o[key]) = "roArray" then
        for each t in o[key]
            if t.tag <> invalid then out.Push(t.tag)
        end for
    end if
    return out
end function

' Every movie and episode in `sections` (invalid = every movie and TV section), in section order.
function Plex_libraryItems(s as Object, sections as Dynamic) as Object
    dirs = []
    if sections = invalid then
        r = Plex_sections(s)
        if not r.ok then return r
        for each d in r.value
            if d.type = "movie" or d.type = "show" then dirs.Push({key: d.key, type: d.type})
        end for
    else
        for each sec in sections
            if sec.kind = "movies" then dirs.Push({key: sec.id, type: "movie"})
            if sec.kind = "shows" then dirs.Push({key: sec.id, type: "show"})
        end for
    end if
    out = []
    for each d in dirs
        if d.type = "movie" then
            r = Plex_all(s, d.key, 1, Plex_movies, d.key)
        else
            ' Genres, cast, rating and the blurb live on the show, not the episode: joined on grandparentRatingKey,
            ' each show's read once.
            shows = Plex_all(s, d.key, 2, invalid, invalid)
            if not shows.ok then return shows
            byKey = newMap()
            for each sh in shows.value
                if sh.ratingKey <> invalid and byKey[sh.ratingKey] = invalid then byKey[sh.ratingKey] = Plex_show(sh)
            end for
            r = Plex_all(s, d.key, 4, Plex_episodes, {byKey: byKey, section: d.key})
        end if
        if not r.ok then return r
        out.Append(r.value)
    end for
    return {ok: true, value: out}
end function

' A page of films as MediaItems.
function Plex_movies(items as Object, section as String) as Object
    out = []
    for each mt in items
        it = Plex_movie(mt, section)
        if it <> invalid then out.Push(it)
    end for
    return out
end function

' A page of episodes as MediaItems, each with its show's (Plex_show by rating key).
function Plex_episodes(items as Object, ctx as Object) as Object
    out = []
    for each e in items
        show = invalid
        if e.grandparentRatingKey <> invalid then show = ctx.byKey[e.grandparentRatingKey]
        it = Plex_episode(e, show, ctx.section)
        if it <> invalid then out.Push(it)
    end for
    return out
end function

' What a show's episodes take from it: its genres, directors, first 6 actors and rating.
function Plex_show(o as Object) as Object
    return {genres: Plex_tags(o, "Genre"), directors: Plex_tags(o, "Director"), actors: prefix(Plex_tags(o, "Role"), 6), contentRating: o.contentRating}
end function

function Plex_runtime(o as Object) as Dynamic
    if o.duration = invalid or o.duration <= 0 then return invalid
    return o.duration / 1000#
end function

function Plex_movie(o as Object, section as String) as Dynamic
    runtime = Plex_runtime(o)
    if runtime = invalid or o.ratingKey = invalid then return invalid
    title = o.title
    if title = invalid then title = "Untitled"
    added = invalid
    if o.addedAt <> invalid then added = o.addedAt * 1#
    viewCount = o.viewCount
    if viewCount = invalid then viewCount = 0
    return MediaItem_new({id: o.ratingKey, kind: "movie", title: MediaItem_title(title, o.editionTitle), year: o.year,
        genres: Plex_tags(o, "Genre"), runtime: runtime, artworkPath: o.thumb, backdropPath: o.art, overview: o.summary,
        contentRating: o.contentRating, directors: Plex_tags(o, "Director"), actors: prefix(Plex_tags(o, "Role"), 6),
        libraryID: section, addedAt: added, watched: viewCount > 0})
end function

function Plex_episode(e as Object, show as Dynamic, section as String) as Dynamic
    runtime = Plex_runtime(e)
    if runtime = invalid or e.ratingKey = invalid then return invalid
    title = e.title
    if title = invalid then title = "Untitled"
    genres = []
    directors = []
    actors = []
    rating = invalid
    if show <> invalid then   ' the show's lists, shared by its episodes as in the other ports: nothing changes them in place
        genres = show.genres
        directors = show.directors
        actors = show.actors
        rating = show.contentRating
    end if
    art = e.grandparentThumb
    if art = invalid then art = e.thumb
    wide = e.grandparentArt
    if wide = invalid then wide = e.art
    added = invalid
    if e.addedAt <> invalid then added = e.addedAt * 1#
    viewCount = e.viewCount
    if viewCount = invalid then viewCount = 0
    return MediaItem_new({id: e.ratingKey, kind: "episode", title: title, seriesTitle: e.grandparentTitle,
        seriesID: e.grandparentRatingKey, season: e.parentIndex, episode: e.index, year: e.year, genres: genres,
        runtime: runtime, artworkPath: art, backdropPath: wide, overview: e.summary, contentRating: rating,
        directors: directors, actors: actors, libraryID: section, addedAt: added, watched: viewCount > 0})
end function

' The first part of /library/metadata/{key} ({id, Stream}); a failure when the item has no playable part.
function Plex_streams(s as Object, key as String) as Object
    r = Plex_get(s, "/library/metadata/" + key)
    if not r.ok then return r
    part = PlexMedia_part(r.value)
    if part = invalid then return Http_fail("notFound", "Not found: media part for " + key)
    if part.id = invalid then return Http_fail("notFound", "Not found: media part for " + key)
    return {ok: true, value: part}
end function

' The item's audio and subtitle tracks (MediaTrack_fromPlex) and its part's id (for the PUT that picks them): {tracks,
' sourceID}.
function Plex_tracks(s as Object, key as String) as Object
    p = Plex_streams(s, key)
    if not p.ok then return p
    out = []
    if type(p.value.Stream) = "roArray" then
        for each st in p.value.Stream
            t = MediaTrack_fromPlex(st)
            if t <> invalid then out.Push(t)
        end for
    end if
    return {ok: true, value: {tracks: out, sourceID: iStr(p.value.id)}}
end function

' The universal transcoder's fMP4 HLS for a rating key, starting at 0 (the player starts at the offset itself). The
' session id is stable per device and purpose, so a reload replaces the old transcode instead of adding one. The guide's
' muted preview is capped at 720p / 4 Mbps.
' `tracks` (a TrackSelection) that isn't the server's default goes first to the part: the transcoder follows the part's
' selected streams, and the only way to pick them is the PUT every official client makes. Side effect: it changes the
' part's default audio and subtitle for this account, server-wide, as choosing a track in Plex's own player does.
' subtitleStreamID=0 clears the subtitle. A failed PUT just means the server's defaults; playback still starts. Then a
' picked subtitle is burned into the picture (subtitles=burn), Off skips them (skipSubtitles=1), the default asks nothing.
' `caption` names the picked subtitle when it goes to Roku as a caption track instead (the render thread's
' captionTrack, MediaTrack_plexCaption): put on the part all the same, then asked as WebVTT segments in the HLS
' (subtitles=auto and a webvtt subtitleProfile target), the video copied where it can be rather than re-encoded.
' captionBurned: the decision says Plex burned it in after all. `pickBack` ("0" for none, "" to leave it) is the part's
' own subtitle pick, put back right after the decision for a caption track the settings chose rather than the viewer:
' the session keeps the track it decided on, its start and a jump that restarts the transcoder included (seen on PMS,
' 2026-11-15), and this account's other Plex apps keep the pick they had. `partID` is the one Plex_tracks found,
' invalid when that failed: then the item is asked for it, and if that fails too the server's tracks play (the web's
' client stops there instead).
function Plex_playbackSource(s as Object, ratingKey as String, session as String, tracks as Object, partID = invalid as Dynamic, caption = "" as String, pickBack = "" as String) as Object
    asCaption = tracks.subtitle.kind = "track" and tracks.subtitle.id = caption
    part = invalid
    if not TrackSelection_isDefault(tracks) then   ' the server's defaults (the guide's preview): nothing to change
        part = partID
        if part = invalid then
            p = Plex_streams(s, ratingKey)
            if p.ok then
                part = iStr(p.value.id)
            else if p.kind = "unauthorized" then
                return p
            else
                print "Plex_playbackSource: the part of " + ratingKey + ": " + p.error
            end if
        end if
        if part <> invalid then
            pick = [["allParts", "1"]]
            if tracks.audioID <> invalid then pick.Push(["audioStreamID", tracks.audioID])
            if tracks.subtitle.kind = "track" then
                pick.Push(["subtitleStreamID", tracks.subtitle.id])
            else if tracks.subtitle.kind = "off" and tracks.subtitle.skip <> true then   ' Subtitle_skip leaves the part's pick
                pick.Push(["subtitleStreamID", "0"])
            end if
            if pick.Count() > 1 then
                sent = Http_send("PUT", Plex_url(s.baseURL, "/library/parts/" + part, pick), Plex_headers(s.token, s.deviceID), "")
                if not sent.ok then print "Plex_playbackSource: select streams on part " + part + ": " + sent.error
            end if
        end if
    end if
    profile = "add-transcode-target(type=videoProfile&context=streaming&protocol=hls&container=mp4&videoCodec=" + Http_videoCodecs() + "&audioCodec=" + Http_audioCodecs() + ")"
    if asCaption then profile = profile + "+add-transcode-target(type=subtitleProfile&context=streaming&protocol=hls&container=webvtt&subtitleCodec=webvtt)"
    cap = s.maxBitrateKbps
    if session = "preview" and (cap <= 0 or cap > 4000) then cap = 4000
    query = [["path", "/library/metadata/" + ratingKey], ["mediaIndex", "0"], ["partIndex", "0"], ["protocol", "hls"],
        ["directPlay", "0"], ["directStream", "1"], ["fastSeek", "1"], ["offset", "0"], ["session", s.deviceID + "-" + session],
        ["X-Plex-Client-Identifier", s.deviceID], ["X-Plex-Token", s.token], ["X-Plex-Platform", "Roku"],
        ["X-Plex-Product", "Rerun Guide"], ["X-Plex-Version", "1.0"], ["X-Plex-Client-Profile-Extra", profile]]
    if cap > 0 then
        query.Push(["maxVideoBitrate", iStr(cap)])
        if cap <= 4000 then query.Push(["videoResolution", "1280x720"]) else query.Push(["videoResolution", "1920x1080"])
    end if
    if asCaption then
        query.Push(["subtitles", "auto"])
    else if tracks.subtitle.kind = "track" then
        query.Push(["subtitles", "burn"])
    else if tracks.subtitle.kind = "off" then
        query.Push(["skipSubtitles", "1"])
    end if
    ' PMS 1.43 can answer start.m3u8 with 400 unless this client asked for a decision first, as every official client does.
    ' The answer says what Plex made of a caption track (PlexDecision_burned); a failed or unreadable one counts as asked.
    decisionURL = Plex_url(s.baseURL, "/video/:/transcode/universal/decision", query)
    d = Http_json("GET", decisionURL, {"Accept": "application/json"}, invalid, 10)
    if asCaption and d.ok and part <> invalid then
        ' No subtitle in the decision: the pick wasn't on the part as Plex decided (an older load of this program put its
        ' pick back meanwhile). Once more.
        if not PlexDecision_hasSubtitle(d.value) then
            Plex_pickSubtitle(s, part, caption)
            d = Http_json("GET", decisionURL, {"Accept": "application/json"}, invalid, 10)
        end if
    end if
    burned = false
    if asCaption and d.ok then burned = PlexDecision_burned(d.value)
    pickedBack = false
    if asCaption and pickBack <> "" and part <> invalid then pickedBack = Plex_pickSubtitle(s, part, pickBack).ok
    return {ok: true, value: {url: Plex_url(s.baseURL, "/video/:/transcode/universal/start.m3u8", query), startsAtOffset: false, format: "hls", captionBurned: burned, pickedBack: pickedBack}}
end function

' The part's subtitle pick (`id`, "0" for none) with no stream asked: the pick put back after a decision
' (Plex_playbackSource), or the viewer's pick of the caption track the stream on screen carries already (setTracks).
function Plex_pickSubtitle(s as Object, part as String, id as String) as Object
    r = Http_send("PUT", Plex_url(s.baseURL, "/library/parts/" + part, [["allParts", "1"], ["subtitleStreamID", id]]), Plex_headers(s.token, s.deviceID), "")
    if not r.ok then print "Plex_pickSubtitle: part " + part + ": " + r.error
    return r
end function

function Plex_stopPlayback(s as Object, session as String) as Object
    Http_send("GET", Plex_url(s.baseURL, "/video/:/transcode/universal/stop", [["session", s.deviceID + "-" + session]]), Plex_headers(s.token, s.deviceID), invalid, 10)
    return {ok: true, value: invalid}
end function

' Plex's own "mark as played".
function Plex_markWatched(s as Object, item as Object) as Object
    return Http_send("PUT", Plex_url(s.baseURL, "/:/scrobble", [["identifier", "com.plexapp.plugins.library"], ["key", item.id]]), Plex_headers(s.token, s.deviceID), "")
end function
