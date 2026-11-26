' The track checks: TrackSelection_preferred (the web's models.test.ts, from Kotlin's TrackSelectionTests), Roku's
' caption setting over it (Roku only: its language, its style, a replay's span, Plex's skip), the language helpers, the
' banner's track names, the servers' streams as tracks, the Plex subtitles Roku gets as caption tracks and the
' transcode decision that says so, WebVTT and its cue lookup, and the Lang helpers they use (toIntOrNull, nextIn).

sub main()
    t = {fails: 0, checks: 0}
    tracks = [TT_audio("1", "eng", "English"), TT_sub("2", "fre", "French (Forced SUBRIP)", false, true),
        TT_sub("3", "eng", "English (Default Forced SUBRIP)", true, true), TT_sub("4", "eng", "English (SUBRIP)", false, false)]

    ' Forced only picks the forced track on Emby and Jellyfin.
    TT_eq(t, TT_pick(tracks, "emby", "forced", "eng"), "track 3", "forced emby")
    TT_eq(t, TT_pick(tracks, "jellyfin", "forced", "eng"), "track 3", "forced jellyfin")
    TT_eq(t, TT_pick(tracks, "emby", "forced", "spa"), "track 3", "forced, English audio")
    TT_eq(t, TT_sel(TrackSelection_preferred(tracks, "emby", invalid, "forced", "spa", "fra")), "track 2", "forced, device French")
    TT_eq(t, TT_pick([tracks[1], tracks[2]], "emby", "forced", "spa"), "off", "forced, no audio track to go by")
    TT_eq(t, TT_pick([TT_audio("1", "spa", "Spanish"), tracks[1], tracks[2], tracks[3]], "emby", "forced", "spa"), "off", "forced, Spanish audio")
    TT_eq(t, TT_pick([tracks[0], tracks[3]], "emby", "forced", "eng"), "off", "forced, no forced track")

    ' Bibliographic and terminology codes match.
    TT_eq(t, TT_pick(tracks, "emby", "forced", "fra"), "track 2", "fra matches fre")
    ger = [TT_audio("1", "ger", "Deutsch"), TT_sub("2", "ger", "Deutsch", false, false), TT_sub("3", "eng", "English", false, false)]
    TT_eq(t, TT_pick(ger, "emby", "on", "deu"), "track 2", "deu matches ger")
    TT_eq(t, TrackSelection_preferred(ger, "emby", "deu", "off", "eng").audioID, "1", "audio deu")
    TT_check(t, MediaTrack_sameLanguage("CHI", "zho"), "CHI zho")
    TT_check(t, MediaTrack_sameLanguage("nob", "nor"), "nob nor")
    TT_check(t, MediaTrack_sameLanguage("NNO", "nor"), "NNO nor")
    TT_check(t, not MediaTrack_sameLanguage(invalid, invalid), "invalid invalid")
    TT_check(t, not MediaTrack_sameLanguage("und", "und"), "und und")

    ' A forced track without a language never counts; Plex leaves Forced only to the server.
    TT_eq(t, TT_pick([tracks[0], TT_sub("2", invalid, "Forced", false, true)], "emby", "forced", "eng"), "off", "forced, no language")
    TT_eq(t, TT_pick(tracks, "plex", "forced", "eng"), "auto", "forced plex")
    TT_eq(t, TT_pick(tracks, invalid, "forced", "eng"), "auto", "forced no server")

    ' On and off.
    TT_eq(t, TT_pick(tracks, "emby", "on", "eng"), "track 4", "on emby")
    TT_eq(t, TT_pick(tracks, "plex", "on", "eng"), "track 4", "on plex")
    TT_eq(t, TT_pick(tracks, "emby", "off", "eng"), "off", "off")
    TT_eq(t, TT_pick([tracks[0]], "emby", "on", "eng"), "auto", "on, no subtitle tracks")
    TT_eq(t, TrackSelection_preferred(tracks, "emby", "eng", "off", "eng").audioID, "1", "audio eng")
    TT_check(t, TrackSelection_preferred(tracks, "plex", "spa", "forced", "eng").audioID = invalid, "audio unmatched")

    ' A selection's copy and default.
    d = TrackSelection_new()
    TT_check(t, TrackSelection_isDefault(d), "new is default")
    a = TrackSelection_copy(d, {audioID: "7"})
    TT_check(t, a.audioID = "7" and a.subtitle.kind = "auto" and not TrackSelection_isDefault(a), "copy audio")
    o = TrackSelection_copy(a, {subtitle: Subtitle_off()})
    TT_check(t, o.audioID = "7" and o.subtitle.kind = "off" and a.subtitle.kind = "auto", "copy subtitle")

    ' Language names, the device's language.
    ' Subtitles the bundled fonts can draw; the others are burned in (JF_tracks).
    for each c in [invalid, "", "und", "eng", "fre", "POL", "vie", "tur", "ron", "xx"]
        TT_check(t, MediaTrack_drawable(c), "drawable")
    end for
    for each c in ["chi", "zho", "zh", "JPN", "ja", "kor", "rus", "ukr", "gre", "ara", "heb", "per", "tha", "srp"]
        TT_check(t, not MediaTrack_drawable(c), "not drawable")
    end for
    TT_eq(t, MediaTrack_languageName("spa"), "Spanish", "spa")
    TT_eq(t, MediaTrack_languageName("fre"), "French", "fre")
    TT_eq(t, MediaTrack_languageName("ENG"), "English", "ENG")
    TT_eq(t, MediaTrack_languageName("en"), "English", "en")
    TT_eq(t, MediaTrack_languageName("mao"), "Māori", "mao")
    TT_eq(t, MediaTrack_languageName("xyz"), "xyz", "unknown code")
    TT_check(t, MediaTrack_languageName("und") = invalid and MediaTrack_languageName("") = invalid and MediaTrack_languageName(invalid) = invalid, "no language")
    TT_eq(t, isO3Language("en_US"), "eng", "en_US")
    TT_eq(t, isO3Language("en-US"), "eng", "en-US")
    TT_eq(t, isO3Language("pt_BR"), "por", "pt_BR")
    TT_eq(t, isO3Language("nb_NO"), "nob", "nb_NO")
    TT_eq(t, isO3Language("fil"), "fil", "three letters")
    TT_check(t, isO3Language("zz_ZZ") = invalid and isO3Language("") = invalid, "unknown locale")
    ' Roku's caption language codes, its own odd ones too, and its caption style.
    TT_eq(t, isO3CaptionLanguage("en"), "eng", "caption en")
    TT_eq(t, isO3CaptionLanguage("sp"), "spa", "caption sp")
    TT_eq(t, isO3CaptionLanguage("es"), "spa", "caption es")
    TT_eq(t, isO3CaptionLanguage("Pt"), "por", "caption Pt")
    TT_eq(t, isO3CaptionLanguage("Rm"), "ron", "caption Rm")
    TT_check(t, isO3CaptionLanguage("") = invalid and isO3CaptionLanguage(invalid) = invalid, "caption none")
    d = CaptionStyle_make({size: "Default", textColor: "Default", textOpacity: "Default", backgroundColor: "Default", backgroundOpacity: "Default"})
    TT_check(t, d.scale = 1.0 and d.ink = "0xFFFFFFFF" and d.fill = "0x0000008C", "caption style default")
    y = CaptionStyle_make({size: "Large", textColor: "Yellow", textOpacity: "75%", backgroundColor: "Blue", backgroundOpacity: "Off"})
    TT_check(t, y.scale = 1.25 and y.ink = "0xFFFF00BF" and y.fill = "0x0000FF00", "caption style set")
    TT_eq(t, CaptionStyle_make({size: "Huge", textColor: "", textOpacity: "", backgroundColor: "", backgroundOpacity: "50%"}).fill, "0x00000080", "caption style unknown")

    ' Roku's caption setting over the settings (Roku only): On, a replay's span (subtitles the app draws only), off.
    TT_eq(t, TT_sel(TrackSelection_captioned(tracks, "emby", invalid, "forced", "on", "eng", "eng", ["4"])), "track 4", "captions on")
    TT_eq(t, TT_sel(TrackSelection_captioned(tracks, "plex", invalid, "off", "on", "eng", "eng", [])), "track 4", "captions on over the app's Off")
    TT_eq(t, TT_sel(TrackSelection_captioned(tracks, "emby", invalid, "on", "off", "eng", "eng", ["4"])), "track 3", "captions off: a saved On is Forced only")
    TT_eq(t, TT_sel(TrackSelection_captioned(tracks, "emby", invalid, "off", "off", "eng", "eng", ["4"])), "off", "captions off, the app's Off")
    TT_eq(t, TT_sel(TrackSelection_captioned(tracks, "emby", invalid, "forced", "replay", "eng", "eng", ["3", "4"])), "track 4", "a replay draws")
    TT_eq(t, TT_sel(TrackSelection_captioned(tracks, "emby", invalid, "forced", "replay", "eng", "eng", ["3"])), "track 3", "a replay never burns one in")
    TT_eq(t, TT_sel(TrackSelection_captioned(tracks, "plex", invalid, "forced", "replay", "eng", "eng", [])), "auto", "a replay on Plex")
    TT_eq(t, TT_sel(TrackSelection_captioned([tracks[0]], "emby", invalid, "forced", "replay", "eng", "eng", [])), "off", "a replay, no subtitles")
    TT_eq(t, TT_sel(TrackSelection_captioned(tracks, "emby", invalid, "forced", "replay", "eng", "eng", ["4"])), "track 3", "a replay never burns one out")
    pgs = [TT_audio("1", "eng", "English"), TT_sub("2", "eng", "English (PGSSUB)", false, false), TT_sub("3", "eng", "English (SUBRIP)", false, false)]
    TT_eq(t, TT_sel(TrackSelection_captioned(pgs, "jellyfin", invalid, "forced", "replay", "eng", "eng", ["3"])), "track 3", "a replay draws a drawn one in the On pick's language")
    pfr = [TT_audio("1", "eng", "English"), TT_sub("2", "eng", "English (PGSSUB)", false, false), TT_sub("3", "fre", "French (SUBRIP)", false, true)]
    TT_eq(t, TT_sel(TrackSelection_captioned(pfr, "jellyfin", invalid, "forced", "replay", "eng", "eng", ["3"])), "off", "a replay, none in that language")
    ' The Subtitle language at its default: Roku's caption language when a full track has it, else the device's.
    TT_eq(t, TrackSelection_captionLanguage(tracks, "eng", "spa"), "eng", "caption language, a full track")
    TT_eq(t, TrackSelection_captionLanguage(tracks, "fra", "spa"), "spa", "caption language, only a forced track")
    TT_eq(t, TrackSelection_captionLanguage(tracks, invalid, "spa"), "spa", "no caption language")
    TT_eq(t, TrackSelection_captionLanguage(ger, "deu", "eng"), "deu", "caption language, a ger track")
    fe = [TT_audio("1", "eng", "English"), TT_sub("5", "fre", "French", false, false), TT_sub("6", "eng", "English", false, false)]
    TT_eq(t, TT_sel(TrackSelection_captioned(fe, "jellyfin", invalid, "forced", "on", TrackSelection_captionLanguage(fe, "spa", "eng"), "eng", ["5", "6"])), "track 6", "caption language missing: the device's")
    ' Plex with Roku's captions off: the part's full subtitle in the spoken language is skipped; a translation stays.
    TT_check(t, not TrackSelection_skipsPlexSubtitle(TT_plexTracks("", ""), invalid), "plex skip, nothing selected")
    TT_check(t, TrackSelection_skipsPlexSubtitle(TT_plexTracks("3", ""), invalid), "plex skip, the default audio's language")
    TT_check(t, not TrackSelection_skipsPlexSubtitle(TT_plexTracks("4", ""), invalid), "plex skip, a translation stays")
    TT_check(t, not TrackSelection_skipsPlexSubtitle(TT_plexTracks("5", ""), invalid), "plex skip, a forced one stays")
    TT_check(t, TrackSelection_skipsPlexSubtitle(TT_plexTracks("4", "2"), invalid), "plex skip, the selected audio")
    TT_check(t, not TrackSelection_skipsPlexSubtitle(TT_plexTracks("3", ""), "2"), "plex skip, the picked audio")
    TT_check(t, TrackSelection_skipsPlexSubtitle(TT_plexTracks("4", "1"), "2"), "plex skip, the picked audio over the selected")
    TT_check(t, TrackSelection_skipsPlexSubtitle(TT_plexTracks("4", ""), invalid, "4"), "plex skip, the app's own translation")
    TT_check(t, not TrackSelection_skipsPlexSubtitle(TT_plexTracks("4", ""), invalid, "3"), "plex skip, another of the app's picks")
    TT_check(t, not TrackSelection_skipsPlexSubtitle(TT_plexTracks("5", ""), invalid, "5"), "plex skip, the app's forced one stays")
    TT_check(t, MediaTrack_fromPlex({id: 7, streamType: 3, selected: true}).isSelected, "plex selected")
    TT_check(t, not MediaTrack_fromPlex({id: 7, streamType: 3}).isSelected, "plex not selected")

    ' The banner's track names.
    TT_eq(t, trackName(tracks[0], [tracks[0]]), "English", "name by language")
    two = [TT_audio("1", "eng", "English (AC3 5.1)"), TT_audio("2", "eng", "Commentary")]
    TT_eq(t, trackName(two[1], two), "Commentary", "a shared language: the title")
    TT_eq(t, trackName(TT_audio("5", invalid, "Director"), []), "Director", "no language: the title")
    TT_eq(t, trackName(TT_audio("5", invalid, ""), []), "Track 5", "nothing: the id")
    TT_eq(t, trackName(TT_audio("5", "xyz", ""), []), "xyz", "an unknown code")
    named = []
    for each tr in two   ' a for each over the list trackName reads (it must not share the loop's iterator)
        named.Push(trackName(tr, two))
    end for
    TT_eq(t, named.Join("|"), "English (AC3 5.1)|Commentary", "trackName inside a for each over its own list")

    ' Plex streams as tracks.
    TT_check(t, MediaTrack_fromPlex({id: 1, streamType: 1, codec: "h264"}) = invalid, "plex video skipped")
    p = MediaTrack_fromPlex({id: 20000001, streamType: 2, languageCode: "eng", displayTitle: "English (AAC Stereo)", title: "Commentary", "default": true})
    TT_check(t, p.id = "20000001" and p.kind = "audio" and p.language = "eng" and p.isDefault and not p.isForced, "plex audio fields")
    TT_eq(t, p.title, "Commentary · English (AAC Stereo)", "plex title and summary")
    TT_eq(t, MediaTrack_fromPlex({id: 2, streamType: 3, languageCode: "eng", displayTitle: "English", title: "English (SDH)"}).title, "English (SDH)", "plex title holds the summary")
    TT_eq(t, MediaTrack_fromPlex({id: 2, streamType: 3, languageCode: "spa", displayTitle: "Español (SRT)", title: "Spanish (Castilian)"}).title, "Spanish (Castilian)", "plex title holds the language")
    TT_eq(t, MediaTrack_fromPlex({id: 2, streamType: 3, displayTitle: "English (Forced SRT)", title: "Forced"}).title, "English (Forced SRT)", "plex summary holds the title")
    TT_eq(t, MediaTrack_fromPlex({id: 3, streamType: 3, language: "English"}).title, "English", "plex language only")
    TT_eq(t, MediaTrack_fromPlex({id: 4, streamType: 3, codec: "pgs"}).title, "pgs", "plex codec only")
    TT_eq(t, MediaTrack_fromPlex({id: 5, streamType: 3}).title, "Track 5", "plex nothing")
    TT_check(t, MediaTrack_fromPlex({id: 6, streamType: 3, forced: true}).isForced, "plex forced")
    TT_eq(t, MediaTrack_fromPlex({id: 6, streamType: 3, codec: "SRT"}).codec, "srt", "plex codec, lowercase")
    TT_eq(t, MediaTrack_fromPlex({id: 6, streamType: 3}).codec, "", "plex no codec")

    ' Plex subtitles Roku gets as caption tracks (WebVTT in the HLS): full text ones. The rest are burned in.
    for each c in ["srt", "subrip", "mov_text", "webvtt", "vtt", "smi", "ttml", "SubRip"]
        TT_check(t, MediaTrack_plexCaption(MediaTrack_fromPlex({id: 8, streamType: 3, codec: c})), "plex caption track: " + c)
    end for
    for each c in ["ass", "ssa", "pgs", "hdmv_pgs_subtitle", "vobsub", "dvd_subtitle", "dvb_subtitle", "eia_608", "xyz", ""]
        TT_check(t, not MediaTrack_plexCaption(MediaTrack_fromPlex({id: 8, streamType: 3, codec: c})), "plex burns: " + c)
    end for
    TT_check(t, not MediaTrack_plexCaption(MediaTrack_fromPlex({id: 8, streamType: 3})), "plex burns: no codec")
    TT_check(t, not MediaTrack_plexCaption(MediaTrack_fromPlex({id: 8, streamType: 3, codec: "srt", forced: true})), "plex burns a forced srt")
    TT_check(t, not MediaTrack_plexCaption(MediaTrack_fromPlex({id: 8, streamType: 2, codec: "srt"})), "plex audio is no caption track")
    TT_check(t, not MediaTrack_plexCaption(tracks[3]), "a track with no codec (Jellyfin, Emby) is no caption track")
    ' Plex's transcode decision: the caption track as WebVTT segments, or burned in after all.
    TT_check(t, not PlexDecision_burned(TT_decision({streamType: 3, codec: "webvtt", decision: "transcode", location: "segments-subs"})), "decision, a caption track")
    TT_check(t, PlexDecision_burned(TT_decision({streamType: 3, codec: "srt", decision: "burn", location: "segments-video"})), "decision, burned in after all")
    TT_check(t, not PlexDecision_burned(TT_decision({streamType: 2, decision: "transcode"})), "decision, no subtitle stream")
    TT_check(t, not PlexDecision_burned(ParseJson("{""MediaContainer"":{""size"":0}}")), "decision, no item")
    TT_check(t, not PlexDecision_burned(invalid) and not PlexDecision_burned(ParseJson("[1]")) and not PlexDecision_burned("x"), "decision, not one")
    TT_check(t, PlexDecision_hasSubtitle(TT_decision({streamType: 3, codec: "webvtt", decision: "transcode", location: "segments-subs"})), "decision has the caption track")
    TT_check(t, PlexDecision_hasSubtitle(TT_decision({streamType: 3, codec: "srt", decision: "burn", location: "segments-video"})), "decision has a burned subtitle")
    TT_check(t, not PlexDecision_hasSubtitle(TT_decision({streamType: 2, decision: "transcode"})), "decision without a subtitle: asked again")
    TT_check(t, not PlexDecision_hasSubtitle(invalid) and not PlexDecision_hasSubtitle(ParseJson("{""MediaContainer"":{""size"":0}}")), "decision, not one: no subtitle")
    TT_eq(t, iStr(PlexMedia_part(ParseJson("{""MediaContainer"":{""Metadata"":[{""Media"":[{""Part"":[{""id"":42}]}]}]}}")).id), "42", "a part")
    TT_check(t, PlexMedia_part(ParseJson("{""MediaContainer"":{""Metadata"":[{""Media"":[]}]}}")) = invalid, "no part")

    ' Jellyfin and Emby streams as tracks.
    TT_check(t, MediaTrack_fromJellyfin({Index: 0, Type: "Video"}) = invalid, "jellyfin video skipped")
    j = MediaTrack_fromJellyfin({Index: 3, Type: "Subtitle", Language: "eng", Title: "SDH", DisplayTitle: "English (SDH) - SUBRIP", IsForced: true})
    TT_check(t, j.id = "3" and j.kind = "subtitle" and j.language = "eng" and j.isForced and not j.isDefault, "jellyfin fields")
    TT_eq(t, j.title, "English (SDH) - SUBRIP", "jellyfin display title")
    TT_eq(t, MediaTrack_fromJellyfin({Index: 1, Type: "Audio", Codec: "aac", DisplayLanguage: "English"}).title, "English", "jellyfin display language")
    TT_eq(t, MediaTrack_fromJellyfin({Index: 1, Type: "Audio"}).title, "", "jellyfin nothing")

    ' WebVTT.
    lf = Chr(10)
    crlf = Chr(13) + lf
    src = "WEBVTT" + crlf + crlf + "NOTE a comment" + crlf + crlf + "1" + crlf + "00:00:01.000 --> 00:00:04.000 align:start" + crlf
    src = src + "<i>Hello</i> &amp; welcome" + crlf + "{\an8}second &lt;line&gt;" + crlf + crlf + "00:03.5 --> 00:05,25" + crlf + "Overlap" + crlf + crlf
    src = src + "00:00:06.000 --> 00:00:06.000" + lf + "Empty span" + lf + lf + "00:00:07.000 --> 00:00:08.000" + lf + "<b></b>" + lf + lf
    src = src + "1:00:00.000 --> 1:00:02.000" + lf + "An hour&nbsp;in"
    cues = parseWebVTT(src)
    TT_eq(t, iStr(cues.Count()), "3", "cue count")
    if cues.Count() = 3 then
        TT_check(t, cues[0].start = 1 and cues[0].finish = 4, "cue 1 times")
        TT_eq(t, cues[0].text, "Hello & welcome" + lf + "second <line>", "cue 1 text")
        TT_check(t, cues[1].start = 3.5 and cues[1].finish = 5.25, "cue 2 times")
        TT_check(t, cues[2].start = 3600 and cues[2].finish = 3602 and cues[2].text = "An hour in", "cue 3")
    end if
    TT_eq(t, cueText(cues, 0.5), "", "before the first cue")
    TT_eq(t, cueText(cues, 1), "Hello & welcome" + lf + "second <line>", "at a cue's start")
    TT_eq(t, cueText(cues, 3.75), "Hello & welcome" + lf + "second <line>" + lf + "Overlap", "overlapping cues")
    TT_eq(t, cueText(cues, 4), "Overlap", "at a cue's end")
    TT_eq(t, cueText(cues, -1), "", "no picture yet")
    TT_eq(t, cueText([], 3), "", "no cues")
    ' The lookup against a plain scan, with a long cue under short ones.
    many = "WEBVTT" + lf + lf + "00:00:00.000 --> 00:01:00.000" + lf + "Long"
    for k = 0 to 59
        many = many + lf + lf + "00:00:" + zeroPad(k, 2) + ".000 --> 00:00:" + zeroPad(k, 2) + ".800" + lf + "Line " + iStr(k)
    end for
    mc = parseWebVTT(many)
    same = mc.Count() = 61
    x = -0.5#
    while x < 62
        if cueText(mc, x) <> TT_scan(mc, x) then same = false
        x = x + 0.25#
    end while
    TT_check(t, same, "the lookup is the scan")
    unordered = parseWebVTT("00:00:05.000 --> 00:00:06.000" + lf + "B" + lf + lf + "00:00:01.000 --> 00:00:02.000" + lf + "A")
    TT_check(t, unordered.Count() = 2 and unordered[0].text = "A" and cueText(unordered, 5.5) = "B", "a file out of order")
    notes = parseWebVTT("00:00:01.000 --> 00:00:02.000" + lf + Chr(9834) + " Happy birthday " + Chr(9835) + lf + lf + "00:00:03.000 --> 00:00:04.000" + lf + Chr(9833) + " " + Chr(9836))
    TT_eq(t, cueText(notes, 1.5), "# Happy birthday #", "music notes as #")
    TT_eq(t, cueText(notes, 3.5), "# #", "a music-only cue")

    ' toIntOrNull and nextIn.
    TT_check(t, toIntOrNull("12") = 12 and toIntOrNull("-1") = -1 and toIntOrNull("+5") = 5, "toIntOrNull digits")
    TT_check(t, toIntOrNull("x") = invalid and toIntOrNull("") = invalid and toIntOrNull("1.5") = invalid and toIntOrNull(invalid) = invalid, "toIntOrNull rejects")
    langs = [invalid, "eng", "spa"]
    TT_eq(t, nextIn(langs, invalid), "eng", "nextIn after invalid")
    TT_check(t, nextIn(langs, "spa") = invalid, "nextIn wraps to invalid")
    TT_check(t, nextIn(langs, "xyz") = invalid, "nextIn unknown is the first")
    TT_eq(t, nextIn(["forced", "on", "off"], "auto"), "forced", "nextIn unknown mode")
    TT_eq(t, nextIn(["forced", "on", "off"], "on"), "off", "nextIn mode")

    if t.fails = 0 then
        print "PASS tracks: " + iStr(t.checks) + " checks"
    else
        print "FAIL tracks: " + iStr(t.fails) + " of " + iStr(t.checks) + " checks failed"
    end if
