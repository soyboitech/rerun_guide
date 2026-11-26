' Port of web/src/core/Models.ts. Objects are plain AAs with the TS field names and null as invalid, built by the *_new
' functions. Two names differ: a Slot's `end` is `finish`, and a years chip's from/to are `yearFrom`/`yearTo` (END and TO
' are BrightScript keywords). A Channel copies its definition's fields (id, number, name, ...) next to `definition`:
' definitions are never changed in place, only replaced (ChannelDefinition_copy), and a new Channel built from them.

' MediaItem(p): p is an AA with the TS MediaItemInit fields (id, kind, title, runtime required).
function MediaItem_new(p as Object) as Object
    it = {
        id: p.id, kind: p.kind, title: p.title, seriesTitle: p.seriesTitle, seriesID: p.seriesID,
        season: p.season, episode: p.episode, year: p.year, genres: p.genres, runtime: p.runtime * 1#,
        artworkPath: p.artworkPath, backdropPath: p.backdropPath, overview: p.overview, contentRating: p.contentRating,
        directors: p.directors, actors: p.actors, libraryID: p.libraryID, addedAt: p.addedAt, watched: isTrue(p.watched)
    }
    if it.genres = invalid then it.genres = []
    if it.directors = invalid then it.directors = []
    if it.actors = invalid then it.actors = []
    if it.addedAt <> invalid then it.addedAt = it.addedAt * 1#
    return it
end function

' A copy with `changes` (an AA of fields) applied.
function MediaItem_copy(it as Object, changes as Object) as Object
    c = {}
    c.Append(it)
    c.Append(changes)
    return c
end function

' Guide-cell headline: series name for episodes, title for movies.
function MediaItem_displayTitle(it as Object) as String
    if it.kind = "episode" and it.seriesTitle <> invalid then return it.seriesTitle
    return it.title
end function

' "S5 E9" or "".
function MediaItem_seasonEpisode(it as Object) as String
    parts = []
    if it.season <> invalid then parts.Push("S" + iStr(it.season))
    if it.episode <> invalid then parts.Push("E" + iStr(it.episode))
    return parts.Join(" ")
end function

' Guide-cell second line: episode title for episodes, year for movies.
function MediaItem_subtitle(it as Object) as String
    if it.kind = "episode" then return it.title
    if it.year <> invalid then return iStr(it.year)
    return ""
end function

' Info-panel sub line. Episodes: "Episode" · S5 E9 · 1986. Movies: 1981 · PG · 115 min.
function MediaItem_infoLine(it as Object) as String
    parts = []
    if it.kind = "episode" then
        parts.Push("“" + it.title + "”")
        se = MediaItem_seasonEpisode(it)
        if se <> "" then parts.Push(se)
        if it.year <> invalid then parts.Push(iStr(it.year))
    else
        if it.year <> invalid then parts.Push(iStr(it.year))
        if it.contentRating <> invalid then parts.Push(it.contentRating)
        parts.Push(iStr(Fix(it.runtime / 60)) + " min")
    end if
    return parts.Join(" · ")
end function

' A film's title with its cut, "Watchmen (Directors Cut)".
function MediaItem_title(title as String, edition as Dynamic) as String
    if edition = invalid then return title
    e = edition.Trim()
    if e = "" then return title
    return title + " (" + e + ")"
end function

' Keys as Swift's synthesized Codable; dates as epoch seconds; nulls omitted.
function MediaItem_toJson(it as Object) as Object
    o = {id: it.id, kind: it.kind, title: it.title}
    for each k in ["seriesTitle", "seriesID", "season", "episode", "year"]
        if it[k] <> invalid then o[k] = it[k]
    end for
    o.genres = it.genres
    o.runtime = it.runtime
    for each k in ["artworkPath", "backdropPath", "overview", "contentRating"]
        if it[k] <> invalid then o[k] = it[k]
    end for
    o.directors = it.directors
    o.actors = it.actors
    if it.libraryID <> invalid then o["libraryID"] = it.libraryID
    if it.addedAt <> invalid then o["addedAt"] = it.addedAt
    o.watched = it.watched
    return o
end function

' Invalid for a shape that isn't an item (an older cache: the caller refetches).
function MediaItem_fromJson(o as Dynamic) as Dynamic
    if type(o) <> "roAssociativeArray" then return invalid
    if o.id = invalid or o.title = invalid or o.runtime = invalid or o.watched = invalid then return invalid
    if o.kind <> "movie" and o.kind <> "episode" then return invalid
    return MediaItem_new(o)
end function

' ---- PlayOrder: "shuffle" | "inOrder" | "newestFirst" ----

function PlayOrder_rawValue(o as String) as String
    if o = "inOrder" then return "In order"
    if o = "newestFirst" then return "Newest first"
    return "Shuffle"
end function

function PlayOrder_next(o as String) as String
    if o = "shuffle" then return "inOrder"
    if o = "inOrder" then return "newestFirst"
    return "shuffle"
end function

function PlayOrder_from(raw as Dynamic) as Dynamic
    for each o in ["shuffle", "inOrder", "newestFirst"]
        if PlayOrder_rawValue(o) = raw then return o
    end for
    return invalid
end function

' ---- RuleChip: one criterion of a channel's rule; a channel airs the items matching EVERY chip ----

