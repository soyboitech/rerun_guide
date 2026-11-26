' The lineup as the worker builds it (resolveChannels, Edit_apply and byNumber, moved from app/Model.brs), what crosses
' to the render thread (the channel meta, the day projection, the title entries), the memo a rebuilt lineup keeps and
' the launch snapshot.
' Used by MainScene (byNumber, Lineup_scrambled, Lineup_metaWith, Projection_slots) and by LineupWorker (everything).

function byNumber(a as Object, b as Object) as Integer
    if a.number <> b.number then return a.number - b.number
    return swiftCompare(a.id, b.id)
end function

' The lineup from `library` (which automatic channels exist, and their numbers) plus the viewer's edits and custom
' channels; `fresh` only adds to the "what's new" channels; `x` is CB_index(library) when the caller keeps one. {auto, channels}.
function resolveChannels(library as Object, fresh as Object, edits as Object, custom as Object, now = invalid as Dynamic, x = invalid as Dynamic) as Object
    if now = invalid then now = Time_now()
    auto = ChannelBuilder_automaticChannels(library, 4, 24, 12, now)
    defs = []
    for each d in auto
        e = edits[d.id]
        if e <> invalid then d = ChannelDefinition_copy(d, Edit_apply(e))
        defs.Push(d)
    end for
    ' The holiday channel, last of the automatic ones, steps past a custom channel's number as the lineup steps past 99.
    for i = 0 to defs.Count() - 1
        if defs[i].id = "holiday" and (edits["holiday"] = invalid or edits["holiday"].number = invalid) then
            taken = newMap()
            for each c in custom
                taken[iStr(c.number)] = true
            end for
            n = defs[i].number
            while taken[iStr(n)] <> invalid or n = 99
                n = n + 1
            end while
            defs[i] = ChannelDefinition_copy(defs[i], {number: n})
        end if
    end for
    resolved = ChannelBuilder_channels(concat(defs, custom), library, fresh, now, x)
    if library.Count() > 0 then resolved.Push(Lineup_scrambled(edits))   ' channel 99 rides along with any real lineup
    return {auto: auto, channels: stableSort(resolved, byNumber)}
end function

' The fields an edit overrides on definition d.
function Edit_apply(e as Object) as Object
    c = {}
    if e.name <> invalid then c.name = e.name
    if e.number <> invalid then c.number = e.number
    if e.order <> invalid then c.order = e.order
    if e.trailerBreaks <> invalid then c.trailerBreaks = e.trailerBreaks
    if e.tuneMode <> invalid then c.tuneMode = e.tuneMode
    return c
end function

' Channel 99 with the viewer's rename, renumber and tune mode (its order and breaks don't apply).
function Lineup_scrambled(edits as Object) as Object
    scr = Channel_scrambled()
    e = edits[scr.id]
    if e = invalid then return scr
    ch = {}
    if e.name <> invalid then ch.name = e.name
    if e.number <> invalid then ch.number = e.number
    if e.tuneMode <> invalid then ch.tuneMode = e.tuneMode
    return Channel_new(ChannelDefinition_copy(scr.definition, ch), scr.items)
end function

' The definition a splice of channel `id` resolves: the custom channel, else the automatic one with its edit, else
' invalid (a deleted custom channel). The same one updateChannel and resetChannel spliced on the render thread.
function Lineup_definition(id as String, auto as Object, edits as Object, custom as Object) as Dynamic
    for each d in custom
        if d.id = id then return d
    end for
    for each d in auto
        if d.id = id then
            e = edits[id]
            if e = invalid then return d
            return ChannelDefinition_copy(d, Edit_apply(e))
        end if
    end for
    return invalid
end function

' ---- What the render thread keeps of a channel ----

' A Channel without its items, plus what the screens read of them (the editor's counts and Order label). Fresh AAs all
' through, so posting it never touches the worker's own channels.
function Lineup_meta(channels as Object) as Object
    out = []
    for each c in channels
        films = 0
        for each it in c.items
            if it.kind = "movie" then films = films + 1
        end for
        out.Push({definition: Lineup_copy(c.definition), id: c.id, number: c.number, name: c.name, tag: c.tag, order: c.order,
                  trailerBreaks: c.trailerBreaks, isCustom: c.isCustom, isScrambled: c.isScrambled, isMovies: c.isMovies,
                  films: films, episodes: c.items.Count() - films, turns: GuideGenerator_takesTurns(c)})
    end for
    return out
end function

' A meta entry with an edited definition: what Channel_new derives from it (the items, so the counts and turns, stay).
function Lineup_metaWith(c as Object, d as Object) as Object
    o = {}
    o.Append(c)
    o.definition = d
    o.number = d.number
    o.name = d.name
    o.tag = d.tag
    o.order = d.order
    o.trailerBreaks = d.trailerBreaks
    return o
