' Port of web/src/core/WebVTT.ts: WebVTT for the app's own subtitle drawing (the Emby and Jellyfin
' `Subtitles/{index}/Stream.vtt`): cue times and plain text. A cue is {start, finish, text, reach} (END is a keyword).
' Parsed on a ServerTask (the file comes over roUrlTransfer), read on the render thread five times a second.
' ponytail: cue styling and positions are dropped (tags, {\an8}); every cue sits at the bottom. Add them if anyone misses them.

' Seconds from "hh:mm:ss.mmm" or "mm:ss.mmm" (SRT's comma works too), else invalid. `re` is the timing pattern.
function WebVTT_seconds(s as String, re as Object) as Dynamic
    r = re.Match(s.Trim())
    if r.Count() < 5 then return invalid
    ms = r[4]
    while Len(ms) < 3
        ms = ms + "0"
    end while
    h = 0#
    if r[1] <> "" then h = r[1].ToInt() * 3600#
    return h + r[2].ToInt() * 60# + r[3].ToInt() + ms.ToInt() / 1000#
end function

' The cues of a WebVTT file, text without tags. Blocks with no valid timing line (the header, NOTE, STYLE) are skipped.
' In start order (WebVTT files are; one that isn't is put in it), each with its `reach`: the latest end of it and every
' cue before it, so cueText can stop looking back.
function parseWebVTT(src as String) as Object
    out = []
    timing = CreateObject("roRegex", "^(?:(\d+):)?(\d{1,2}):(\d{1,2})[.,](\d{1,3})$", "")
    tags = CreateObject("roRegex", "<[^>]*>", "")
    braces = CreateObject("roRegex", "\{\\[^}]*\}", "")
    spaces = CreateObject("roRegex", "\s+", "")
    lf = Chr(10)
    text = src.Replace(Chr(13) + lf, lf).Replace(Chr(13), lf)
    for each block in CreateObject("roRegex", "\n{2,}", "").Split(text)
        lines = block.Split(lf)
        i = -1
        for j = 0 to lines.Count() - 1
            if Instr(1, lines[j], "-->") > 0 then
                i = j
                exit for
            end if
        end for
        if i >= 0 then
            arrow = Instr(1, lines[i], "-->")
            start = WebVTT_seconds(Left(lines[i], arrow - 1), timing)
            rest = spaces.Split(Mid(lines[i], arrow + 3).Trim())   ' the end time, then any cue settings
            finish = invalid
            if rest.Count() > 0 then finish = WebVTT_seconds(rest[0], timing)
            if start <> invalid and finish <> invalid then
                if finish > start then
                    body = []
                    for j = i + 1 to lines.Count() - 1
                        body.Push(lines[j])
                    end for
                    t = braces.ReplaceAll(tags.ReplaceAll(body.Join(lf), ""), "")
                    t = t.Replace("&lt;", "<").Replace("&gt;", ">").Replace("&nbsp;", " ").Replace("&amp;", "&").Trim()
                    ' The bundled fonts have no music notes (a box on a Roku): the plain-text subtitle mark instead.
                    t = t.Replace(Chr(9833), "#").Replace(Chr(9834), "#").Replace(Chr(9835), "#").Replace(Chr(9836), "#")
                    if t <> "" then out.Push({start: start, finish: finish, text: t})
                end if
            end if
        end if
    end for
    out = stableSort(out, WebVTT_byStart)
    reach = -1#
    for each c in out
        if c.finish > reach then reach = c.finish
        c.reach = reach
    end for
    return out
end function

function WebVTT_byStart(a as Object, b as Object) as Integer
    return compareValues(a.start, b.start)
end function

' The text on screen at `t` seconds: every cue covering it, one per line, in file order ("" when none). The cues from
' parseWebVTT: a search for the first that starts after `t`, then back while an earlier one could still be on.
function cueText(cues as Object, t as Double) as String
    lo = 0
    hi = cues.Count()
    while lo < hi
        md = (lo + hi) \ 2
        if cues[md].start <= t then lo = md + 1 else hi = md
    end while
    out = []
    j = lo - 1
    while j >= 0
        c = cues[j]
        if c.reach <= t then exit while
        if t < c.finish then out.Unshift(c.text)
        j = j - 1
    end while
    return out.Join(Chr(10))
end function