function RuleChip_genre(value as String) as Object
    return {kind: "genre", value: value}
end function

function RuleChip_years(yearFrom as Integer, yearTo as Integer) as Object
    return {kind: "years", yearFrom: yearFrom, yearTo: yearTo}
end function

function RuleChip_director(name as String) as Object
    return {kind: "director", name: name}
end function

function RuleChip_actor(name as String) as Object
    return {kind: "actor", name: name}
end function

function RuleChip_series(id as String, title as String) as Object
    return {kind: "series", id: id, title: title}
end function

function RuleChip_year(value as Integer) as Object
    return {kind: "year", value: value}
end function

function RuleChip_movies() as Object
    return {kind: "movies"}
end function

function RuleChip_tv() as Object
    return {kind: "tv"}
end function

function RuleChip_addedWithin(days as Integer) as Object
    return {kind: "addedWithin", days: days}
end function

function RuleChip_anyGenre(genres as Object) as Object
    return {kind: "anyGenre", genres: genres}
end function

function RuleChip_keywords(words as Object) as Object
    return {kind: "keywords", words: words}
end function

function RuleChip_unwatched() as Object
    return {kind: "unwatched"}
end function

function RuleChip_holiday() as Object
    return {kind: "holiday"}
end function

' Chip text as shown in the channel editor: "Genre: Sitcom", "1975–1999", "Director: Steven Spielberg", "TV".
function RuleChip_label(c as Object) as String
    k = c.kind
    if k = "genre" then return "Genre: " + c.value
    if k = "years" then
        if c.yearFrom <= 1900 then return "Before " + iStr(c.yearTo + 1)
        return iStr(c.yearFrom) + "–" + iStr(c.yearTo)
    end if
    if k = "director" then return "Director: " + c.name
    if k = "actor" then return "Actor: " + c.name
    if k = "series" then return "Show: " + c.title
    if k = "year" then return "Year: " + iStr(c.value)
    if k = "movies" then return "Movies"
    if k = "tv" then return "TV"
    if k = "addedWithin" then return "Added in the last " + iStr(c.days) + " days"
    if k = "anyGenre" then return "Genre: " + c.genres.Join(" / ")
    if k = "keywords" then
        s = "Mentions: " + prefix(c.words, 4).Join(", ")
        if c.words.Count() > 4 then s = s + "…"
        return s
    end if
    if k = "unwatched" then return "Unwatched"
    return "Nearest holiday"
end function

' Swift's synthesized enum Codable shape: {"genre":{"_0":"Comedy"}}, {"series":{"id":…,"title":…}}, {"movies":{}}.
function RuleChip_toJson(c as Object) as Object
    k = c.kind
    v = {}
    if k = "genre" then
        v._0 = c.value
    else if k = "years" then
        v._0 = c.yearFrom
        v._1 = c.yearTo
    else if k = "director" or k = "actor" then
        v._0 = c.name
    else if k = "series" then
        v.id = c.id
        v.title = c.title
    else if k = "year" then
        v._0 = c.value
    else if k = "addedWithin" then
        v.days = c.days
    else if k = "anyGenre" then
        v._0 = c.genres
    else if k = "keywords" then
        v._0 = c.words
    end if
    o = {}
    o[k] = v
    return o
end function

' Invalid for an unknown case.
function RuleChip_fromJson(o as Object) as Dynamic
    for each k in o
        v = o[k]
        if type(v) <> "roAssociativeArray" then return invalid
        if k = "genre" then return RuleChip_genre(v._0)
        if k = "years" then return RuleChip_years(v._0, v._1)
        if k = "director" then return RuleChip_director(v._0)
        if k = "actor" then return RuleChip_actor(v._0)
        if k = "series" then return RuleChip_series(v.id, v.title)
        if k = "year" then return RuleChip_year(v._0)
        if k = "movies" then return RuleChip_movies()
        if k = "tv" then return RuleChip_tv()
        if k = "addedWithin" then return RuleChip_addedWithin(v.days)
        if k = "anyGenre" then return RuleChip_anyGenre(v._0)
        if k = "keywords" then return RuleChip_keywords(v._0)
        if k = "unwatched" then return RuleChip_unwatched()
        if k = "holiday" then return RuleChip_holiday()
        return invalid
    end for
    return invalid
end function

' ---- ChannelDefinition: what a channel IS, independent of the library contents ----

' p: {id, number, name, tag, rule} and optionally order ("shuffle"), trailerBreaks (true), isCustom (false), tuneMode.
function ChannelDefinition_new(p as Object) as Object
    d = {id: p.id, number: p.number, name: p.name, tag: p.tag, rule: p.rule, order: p.order, trailerBreaks: p.trailerBreaks,
         isCustom: isTrue(p.isCustom), tuneMode: p.tuneMode}
    if d.order = invalid then d.order = "shuffle"
    if d.trailerBreaks = invalid then d.trailerBreaks = true
    return d
end function

function ChannelDefinition_copy(d as Object, changes as Object) as Object
    c = {}
    c.Append(d)
    c.Append(changes)
    return c
end function

' Stable 0..<360 hue for gradients, from the id.
function ChannelDefinition_hue(d as Object) as Integer
    return U64_mod(StableHash_fnv1a(d.id), 360)
end function

