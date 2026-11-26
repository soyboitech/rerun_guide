' The OrderMigration checks (OrderMigrationTests in the other ports): version 1 loses the Shuffles an older build saved
' by default, keeps the viewer's orders and a marathon's or New Releases' Shuffle, and leaves version 2 alone; read back
' from its JSON (Persisted_toJson's shape, Persisted_load's reading), the result migrates no further.

sub main()
    t = {fails: 0, checks: 0}
    edits = OMT_edits([
        ["genre:Drama:tv", "Night Shift", "shuffle"],   ' renamed only
        ["lead:just-added-tv", "Fresh", "shuffle"],
        ["genre:Comedy:tv", invalid, "inOrder"],
        ["director:Ann Lee", invalid, "newestFirst"],
        ["series:s1", "Columbo", "shuffle"],
        ["lead:new-movies", invalid, "shuffle"]
    ])
    want = OMT_edits([
        ["genre:Drama:tv", "Night Shift", invalid],
        ["lead:just-added-tv", "Fresh", invalid],
        ["genre:Comedy:tv", invalid, "inOrder"],
        ["director:Ann Lee", invalid, "newestFirst"],
        ["series:s1", "Columbo", "shuffle"],
        ["lead:new-movies", invalid, "shuffle"]
    ])
    OMT_check(t, OrderMigration_migrate(1, edits), "version 1 migrates")
    OMT_check(t, OMT_same(edits, want), "version 1 drops the Shuffles saved by default")
    back = OMT_read(FormatJson(OMT_json(edits)))
    OMT_check(t, OMT_same(back, want), "read back")
    OMT_check(t, not OrderMigration_migrate(OrderMigration_version(), back), "read back, migrates no further")
    OMT_check(t, OMT_same(back, want), "read back, unchanged")

    kept = OMT_edits([["genre:Drama:tv", "Night Shift", "shuffle"]])
    OMT_check(t, not OrderMigration_migrate(2, kept), "version 2 does not migrate")
    OMT_check(t, OMT_same(kept, OMT_edits([["genre:Drama:tv", "Night Shift", "shuffle"]])), "version 2 keeps its Shuffle")

    if t.fails = 0 then
        print "PASS order-migration: " + iStr(t.checks) + " checks"
    else
        print "FAIL order-migration: " + iStr(t.fails) + " of " + iStr(t.checks) + " checks failed"
    end if
end sub

' [[id, name, order]] as the model keeps its edits: a case-sensitive map of {name, order}.
function OMT_edits(rows as Object) as Object
    out = newMap()
    for each r in rows
        out[r[0]] = {name: r[1], order: r[2]}
    end for
    return out
end function

' The edits as Persisted_toJson writes them: the order by its raw value, no key for invalid.
function OMT_json(edits as Object) as Object
    o = {}
    for each id in edits
        j = {}
        if edits[id].name <> invalid then j["name"] = edits[id].name
        if edits[id].order <> invalid then j["order"] = PlayOrder_rawValue(edits[id].order)
        o[id] = j
    end for
    return o
end function

' The edits as Persisted_load reads them.
function OMT_read(s as String) as Object
    out = newMap()
    o = ParseJson(s)
    for each id in o
        out[id] = {name: o[id].name, order: PlayOrder_from(o[id].order)}
    end for
    return out
end function

function OMT_same(a as Object, b as Object) as Boolean
    if a.Count() <> b.Count() then return false
    for each id in a
        if b[id] = invalid then return false
        if not Lineup_same(a[id].name, b[id].name) or not Lineup_same(a[id].order, b[id].order) then return false
    end for
    return true
end function

sub OMT_check(t as Object, ok as Boolean, label as String)
    t.checks = t.checks + 1
    if not ok then
        t.fails = t.fails + 1
        print "FAIL " + label
    end if
end sub
