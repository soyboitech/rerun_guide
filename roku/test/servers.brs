' The server list's owner checks (PlexAddressTests in the other ports): a plex.tv resource shared with the account
' names its owner, its sourceTitle when owned is false; the account's own servers, a missing owned and an empty or
' missing sourceTitle name none.

sub main()
    cases = [
        ["{""owned"":false,""sourceTitle"":""dana""}", "dana", "shared"],
        ["{""owned"":true,""sourceTitle"":""me""}", invalid, "own, with a sourceTitle"],
        ["{""owned"":true,""sourceTitle"":null}", invalid, "own"],
        ["{""owned"":false,""sourceTitle"":""""}", invalid, "shared, empty sourceTitle"],
        ["{""owned"":false}", invalid, "shared, no sourceTitle"],
        ["{""sourceTitle"":""sam""}", invalid, "no owned"]
    ]
    fails = 0
    for each c in cases
        if not Lineup_same(PlexServer_owner(ParseJson(c[0])), c[1]) then
            fails = fails + 1
            print "FAIL " + c[2]
        end if
    end for
    if fails = 0 then
        print "PASS servers: " + iStr(cases.Count()) + " checks"
    else
        print "FAIL servers: " + iStr(fails) + " of " + iStr(cases.Count()) + " checks failed"
    end if
end sub
