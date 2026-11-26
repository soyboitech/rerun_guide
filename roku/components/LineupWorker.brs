' The app's one long-lived worker. It owns the library, the resolved channels (with their tape memos), the day
' schedules and the Search index for the app's lifetime, and answers the render thread with freshly built copies only:
' the channel meta, day projections and the title entries. Nothing here reads or writes a field of m.top after start.
' Asks (render thread: worker.ask = {...}; each set is one event on this thread's port, in order):
'   load {gen, link, server, sectionIDs, edits, custom, editSerial, cacheFirst, force, progressive}
'   day {lv, day}     edits {serial, edits, custom, id}     trim {}     reset {}
' Answers (roRenderThreadQueue "worker", moved; every one carries `epoch` and `kind`):
'   ready {}   lineup {lv, editSerial, link, meta, auto, counts, days, load}   day {lv, p}   titles {link, entries}
'   loaded {gen, link, ok: false, error, errKind}   failed {op, detail}
' Files (cachefs:): library.json, the library cache (app/Store.brs), and lineup.json, the launch snapshot.

sub init()
    m.top.functionName = "W_serve"
end sub

sub W_serve()
    m.epoch = m.top.epoch   ' read once
    m.port = CreateObject("roMessagePort")
    m.top.ObserveField("ask", m.port)
    m.queue = CreateObject("roRenderThreadQueue")
    m.lv = 0
    m.editSerial = 0
    m.edits = newMap()
    m.custom = []
    m.deferred = []
    W_clear()
    GetGlobalAA().httpPump = W_pump   ' Http_send and Http_jsonPool call it while pages are on their way
    ' An ask set before the port observed the field is lost: the render thread holds its asks until this.
    W_post({kind: "ready"})
    while true
        if m.deferred.Count() > 0 then
            a = m.deferred.Shift()
        else
            a = invalid
            msg = Wait(60000, m.port)
            if type(msg) = "roSGNodeEvent" then a = msg.GetData()
        end if
        if type(a) = "roAssociativeArray" and a.op <> invalid then W_run(a)
        W_tickSafe()
    end while
end sub

' One ask, its errors caught: a load that throws ends as a failed load, anything else as `failed`.
sub W_run(a as Object)
    try
        W_handle(a)
    catch e
        if a.op = "load" then
            W_post({kind: "loaded", gen: a.gen, link: a.link, ok: false, error: "The operation couldn’t be completed.", errKind: "invalid", bare: m.chans = invalid})
        else
            W_post({kind: "failed", op: a.op, detail: e.message})
        end if
    end try
end sub

sub W_tickSafe()
    try
        W_tick()
    catch e
        W_post({kind: "failed", op: "tick", detail: e.message})
    end try
end sub

' While library pages are on their way (Http_send every 100 ms, Http_jsonPool after each wait): days, edits and trims
' are answered now, against the lineup on screen; a newer load or a reset, and everything asked after it, waits its
' turn and stops the fetch (true).
function W_pump() as Boolean
    ' Asks left behind the load now running were asked during it: answered now, up to a newer load or a reset. (Left
    ' there, they would make this load's own fetch read as superseded and end it without a word.)
    while m.deferred.Count() > 0
        op = m.deferred[0].op
        if op = "load" or op = "reset" then exit while
        W_run(m.deferred.Shift())
    end while
    while true
        msg = m.port.GetMessage()
        if msg = invalid then exit while
        if type(msg) = "roSGNodeEvent" then
            a = msg.GetData()
            if type(a) = "roAssociativeArray" and a.op <> invalid then
                if m.deferred.Count() > 0 or a.op = "load" or a.op = "reset" then m.deferred.Push(a) else W_run(a)
            end if
        end if
    end while
    W_tickSafe()
    return m.deferred.Count() > 0
end function

sub W_clear()
    m.lib = invalid
    m.libLink = invalid
    m.index = invalid
    m.titles = invalid
    m.titlesSent = false
    m.chans = invalid
    m.auto = []
    m.counts = {films: 0, shows: 0}
    m.days = newMap()
    m.pushed = 0#
    m.snapTomorrow = false   ' a snapshot's tomorrow is on screen: the next lineup brings both days
end sub