function ChannelDefinition_hasChip(d as Object, kind as String) as Boolean
    for each c in d.rule
        if c.kind = kind then return true
    end for
    return false
end function

function ChannelDefinition_toJson(d as Object) as Object
    rule = []
    for each c in d.rule
        rule.Push(RuleChip_toJson(c))
    end for
    o = {id: d.id, number: d.number, name: d.name, tag: d.tag, rule: rule, order: PlayOrder_rawValue(d.order),
         trailerBreaks: d.trailerBreaks, isCustom: d.isCustom}
    if d.tuneMode <> invalid then o["tuneMode"] = d.tuneMode
    return o
end function

function ChannelDefinition_fromJson(o as Object) as Dynamic
    if o.id = invalid then return invalid
    rule = []
    if type(o.rule) = "roArray" then
        for each c in o.rule
            if type(c) = "roAssociativeArray" then
                chip = RuleChip_fromJson(c)
                if chip = invalid then return invalid
                rule.Push(chip)
            end if
        end for
    end if
    number = o.number
    if number = invalid then number = 0
    name = o.name
    if name = invalid then name = ""
    tag = o.tag
    if tag = invalid then tag = ""
    tm = o.tuneMode
    if tm <> "live" and tm <> "start" then tm = invalid
    return ChannelDefinition_new({id: o.id, number: number, name: name, tag: tag, rule: rule, order: PlayOrder_from(o.order),
        trailerBreaks: not isFalse(o.trailerBreaks), isCustom: isTrue(o.isCustom), tuneMode: tm})
end function

' ---- Channel: a guide row, a definition plus the library items it resolved to ----

function Channel_new(d as Object, items as Object) as Object
    movies = 0
    for each it in items
        if it.kind = "movie" then movies = movies + 1
    end for
    return {definition: d, items: items, isMovies: movies * 2 >= items.Count(), id: d.id, number: d.number, name: d.name,
            tag: d.tag, order: d.order, trailerBreaks: d.trailerBreaks, isCustom: d.isCustom, isScrambled: d.id = "scrambled"}
end function

' Kotlin's convenience constructor, for tests and channel 99: a plain genre-style channel.
function Channel_make(id as String, number as Integer, name as String, items as Object, tag = "" as String, order = "shuffle" as String) as Object
    return Channel_new(ChannelDefinition_new({id: id, number: number, name: name, tag: tag, rule: [], order: order}), items)
end function

' Channel 99: the one every cable box had that nobody could quite make out. Its programs are stand-ins the app never
' asks the server for; the picture is the scramble itself.
function Channel_scrambled() as Object
    g = GetGlobalAA()
    if g.scrambledChannel = invalid then
        titles = ["Late Night Feature", "Mystery Matinee", "After Hours Special", "Double Feature", "Feature Presentation", "Encore Showing"]
        items = []
        for i = 0 to titles.Count() - 1
            ' Exactly an hour: the scheduler skips its pad for these, so the picture never drops into a station break.
            items.Push(MediaItem_new({id: "scrambled-" + iStr(i), kind: "movie", title: titles[i], year: 1986 + i, runtime: 3600,
                overview: "Nothing comes in clearly on 99.", contentRating: "NR"}))
        end for
        d = ChannelDefinition_new({id: "scrambled", number: 99, name: "Channel 99", tag: "Scrambled", rule: [], order: "shuffle",
            trailerBreaks: false})
        g.scrambledChannel = Channel_new(d, items)
    end if
    return g.scrambledChannel
end function

' ---- Slot: one guide cell, an item airing between `start` and `finish` ----

function Slot_new(item as Object, start as Double, finish as Double) as Object
    return {item: item, start: start, finish: finish}
end function

function Slot_id(s as Object) as String
    return s.item.id + "@" + iStr(s.start)
end function

' When the item itself stops playing and the break begins.
function Slot_itemEnd(s as Object) as Double
    return minD(s.finish, s.start + s.item.runtime)
end function

' ---- PlexServer: a row of the server list (server/Plex.brs) ----

' Who shared a plex.tv resource with this account: its sourceTitle when owned is false. invalid for the account's own
' servers and for an empty sourceTitle.
function PlexServer_owner(r as Object) as Dynamic
    who = r.sourceTitle
    if not isFalse(r.owned) or (type(who) <> "String" and type(who) <> "roString") then return invalid
    if who = "" then return invalid
    return who
end function

' ---- MediaTrack: one audio or subtitle track of an item, as the server reports it ----
' {id (the Plex stream id, or the Jellyfin and Emby stream index, as a String), kind ("audio" | "subtitle"), language (the
' ISO 639-2 code when the server knows it, else invalid), title ("English (AAC Stereo)", "Commentary"), isDefault,
' isForced, and on Plex isSelected (the part's pick on the server, which Plex's own choice follows) and codec (the
' stream's, lowercase: "srt", "pgs"; "" when Plex names none)}.