end function

' A deep copy of plain AAs and arrays (a definition, a rule). Not for newMap() maps: the copy ignores case again.
function Lineup_copy(v as Dynamic) as Dynamic
    t = type(v)
    if t = "roAssociativeArray" then
        o = {}
        for each k in v
            o[k] = Lineup_copy(v[k])
        end for
        return o
    end if
    if t = "roArray" then
        a = []
        for each x in v
            a.Push(Lineup_copy(x))
        end for
        return a
    end if
    return v
end function

' ---- The day projection: one lineup-day as it crosses to the render thread ----

' The item fields the screens read of a program (guide cells and panel, Program info, the player and its banner, the
' server calls), and its Search entry id (`entryOf` from TitleSearch_index; invalid for channel 99's stand-ins).
function Card_new(it as Object, entryOf as Object) as Object
    return {id: it.id, kind: it.kind, title: it.title, seriesTitle: it.seriesTitle, season: it.season, episode: it.episode,
            year: it.year, runtime: it.runtime, overview: it.overview, contentRating: it.contentRating,
            artworkPath: it.artworkPath, backdropPath: it.backdropPath, entry: entryOf[it.id]}
end function

' {day, ids (lineup order), cards (one per item airing that day), ch (per channel: card, start, finish, ... as Integers)}.
' Every slot boundary is a whole second (local midnights, 1800 s slot lengths, whole-second parts), so Integers are exact.
function Projection_make(lineup as Object, all as Object, day as Double, entryOf as Object) as Object
    at = newMap()
    cards = []
    ids = []
    ch = []
    for each c in lineup
        ids.Push(c.id)
        flat = []
        s = all[c.id]
        if s <> invalid then
            for each x in s
                k = at[x.item.id]
                if k = invalid then
                    k = cards.Count()
                    at[x.item.id] = k
                    cards.Push(Card_new(x.item, entryOf))
                end if
                flat.Push(k)
                flat.Push(floorI(x.start))
                flat.Push(floorI(x.finish))
            end for
        end if
        ch.Push(flat)
    end for
    return {day: floorI(day), ids: ids, cards: cards, ch: ch}
end function

' The render thread's side: one channel's slots of a projection, built the first time they're asked for.
function Projection_slots(p as Object, channelID as String) as Object
    if p.at = invalid then
        p.at = newMap()
        p.slots = newMap()
        for i = 0 to p.ids.Count() - 1
            p.at[p.ids[i]] = i
        end for
    end if
    s = p.slots[channelID]
    if s <> invalid then return s
    s = []
    i = p.at[channelID]
    if i <> invalid then
        flat = p.ch[i]
        cards = p.cards
        j = 0
        n = flat.Count()
        while j < n
            s.Push(Slot_new(cards[flat[j]], flat[j + 1], flat[j + 2]))
            j = j + 3
        end while
    end if
    p.slots[channelID] = s
    return s
end function

' The Search entries without their items: what TitleSearch_search reads on the render thread.
function Lineup_titles(index as Object) as Object
    out = []
    for each e in index.entries
        out.Push({id: e.id, title: e.title, year: e.year, isShow: e.isShow, full: e.full, bare: e.bare})
    end for
    return out
end function

' ---- A rebuilt lineup keeps the year's walk where nothing it reads changed ----

' Channels of `fresh` take the tape memo of the `old` channel with the same id when the tape would come out the same:
' the same order, the same items in the same order with the fields Tape_new reads. The tape is rebound to the fresh
' items, so the slots air the fresh objects (a refreshed overview or artwork) and the old library can go.
sub Lineup_keepMemos(old as Object, fresh as Object)
    byID = newMap()
    for each c in old
        if c.tapeMemo <> invalid then byID[c.id] = c
    end for
    for each c in fresh
        o = byID[c.id]
        if o <> invalid and c.tapeMemo = invalid then
            if Lineup_sameTape(o, c, o.tapeMemo.t) then
                tm = o.tapeMemo
                t = {}
                t.Append(tm.t)
                t.items = c.items
                c.tapeMemo = {year: tm.year, t: t, fits: tm.fits, lengths: concat(tm.lengths, []), p: concat(tm.p, []), last: concat(tm.last, [])}
            end if
        end if
    end for
end sub

