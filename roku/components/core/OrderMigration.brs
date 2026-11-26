' Port of web/src/core/OrderMigration.ts: version 2 of the saved state. Until it, every channel edit (a rename, a
' number, a tune mode, breaks) saved the channel's order too, so an older build's edit holds Shuffle wherever the
' automatic channel was Shuffle, chosen or not. An edit now saves the order only once the viewer sets it, and an
' automatic channel of one show's episodes is In order (CB_isOneShow), which that Shuffle would keep from a renamed
' one. So a version 1 Shuffle goes where it was the automatic channel's own: everywhere but the series marathons (In
' order) and New Releases (Newest first). Any other order was the viewer's and stays. Custom channels keep theirs in
' their definition, not in an edit.

' The saved state's version from this migration on. An older build's state has none, which reads as 1.
function OrderMigration_version() as Integer
    return 2
end function

' `edits`: the channel edits, by channel id, of state saved at `version` (updated in place). Drops version 1's Shuffles
' and returns true: the state is at OrderMigration_version() now and wants saving. From version 2 on it returns false
' and changes nothing.
function OrderMigration_migrate(version as Integer, edits as Object) as Boolean
    if version >= OrderMigration_version() then return false
    for each id in edits
        e = edits[id]
        if e.order <> invalid and e.order = "shuffle" and not startsWith(id, "series:") and id <> "lead:new-movies" then e.order = invalid
    end for
    return true
end function