' ISO 639-2/T code, 639-1 code, English name. Swift and Kotlin name languages in the device's language; the web and Roku
' have this table. ponytail: English names for the common languages; anything else shows its code.
function MediaTrack_languageTable() as Object
    return [
        ["afr", "af", "Afrikaans"], ["ara", "ar", "Arabic"], ["aze", "az", "Azerbaijani"], ["bel", "be", "Belarusian"],
        ["ben", "bn", "Bangla"], ["bod", "bo", "Tibetan"], ["bos", "bs", "Bosnian"], ["bul", "bg", "Bulgarian"],
        ["cat", "ca", "Catalan"], ["ces", "cs", "Czech"], ["cym", "cy", "Welsh"], ["dan", "da", "Danish"], ["deu", "de", "German"],
        ["ell", "el", "Greek"], ["eng", "en", "English"], ["est", "et", "Estonian"], ["eus", "eu", "Basque"], ["fas", "fa", "Persian"],
        ["fil", "", "Filipino"], ["fin", "fi", "Finnish"], ["fra", "fr", "French"], ["gle", "ga", "Irish"], ["glg", "gl", "Galician"],
        ["guj", "gu", "Gujarati"], ["heb", "he", "Hebrew"], ["hin", "hi", "Hindi"], ["hrv", "hr", "Croatian"], ["hun", "hu", "Hungarian"],
        ["hye", "hy", "Armenian"], ["ind", "id", "Indonesian"], ["isl", "is", "Icelandic"], ["ita", "it", "Italian"],
        ["jpn", "ja", "Japanese"], ["kan", "kn", "Kannada"], ["kat", "ka", "Georgian"], ["kaz", "kk", "Kazakh"], ["khm", "km", "Khmer"],
        ["kor", "ko", "Korean"], ["lao", "lo", "Lao"], ["lat", "la", "Latin"], ["lav", "lv", "Latvian"], ["lit", "lt", "Lithuanian"],
        ["mal", "ml", "Malayalam"], ["mar", "mr", "Marathi"], ["mkd", "mk", "Macedonian"], ["mon", "mn", "Mongolian"],
        ["mri", "mi", "Māori"], ["msa", "ms", "Malay"], ["mya", "my", "Burmese"], ["nep", "ne", "Nepali"], ["nld", "nl", "Dutch"],
        ["nor", "no", "Norwegian"], ["pan", "pa", "Punjabi"], ["pol", "pl", "Polish"], ["por", "pt", "Portuguese"],
        ["ron", "ro", "Romanian"], ["rus", "ru", "Russian"], ["sin", "si", "Sinhala"], ["slk", "sk", "Slovak"], ["slv", "sl", "Slovenian"],
        ["spa", "es", "Spanish"], ["sqi", "sq", "Albanian"], ["srp", "sr", "Serbian"], ["swa", "sw", "Swahili"], ["swe", "sv", "Swedish"],
        ["tam", "ta", "Tamil"], ["tel", "te", "Telugu"], ["tgl", "tl", "Tagalog"], ["tha", "th", "Thai"], ["tur", "tr", "Turkish"],
        ["ukr", "uk", "Ukrainian"], ["urd", "ur", "Urdu"], ["uzb", "uz", "Uzbek"], ["vie", "vi", "Vietnamese"], ["yue", "", "Cantonese"],
        ["zho", "zh", "Chinese"], ["zul", "zu", "Zulu"]
    ]
end function

' The table as lookups, built once per thread: `names` by both codes, `threeLetter` (639-1 to 639-2), and
' `bibliographic` (639-2/B to /T: a Norwegian device says Bokmål or Nynorsk, servers tag "nor"). Keys are lowercase.
function MediaTrack_maps() as Object
    g = GetGlobalAA()
    if g.mediaTrackMaps = invalid then
        names = {}
        threeLetter = {}
        for each row in MediaTrack_languageTable()
            names[row[0]] = row[2]
            if row[1] <> "" then
                names[row[1]] = row[2]
                threeLetter[row[1]] = row[0]
            end if
        end for
        threeLetter["nb"] = "nob"
        threeLetter["nn"] = "nno"
        bibliographic = {"fre": "fra", "ger": "deu", "chi": "zho", "dut": "nld", "gre": "ell", "cze": "ces", "rum": "ron",
            "may": "msa", "baq": "eus", "per": "fas", "ice": "isl", "mac": "mkd", "slo": "slk", "wel": "cym", "arm": "hye",
            "geo": "kat", "bur": "mya", "tib": "bod", "alb": "sqi", "mao": "mri", "nob": "nor", "nno": "nor"}
        g.mediaTrackMaps = {names: names, threeLetter: threeLetter, bibliographic: bibliographic}
    end if
    return g.mediaTrackMaps
end function

' "Spanish" for "spa"; the code itself when the table doesn't know it; invalid for none or "und". Handles the
' bibliographic ISO 639-2/B codes Emby and Plex emit.
function MediaTrack_languageName(code as Dynamic) as Dynamic
    if code = invalid then return invalid
    if code = "" or code = "und" then return invalid
    t = MediaTrack_terminology(code)
    if t = invalid then t = code
    name = MediaTrack_maps().names[t]
    if name = invalid then return code
    return name
end function

' The ISO 639-2/T code for `code` ("fre" to "fra", "ger" to "deu"; others lowercased as they are). invalid for none or
' "und".
function MediaTrack_terminology(code as Dynamic) as Dynamic
    if code = invalid then return invalid
    c = LCase(code)
    if c = "" or c = "und" then return invalid
    t = MediaTrack_maps().bibliographic[c]
    if t <> invalid then return t
    return c
end function

