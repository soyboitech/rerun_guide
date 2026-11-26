' Scratch: the worker's exactness checks. The day projection gives back the scheduler's slots value for value, the tape
' memo gives the same slots in any order of days (DST, the new year), a rebuilt lineup that keeps memos schedules what a
' fresh one does and airs its own items, and the indexed resolve picks what the scan picks.

sub main()
    t = {fails: 0, checks: 0, printed: 0}
    f = ParseJson(ReadAsciiFile("ext1:/parity-fixture.json"))
    now = f.now * 1#
    today = Time_startOfDay(now)

    ' 1. Projection round trip, three days of the demo lineup.
    lineup = WT_lineup(WT_lib(now, ""), now)
    for d = 0 to 2
        day = Time_addDays(today, d)
        all = GuideGenerator_scheduleLineup(lineup, day)
        x = TitleSearch_index(WT_lib(now, ""))
        p = Projection_make(lineup, all, day, x.entryOf)
        for each c in lineup
            got = WT_rows(Projection_slots(p, c.id))
            want = WT_rows(all[c.id])
            WT_eq(t, got, want, "projection " + c.id + " day " + iStr(d))
            back = Projection_slots(p, c.id)
            src = all[c.id]
            ok = true
            for i = 0 to src.Count() - 1
                a = back[i].item
                b = src[i].item
                for each k in ["id", "kind", "title", "seriesTitle", "season", "episode", "year", "runtime", "overview", "contentRating", "artworkPath", "backdropPath"]
                    if not Lineup_same(a[k], b[k]) then ok = false
                end for
                if not Lineup_same(a.entry, x.entryOf[b.id]) then ok = false
            end for
            WT_check(t, ok, "projection cards " + c.id + " day " + iStr(d))
        end for
    end for

    ' 2. The memo, days out of order and across DST and the new year, against fresh channels for every day.
    y = Time_localYear(now)
    days = [Time_addDays(today, 2), today, Time_addDays(today, 1), Time_addDays(today, 5), Time_addDays(today, 3)]
    for each md in [[3, 7], [3, 8], [3, 9], [11, 1], [12, 31], [12, 30]]
        days.Push(Time_midnight(y, md[0], md[1]))
    end for
    days.Push(Time_midnight(y + 1, 1, 1))
    days.Push(Time_midnight(y + 1, 1, 2))
    days.Push(Time_midnight(y, 12, 31))
    kept = WT_lineup(WT_lib(now, ""), now)
    lib = WT_lib(now, "")
    for each day in days
        a = GuideGenerator_scheduleLineup(kept, day)
        fresh = WT_lineup(lib, now)
        b = GuideGenerator_scheduleLineup(fresh, day)
        for each c in kept
            WT_eq(t, WT_rows(a[c.id]), WT_rows(b[c.id]), "memo " + c.id + " " + iStr(day))
        end for
    end for

    ' 3. A rebuild keeps the memos of unchanged tapes, schedules as a fresh lineup does, and airs its own items.
    old = WT_lineup(WT_lib(now, "A"), now)
    GuideGenerator_scheduleLineup(old, today)
    rebuilt = WT_lineup(WT_lib(now, "B"), now)
    Lineup_keepMemos(old, rebuilt)
    kept = 0
    for each c in rebuilt
        if c.tapeMemo <> invalid then kept = kept + 1
    end for
    WT_check(t, kept > 0, "memos kept: " + iStr(kept))
    tomorrow = Time_addDays(today, 1)
    a = GuideGenerator_scheduleLineup(rebuilt, tomorrow)
    b = GuideGenerator_scheduleLineup(WT_lineup(WT_lib(now, "C"), now), tomorrow)
    own = true
    for each c in rebuilt
        WT_eq(t, WT_rows(a[c.id]), WT_rows(b[c.id]), "rebuilt " + c.id)
        for each s in a[c.id]
            if s.item.mark <> "B" and not c.isScrambled then own = false
        end for
    end for
    WT_check(t, own, "rebuilt lineup airs its own items")
    ' Runtimes that went through the cache (ParseJson: a Float) against the server's Doubles: the same tapes.
    dbl = WT_lib(now, "")
    flt = WT_lib(now, "F")
    for i = 0 to dbl.Count() - 1
        dbl[i].runtime = dbl[i].runtime + 0.512#
        f! = dbl[i].runtime
        flt[i].runtime = f!
    end for
    fromCache = WT_lineup(flt, now)
    GuideGenerator_scheduleLineup(fromCache, today)
    fromServer = WT_lineup(dbl, now)
    Lineup_keepMemos(fromCache, fromServer)
    keptF = 0
    tapes = 0
    for each c in fromServer
        if GuideGenerator_isContinuous(c) then tapes = tapes + 1
        if c.tapeMemo <> invalid then keptF = keptF + 1
    end for
    WT_check(t, keptF = tapes and tapes > 0, "Float runtimes keep every memo: " + iStr(keptF) + " of " + iStr(tapes))
    a = GuideGenerator_scheduleLineup(fromServer, tomorrow)
    b = GuideGenerator_scheduleLineup(WT_lineup(dbl, now), tomorrow)
    for each c in fromServer
        WT_eq(t, WT_rows(a[c.id]), WT_rows(b[c.id]), "after the cache " + c.id)
    end for
    ' A changed runtime is another tape.
    x = WT_lineup(WT_lib(now, "D"), now)
    y2 = WT_lineup(WT_lib(now, "E"), now)
    for each c in x
        if GuideGenerator_isContinuous(c) then
            GuideGenerator_scheduleLineup([c], today)
            WT_check(t, Lineup_sameTape(c, WT_find(y2, c.id), c.tapeMemo.t), "same tape " + c.id)
            other = WT_find(y2, c.id)
            other.items[0].runtime = other.items[0].runtime + 1   ' the server says it runs a second longer
            WT_check(t, not Lineup_sameTape(c, other, c.tapeMemo.t), "changed tape " + c.id)
            exit for
        end if
    end for

    ' 4. The indexed resolve against a scan of the whole library, with title-only shows and a genre listed twice.
    for each variant in ["", "odd"]
        lib = WT_lib(now, "")
        if variant = "odd" then
            for i = 0 to lib.Count() - 1
                it = lib[i]
                if it.kind = "episode" and i mod 7 = 0 then it.seriesID = invalid
                if it.genres.Count() > 0 and i mod 5 = 0 then it.genres.Push(it.genres[0])
            end for
        end if
        defs = ChannelBuilder_automaticChannels(lib, 4, 24, 12, now)
        got = ChannelBuilder_channelsFrom(defs, lib, now)
        want = []
        for each d in defs
            items = WT_scanResolve(d, lib, now)
            if items.Count() > 0 then want.Push(Channel_new(d, items))
        end for
        WT_check(t, got.Count() = want.Count(), "index channel count " + variant)
        for i = 0 to want.Count() - 1
            if i < got.Count() then
                gi = []
                for each it in got[i].items
                    gi.Push(it.id)
                end for
                wi = []
                for each it in want[i].items
                    wi.Push(it.id)
                end for
                WT_eq(t, concat([got[i].id], gi), concat([want[i].id], wi), "index " + variant + " " + want[i].id)
            end if
        end for
    end for

    ' 5. The definition a splice resolves (Lineup_definition) is the one updateChannel and resetChannel spliced.
    lib = WT_lib(now, "")
    r = resolveChannels(lib, [], newMap(), [], now)
    custom = [ChannelDefinition_new({id: "custom:1", number: 50, name: "Mine", tag: "", rule: [RuleChip_movies()], isCustom: true})]
    edits = newMap()
    n = 0
    for each c in r.channels
        if not c.isScrambled and n < 6 then
            ' updateChannel: the copy of the shown definition with the change, recorded as the full edit
            changes = {name: "Ed " + c.id}
            if n mod 3 = 1 then changes = {number: 200 + n}
            if n mod 3 = 2 then changes = {order: PlayOrder_next(c.order), tuneMode: "start"}
            d = ChannelDefinition_copy(c.definition, changes)
            edits[c.id] = {name: d.name, number: d.number, order: d.order, tuneMode: d.tuneMode, trailerBreaks: d.trailerBreaks}
            got = Lineup_definition(c.id, r.auto, edits, custom)
            WT_check(t, FormatJson(ChannelDefinition_toJson(got)) = FormatJson(ChannelDefinition_toJson(d)), "definition " + c.id)
            n = n + 1
        end if
    end for
    resetID = r.auto[0].id
    edits.Delete(resetID)
    WT_check(t, Lineup_definition(resetID, r.auto, edits, custom).number = r.auto[0].number, "reset definition")
    WT_check(t, Lineup_definition("custom:1", r.auto, edits, custom).name = "Mine", "custom definition")
    WT_check(t, Lineup_definition("custom:gone", r.auto, edits, custom) = invalid, "deleted custom definition")

    ' 6. Channel 99 spliced alone is the one a full resolve makes.
    edits99 = newMap()
    edits99["scrambled"] = {name: "Snow", number: 98, order: "inOrder", tuneMode: "start", trailerBreaks: invalid}
    full = resolveChannels(lib, [], edits99, [], now)
    alone = Lineup_scrambled(edits99)
    f99 = WT_find(full.channels, "scrambled")
    WT_check(t, f99.name = alone.name and f99.number = alone.number and f99.order = alone.order and f99.definition.tuneMode = alone.definition.tuneMode, "channel 99 alone")

    ' 7. A rename (same number, order and items) leaves every channel's day as it was; a renumber is scheduled again.
    base = WT_lineup(lib, now)
    before = GuideGenerator_scheduleLineup(base, today)
    renamed = []
    for each c in base
        if c.id = base[3].id then
            ch = Channel_new(ChannelDefinition_copy(c.definition, {name: "Renamed", tuneMode: "start", trailerBreaks: false}), c.items)
            ch.tapeMemo = c.tapeMemo
            ch.continuousMemo = c.continuousMemo
            renamed.Push(ch)
        else
            renamed.Push(c)
        end if
    end for
    after = GuideGenerator_scheduleLineup(renamed, today)
    fresh = GuideGenerator_scheduleLineup(WT_lineup(WT_lib(now, ""), now), today)
    for each c in base
        WT_eq(t, WT_rows(after[c.id]), WT_rows(before[c.id]), "rename keeps " + c.id)
        WT_eq(t, WT_rows(after[c.id]), WT_rows(fresh[c.id]), "rename fresh " + c.id)
    end for
    WT_check(t, Lineup_sameItems(base[3], renamed[3]), "same items")

    ' 8. Search's next airings on the render thread (cards and their entry ids) are the worker's (items and the index).
    x = TitleSearch_index(lib)
    t0 = now
    d0 = Time_startOfDay(t0)
    d1 = Time_addDays(d0, 1)
    s0 = GuideGenerator_scheduleLineup(base, d0)
    s1 = GuideGenerator_scheduleLineup(base, d1)
    p0 = Projection_make(base, s0, d0, x.entryOf)
    p1 = Projection_make(base, s1, d1, x.entryOf)
    workerSide = []
    renderSide = []
    for each c in base
        a = []
        for each sl in concat(s0[c.id], s1[c.id])
            if sl.finish > t0 and sl.start < t0 + TitleSearch_window() then a.Push(sl)
        end for
        workerSide.Push({channel: c, slots: a})
        ' As refreshAirings: both days' whole projections, the window left to nextAirings, entries read off the cards.
        renderSide.Push({channel: c, slots: Projection_slots(p0, c.id)})
        renderSide.Push({channel: c, slots: Projection_slots(p1, c.id)})
    end for
    wantA = TitleSearch_nextAirings(workerSide, x, t0)
    gotA = TitleSearch_nextAirings(renderSide, invalid, t0)
    WT_check(t, gotA.Count() = wantA.Count() and wantA.Count() > 0, "airings count " + iStr(wantA.Count()))
    for each k in wantA
        g = gotA[k]
        w = wantA[k]
        WT_check(t, g <> invalid and g.channelID = w.channelID and g.start = w.start, "airing " + k)
    end for
    entries = Lineup_titles(x)
    for each q in ["the", "night", "a", "zz"]
        WT_eq(t, WT_ids(TitleSearch_search(q, {entries: entries})), WT_ids(TitleSearch_search(q, x)), "search " + q)
    end for

    ' 9. The memo's day-start states against a plain walk from January 1: days out of order, then another zone's
    ' lengths (a DST change moved), then the first zone's again.
    lengths = GuideGenerator_dayLengths(today).lengths
    other = concat(lengths, [])
    if other.Count() > 120 then other[60] = other[60] - 3600   ' another zone's spring forward
    tapes = 0
    for each c in WT_lineup(WT_lib(now, ""), now)
        if GuideGenerator_isContinuous(c) and tapes < 6 then
            tapes = tapes + 1
            tm = GG_tapeMemo(c, Time_localYear(now))
            for each L in [prefix(lengths, 200), prefix(lengths, 100), lengths, prefix(lengths, 50), other, prefix(other, 80), prefix(lengths, 80), lengths]
                got = GG_stateAt(tm, L)
                want = WT_plain(tm.t, L)
                WT_check(t, got.p = want.p and got.last = want.last, "memo state " + c.id + " " + iStr(L.Count()))
            end for
        end if
    end for
    WT_check(t, tapes > 0, "memo tapes")

    ' 10. The launch snapshot's edits key: the same edits in another order, a typed number (Val()'s Float) and a custom
    ' channel read back from the registry give the same key; any edit or custom channel that differs gives another.
    e1 = newMap()
    e1["genre:Comedy"] = {name: "Laughs", number: 205, order: "inOrder", tuneMode: invalid, trailerBreaks: true}
    e1["scrambled"] = {name: "Snow", number: invalid, order: invalid, tuneMode: "start", trailerBreaks: invalid}
    e2 = newMap()
    e2["scrambled"] = {trailerBreaks: invalid, tuneMode: "start", order: invalid, number: invalid, name: "Snow"}
    e2["genre:Comedy"] = {trailerBreaks: true, tuneMode: invalid, order: "inOrder", number: Val("205"), name: "Laughs"}
    c1 = [ChannelDefinition_new({id: "custom:1", number: 50, name: "Mine", tag: "", rule: [RuleChip_movies(), RuleChip_years(1980, 1989)], isCustom: true})]
    c2 = ChannelDefinition_new({id: "custom:2", number: 51, name: "Yours", tag: "", rule: [RuleChip_genre("Horror")], isCustom: true})
    k1 = Lineup_editsKey(e1, c1)
    WT_check(t, k1 = Lineup_editsKey(e2, c1), "edits key: another order, a typed number")
    readBack = ChannelDefinition_fromJson(ParseJson(FormatJson(ChannelDefinition_toJson(c1[0]))))
    WT_check(t, k1 = Lineup_editsKey(e1, [readBack]), "edits key: a custom channel read back")
    for each change in [{name: "Laughs!"}, {number: 206}, {order: "shuffle"}, {tuneMode: "live"}, {trailerBreaks: false}]
        e3 = newMap()
        e3["scrambled"] = e1["scrambled"]
        e3["genre:Comedy"] = ChannelDefinition_copy(e1["genre:Comedy"], change)
        WT_check(t, Lineup_editsKey(e3, c1) <> k1, "edits key: an edit's " + FormatJson(change))
    end for
    e4 = newMap()
    e4["genre:Comedy"] = e1["genre:Comedy"]
    WT_check(t, Lineup_editsKey(e4, c1) <> k1, "edits key: an edit reset")
    WT_check(t, Lineup_editsKey(newMap(), []) <> Lineup_editsKey(newMap(), c1), "edits key: a custom channel added")
    WT_check(t, Lineup_editsKey(e1, [ChannelDefinition_copy(c1[0], {name: "Ours"})]) <> k1, "edits key: a custom channel renamed")
    WT_check(t, Lineup_editsKey(e1, [ChannelDefinition_copy(c1[0], {rule: [RuleChip_movies()]})]) <> k1, "edits key: a custom channel's rule")
    WT_check(t, Lineup_editsKey(e1, [c1[0], c2]) <> Lineup_editsKey(e1, [c2, c1[0]]), "edits key: custom channels reordered")

    ' 11. The snapshot written (FormatJson) and read back (ParseJson): today's and tomorrow's slots, every card field
    ' and the Search entry, and the meta and automatic channels are the ones scheduled here.
    x = TitleSearch_index(lib)
    lineup = WT_lineup(lib, now)
    auto = ChannelBuilder_automaticChannels(lib, 4, 24, 12, now)
    keys = Snapshot_keys("1.1.1+1", "plex|machine|user", "stamp-1", e1, c1, "US/Pacific")
    sched = []
    projections = []
    for d = 0 to 1
        day = Time_addDays(today, d)
        sched.Push(GuideGenerator_scheduleLineup(lineup, day))
        projections.Push(Projection_make(lineup, sched[d], day, x.entryOf))
    end for
    written = FormatJson(Snapshot_make(keys, lineup, auto, {films: 3, shows: 2}, projections))
    snap = Snapshot_take(ParseJson(written), keys, today)
    WT_check(t, snap <> invalid and snap.tomorrow <> invalid, "snapshot read back with today and tomorrow")
    if snap <> invalid and snap.tomorrow <> invalid then
        WT_check(t, FormatJson(snap.meta) = FormatJson(Lineup_meta(lineup)), "snapshot meta")
        WT_check(t, FormatJson(snap.auto) = FormatJson(auto) and snap.counts.films = 3 and snap.counts.shows = 2, "snapshot auto and counts")
        for d = 0 to 1
            p = snap.today
            if d = 1 then p = snap.tomorrow
            WT_check(t, p.day = floorI(Time_addDays(today, d)), "snapshot day " + iStr(d))
            for each c in lineup
                back = Projection_slots(p, c.id)
                src = sched[d][c.id]
                if src = invalid then src = []
                WT_eq(t, WT_rows(back), WT_rows(src), "snapshot " + c.id + " day " + iStr(d))
                ok = back.Count() = src.Count()
                for i = 0 to src.Count() - 1
                    if ok then
                        a = back[i].item
                        b = src[i].item
                        for each k in ["id", "kind", "title", "seriesTitle", "season", "episode", "year", "runtime", "overview", "contentRating", "artworkPath", "backdropPath"]
                            if not Lineup_same(a[k], b[k]) then ok = false
                        end for
                        if not Lineup_same(a.entry, x.entryOf[b.id]) then ok = false
                    end if
                end for
                WT_check(t, ok, "snapshot cards " + c.id + " day " + iStr(d))
            end for
        end for
    end if

    ' 12. Used only when it is this launch's: any one key that differs, a key this launch lacks (no cache stamp), a day
    ' that isn't in it as today, or a file that doesn't parse, and it is not.
    for each k in keys
        moved = {}
        moved.Append(keys)
        if k = "v" or k = "scheduler" then moved[k] = keys[k] + 1 else moved[k] = keys[k] + "?"
        WT_check(t, Snapshot_take(ParseJson(written), moved, today) = invalid, "snapshot refused: another " + k)
    end for
    WT_check(t, keys.Count() = 7, "snapshot keys: " + iStr(keys.Count()))
    refusals = [Snapshot_keys("1.1.1+1", "plex|machine|user", invalid, e1, c1, "US/Pacific"),
                Snapshot_keys("1.1.1+1", "plex|machine|other", "stamp-1", e1, c1, "US/Pacific"),
                Snapshot_keys("1.1.1+1", "plex|machine|user", "stamp-2", e1, c1, "US/Pacific"),
                Snapshot_keys("1.1.1+1", "plex|machine|user", "stamp-1", e3, c1, "US/Pacific"),
                Snapshot_keys("1.1.1+1", "plex|machine|user", "stamp-1", e1, [c1[0], c2], "US/Pacific"),
                Snapshot_keys("1.1.1+1", "plex|machine|user", "stamp-1", e1, c1, "Europe/London"),
                Snapshot_keys("1.1.2+1", "plex|machine|user", "stamp-1", e1, c1, "US/Pacific")]
    for i = 0 to refusals.Count() - 1
        WT_check(t, Snapshot_take(ParseJson(written), refusals[i], today) = invalid, "snapshot refused: keys " + iStr(i))
    end for
    stampless = FormatJson(Snapshot_make(refusals[0], lineup, auto, {films: 3, shows: 2}, projections))
    WT_check(t, Snapshot_take(ParseJson(stampless), refusals[0], today) = invalid, "snapshot refused: no stamp either side")
    WT_check(t, Snapshot_take(ParseJson(written), keys, Time_addDays(today, 2)) = invalid, "snapshot refused: without today")
    WT_check(t, Snapshot_take(ParseJson(written), keys, Time_addDays(today, -1)) = invalid, "snapshot refused: the clock went back")
    nextDay = Snapshot_take(ParseJson(written), keys, Time_addDays(today, 1))
    WT_check(t, nextDay <> invalid and nextDay.today.day = floorI(Time_addDays(today, 1)) and nextDay.tomorrow = invalid, "snapshot the next day: its tomorrow as today")
    WT_check(t, Snapshot_take(ParseJson(Left(written, Len(written) \ 2)), keys, today) = invalid, "snapshot refused: a truncated file")
    WT_check(t, Snapshot_take(invalid, keys, today) = invalid, "snapshot refused: no file")

    if t.fails = 0 then
        print "PASS worker: " + iStr(t.checks) + " checks"
    else
        print "FAIL worker: " + iStr(t.fails) + " of " + iStr(t.checks) + " checks failed"
    end if
end sub

' The demo library as the parity test has it; `mark` tags the objects of one copy.
function WT_lib(now as Double, mark as String) as Object
    lib = []
    for each it in DemoServer_items(now)
        if it.kind = "movie" then it.watched = (Val(Mid(it.id, 2)) mod 3) = 0
        if mark <> "" then it.mark = mark
        lib.Push(it)
    end for
    return lib
end function

function WT_lineup(lib as Object, now as Double) as Object
    return resolveChannels(lib, [], newMap(), [], now).channels
end function

function WT_find(chans as Object, id as String) as Dynamic
    for each c in chans
        if c.id = id then return c
    end for
    return invalid
end function

' The resolve as it was: CB_filter over the whole library.
function WT_scanResolve(definition as Object, library as Object, now as Double) as Object
    rule = []
    for each chip in definition.rule
        if chip.kind = "series" then
            found = false
            for each it in library
                if it.seriesID = chip.id then
                    found = true
                    exit for
                end if
            end for
            if not found then
                for each it in library
                    if it.seriesTitle = chip.title and it.seriesID <> invalid then
                        chip = RuleChip_series(it.seriesID, chip.title)
                        exit for
                    end if
                end for
            end if
        end if
        rule.Push(chip)
    end for
    items = CB_filter(library, rule, now)
    if definition.order = "inOrder" then return stableSort(items, ChannelBuilder_episodeOrder)
    if definition.order = "newestFirst" then return stableSort(items, CB_newestFirst)
    return items
end function

function WT_rows(slots as Dynamic) as Object
    out = []
    if slots = invalid then return out
    for each s in slots
        out.Push(s.item.id + " " + iStr(s.start) + " " + iStr(s.finish))
    end for
    return out
end function

sub WT_check(t as Object, ok as Boolean, label as String)
    t.checks = t.checks + 1
    if not ok then
        t.fails = t.fails + 1
        if t.printed < 30 then print "FAIL " + label
        t.printed = t.printed + 1
    end if
end sub

sub WT_eq(t as Object, got as Object, want as Object, label as String)
    ok = got.Count() = want.Count()
    if ok then
        for i = 0 to got.Count() - 1
            if got[i] <> want[i] then
                ok = false
                exit for
            end if
        end for
    end if
    WT_check(t, ok, label + " (" + iStr(got.Count()) + " vs " + iStr(want.Count()) + ")")
end sub

function WT_ids(found as Object) as Object
    out = []
    for each e in found
        out.Push(e.id)
    end for
    return out
end function

' The day-start state with no memo: January 1 at p0, every day walked since.
function WT_plain(t as Object, lengths as Object) as Object
    s = {p: t.p0, last: -1}
    for each l in lengths
        s = GG_walk(t, s, l, t.fit(l), false).state
    end for
    return s
end function
