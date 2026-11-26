' The render thread's side of web/src/core/MediaServer.ts and the clients: roUrlTransfer isn't allowed on the render
' thread, so every server call runs in a ServerTask (components/ServerTask.brs, one task per request) and answers a
' named continuation here. The Sample station answers at once, on this thread.
' m.server is the client's settings (ServerTask builds its client from them): {kind, serverName, baseURL, token,
' userID, deviceID, maxBitrateKbps, addresses, machineID}.

function Server_make(cfg as Object, token as String, devID as String, maxBitrateKbps as Integer) as Object
    return {kind: cfg.kind, serverName: cfg.name, baseURL: cfg.baseURL, token: token, userID: cfg.userID, deviceID: devID,
            maxBitrateKbps: maxBitrateKbps, addresses: cfg.addresses, machineID: cfg.machineID}
end function

' Ask a ServerTask for `op` with `args` (m.server rides along as args.server). `onDone(r, ctx)` runs here with
' {ok, value} or {ok: false, error (one short user-safe line), kind ("unauthorized", "notFound", "unreachable", ...)};
' invalid for a call whose answer nobody needs (stopPlayback, markWatched).
sub request(op as String, args as Object, onDone as Dynamic, ctx = invalid as Dynamic)
    if ctx = invalid then ctx = {}
    m.requestSerial = m.requestSerial + 1
    id = "request" + iStr(m.requestSerial)
    t = CreateObject("roSGNode", "ServerTask")
    t.id = id
    if args.server = invalid and m.server <> invalid then args.server = m.server
    args.deviceID = deviceID()
    t.request = {op: op, args: args}
    t.ObserveField("response", "onServerResponse")
    m.pending[id] = {onDone: onDone, ctx: ctx, task: t}
    t.control = "RUN"
end sub

sub onServerResponse(e as Object)
    id = e.GetNode()
    p = m.pending[id]
    if p = invalid then return
    m.pending.Delete(id)
    r = e.GetData()
    if type(r) <> "roAssociativeArray" then r = {ok: false, error: "The operation couldn’t be completed.", kind: "invalid"}
    if not r.ok and r.kind = "unauthorized" and p.ctx.signsOut = true then serverUnauthorized()
    ' Called through a local, never as p.onDone(...): that would make `m` the pending record inside the continuation.
    f = p.onDone
    if f <> invalid then f(r, p.ctx)
    render()
end sub

' A dead token: the device is signed out, with a toast that says so.
sub serverUnauthorized()
    name = "The server"
    if m.server <> invalid then name = serverKindName(m.server.kind)
    msg = name + " signed this device out. Sign in again."
    toast(msg)
    signOut()
end sub

' The server's libraries: onDone(r) with r.value [{id, title, kind, itemCount}].
sub serverLibraries(onDone as Function, ctx as Object)
    if m.server.kind = "demo" then
        onDone({ok: true, value: DemoServer_libraries()}, ctx)
        return
    end if
    ctx.signsOut = true
    request("libraries", {}, onDone, ctx)
end sub

' ---- The worker (components/LineupWorker.*): the library, the lineup and the day schedules live on its thread ----
' Asks go out as worker.ask (a copy, no rendezvous); answers come back through roRenderThreadQueue to onWorker.

' Once, from init: the queue and its handler, then the worker.
sub Worker_init()
    m.workerEpoch = 0
    m.workerQueue = CreateObject("roRenderThreadQueue")
    m.workerQueue.AddMessageHandler("worker", "onWorker")
    Worker_start()
end sub

' A new worker: answers from an earlier one (a different epoch) are dropped, and lineup versions start over.
sub Worker_start()
    m.workerEpoch = m.workerEpoch + 1
    m.workerReady = false
    m.workerOutbox = []
    m.lineupV = 0
    w = CreateObject("roSGNode", "LineupWorker")
    w.epoch = m.workerEpoch
    w.ObserveField("state", "onWorkerState")
    w.control = "RUN"
    m.worker = w
end sub

' Asks set before the worker observes its field would be lost: they wait here for its ready.
sub workerAsk(a as Object)
    if m.workerReady then m.worker.ask = a else m.workerOutbox.Push(a)
end sub

' The worker never returns; if it stopped anyway, a new one loads the library again from the cache.
sub onWorkerState(e as Object)
    s = e.GetData()
    if (s <> "stop" and s <> "done") or e.GetRoSGNode().epoch <> m.workerEpoch then return
    print "worker stopped: starting another"
    Worker_start()
    if m.server <> invalid then loadLibrary(true, false)
end sub

' Load the library on the worker: the cached index first at launch (its lineup with today and tomorrow, then the
' server's, unless the cache is under six hours old), or straight from the server (`force`: Building, Settings >
' Rebuild, a deep link on a fresh install). A newer load or a sign-out supersedes this one (libraryGen).
sub loadLibrary(cacheFirst as Boolean, force as Boolean)
    if m.server = invalid then return
    m.libraryGen = m.libraryGen + 1
    m.libraryLoading = true
    m.libraryError = invalid
    workerAsk({op: "load", gen: m.libraryGen, link: Server_link(m.persisted.serverConfig), server: m.server,
        sectionIDs: m.persisted.selectedLibraryIDs, edits: editPairs(), custom: m.persisted.customChannels,
        editSerial: m.editSerial, cacheFirst: cacheFirst, force: force, progressive: m.screen = "building"})
end sub

function linkIsCurrent(link as Dynamic) as Boolean
    return link <> invalid and m.persisted.serverConfig <> invalid and Server_link(m.persisted.serverConfig) = link
end function

' Every answer from the worker. The handler only delegates: the simulator's engine fails a bare `return` in a queue
' handler ("Return must return a value"), so the work and its early returns are in Worker_take.
sub onWorker(data as Dynamic, info as Object)
    if type(data) = "roAssociativeArray" then
        Worker_take(data)
        render()
    else   ' the worker only posts AAs: anything else is logged with the queue's info and dropped
        print "worker: unexpected message "; type(data); " "; info
    end if
end sub

sub Worker_take(data as Object)
    if data.epoch <> m.workerEpoch then return
    k = data.kind
    if k = "ready" then
        m.workerReady = true
        for each a in m.workerOutbox
            m.worker.ask = a
        end for
        m.workerOutbox = []
        return
    end if
    if k = "lineup" then
        if data.load <> invalid then onLoadDone(data.load, data.link)
        takeLineup(data)
    else if k = "day" then
        if data.lv = m.lineupV and not m.awaitEdit then
            m.days[iStr(data.p.day)] = data.p
            pruneDays(Time_addDays(Time_startOfDay(Time_now()), -1))
            m.daysVersion = m.daysVersion + 1
            keepFocus()
        end if
    else if k = "titles" then
        if linkIsCurrent(data.link) then
            m.titleIndex = {entries: data.entries}
            if m.searchQuery <> "" then setSearchQuery(m.searchQuery)   ' typed before the titles came
        end if
    else if k = "loaded" then
        onLoadDone(data, data.link)
    else if k = "failed" then
        print "worker: "; data.op; " failed: "; data.detail
        m.daysAsked = newMap()   ' a day the failure kept from being sent is asked for again
        if data.op = "day" or data.op = "tick" then m.askBackoffUntil = UpTime(0) + 30
    end if
end sub

' A lineup version: taken when it is newer, of the signed-in link, and has every edit made here. On Building only
' the current load's (Back and Continue again: the earlier load's lineup lands nowhere).
sub takeLineup(data as Object)
    if data.lv <= m.lineupV or data.editSerial < m.editSerial or not linkIsCurrent(data.link) then return
    if m.screen = "building" and (data.load = invalid or data.load.gen <> m.libraryGen) then return
    m.lineupV = data.lv
    m.awaitEdit = false
    m.autoDefinitions = data.auto
    m.libraryCounts = data.counts
    setChannels(data.meta)
    for each p in data.days
        m.days[iStr(p.day)] = p
    end for
    ' The worker sends tomorrow after every lineup, and today after one without it: not asked for again.
    t = Time_startOfDay(Time_now())
    m.daysAsked[iStr(Time_addDays(t, 1))] = data.lv
    if data.days.Count() = 0 then m.daysAsked[iStr(t)] = data.lv
    keepFocus()
    if m.screen = "building" then revealBuild()
    if m.screen = "guide" then holdForLaunch()
end sub

' A focus on a slot the new lineup lacks stays on its channel, on the cell at the same time (a launch snapshot resolved
' the day before, a refresh). Not while its day is on its way: the slot may come back with it.
sub keepFocus()
    k = m.focused
    if k = invalid or not dayReady(k.start) or programAt(k) <> invalid then return
    ch = findChannel(k.channelID)
    if ch = invalid then return
    c = cellAt(ch, k.start, windowStart(Time_now()))
    if c <> invalid then m.focused = c
end sub

' The worker finished a load: {gen, ok, sections} or {gen, ok: false, error, errKind}.
sub onLoadDone(r as Object, link as Dynamic)
    if not r.ok and r.errKind = "unauthorized" and linkIsCurrent(link) then
        serverUnauthorized()
        return
    end if
    if r.gen <> m.libraryGen then return
    m.libraryLoading = false
    if not r.ok then
        m.libraryError = r.error
        if r.bare = true then   ' a snapshot with no library behind it: the error shows, as at a launch without one
            setChannels([])
            m.awaitEdit = false
        end if
        if m.channels.Count() > 0 then toast(r.error)   ' the cache is on screen, so the guide's empty line never shows
        m.rebuildToast = false
        return
    end if
    if r.sections <> invalid then m.librarySections = r.sections
    if m.rebuildToast = true then
        m.rebuildToast = false
        toast("Channels rebuilt. Your edits and custom channels stayed put.")
    end if
end sub

' The audio and subtitle tracks of `item`, for the watch player's banner: onDone(r) with r.value [MediaTrack] ([] for the
' Sample station). The servers say more about the item, which the web's client keeps: Jellyfin and Emby its
' MediaSourceId and which subtitles are text, Plex its part's id. Each request here is a new task, so it is kept on this
' thread (m.sourceIDs, m.textSubtitles), for playbackSource and drawnSubtitleURL.
sub serverTracks(item as Object, onDone as Function, ctx as Object)
    if m.server = invalid or m.server.kind = "demo" then
        onDone({ok: true, value: []}, ctx)
        return
    end if
    request("tracks", {item: item}, onTracks, {itemID: item.id, onDone: onDone, ctx: ctx})
end sub

sub onTracks(r as Object, ctx as Object)
    f = ctx.onDone
    if not r.ok then
        f(r, ctx.ctx)
        return
    end if
    if r.value.sourceID <> invalid then m.sourceIDs[ctx.itemID] = r.value.sourceID
    if r.value.textSubtitles <> invalid then m.textSubtitles[ctx.itemID] = r.value.textSubtitles
    f({ok: true, value: r.value.tracks}, ctx.ctx)
end sub

' Jellyfin and Emby: the app draws their text subtitles (drawnSubtitleURL). Plex burns every subtitle into the picture
' but the caption track it sends Roku (captionTrack), which Roku draws.
function drawsSubtitles() as Boolean
    if m.server = invalid then return false
    return m.server.kind = "jellyfin" or m.server.kind = "emby"
end function

' The WebVTT the app draws for subtitle `trackID` of `itemID`, or invalid when the app doesn't draw it: the server burns
' it into the picture (an image subtitle, text in a script the fonts lack, any on Plex but its caption track, which Roku
' draws) or the item's tracks aren't in yet.
function drawnSubtitleURL(itemID as String, trackID as String) as Dynamic
    if not drawsSubtitles() then return invalid
    index = toIntOrNull(trackID)
    sid = m.sourceIDs[itemID]
    text = m.textSubtitles[itemID]
    if index = invalid or sid = invalid or text = invalid then return invalid
    if not contains(text, iStr(index)) then return invalid
    s = m.server
    return s.baseURL + "/Videos/" + itemID + "/" + sid + "/Subtitles/" + iStr(index) + "/Stream.vtt?api_key=" + encodeURIComponent(s.token)
end function

' What the player loads for `item` from `offset` seconds in: onDone(r) with r.value {url, startsAtOffset, loop}.
' `session` is "preview" (the guide's window) or "watch"; `tracks` the TrackSelection to ask for, invalid for the
' server's defaults.
sub playbackSource(item as Object, offset as Double, session as String, onDone as Function, ctx as Object, tracks = invalid as Dynamic)
    if m.server = invalid then
        onDone({ok: false, error: "Could not connect to the server.", kind: "unreachable"}, ctx)
        return
    end if
    if m.server.kind = "demo" then   ' a fixed ~10 min sample that starts at its own beginning; the player loops it
        onDone({ok: true, value: {url: DemoServer_playbackURL(), startsAtOffset: true, loop: true, format: "hls"}}, ctx)
        return
    end if
    caption = ""   ' Plex's caption track, asked as WebVTT segments instead of burned in (captionTrack)
    pickBack = ""   ' the part's own subtitle pick, put back once Plex has decided ("0" for none, "" to leave the PUT's)
    if tracks <> invalid and m.server.kind = "plex" then
        caption = captionTrack(item.id, tracks)
        ' A caption track the settings chose under Roku's captions, not the viewer in the banner, leaves the part's pick
        ' as it was, so this account's other Plex apps don't start showing it (the session keeps the track it decided on).
        if caption <> "" and not subtitlePicked(item.id) then
            pickBack = "0"
            for i = 0 to m.playbackTracks.Count() - 1   ' this item's: captionTrack checked
                t = m.playbackTracks[i]
                if t.kind = "subtitle" and isTrue(t.isSelected) then pickBack = t.id
            end for
            if pickBack = caption then pickBack = ""   ' already the part's pick
        end if
        ' The PUT makes it the part's pick (trackSelection's Plex skip), unless it is put back.
        if tracks.subtitle.kind = "track" and pickBack = "" then m.plexPut[item.id] = tracks.subtitle.id
    end if
    stopID = invalid
    if m.playSessions <> invalid then stopID = m.playSessions[session]
    wrap = {signsOut: true, session: session, onDone: onDone, ctx: ctx}
    if pickBack <> "" then wrap.put = {itemID: item.id, id: caption}   ' recorded if the answer says the pick didn't go back
    request("playbackSource", {item: item, offset: offset, session: session, stopID: stopID, tracks: tracks,
        sourceID: m.sourceIDs[item.id], textSubtitles: m.textSubtitles[item.id], captionTrack: caption, pickBack: pickBack}, onPlaybackSource, wrap)
end sub

' Each request is a new task, so the transcode a Jellyfin or Emby load started (its PlaySessionId) is kept here, for
' the next load or stopPlayback of that session to end.
sub onPlaybackSource(r as Object, ctx as Object)
    if m.playSessions = invalid then m.playSessions = {}
    if r.ok then m.playSessions[ctx.session] = r.value.playSessionId
    if ctx.put <> invalid and not (r.ok and r.value.pickedBack = true) then m.plexPut[ctx.put.itemID] = ctx.put.id   ' the PUT's pick stayed on the part
    f = ctx.onDone
    f(r, ctx.ctx)
end sub

' Best-effort: the server's transcode for `session` can stop now.
sub stopPlayback(session as String)
    if m.server = invalid or m.server.kind = "demo" then return
    stopID = invalid
    if m.playSessions <> invalid then
        stopID = m.playSessions[session]
        m.playSessions.Delete(session)
    end if
    request("stopPlayback", {session: session, stopID: stopID}, invalid)
end sub

' A program started from its beginning played to 90%: marked watched on the server. No-op for the Sample station.
sub markWatched(item as Object)
    if m.server = invalid or m.server.kind = "demo" then return
    request("markWatched", {item: item}, invalid)
end sub

' Absolute, authenticated URL for a server-relative artwork path, or "" (the Sample station has none).
function artworkURL(path as Dynamic, w = 600 as Integer, h = 400 as Integer) as String
    s = m.server
    if s = invalid or path = invalid or path = "" or s.kind = "demo" then return ""
    if s.kind = "plex" then
        return s.baseURL + "/photo/:/transcode?width=" + iStr(w) + "&height=" + iStr(h) + "&minSize=1&url=" + encodeURIComponent(path) + "&X-Plex-Token=" + encodeURIComponent(s.token)
    end if
    ' Emby and Jellyfin: the path is "Items/{id}/Images/{type}"; the token rides in the query (an image request has no headers).
    sep = "?"
    if Instr(1, path, "?") > 0 then sep = "&"
    return s.baseURL + "/" + path + sep + "maxWidth=" + iStr(w) + "&quality=90&api_key=" + encodeURIComponent(s.token)
end function

' Wide art for the preview window, falling back to the poster.
function backdropURL(item as Object) as String
    p = item.backdropPath
    if p = invalid then p = item.artworkPath
    return artworkURL(p, 1280, 720)
end function

' RFC 3986 unreserved characters stay; everything else is %XX of its UTF-8 bytes (roUrlTransfer isn't allowed here).
function encodeURIComponent(s as String) as String
    ba = CreateObject("roByteArray")
    ba.FromAsciiString(s)
    hexd = "0123456789ABCDEF"
    out = ""
    for i = 0 to ba.Count() - 1
        b = ba[i]
        if (b >= 48 and b <= 57) or (b >= 65 and b <= 90) or (b >= 97 and b <= 122) or b = 45 or b = 46 or b = 95 or b = 126 then
            out = out + Chr(b)
        else
            out = out + "%" + Mid(hexd, b \ 16 + 1, 1) + Mid(hexd, b mod 16 + 1, 1)
        end if
    end for
    return out
end function