' Whether the bundled fonts (Latin, Latin Extended-A, Vietnamese; a missing glyph draws as a box) can draw subtitles in
' `code`. No language, or one not listed, counts as Latin. Serbian may be Cyrillic, so it is not.
function MediaTrack_drawable(code as Dynamic) as Boolean
    t = MediaTrack_terminology(code)
    if t = invalid then return true
    three = MediaTrack_maps().threeLetter[t]
    if three <> invalid then t = three
    return Instr(1, " amh ara bel ben bod bul ell fas guj heb hin hye jpn kan kat kaz khm kor lao mal mar mkd mon mya nep pan rus sin srp tam tel tha ukr urd yue zho ", " " + t + " ") = 0
end function

' The same language, /B and /T codes alike; an unknown language matches nothing.
function MediaTrack_sameLanguage(a as Dynamic, b as Dynamic) as Boolean
    t = MediaTrack_terminology(a)
    u = MediaTrack_terminology(b)
    if t = invalid or u = invalid then return false
    return t = u
end function

' Java Locale.isO3Language for a locale tag: "en_US" (Roku's GetCurrentLocale) or "en-US" to "eng", "nb" to "nob".
' invalid when the table doesn't know the language.
function isO3Language(tag as Dynamic) as Dynamic
    if tag = invalid then return invalid
    two = LCase(tag)
    for each sep in ["-", "_"]
        i = Instr(1, two, sep)
        if i > 0 then two = Left(two, i - 1)
    end for
    t = MediaTrack_maps().threeLetter[two]
    if t <> invalid then return t
    if Len(two) = 3 then return two
    return invalid
end function

' Roku's preferred caption language (GetPreferredCaptionLanguage: ISO 639-1, but "sp" for Spanish and "Rm" for Romanian
' in Roku's own list) as an ISO 639-2 code; invalid when unknown.
function isO3CaptionLanguage(code as Dynamic) as Dynamic
    if code = invalid then return invalid
    c = LCase(code)
    if c = "sp" then c = "es"
    if c = "rm" then c = "ro"
    return isO3Language(c)
end function