sub W_handle(a as Object)
    op = a.op
    if op = "load" then
        W_load(a)
    else if op = "day" then
        if m.chans <> invalid and a.lv = m.lv then W_post({kind: "day", lv: m.lv, p: W_projection(a.day * 1#)})
    else if op = "edits" then
        W_edits(a)
    else if op = "trim" then
        W_prune(Time_startOfDay(Time_now()))
    else if op = "reset" then
        W_clear()
        LibraryCache_clear()   ' after any load ahead of this ask has written it
    end if
end sub

sub W_post(msg as Object)
    msg.epoch = m.epoch
    m.queue.PostMessage("worker", msg)
end sub

' ---- The library and the lineup ----

' Launch (cacheFirst): the last launch's snapshot when it is this one's, then the cached library's lineup with today
' and tomorrow, before any refresh starts, so the guide never waits on the network. Building (progressive): the meta
' first, so the board fills while today schedules.
sub W_load(a as Object)
    W_setEdits(a)
    link = a.link
    demo = a.server.kind = "demo"
    if a.cacheFirst = true and not demo and m.libLink <> link then
        try
            W_snapshot(link)
        catch e
            print "snapshot skipped: "; e.message
        end try
        cached = LibraryCache_load(link)   ' a Roku-written cache is merged already: no Duplicates_merge again
        if cached <> invalid then
            W_setLibrary(cached, link)
            cached = invalid   ' m.lib holds it now: a refresh below can free it
            W_post({kind: "titles", link: link, entries: Lineup_titles(m.titles)})   ' Search works under a snapshot's lineup
            m.titlesSent = true
            W_rebuild()
            age = LibraryCache_age()
            fresh = a.force <> true and age >= 0 and age < 6 * 3600
            if fresh then
                ' A cache from before stamps is saved once more, so the next launch has a snapshot.
                W_publish({gen: a.gen, ok: true}, false, Store_get("libraryStamp") = invalid)
                return
            end if
            W_publish(invalid, false)   ' the refresh below ends the load
        end if
    end if
    if demo then r = W_demoLibrary(a.sectionIDs) else r = Server_loadLibrary(a.server, a.sectionIDs)
    if not r.ok then
        ' bare: no lineup here behind whatever is on screen (a snapshot's): the render thread shows the error instead
        if r.kind <> "cancelled" then W_post({kind: "loaded", gen: a.gen, link: link, ok: false, error: r.error, errKind: r.kind, bare: m.chans = invalid})
        return
    end if
    sections = []
    for each s in r.value.sections
        if s.itemCount = invalid or s.itemCount <> 0 then sections.Push(s)
    end for
    W_setLibrary(r.value.items, link)
    W_rebuild()
    W_publish({gen: a.gen, ok: true, sections: sections}, a.progressive = true, not demo)
end sub

function W_demoLibrary(ids as Dynamic) as Object
    items = []
    for each it in DemoServer_items()
        if ids = invalid or contains(ids, it.libraryID) then items.Push(it)
    end for
    return {ok: true, value: {sections: DemoServer_libraries(), items: items}}
end function

' The edits arrive as [[channel id, edit]] pairs: a case-sensitive map does not survive the crossing.
sub W_setEdits(a as Object)
    if type(a.edits) = "roArray" then
        m.edits = newMap()
        for each pr in a.edits
            m.edits[pr[0]] = pr[1]
        end for
    end if
    if type(a.custom) = "roArray" then m.custom = a.custom
    s = a.editSerial
    if s = invalid then s = a.serial
    if s <> invalid and s > m.editSerial then m.editSerial = s
end sub

sub W_setLibrary(items as Object, link as String)
    m.lib = items
    m.libLink = link
    m.index = CB_index(items)
    m.titles = TitleSearch_index(items)
    m.titlesSent = false
    films = 0
    shows = newMap()
    for each it in items
        if it.kind = "movie" then
            films = films + 1
        else
            k = it.seriesID
            if k = invalid then k = it.seriesTitle
            if k = invalid then k = it.title
            shows[k] = true
        end if
    end for
    m.counts = {films: films, shows: shows.Count()}
end sub

' Resolve the lineup again; channels whose tape didn't change keep the year's walk.
sub W_rebuild()
    old = m.chans
    r = resolveChannels(m.lib, [], m.edits, m.custom, Time_now(), m.index)
    if old <> invalid then Lineup_keepMemos(old, r.channels)
    m.chans = r.channels
    m.auto = r.auto
    m.days = newMap()
end sub

' Publish the lineup as a new version: the meta with today in the same message (progressive, for Building: the meta
' alone, today right after it), then tomorrow. `load` ends the render thread's load of that gen. The title entries
' follow once per library. `saveCache`: the library cache is written once today is out (the guide is up), before
' the snapshot, which carries its stamp.
sub W_publish(load as Dynamic, progressive as Boolean, saveCache = false as Boolean)
    m.lv = m.lv + 1
    t = Time_startOfDay(Time_now())
    both = m.snapTomorrow and not progressive   ' the snapshot's tomorrow is on screen: replaced in this message, not dropped
    m.snapTomorrow = false
    msg = {kind: "lineup", lv: m.lv, editSerial: m.editSerial, link: m.libLink, meta: Lineup_meta(m.chans),
           auto: Lineup_copy(m.auto), counts: {films: m.counts.films, shows: m.counts.shows}, days: [], load: load}
    if not progressive then msg.days.Push(W_projection(t))
    if both then msg.days.Push(W_projection(Time_addDays(t, 1)))
    W_post(msg)
    if progressive then W_post({kind: "day", lv: m.lv, p: W_projection(t)})
    if saveCache then W_saveLibrary()
    if not both then W_post({kind: "day", lv: m.lv, p: W_projection(Time_addDays(t, 1))})
    m.pushed = t
    if not m.titlesSent then
        W_post({kind: "titles", link: m.libLink, entries: Lineup_titles(m.titles)})
        m.titlesSent = true
    end if
    W_snapshotWrite()
end sub

' A write that throws leaves no age and no stamp, as a failed one does: no snapshot of this lineup goes out under the
' last cache's stamp, and the load it follows still ends as it should.
sub W_saveLibrary()
    try
        LibraryCache_save(m.lib, m.libLink)
    catch e
        Store_delete("libraryCachedAt")
        Store_delete("libraryStamp")
        print "library cache not written: "; e.message
    end try
end sub

' ---- The launch snapshot (cachefs:/lineup.json; its keys are Snapshot_keys) ----

' Posted as the next lineup version, with today and then tomorrow, when it is this launch's to the key and holds today.
sub W_snapshot(link as String)
    if not CreateObject("roFileSystem").Exists("cachefs:/lineup.json") then return
    raw = ReadAsciiFile("cachefs:/lineup.json")
    snap = Snapshot_take(ParseJson(raw), W_snapshotKeys(link), Time_startOfDay(Time_now()))
    if snap = invalid then return
    m.lv = m.lv + 1
    W_post({kind: "lineup", lv: m.lv, editSerial: m.editSerial, link: link, meta: snap.meta, auto: snap.auto,
            counts: snap.counts, days: [snap.today], load: invalid})
    if snap.tomorrow <> invalid then W_post({kind: "day", lv: m.lv, p: snap.tomorrow})
    m.snapTomorrow = snap.tomorrow <> invalid
end sub

' Once a lineup version or a new day has gone out: today and tomorrow, for the next launch. Never for the Sample
' station, nor for a library the cache holds no stamp for (a failed write, or a cache from an earlier build).
sub W_snapshotWrite()
    if startsWith(m.libLink, "demo|") then return
    try
        keys = W_snapshotKeys(m.libLink)
        if keys.libStamp <> invalid then
            t = Time_startOfDay(Time_now())
            raw = FormatJson(Snapshot_make(keys, m.chans, m.auto, m.counts, [W_projection(t), W_projection(Time_addDays(t, 1))]))
            WriteAsciiFile("cachefs:/lineup.json", raw)
        end if
    catch e
        print "snapshot not written: "; e.message   ' a load or an edit it follows still ends as it should
    end try
end sub

' This build, the link, the library cache's stamp, the edits as this thread holds them, the device's time zone now.
function W_snapshotKeys(link as String) as Object
    ai = CreateObject("roAppInfo")
    app = ai.GetVersion() + "+" + ai.GetValue("build_stamp")   ' build.mjs stamps every package
    zone = CreateObject("roDeviceInfo").GetTimeZone()
    return Snapshot_keys(app, link, Store_get("libraryStamp"), m.edits, m.custom, zone)
end function

' A lineup-day of the current lineup, scheduled once and kept here.
function W_projection(day as Double) as Object
    d = Time_startOfDay(day)
    return Projection_make(m.chans, W_schedule(d), d, m.titles.entryOf)
end function

function W_schedule(d as Double) as Object
    k = iStr(d)
    all = m.days[k]
    if all = invalid then
        all = GuideGenerator_scheduleLineup(m.chans, d)
        m.days[k] = all
    end if
    return all
end function

' Midnight: the new tomorrow goes out without being asked; days before yesterday go.
sub W_tick()
    if m.chans = invalid then return
    t = Time_startOfDay(Time_now())
    if t = m.pushed then return
    m.pushed = t
    W_prune(Time_addDays(t, -1))
    W_post({kind: "day", lv: m.lv, p: W_projection(t)})
    W_post({kind: "day", lv: m.lv, p: W_projection(Time_addDays(t, 1))})
    W_snapshotWrite()
end sub

sub W_prune(from as Double)
    kept = newMap()
    for each k in m.days
        if k.ToInt() >= from then kept[k] = m.days[k]   ' not Val(): a Float, off by up to 64 s here
    end for
    m.days = kept
end sub

' One channel edited, reset or deleted: its definition comes from this thread's own automatic channels and the edits
' that came with the ask (never from the render thread's meta), spliced as updateChannel did; channel 99 alone, as
' Swift does. A rename, a tune mode or breaks (the same number, order and items) keeps the scheduled days.
sub W_edits(a as Object)
    W_setEdits(a)
    if m.chans = invalid then return   ' nothing resolved yet: the next load resolves with these edits
    id = a.id
    old = invalid
    others = []
    for each c in m.chans
        if c.id = id then old = c else others.Push(c)
    end for
    keep = false
    if id = "scrambled" then
        ch = Lineup_scrambled(m.edits)
        others.Push(ch)
        keep = old <> invalid and old.number = ch.number
    else
        d = Lineup_definition(id, m.auto, m.edits, m.custom)
        if d <> invalid then
            fresh = ChannelBuilder_channels([d], m.lib, [], Time_now(), m.index)
            if old <> invalid then Lineup_keepMemos([old], fresh)
            others.Append(fresh)
            if old <> invalid and fresh.Count() = 1 then keep = fresh[0].number = old.number and fresh[0].order = old.order and Lineup_sameItems(old, fresh[0])
        end if
    end if
    m.chans = stableSort(others, byNumber)
    if not keep then m.days = newMap()
    W_publish(invalid, false)
end sub

' The library load (AppModel.loadLibraryOnce's server half): the sections and the chosen ones' items with each film
' and episode once (a 4K library's copies last), {sections, items}. The cache is written once the guide is up (W_publish).
function Server_loadLibrary(s as Object, ids as Dynamic) as Object
    clock = CreateObject("roTimespan")
    if s.kind = "plex" then r = Plex_libraries(s, false) else r = JF_libraries(s, false)
    if not r.ok then return r
    sections = r.value
    last = Duplicates_lastResort(sections)
    ' Every library is one query that names none, unless a 4K library has to go last: then library by library.
    chosen = invalid
    if ids <> invalid then
        chosen = []
        for each sec in sections
            if contains(ids, sec.id) then chosen.Push(sec)
        end for
    else if last.Count() > 0 then
        chosen = sections
    end if
    if s.kind = "plex" then
        items = Plex_libraryItems(s, chosen)
    else
        chosenIDs = invalid
        if chosen <> invalid then
            chosenIDs = []
            for each sec in chosen
                chosenIDs.Push(sec.id)
            end for
        end if
        items = JF_libraryItems(s, chosenIDs)
    end if
    if not items.ok then return items
    fetched = clock.TotalMilliseconds()
    merged = Duplicates_merge(items.value, last)
    print "library load: " + iStr(merged.Count()) + " items, " + Str(fetched / 1000).Trim() + " s from the server, " + Str((clock.TotalMilliseconds() - fetched) / 1000).Trim() + " s merging"
    return {ok: true, value: {sections: sections, items: merged}}
end function