' Would `b` make the same tape as `a`, whose tape is `t`? The same order, and item by item what Tape_new reads: the
' keys and the show grouping (id, kind, title, year, show id and title, season, episode) and the runtime as the tape
' holds it (slot length, part length, the short test), not as stored: the cache's comes back from ParseJson a Float.
function Lineup_sameTape(a as Object, b as Object, t as Object) as Boolean
    if a.order <> b.order or a.items.Count() <> b.items.Count() then return false
    if ChannelDefinition_hasChip(a.definition, "holiday") <> ChannelDefinition_hasChip(b.definition, "holiday") then return false
    for i = 0 to a.items.Count() - 1
        x = a.items[i]
        y = b.items[i]
        if x.id <> y.id or x.kind <> y.kind or x.title <> y.title then return false
        if not Lineup_same(x.year, y.year) or not Lineup_same(x.season, y.season) or not Lineup_same(x.episode, y.episode) then return false
        if not Lineup_same(x.seriesID, y.seriesID) or not Lineup_same(x.seriesTitle, y.seriesTitle) then return false
        if x.runtime <> y.runtime then
            ly = GuideGenerator_slotLength(y)
            if ly <> t.len[i] or GuideGenerator_partLength(y) <> t.part[i] or (y.runtime * 2 <= ly) <> t.short[i] then return false
        end if
    end for
    return true
end function

' The same items (by id) in the same order: a splice of the same library that changed nothing the scheduler reads.
function Lineup_sameItems(a as Object, b as Object) as Boolean
    if a.items.Count() <> b.items.Count() then return false
    for i = 0 to a.items.Count() - 1
        if a.items[i].id <> b.items[i].id then return false
    end for
    return true
end function

function Lineup_same(a as Dynamic, b as Dynamic) as Boolean
    if a = invalid or b = invalid then return a = invalid and b = invalid
    return a = b
end function

' ---- The launch snapshot (cachefs:/lineup.json, LineupWorker): the lineup and its days as the last launch left them ----
' A relaunch shows it at once and rebuilds behind it, so it is used only when it is this launch's to the key: the
' format (v), the build, the scheduler, the link, the library cache's stamp, the edits and custom channels, and the
' time zone its days were cut in. build.mjs stamps every package (`build_stamp`, part of the build key), so a new build
' never reads the last one's; `v` and `scheduler` are for a package made some other way. No key covers the date the
' lineup was resolved on, so a snapshot from yesterday can differ in the date-dependent channels (Added within, the
' New Releases and New This Season years) until the rebuild lands, about 18 s later on a 3830R; a program tuned
' before then keeps its slot to its end, as after a refresh.

function Snapshot_keys(app as String, link as String, libStamp as Dynamic, edits as Object, custom as Object, zone as String) as Object
    return {v: 1, app: app, scheduler: 1, link: link, libStamp: libStamp, editsKey: Lineup_editsKey(edits, custom), zone: zone}
end function

' The edits (a map of channel id to edit) by channel id, then the custom channels in their order, hashed. Numbers as
' digits: a number typed in the editor is Val()'s Float, the same edit read back from the registry an Integer.
function Lineup_editsKey(edits as Object, custom as Object) as String
    ids = []
    for each id in edits
        ids.Push({id: id})
    end for
    rows = []
    for each x in stableSort(ids, CB_byID)
        e = edits[x.id]
        rows.Push([x.id, e.name, Lineup_digits(e.number), e.order, e.tuneMode, e.trailerBreaks])
    end for
    for each d in custom
        j = ChannelDefinition_toJson(d)
        j.number = Lineup_digits(d.number)
        rows.Push(j)
    end for
    return U64_toStr(StableHash_fnv1a(FormatJson(rows)))
end function

function Lineup_digits(n as Dynamic) as Dynamic
    if n = invalid then return invalid
    return iStr(n)
end function

' What the worker writes: the keys, the lineup as a lineup message carries it, and `days` (fresh projections).
function Snapshot_make(keys as Object, chans as Object, auto as Object, counts as Object, days as Object) as Object
    s = {meta: Lineup_meta(chans), auto: auto, counts: counts, days: days}
    s.Append(keys)
    return s
end function

' Snapshot `s` (as ParseJson read it) when every key matches `keys` and it holds `today` (a local midnight):
' {meta, auto, counts, today, tomorrow (invalid when it lacks it)}. Else invalid; a key this launch lacks (no cache
' stamp) matches nothing.
function Snapshot_take(s as Dynamic, keys as Object, today as Double) as Dynamic
    if type(s) <> "roAssociativeArray" or type(s.days) <> "roArray" or type(s.meta) <> "roArray" then return invalid
    for each k in keys
        if keys[k] = invalid or s[k] = invalid or s[k] <> keys[k] then return invalid
    end for
    out = {meta: s.meta, auto: s.auto, counts: s.counts, today: invalid, tomorrow: invalid}
    for each p in s.days
        if p.day = floorI(today) then out.today = p
        if p.day = floorI(Time_addDays(today, 1)) then out.tomorrow = p
    end for
    if out.today = invalid then return invalid
    return out
end function