' Roku's caption style (GetCaptionsOption's Text/Size, Text/Color, Text/Opacity, Background/Color, Background/Opacity:
' "Default", "Large", "Yellow", "75%") as {scale (of the font size), ink and fill (0xRRGGBBAA, the text's and its
' box's)}. Default, or a value Roku's list doesn't have, is the app's own look: white on a 55% black box.
' ponytail: Roku's text font, edge effect and window color are left out (the bundled fonts are one sans family, and a
' Label has no outline or shadow); add them if anyone asks.
function CaptionStyle_make(o as Object) as Object
    colors = {"White": "FFFFFF", "Black": "000000", "Red": "FF0000", "Green": "00FF00", "Blue": "0000FF", "Yellow": "FFFF00",
        "Magenta": "FF00FF", "Cyan": "00FFFF"}
    alphas = {"Off": "00", "25%": "40", "50%": "80", "75%": "BF", "100%": "FF"}
    sizes = {"Extra small": 0.6, "Small": 0.8, "Medium": 1.0, "Large": 1.25, "Extra large": 1.5}
    style = {scale: sizes[o.size], ink: colors[o.textColor], fill: colors[o.backgroundColor]}
    if style.scale = invalid then style.scale = 1.0
    if style.ink = invalid then style.ink = "FFFFFF"
    if style.fill = invalid then style.fill = "000000"
    a = alphas[o.textOpacity]
    if a = invalid then a = "FF"
    style.ink = "0x" + style.ink + a
    a = alphas[o.backgroundOpacity]
    if a = invalid then a = "8C"
    style.fill = "0x" + style.fill + a
    return style
end function

' "English"; the server's own title ("Commentary", "English (AC3 5.1)") when the language is unknown or another track in
' `among` has the same one; "Track <id>" when there is neither (AppModel.trackName). `among` by index: a caller's
' for each over the same array would share its iterator, and stop after one.
function trackName(t as Object, among as Object) as String
    lang = MediaTrack_languageName(t.language)
    n = 0
    for i = 0 to among.Count() - 1
        x = among[i]
        if x.language = invalid or t.language = invalid then
            if x.language = invalid and t.language = invalid then n = n + 1
        else if x.language = t.language then
            n = n + 1
        end if
    end for
    if (lang = invalid or n > 1) and t.title <> "" then return t.title
    if lang <> invalid then return lang
    return "Track " + t.id
end function

' A Plex Stream (/library/metadata/{key}: Media[0].Part[0].Stream[]) as a MediaTrack; invalid for anything but audio
' (streamType 2) and subtitles (3). title is a custom name ("Commentary"), displayTitle Plex's summary ("English (AAC
' Stereo)"): "Commentary · English (AAC Stereo)", but the title alone once it names the summary or the language
' ("English (SDH)" over "English", "Spanish (Castilian)" over "Español"), and the summary alone if it holds the title.
' Stream ids are server-wide counters: iStr, never Str() or Int().
function MediaTrack_fromPlex(st as Object) as Dynamic
    if st.streamType = 2 then
        kind = "audio"
    else if st.streamType = 3 then
        kind = "subtitle"
    else
        return invalid
    end if
    if st.id = invalid then return invalid
    id = iStr(st.id)
    title = "Track " + id
    for each v in [st.codec, st.language, st.title, st.displayTitle]   ' the last one there wins
        if v <> invalid then title = v
    end for
    t = st.title
    d = st.displayTitle
    if t <> invalid and d <> invalid then
        if t <> "" and d <> "" then
            lang = MediaTrack_languageName(st.languageCode)
            if MediaTrack_has(t, d) then
                title = t
            else if lang <> invalid and MediaTrack_has(t, lang) then
                title = t
            else if MediaTrack_has(d, t) then
                title = d
            else
                title = t + " · " + d
            end if
        end if
    end if
    codec = ""
    if st.codec <> invalid then codec = LCase(st.codec)
    return {id: id, kind: kind, language: st.languageCode, title: title, isDefault: isTrue(st["default"]), isForced: isTrue(st.forced),
        isSelected: isTrue(st.selected), codec: codec}
end function

' `a` holds `b`, ignoring case.
function MediaTrack_has(a as String, b as String) as Boolean
    return Instr(1, LCase(a), LCase(b)) > 0
end function

' Roku only: Plex sends subtitle track `t` (MediaTrack_fromPlex) to Roku as a caption track, WebVTT segments in the HLS
' that Roku draws in its caption style, lists in its * panel and shows or hides with its captions, instead of burning
' it into the picture. Plain text only (srt, subrip, mov_text, webvtt, vtt, smi, ttml): ass and ssa keep their styling
' only burned in, image subtitles (pgs, vobsub, dvb) have no text, and eia_608 is in the video already. An unknown
' codec burns, as every Plex subtitle did. Never a forced track: it must show whatever Roku's caption setting says.
function MediaTrack_plexCaption(t as Object) as Boolean
    if t.kind <> "subtitle" or isTrue(t.isForced) or t.codec = invalid then return false
    return Instr(1, " srt subrip mov_text webvtt vtt smi ttml ", " " + t.codec + " ") > 0
end function

' The first part of a Plex MediaContainer's first item (Metadata[0].Media[0].Part[0]: /library/metadata/{key}, a
' transcode decision), or invalid.
function PlexMedia_part(j as Dynamic) as Dynamic
    o = j
    for each k in ["MediaContainer", "Metadata", "Media", "Part"]
        if type(o) <> "roAssociativeArray" then return invalid
        o = o[k]
        if k <> "MediaContainer" then
            if type(o) <> "roArray" then return invalid
            if o.Count() = 0 then return invalid
            o = o[0]
        end if
    end for
    if type(o) <> "roAssociativeArray" then return invalid
    return o
end function

' Roku only: Plex's transcode decision (/video/:/transcode/universal/decision, as JSON) burns the subtitle into the
' picture: the part's subtitle stream (streamType 3) says decision "burn". A caption track it sends says location
' segments-subs instead. False with no subtitle stream, or an answer that isn't a decision.
function PlexDecision_burned(j as Dynamic) as Boolean
    st = PlexDecision_subtitle(j)
    if st = invalid then return false
    return st.decision = "burn"
end function

' Roku only: Plex's transcode decision has a subtitle stream at all (burned in or sent), so the part's pick was there
' when Plex decided. False for an answer that isn't a decision.
function PlexDecision_hasSubtitle(j as Dynamic) as Boolean
    return PlexDecision_subtitle(j) <> invalid
end function

' The decision's subtitle stream (streamType 3), or invalid.
function PlexDecision_subtitle(j as Dynamic) as Dynamic
    part = PlexMedia_part(j)
    if part = invalid then return invalid
    if type(part.Stream) <> "roArray" then return invalid
    for each st in part.Stream
        if type(st) = "roAssociativeArray" then
            if st.streamType = 3 then return st
        end if
    end for
    return invalid
end function

' A Jellyfin or Emby MediaStream (the same on both) as a MediaTrack; invalid for anything but Audio and Subtitle. id is
' its Index; title DisplayTitle, else Title, else DisplayLanguage, else Codec.
function MediaTrack_fromJellyfin(st as Object) as Dynamic
    if st.Type = "Audio" then
        kind = "audio"
    else if st.Type = "Subtitle" then
        kind = "subtitle"
    else
        return invalid
    end if
    if st.Index = invalid then return invalid
    title = ""
    for each v in [st.Codec, st.DisplayLanguage, st.Title, st.DisplayTitle]   ' the last one there wins
        if v <> invalid then title = v
    end for
    return {id: iStr(st.Index), kind: kind, language: st.Language, title: title, isDefault: isTrue(st.IsDefault), isForced: isTrue(st.IsForced)}
end function

' ---- TrackSelection: what the viewer asked for. {audioID (invalid: the server's default), subtitle: {kind: "auto" (the
' server's default) | "off" | "track", id}} ----

function TrackSelection_new(audioID = invalid as Dynamic, subtitle = invalid as Dynamic) as Object
    if subtitle = invalid then subtitle = Subtitle_auto()
    return {audioID: audioID, subtitle: subtitle}
end function

function Subtitle_auto() as Object
    return {kind: "auto"}
end function

function Subtitle_off() as Object
    return {kind: "off"}
end function

' Off for this stream only: Plex's part keeps its pick on the server (skipSubtitles, no PUT).
function Subtitle_skip() as Object
    return {kind: "off", skip: true}
end function

function Subtitle_track(id as String) as Object
    return {kind: "track", id: id}
end function

' A copy with `changes` applied: {audioID} and or {subtitle} (a banner row's pick, the web's TrackChoice.apply as data).
function TrackSelection_copy(s as Object, changes as Object) as Object
    c = TrackSelection_new(s.audioID, s.subtitle)
    if changes.DoesExist("audioID") then c.audioID = changes.audioID
    if changes.subtitle <> invalid then c.subtitle = changes.subtitle
    return c
end function

function TrackSelection_isDefault(s as Object) as Boolean
    return s.audioID = invalid and s.subtitle.kind = "auto"
end function

' The Settings preferences matched against an item's tracks. `subtitleMode` "off" / "on" / anything else = "Forced
' only": Plex leaves that to the server (an explicit Plex pick changes the account-wide choice), Emby and Jellyfin get
' the forced track asked for by index, or none, so the server account's subtitle preference never decides. A forced
' track counts only in `subtitleLanguage`, else `deviceLang`, else the language of the audio that will play (picked,
' else the item's default); a foreign forced track is never shown. An unmatched audio language, or "on" without
' subtitle tracks, = the server's default.
function TrackSelection_preferred(tracks as Object, serverKind as Dynamic, audioLanguage as Dynamic, subtitleMode as String, subtitleLanguage as String, deviceLang = invalid as Dynamic) as Object
    audio = []
    subs = []
    for each t in tracks
        if t.kind = "audio" then audio.Push(t)
        if t.kind = "subtitle" then subs.Push(t)
    end for
    audioID = invalid
    for each t in audio
        if MediaTrack_sameLanguage(t.language, audioLanguage) then
            audioID = t.id
            exit for
        end if
    end for
    if subtitleMode = "off" then
        subtitle = Subtitle_off()
    else if subtitleMode = "on" then
        ' The chosen language if the program has it, else any full subtitle track; forced-only tracks last.
        pick = invalid
        for each t in subs
            if MediaTrack_sameLanguage(t.language, subtitleLanguage) and not isTrue(t.isForced) then
                pick = t
                exit for
            end if
        end for
        if pick = invalid then
            for each t in subs
                if not isTrue(t.isForced) then
                    pick = t
                    exit for
                end if
            end for
        end if
        if pick = invalid and subs.Count() > 0 then pick = subs[0]
        if pick <> invalid then subtitle = Subtitle_track(pick.id) else subtitle = Subtitle_auto()
    else if serverKind <> "emby" and serverKind <> "jellyfin" then
        subtitle = Subtitle_auto()
    else
        forced = []
        for each t in subs
            if isTrue(t.isForced) then forced.Push(t)
        end for
        playing = invalid
        for each t in audio
            if playing = invalid and audioID <> invalid then
                if t.id = audioID then playing = t
            end if
        end for
        for each t in audio
            if playing = invalid and isTrue(t.isDefault) then playing = t
        end for
        if playing = invalid and audio.Count() > 0 then playing = audio[0]
        playingLanguage = invalid
        if playing <> invalid then playingLanguage = playing.language
        pick = invalid
        for each lang in [subtitleLanguage, deviceLang, playingLanguage]
            for each t in forced
                if pick = invalid and MediaTrack_sameLanguage(t.language, lang) then pick = t
            end for
            if pick <> invalid then exit for
        end for
        if pick <> invalid then subtitle = Subtitle_track(pick.id) else subtitle = Subtitle_off()
    end if
    return TrackSelection_new(audioID, subtitle)