end sub

function TT_audio(id as String, language as Dynamic, title as String) as Object
    return {id: id, kind: "audio", language: language, title: title}
end function

function TT_sub(id as String, language as Dynamic, title as String, isDefault as Boolean, isForced as Boolean) as Object
    return {id: id, kind: "subtitle", language: language, title: title, isDefault: isDefault, isForced: isForced}
end function

' A Plex part's tracks: English (the default) and French audio; full English and French subtitles, a forced English
' one; Plex's selected flag on subtitle `subID` and audio `audioID` ("" for none).
function TT_plexTracks(subID as String, audioID as String) as Object
    out = [TT_audio("1", "eng", "English"), TT_audio("2", "fra", "French"), TT_sub("3", "eng", "English", false, false),
        TT_sub("4", "fra", "French", false, false), TT_sub("5", "eng", "English (Forced)", false, true)]
    out[0]["isDefault"] = true
    for i = 0 to out.Count() - 1
        out[i]["isSelected"] = (out[i].id = subID or out[i].id = audioID)
    end for
    return out
end function

' A Plex transcode decision's JSON: the video copied, the audio transcoded, and subtitle stream `st`.
function TT_decision(st as Object) as Object
    return ParseJson(FormatJson({"MediaContainer": {"Metadata": [{"Media": [{"Part": [{"Stream": [{"streamType": 1, "decision": "copy", "location": "segments-av"}, {"streamType": 2, "decision": "transcode"}, st]}]}]}]}}))
end function

function TT_pick(tracks as Object, serverKind as Dynamic, mode as String, lang as String) as String
    return TT_sel(TrackSelection_preferred(tracks, serverKind, invalid, mode, lang))
end function

' A selection's subtitle as "auto", "off" or "track <id>".
function TT_sel(s as Object) as String
    if s.subtitle.kind = "track" then return "track " + s.subtitle.id
    return s.subtitle.kind
end function

' cueText's definition: every cue covering `x`, in order.
function TT_scan(cues as Object, x as Double) as String
    out = []
    for each c in cues
        if x >= c.start and x < c.finish then out.Push(c.text)
    end for
    return out.Join(Chr(10))
end function

sub TT_eq(t as Object, got as Dynamic, want as String, label as String)
    ok = false
    if got <> invalid then ok = got = want
    TT_check(t, ok, label)
    if not ok then
        shown = "invalid"
        if got <> invalid then shown = got
        print "  got [" + shown + "] want [" + want + "]"
    end if
end sub

sub TT_check(t as Object, ok as Boolean, label as String)
    t.checks = t.checks + 1
    if not ok then
        t.fails = t.fails + 1
        print "FAIL " + label
    end if
end sub