end function

' Roku only (certification 4.8): the Settings preferences under Roku's caption setting, `captions`. "on" shows full
' subtitles (TrackSelection_preferred's On). "off" is the setting's Forced only or Off, a saved On counting as Forced
' only: Roku's captions are the app's On. "replay" (On replay, inside a replay's span) changes only what the app draws
' (ids in `drawn`), never what the server burns in, which would reload the stream twice per replay: the On pick when
' drawn, else the first drawn full track in its language (an image one may be listed first). With none, or when the
' setting's selection is burned in, the span keeps the setting's selection.
function TrackSelection_captioned(tracks as Object, serverKind as Dynamic, audioLanguage as Dynamic, subtitleMode as String, captions as String, subtitleLanguage as String, deviceLang as Dynamic, drawn as Object) as Object
    full = TrackSelection_preferred(tracks, serverKind, audioLanguage, "on", subtitleLanguage, deviceLang)
    if captions = "on" then return full
    mode = subtitleMode
    if mode = "on" then mode = "forced"
    base = TrackSelection_preferred(tracks, serverKind, audioLanguage, mode, subtitleLanguage, deviceLang)
    if captions <> "replay" or full.subtitle.kind <> "track" then return base
    if base.subtitle.kind = "track" and not contains(drawn, base.subtitle.id) then return base
    if contains(drawn, full.subtitle.id) then return full
    lang = invalid
    for i = 0 to tracks.Count() - 1
        if tracks[i].kind = "subtitle" and tracks[i].id = full.subtitle.id then lang = tracks[i].language
    end for
    for i = 0 to tracks.Count() - 1
        t = tracks[i]
        if t.kind = "subtitle" and not isTrue(t.isForced) and contains(drawn, t.id) and MediaTrack_sameLanguage(t.language, lang) then return TrackSelection_new(full.audioID, Subtitle_track(t.id))
    end for
    return base
end function

' Roku only: the Subtitle language at its default is Roku's preferred caption language (`caption`, an ISO 639-2 code or
' invalid) when a full subtitle track has it, else the device's language, the order Roku's own player picks in (4.8).
' The other ports' default is the device's language.
function TrackSelection_captionLanguage(tracks as Object, caption as Dynamic, deviceLang as String) as String
    if caption = invalid then return deviceLang
    for i = 0 to tracks.Count() - 1
        t = tracks[i]
        if t.kind = "subtitle" and not isTrue(t.isForced) and MediaTrack_sameLanguage(t.language, caption) then return caption
    end for
    return deviceLang
end function

' Roku only, Plex with Roku's captions off: Plex's own choice (Forced only) is the part's pick on the server, which an
' earlier pick leaves set (in Plex's own player, or here while captions were on). True when that pick is a full
' subtitle in the language of the audio that will play (`audioID`, else the part's selected audio, else its default):
' captions for what is spoken, skipped for this stream (Subtitle_skip). One in another language is a translation, like
' a forced one, and stays, unless it is `put`: the full subtitle this app put on the part for Roku's captions (the
' server can't tell it from Plex's own pick), which Off hides whatever its language.
function TrackSelection_skipsPlexSubtitle(tracks as Object, audioID as Dynamic, put = invalid as Dynamic) as Boolean
    shown = invalid
    picked = invalid
    selected = invalid
    fallback = invalid
    for i = 0 to tracks.Count() - 1
        t = tracks[i]
        if t.kind = "subtitle" and isTrue(t.isSelected) then shown = t
        if t.kind = "audio" then
            if audioID <> invalid then
                if t.id = audioID then picked = t
            end if
            if isTrue(t.isSelected) then selected = t
            if fallback = invalid and isTrue(t.isDefault) then fallback = t
        end if
    end for
    if shown = invalid then return false
    if isTrue(shown.isForced) then return false
    if put <> invalid then
        if shown.id = put then return true
    end if
    playing = picked
    if playing = invalid then playing = selected
    if playing = invalid then playing = fallback
    if playing = invalid then return false
    return MediaTrack_sameLanguage(shown.language, playing.language)
end function

' ---- StableHash and SeededGenerator: FNV-1a 64 of a string seeding SplitMix64, the same on every device ----

' 64-bit FNV-1a over the UTF-8 bytes.
function StableHash_fnv1a(s as String) as LongInteger
    ba = CreateObject("roByteArray")
    ba.FromAsciiString(s)
    h = &hCBF29CE484222325&
    n = ba.Count()
    for i = 0 to n - 1
        b = ba[i] + 0&
        h = ((h or b) and not (h and b)) * &h100000001B3&
    end for
    return h
end function

function SeededGenerator(seed as String) as Object
    ' Kotlin `next()` is `nextRaw` here: NEXT is a keyword.
    return {state: StableHash_fnv1a(seed), nextRaw: SeededGenerator_next, nextBelow: SeededGenerator_nextBelow, nextInt: SeededGenerator_nextInt}
end function

' SplitMix64.
function SeededGenerator_next() as LongInteger
    s = m.state + &h9E3779B97F4A7C15&
    m.state = s
    z = s
    if z >= 0 then t = z \ 1073741824& else t = ((z and &h7FFFFFFFFFFFFFFF&) \ 1073741824&) + 8589934592&   ' z >>> 30
    z = ((z or t) and not (z and t)) * &hBF58476D1CE4E5B9&
    if z >= 0 then t = z \ 134217728& else t = ((z and &h7FFFFFFFFFFFFFFF&) \ 134217728&) + 68719476736&     ' z >>> 27
    z = ((z or t) and not (z and t)) * &h94D049BB133111EB&
    if z >= 0 then t = z \ 2147483648& else t = ((z and &h7FFFFFFFFFFFFFFF&) \ 2147483648&) + 4294967296&   ' z >>> 31
    return (z or t) and not (z and t)
end function

' Swift's RandomNumberGenerator.next(upperBound:), Lemire's nearly divisionless method: the same draws, the same result.
' 0 < bound < 2^31.
function SeededGenerator_nextBelow(bound as LongInteger) as LongInteger
    r = U64_mulBound(m.nextRaw(), bound)
    if U64_less(r[1], bound) then
        ' (0 - bound) mod bound, which is 2^64 mod bound: (2^32 mod bound)^2 mod bound.
        q = 4294967296& mod bound
        t = q * q mod bound
        while U64_less(r[1], t)
            r = U64_mulBound(m.nextRaw(), bound)
        end while
    end if
    return r[0]
end function

' Swift's Int.random(in: 0..<until, using:).
function SeededGenerator_nextInt(until as Integer) as Integer
    return m.nextBelow(until)
end function

' Swift's shuffled(using:): Fisher-Yates front to back, each swap partner from Int.random(in: 0..<remaining).
function shuffled(list as Object, using as Object) as Object
    result = []
    result.Append(list)
    amount = result.Count()
    i = 0
    while amount > 1
        r = using.nextInt(amount)
        amount = amount - 1
        t = result[i]
        result[i] = result[i + r]
        result[i + r] = t
        i = i + 1
    end while
    return result
end function
