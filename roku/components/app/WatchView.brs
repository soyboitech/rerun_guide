' Port of web/src/app/WatchScreen.tsx (Late Show): the full-screen player, the break's station card, the loader, the
' Paused chip and the banner (channel, title, next, progress, then its buttons or "Tonight on"). The player reloads
' when what should play changes (the load key: channel, slot, break, and m.tunes for a Start over or a skip the stream
' could not follow); Pause and Play only pause, and a skip seeks inside the stream. A program's tracks come first (the
' banner's Audio and Subtitles, and the selection its stream is asked with); Jellyfin and Emby text subtitles are drawn
' over the picture.
' Not on Roku yet: trailers in the breaks (the station card always shows), the station ident and sting, the VHS rewind,
' the static between channels, channel 99's scramble, and the paused program's art.

sub WatchView_build(parent as Object)
    t = m.t
    ' seekSeen: the model's skips (m.seek) the picture has in it, invalid while nothing on screen follows them.
    ' seekAsked: the last press a reload was asked for. sought: where the last seek (a skip's, or the load's own start)
    ' sent the picture, kept until `position` says so again (or 2 s after the seek is over); -1 when none. seeking: that
    ' seek is still on its way. seekBegan: since when (Time_now) the model's clock has run with it on its way, 0 when not.
    ' loadedKey: the load whose stream is attached, "" while none is (fetching, failed, stopped). shownSlot: the channel
    ' and slot whose picture was last up, so a reload of it buffers rather than tunes in. tracksItem: the item whose tracks
    ' m.playbackTracks holds. subtitleRisk: the attached load asked for a subtitle in the stream, burned in or Plex's
    ' caption track (the one thing a failure before the first frame is blamed on), of program riskItem. The drawn
    ' subtitle: subURL (its WebVTT, "" for none), its cues, subText (on screen now), subNotice (loading, or the
    ' failure), subSerial (the fetch that counts), subFailed (it failed: the next load asks again), cueFiles (this
    ' program's cues by url, the replay span's fetched ahead too: WatchView_prefetch), cueFailed (this program's urls
    ' that failed: never fetched ahead again; a span still asks once), prefetching (that url on its way). loadedBurn:
    ' the subtitle the attached load has burned in ("" for none; burnedSubtitle), a caption track Plex burned in after
    ' all too. loadedCaption: the caption track the attached load asked for ("" for none; captionTrack). burnsCaption:
    ' the program whose caption track Plex burned in after all (onWatchSource), not asked for again under On replay.
    ' captionsAbove: Roku's own captions are moved above the banner (captionRenderArea).
    g = {loadKey: "", loadedKey: "", shownSlot: "", seekAsked: 0, sought: -1, seeking: false, seekBegan: 0, tracksItem: "",
         subtitleRisk: false, riskItem: "", subURL: "", cues: [], subText: "", subNotice: invalid, subLoading: false, subSerial: 0,
         subTicking: false, subFailed: false, cueFiles: newMap(), cueFailed: newMap(), prefetching: "", loadedBurn: "", loadedCaption: "",
         burnsCaption: "", captionsAbove: false}
    g.root = UI_group(parent)
    UI_rect(g.root, 0, 0, 1920, 1080, t.black)
    g.hue = UI_poster(g.root, 0, 0, 1920, 1080, "pkg:/images/picture.png")
    g.art = UI_poster(g.root, 0, 0, 1920, 1080, "")
    g.art.loadDisplayMode = "scaleToZoom"
    ' Focused while its picture is up (PlayerVideo, syncFocus), so * over the picture opens Roku's Options panel.
    g.video = g.root.CreateChild("PlayerVideo")
    g.video.width = 1920
    g.video.height = 1080
    g.video.enableUI = false
    g.video.visible = false
    g.video.ObserveField("state", "onWatchState")
    ' The drawn subtitle (WatchView_drawSubtitles): a box and a label per line, over the picture and under the rest.
    g.sub = UI_group(g.root)
    g.subRows = []
    g.subTimer = g.root.CreateChild("Timer")
    g.subTimer.repeat = true
    g.subTimer.duration = 0.2
    g.subTimer.ObserveField("fire", "onSubtitleTick")
    ' The stand-in while no stream is attached.
    g.standIn = UI_group(g.root)
    g.standKicker = UI_label(g.standIn, 160, 430, "", UI_body(24, 600), "0xFFFFFFC7", 1600, "center")
    g.standTitle = UI_label(g.standIn, 360, 480, "", UI_heading(56, 600), t.white, 1200, "center", 2)
    g.standError = UI_label(g.standIn, 360, 640, "", UI_body(28), t.accent, 1200, "center", 2)
    ' The station card: what just ended and what's next, so a channel between programs doesn't look broken.
    g.station = UI_group(g.root)
    UI_rect(g.station, 0, 0, 1920, 1080, t.bg)
    g.stNumber = UI_label(g.station, 0, 150, "", UI_heading(220), t.accent, 1920, "center")
    g.stName = UI_label(g.station, 160, 420, "", UI_heading(80), t.ink, 1600, "center")
    g.stEnded = UI_label(g.station, 260, 560, "", UI_body(36), t.ink, 1400, "center")
    g.stNext = UI_label(g.station, 260, 616, "", UI_body(36), t.mute, 1400, "center")
    g.stHints = []
    for each glyph in ["glyph-ok.png", "glyph-play.png"]
        cap = UI_rect(g.station, 0, 0, 48, 34, t.line, 8)
        inner = UI_rect(g.station, 0, 0, 44, 30, t.bg, 6)
        sym = UI_poster(g.station, 0, 0, 30, 20, "pkg:/images/" + glyph, t.dim)
        l = UI_label(g.station, 0, 0, "", UI_body(26, 500), t.mute)
        g.stHints.Push({cap: cap, inner: inner, sym: sym, label: l})
    end for
    ' The loader: centered at 960, 400 with its caption (353 tall), clear of the banner. The caption is set as it shows.
    g.loader = Loader_build(g.root, 800, 223, 320, ["Tuning in…"])
    ' Paused: a chip top left.
    g.paused = UI_group(g.root, 80, 64)
    UI_rect(g.paused, 0, 0, 236, 72, "0x00000099", 24)
    UI_rect(g.paused, 28, 18, 10, 36, t.white)
    UI_rect(g.paused, 46, 18, 10, 36, t.white)
    UI_label(g.paused, 78, 15, "Paused", UI_body(32, 600), t.white)
    ' The banner: 72 from the sides, 56 from the bottom.
    b = UI_group(g.root, 72, 626)
    g.banner = b
    UI_rect(b, 0, 0, 1776, 398, "0x14110FEB", 30)
    g.bPill = UI_pill(b, 44, 36, "", UI_body(28, 700), t.accentInk, t.accent, 16, 3)
    g.bName = UI_label(b, 0, 39, "", UI_body(28, 600), t.ink)
    g.bTag = UI_label(b, 0, 39, "", UI_body(28), t.mute)
    g.bTitle = UI_label(b, 44, 86, "", UI_heading(72, 700), t.ink, 1180)
    g.bSub = UI_label(b, 44, 182, "", UI_body(32), t.mute, 1180)
    g.bUpNext = UI_label(b, 1272, 108, "", UI_body(24, 600), t.dim, 460, "right")
    g.bNext = UI_label(b, 1272, 142, "", UI_body(34, 600), t.ink, 460, "right")
    g.bElapsed = UI_label(b, 44, 248, "", UI_body(26, 600), t.ink)
    g.bBarTrack = UI_rect(b, 0, 261, 100, 8, t.line, 4)
    g.bBarFill = UI_rect(b, 0, 261, 8, 8, t.accent, 4)
    g.bBarRing = UI_rect(b, 0, 255, 100, 20, "0xF3EBE040", 8)
    g.bEnds = UI_label(b, 0, 248, "", UI_body(26, 600), t.ink)
    g.bStatus = UI_label(b, 1392, 248, "", UI_body(26, 600), t.ink, 340, "right")
    g.bChips = []
    g.bTonight = UI_group(b, 44, 304)
    g.bTonightHead = UI_label(g.bTonight, 0, 19, "", UI_body(22, 600), t.dim)
    g.bTonightRows = []
    for i = 0 to 3
        row = {}
        row.bg = UI_rect(g.bTonight, 0, 0, 100, 62, t.panel2, 999)
        row.dot = UI_rect(g.bTonight, 0, 27, 8, 8, t.accent, 999)
        row.time = UI_label(g.bTonight, 0, 15, "", UI_body(24, 600), t.accent)
        row.title = UI_label(g.bTonight, 0, 13, "", UI_body(26), t.ink, 300)
        g.bTonightRows.Push(row)
    end for
    ' The Audio or Subtitles list over its button (WatchView_trackList): a panel, its rows in a clipped group, the scroll bar.
    g.menu = UI_group(b)
    g.menuPanel = UI_rect(g.menu, 0, 0, 580, 84, t.panel, 24)
    g.menuClip = UI_group(g.menu, 10, 10)
    g.menuList = UI_group(g.menuClip)
    g.menuRows = []
    g.menuThumb = UI_rect(g.menu, 573, 10, 4, 20, t.mute)
    g.menu.visible = false
    m.watch = g
end sub

sub WatchView_update()
    g = m.watch
    ' A seek that ended with no change of state (the simulator's player stays "playing" through one, or "paused"):
    ' `position` at the spot says so. Before the clock is read, which this moves, and before a new seek is sent, which
    ' it must not judge.
    if g.seeking and (g.video.state = "playing" or g.video.state = "paused") and Abs(g.video.position - g.sought) < 3 then seekOver(g)
    ' Once `position` says the spot or what has played since, it takes over at once: the spot stands still, and each
    ' further press worked out from it would lose what the picture played meanwhile.
    if not g.seeking and g.sought >= 0 and g.video.position >= g.sought and g.video.position - g.sought < 3 then g.sought = -1
    now = Time_now()
    info = watchInfo(now)
    if info = invalid then
        WatchView_stop()
        g.loadKey = ""   ' a slot that comes back (its day still on its way) loads again
        g.hue.visible = true   ' the no-stream look, whatever played before
        g.art.visible = true
        g.station.visible = false
        g.banner.visible = false
        g.paused.visible = false
        g.standIn.visible = true
        g.standKicker.text = ""
        g.standTitle.text = "Nothing on right now"
        g.standError.text = ""
        if g.subURL <> "" then WatchView_subtitles("")
        WatchView_drawSubtitles(g)
        return
    end if
    ch = info.channel
    item = info.slot.item
    isBreak = WatchInfo_isBreak(info)
    paused = m.playback.paused
    ' The picture behind the stream: the channel's hue, then the program's art.
    g.hue.blendColor = UI_channelColor(ChannelDefinition_hue(ch.definition), 0.5, 0.1)
    art = ""
    if not isBreak then art = backdropURL(item)
    if g.art.uri <> art then g.art.uri = art
    ' Load what should play now.
    slotKey = ch.id + "|" + Slot_id(info.slot)
    key = slotKey + "|" + boolStr(isBreak) + "|" + iStr(m.tunes)
    if key <> g.loadKey then
        g.loadKey = key
        g.error = invalid
        g.subtitleRisk = false
        if g.subFailed then WatchView_subtitles("")   ' a subtitle that didn't load: this load asks for it again (below)
        WatchView_stop()
        cancelTimer("seek")   ' this load has every skip in it: a reload still owed to one would be a second
        if isBreak or ch.isScrambled then
            m.playbackTracks = []   ' nothing to pick in a break or on channel 99
        else
            offset = info.position
            if offset < 0 then offset = 0
            if offset > item.runtime then offset = item.runtime
            ' Another program: the banner must not build its pick from the last one's stream indexes meanwhile.
            if g.tracksItem <> item.id then m.playbackTracks = []
            serverTracks(item, onWatchTracks, {key: key, item: item, offset: offset, seek: m.seek})
        end if
    end if
    ' Skips (skip() in WatchModel) the picture does not have yet: it moves as far as the program did, inside the stream
    ' on screen, from where the picture is and not from the model's clock, which a slow start leaves ahead of it. Not
    ' before the first picture, nor in a stream paused so long that the server has likely dropped it: then the stream
    ' is loaded again from the new spot 0.6 s after the last such press, as every skip used to be.
    ' ponytail: not run on a Roku. `position` is trusted to say where the picture is (it is reported every half second,
    ' so the spot a seek was sent to stands in until `position` says it, 2 s after it lands at most, and for as long as
    ' a pause lasts), a seek is taken to be over at the node's next "playing" or with `position` at the spot, the
    ' clock follows only how long the picture stood still, not where the seek landed, and a seek that never lands is
    ' left to the Video node's own error. Check these on a device.
    if g.seekSeen <> invalid and m.seek.n <> g.seekSeen.n then
        reaches = false
        if g.video.visible and not m.seek.stale and g.video.duration > 0 and g.video.state <> "finished" then   ' nor in one that has played out
            at = g.video.position
            if g.sought >= 0 then at = g.sought
            at = at + m.seek.moved - g.seekSeen.moved
            if at < 0 then at = 0
            reaches = at < g.video.duration
            if reaches then
                g.seekSeen = m.seek
                g.sought = at
                g.seeking = true
                g.video.seek = at
                cancelTimer("seek")
            end if
        end if
        if not reaches and g.seekAsked <> m.seek.n then
            g.seekAsked = m.seek.n
            later("seek", 0.6, reloadPlayer)
        end if
    end if
    if g.video.content <> invalid then
        if paused and g.video.state = "playing" then g.video.control = "pause"
        if not paused and g.video.state = "paused" then g.video.control = "resume"
    end if
    if paused then
        g.seekBegan = 0
    else if g.seeking and g.seekBegan = 0 then
        g.seekBegan = Time_now()   ' not UpTime: a Float, it steps by a quarter second after a month up
    end if
    ' The loader (the other ports' loader()): a stream attached with no first frame yet, or one that stalled (a seek on
    ' its way too), by the Video node's state, whose every change renders. A reload of the program that was up (a skip,
    ' Start over) is buffering, not tuning in. Never while paused (the Paused chip says it); its 1 s delay keeps a short
    ' wait from showing it.
    if g.video.visible then g.shownSlot = slotKey
    attached = g.loadedKey <> ""
    tuning = attached and not g.video.visible
    show = not paused and (tuning or (g.video.visible and g.video.state = "buffering"))
    if show then
        caption = "Buffering…"
        if tuning and g.shownSlot <> slotKey then caption = "Tuning in…"
        Loader_caption(g.loader, caption)
    end if
    Loader_show(g.loader, show)
    ' The stand-in while no stream is attached (the fetch, or a failure); once one is, black under the loader until its
    ' first frame, never the title over live video.
    g.standIn.visible = not attached and not isBreak
    g.hue.visible = not attached
    g.art.visible = not attached
    if g.standIn.visible then
        g.standKicker.text = UCase("Playing from " + m.server.serverName)
        title = MediaItem_displayTitle(item)
        if item.kind = "movie" then
            if item.year <> invalid then title = title + " (" + iStr(item.year) + ")"
        else
            title = title + ": “" + item.title + "”"
        end if
        g.standTitle.text = title
        if g.error <> invalid then g.standError.text = g.error else g.standError.text = ""
    end if
    ' The break: the station card.
    g.station.visible = isBreak
    if isBreak then WatchView_station(info)
    g.paused.visible = paused
    g.banner.visible = m.bannerVisible
    if m.bannerVisible then WatchView_banner(info, now)
    ' The subtitle the app draws (a Jellyfin or Emby text subtitle) follows the current pick, not the last load:
    ' switching it never reloads the stream. Its file is fetched as soon as the program's tracks are in. One the server
    ' burns in, or a caption track the stream lacks, follows it by a reload (Roku's caption setting turned subtitles on
    ' or off: followCaptions; WatchView_reloads).
    url = ""
    if not isBreak and not ch.isScrambled then
        sel = trackSelection(m.playbackTracks, item.id)
        if g.loadedKey = key and WatchView_reloads(item.id, WatchView_asked(m.playbackTracks, item.id, sel)) then reloadPlayer()
        pick = sel.subtitle
        if pick.kind = "track" then
            drawn = drawnSubtitleURL(item.id, pick.id)
            if drawn <> invalid then url = drawn
        end if
    end if
    if url <> g.subURL then WatchView_subtitles(url)
    if not isBreak and not ch.isScrambled and g.tracksItem = item.id and captionMode() = "Instant replay" then WatchView_prefetch(item.id)
    ' Roku draws a stream's own captions by its setting (the Sample station's, a 608 track in the video, Plex's caption
    ' track), but not with the app's own subtitle on, drawn or burned in, nor over an overlay; while the banner is up,
    ' above it, where the drawn subtitle goes, at the size the viewer set (captionRenderArea, Roku OS 15.3; before that
    ' they cross it).
    ' ponytail: the area's x, y, width and height keys are lowercase as in the field's other keys; Roku's page writes
    ' them capitalized in its prose. Check on a Roku that the captions move above the banner.
    g.video.suppressCaptions = url <> "" or g.loadedBurn <> "" or m.overlay <> invalid
    if m.bannerVisible <> g.captionsAbove and g.video.hasField("captionRenderArea") then
        g.captionsAbove = m.bannerVisible
        if m.bannerVisible then g.video.captionRenderArea = {mode: "override", x: 160, y: 120, width: 1600, height: 480, scaleFonts: "off"} else g.video.captionRenderArea = {mode: "fullscreen"}
    end if
    WatchView_drawSubtitles(g)
end sub

' Roku's captions On replay: the subtitle a replay's span would draw (trackSelection's "replay") is fetched as soon as
' the program's tracks are in, and kept with this program's others (cueFiles), so the first replay draws at once and
' later ones reuse it.
sub WatchView_prefetch(itemID as String)
    g = m.watch
    pick = trackSelection(m.playbackTracks, itemID, "replay").subtitle
    if pick.kind <> "track" then return
    url = drawnSubtitleURL(itemID, pick.id)
    if url = invalid then return
    if url = g.subURL or url = g.prefetching or g.cueFiles[url] <> invalid or g.cueFailed[url] <> invalid then return
    g.prefetching = url
    request("subtitleCues", {url: url}, onSubtitleCues, {prefetch: true, url: url})
end sub

' Roku itself would draw captions over the stream on screen in a replay's span (instantReplay): its Video lists tracks
' it found (the Sample station's WebVTT, a stream's 608, Plex's caption track loaded while captions were on), and the
' app shows no subtitle of its own over them (none drawn in the span, none burned in: suppressCaptions).
function WatchView_rokuCaptions(itemID as String) as Boolean
    g = m.watch
    if g = invalid then return false
    if g.loadedBurn <> "" or g.video.availableSubtitleTracks.Count() = 0 then return false
    return trackSelection(m.playbackTracks, itemID).subtitle.kind <> "track"
end function

' The attached load can't show selection `s`: what it burns in changes, or `s` wants a caption track it didn't ask for.
' Roku's captions turned off, on, or to On replay over the caption track it carries need none, whatever Settings ›
' Subtitles says: Roku hides and shows the track itself, and the next load asks with the setting's Off or Forced only.
' The banner's Off reloads by itself (setTracks), so it still clears Plex's pick on the part. One Plex burned in after
' all counts as burned (loadedBurn); asked for again, it would come back the same.
function WatchView_reloads(itemID as String, s as Object) as Boolean
    g = m.watch
    want = captionTrack(itemID, s)
    if want <> "" then return want <> g.loadedCaption
    return burnedSubtitle(itemID, s) <> g.loadedBurn
end function

' What a load of program `itemID` asks for, `sel` being the setting's selection. Under Roku's captions On replay (On
' mute on a Roku TV) the On pick rides along as Plex's caption track all the same, so Roku lists it in its * panel and
' shows it for a replay's span (or the mute) with no reload; the part's own pick is put back once Plex has decided
' (playbackSource). A stream loaded before the setting changed to it reloads once to carry it (WatchView_update). Not
' over a subtitle Plex shows from the part under Forced only (its forced one, a translation), nor the banner's or a
' retry's Off (trackSelection keeps them), nor once Plex burned it in after all or it didn't start with it
' (burnsCaption: it would show throughout, or reload in a loop).
function WatchView_asked(tracks as Object, itemID as String, sel as Object) as Object
    if m.watch.burnsCaption = itemID then return sel
    if captionMode() <> "Instant replay" and deviceInfo().GetCaptionsOption("Mode") <> "When mute" then return sel
    if sel.subtitle.kind = "auto" then
        for i = 0 to tracks.Count() - 1
            if tracks[i].kind = "subtitle" and isTrue(tracks[i].isSelected) then return sel
        end for
    else if sel.subtitle.kind <> "off" then   ' Subtitle_skip and the setting's Off ride along
        return sel
    end if
    full = trackSelection(tracks, itemID, "on")
    if captionTrack(itemID, full) <> "" then return full
    return sel
end function

sub WatchView_stop()
    g = m.watch
    if g = invalid then return
    cancelTimer("watchdog")
    if g.video.content <> invalid then g.video.control = "stop"
    g.video.visible = false
    g.subTimer.control = "stop"   ' the drawn subtitle's cues wait for the next stream (WatchView_drawSubtitles)
    g.subTicking = false
    g.video.notificationInterval = 0.5
    g.seekSeen = invalid   ' nothing on screen follows a skip until the next stream is attached
    g.sought = -1
    g.seeking = false
    g.seekBegan = 0
    g.loadedKey = ""
    g.loadedBurn = ""
    g.loadedCaption = ""
    Loader_show(g.loader, false)   ' its Animations stop with the stream, and with the screen (switchScreen)
end sub

' The program's tracks (none when that failed: the settings decide alone), then its stream, asked with the selection.
sub onWatchTracks(r as Object, ctx as Object)
    g = m.watch
    if g = invalid or m.screen <> "watch" or ctx.key <> g.loadKey then return
    tracks = []
    if r.ok then tracks = r.value
    m.playbackTracks = tracks
    if g.tracksItem <> ctx.item.id then   ' another program: the last one's subtitle files go
        g.cueFiles = newMap()
        g.cueFailed = newMap()
        g.prefetching = ""
    end if
    g.tracksItem = ctx.item.id
    sel = WatchView_asked(tracks, ctx.item.id, trackSelection(tracks, ctx.item.id))
    ' Only a subtitle in the stream (burned in, or Plex's caption track, which Plex may yet burn in) can keep the picture
    ' from starting; a drawn one can't. Not Plex's default: the retry's Off would change the account-wide subtitle choice.
    ctx.burn = burnedSubtitle(ctx.item.id, sel)
    ctx.caption = captionTrack(ctx.item.id, sel)
    ctx.risk = ctx.burn <> "" or ctx.caption <> ""
    playbackSource(ctx.item, ctx.offset, "watch", onWatchSource, ctx, sel)
end sub

sub onWatchSource(r as Object, ctx as Object)
    g = m.watch
    if g = invalid or m.screen <> "watch" or ctx.key <> g.loadKey then return
    ' A skip while the stream was being fetched: it would start where the program was before it. Once more, from where it is.
    if ctx.seek.n <> m.seek.n then
        g.loadKey = ""
        render()
        return
    end if
    g.seekSeen = ctx.seek   ' a failed one too: a later skip asks for the stream again
    if not r.ok then
        msg = "Couldn’t play this stream: " + r.error
        g.error = msg
        toast(msg)
        programLoaded(true)
        return
    end if
    c = CreateObject("roSGNode", "ContentNode")
    c.url = r.value.url
    c.streamFormat = r.value.format
    g.pendingSeek = invalid
    if not r.value.startsAtOffset then
        c.PlayStart = Int(ctx.offset)
        g.pendingSeek = ctx.offset
    end if
    g.video.content = c
    g.video.loop = r.value.loop = true
    g.video.control = "play"
    g.loadedKey = ctx.key
    g.loadedBurn = ctx.burn
    g.loadedCaption = ctx.caption
    if r.value.captionBurned = true then   ' Plex's decision: burned in after all
        g.loadedBurn = ctx.caption
        g.burnsCaption = ctx.item.id
    end if
    ' With a subtitle in the stream, one with no first frame in 20 s is blamed on it (WatchView_failed).
    g.subtitleRisk = ctx.risk = true and not g.video.loop
    g.riskItem = ctx.item.id
    if g.subtitleRisk then later("watchdog", 20, watchdogFired)
end sub

' 20 s after a load asked for a subtitle in the stream, still no first frame: the stream stops, and it fails as one that
' never started.
sub watchdogFired()
    g = m.watch
    if g = invalid or g.loadedKey = "" or g.video.visible or not g.subtitleRisk then return
    WatchView_stop()
    WatchView_failed("The stream didn’t start.", false)
end sub

' The attached stream failed (`err`), `started` (its first frame showed) or not. Not started with a subtitle in the
' stream: the program loads again without it (the retry asks for Off, so it can't come back here). Otherwise the title
' card with the error, and a toast.
sub WatchView_failed(err as String, started as Boolean)
    g = m.watch
    g.video.visible = false
    g.loadedKey = ""
    g.loadedBurn = ""      ' as WatchView_stop: no stream attached carries a subtitle (setTracks reloads a pick of it)
    g.loadedCaption = ""
    if not started and g.subtitleRisk then
        g.subtitleRisk = false
        if trackSelection(m.playbackTracks, g.riskItem).subtitle.kind = "track" then
            dropSubtitles(g.riskItem)
        else   ' the On replay ride-along, nobody's pick: that program loads without it from now on, no Off on the part
            g.burnsCaption = g.riskItem
            reloadPlayer()
        end if
        return
    end if
    msg = "Couldn’t play this stream: " + err
    g.error = msg
    toast(msg)
    programLoaded(true)
end sub

sub onWatchState()
    g = m.watch
    if g = invalid then return
    st = g.video.state
    if st = "playing" then
        ' The load's own start: a player that had to be sent there (startedAtOffset: `position` does not say the spot)
        ' is on its way like a skip's seek, and the spot stands in for `position` until that is over.
        start = g.pendingSeek
        sent = startedAtOffset(g)
        g.video.visible = true
        if g.seeking then seekOver(g)
        if sent then
            g.sought = start
            g.seeking = true
        end if
        if m.playback <> invalid and m.playback.paused then g.video.control = "pause"
        cancelTimer("watchdog")
        programLoaded(false)
    else if st = "error" then
        WatchView_failed(g.video.errorMsg, g.video.visible)   ' the title card again, with the error
    end if
    render()
end sub

sub WatchView_station(info as Object)
    g = m.watch
    ch = info.channel
    item = info.slot.item
    nxt = info.next
    g.stNumber.text = iStr(ch.number)
    g.stName.text = ch.name
    what = MediaItem_displayTitle(item)
    if item.kind <> "movie" then what = what + ": “" + item.title + "”"
    if justEnded(info) then
        what = what + " just ended"
    else
        what = what + " ended at " + Clock_time(info.slot.start + item.runtime)
    end if
    g.stEnded.text = what
    if nxt <> invalid then
        g.stNext.text = "Next: " + MediaItem_displayTitle(nxt.item) + " at " + Clock_time(nxt.start)
    else
        g.stNext.text = "More after this"
    end if
    labels = []
    glyphs = []
    if nxt <> invalid then
        labels.Push("Watch " + MediaItem_displayTitle(nxt.item) + " now")
        glyphs.Push("pkg:/images/glyph-ok.png")
    end if
    if m.playback <> invalid and m.playback.paused then   ' a paused break: Play goes back to live (togglePause)
        labels.Push("Play")
    else
        labels.Push("Watch " + MediaItem_displayTitle(item) + " again")
    end if
    glyphs.Push("pkg:/images/glyph-play.png")
    ' Centered: the hints in one row, 48 apart.
    widths = []
    total = 0
    for i = 0 to 1
        h = g.stHints[i]
        show = i < labels.Count()
        h.cap.visible = show
        h.inner.visible = show
        h.sym.visible = show
        h.label.visible = show
        if show then
            h.label.text = labels[i]
            h.sym.uri = glyphs[i]
            w = 60 + UI_width(h.label)
            widths.Push(w)
            total = total + w
        end if
    end for
    total = total + 48 * (widths.Count() - 1)
    x = (1920 - total) / 2
    for i = 0 to widths.Count() - 1
        h = g.stHints[i]
        h.cap.translation = [x, 714]
        h.inner.translation = [x + 2, 716]
        h.sym.translation = [x + 9, 721]
        h.label.translation = [x + 60, 713]
        x = x + widths[i] + 48
    end for
end sub

' The banner (BannerData + Late in the web).
sub WatchView_banner(info as Object, now as Double)
    g = m.watch
    t = m.t
    ch = info.channel
    s = info.slot
    item = s.item
    paused = m.playback.paused
    isBreak = WatchInfo_isBreak(info)
    UI_repill(g.bPill, iStr(ch.number), 16, 3)
    g.bName.text = ch.name
    g.bName.translation = [44 + g.bPill.w + 14, 39]
    g.bTag.text = "· " + ch.tag
    g.bTag.translation = [44 + g.bPill.w + 14 + UI_width(g.bName) + 14, 39]
    g.bTitle.text = MediaItem_displayTitle(item)
    g.bSub.text = bannerSub(item)
    nxt = info.next
    if nxt <> invalid then
        g.bUpNext.text = UCase("Up next · " + Clock_full(nxt.start))
        g.bNext.text = MediaItem_displayTitle(nxt.item)
    else
        g.bUpNext.text = "UP NEXT"
        g.bNext.text = "More after this"
    end if
    ' The progress row: elapsed, the bar, the end time, the status.
    bar = WatchInfo_bar(info, now)
    g.bElapsed.text = bar.elapsed
    g.bEnds.text = bar.ends
    behind = 0
    if not info.live and now >= s.start and now < s.finish then behind = now - s.start - info.position
    if paused then
        status = "Paused"
    else if info.live then
        if isBreak then status = "Station break · back at " + Clock_time(s.finish) else status = "Live"
    else if behind >= 60 then
        status = iStr(Int(behind / 60 + 0.5)) + " min behind live"
    else if behind >= 3 then
        status = iStr(Int(behind + 0.5)) + " s behind live"
    else
        status = "From the beginning"
    end if
    sleepNote = sleepText(now)
    if sleepNote <> invalid then status = status + " · " + sleepNote
    g.bStatus.text = status
    if not paused and info.live and not isBreak then g.bStatus.color = t.accent else g.bStatus.color = t.mute
    eW = UI_width(g.bElapsed)
    endsW = UI_width(g.bEnds)
    endsX = 1392 - 24 - endsW
    g.bEnds.translation = [endsX, 248]
    barX = 44 + eW + 24
    barW = endsX - 24 - barX
    if barW < 20 then barW = 20
    g.bBarTrack.translation = [barX, 261]
    UI_size(g.bBarTrack, barW, 8, 4)
    fw = barW * bar.progress
    if fw > barW then fw = barW
    g.bBarFill.visible = fw >= 8
    g.bBarFill.translation = [barX, 261]
    if fw >= 8 then UI_size(g.bBarFill, fw, 8, 4)
    barFocused = m.barFocused and m.bannerFocus >= 0
    g.bBarRing.visible = barFocused
    if barFocused then
        g.bBarRing.translation = [barX - 6, 255]
        UI_size(g.bBarRing, barW + 12, 20, 8)
    end if
    ' The buttons (focused) or "Tonight on".
    acts = watchActions()
    showButtons = m.bannerFocus >= 0
    g.bTonight.visible = not showButtons
    while g.bChips.Count() < acts.Count()
        g.bChips.Push(UI_pill(g.banner, 0, 304, "", UI_body(28, 600), t.ink, t.panel2, 30, 14))
    end while
    x = 44
    xs = []   ' each button's left edge, for the list over it
    for i = 0 to g.bChips.Count() - 1
        c = g.bChips[i]
        show = showButtons and i < acts.Count()
        c.box.visible = show
        c.label.visible = show
        if show then
            f = i = m.bannerFocus and not barFocused
            UI_repill(c, acts[i].label, 30, 14)
            xs.Push(x)
            c.box.translation = [x, 304]
            c.label.translation = [x + 30, 318]
            if f then
                UI_tint(c.box, t.focusBg)
                c.label.color = t.focusInk
            else
                UI_tint(c.box, t.panel2)
                c.label.color = t.ink
            end if
            x = x + c.w + 16
        end if
    end for
    if not showButtons then WatchView_tonight(ch, s)
    WatchView_trackList(xs)
end sub

' The banner's Audio or Subtitles list (BannerData.menu and TrackList in the web): its left edge on its button's, its
' bottom 16 above the button; a check by the choice that's on, the remote's focus, seven rows at most (an odd count, so
' the middle row is whole), the list kept with the focus in its middle, and a scroll bar when rows are out of view.
' ponytail: the list jumps where the web's slides (0.22 s), and the panel has no shadow.
sub WatchView_trackList(xs as Object)
    g = m.watch
    t = m.t
    tm = m.trackMenu
    rows = []
    if tm <> invalid and m.bannerFocus >= 0 and m.bannerFocus < xs.Count() then rows = trackChoices(tm.kind)
    n = rows.Count()
    g.menu.visible = n > 0
    if n = 0 then return
    focus = tm.focus
    if focus > n - 1 then focus = n - 1
    rowH = 64
    shown = n
    if shown > 7 then shown = 7
    h = shown * rowH
    ty = focus * rowH - (h - rowH) / 2
    if ty > n * rowH - h then ty = n * rowH - h
    if ty < 0 then ty = 0
    g.menu.translation = [xs[m.bannerFocus], 304 - 16 - (h + 20)]
    UI_size(g.menuPanel, 580, h + 20, 24)
    g.menuClip.clippingRect = [0, 0, 560, h]
    g.menuList.translation = [0, -ty]
    while g.menuRows.Count() < n
        y = g.menuRows.Count() * rowH
        r = {}
        r.bg = UI_rect(g.menuList, 0, y, 560, rowH, t.focusBg, 14)
        r.check = UI_poster(g.menuList, 22, y + 21.5, 23, 21, "pkg:/images/check.png", t.ink)
        r.label = UI_label(g.menuList, 59, y, "", UI_body(28, 600), t.ink, 479)
        r.label.height = rowH
        r.label.vertAlign = "center"
        g.menuRows.Push(r)
    end while
    for i = 0 to g.menuRows.Count() - 1
        r = g.menuRows[i]
        show = i < n
        r.label.visible = show
        r.bg.visible = show and i = focus
        r.check.visible = show
        if show then
            ink = t.ink
            if i = focus then ink = t.focusInk
            r.check.visible = rows[i].on
            UI_tint(r.check, ink)
            r.label.text = rows[i].label
            r.label.color = ink
        end if
    end for
    ' The scroll bar, in the right padding: its thumb the share of the rows in view.
    g.menuThumb.visible = n > shown
    if n > shown then
        g.menuThumb.translation = [573, 10 + ty * h / (n * rowH)]
        UI_size(g.menuThumb, 4, h * h / (n * rowH))
    end if
end sub

' "1987 · PG" for a film, "“Pilot” · S1 E1" for an episode.
function bannerSub(item as Object) as String
    parts = []
    if item.kind = "movie" then
        if item.year <> invalid then parts.Push(iStr(item.year))
        if item.contentRating <> invalid then parts.Push(item.contentRating)
    else
        parts.Push("“" + item.title + "”")
        se = MediaItem_seasonEpisode(item)
        if se <> "" then parts.Push(se)
    end if
    return parts.Join(" · ")
end function

' The lineup strip: this slot plus the next three, "9:30 PM" then "10:00" until the meridiem changes.
sub WatchView_tonight(ch as Object, s as Object)
    g = m.watch
    g.bTonightHead.text = UCase("Tonight on " + ch.name)
    x = UI_width(g.bTonightHead) + 16
    entries = [s]
    for each x2 in slotsIn(ch, s.start, s.start + 4 * 3600)
        if x2.start >= s.finish and entries.Count() < 4 then entries.Push(x2)
    end for
    prevAP = ""
    room = 1688 - x
    for i = 0 to 3
        row = g.bTonightRows[i]
        show = i < entries.Count()
        row.bg.visible = show and i = 0
        row.dot.visible = show and i = 0
        row.time.visible = show
        row.title.visible = show
        if show then
            e = entries[i]
            ap = Clock_ap(e.start)
            tm = Clock_time(e.start)
            if ap <> prevAP then tm = tm + " " + ap
            prevAP = ap
            row.time.text = tm
            row.title.text = MediaItem_displayTitle(e.item)
            pad = 0
            if i = 0 then pad = 20
            rx = x
            if i = 0 then
                row.dot.translation = [rx + pad, 27]
                rx = rx + pad + 18
            end if
            row.time.translation = [rx, 15]
            rx = rx + UI_width(row.time) + 10
            tw = UI_width(row.title)
            maxW = room / entries.Count() - (rx - x) - pad - 16
            if maxW < 80 then maxW = 80
            if tw > maxW then tw = maxW
            row.title.width = tw
            row.title.translation = [rx, 13]
            rx = rx + tw + pad
            if i = 0 then
                row.bg.translation = [x, 0]
                UI_size(row.bg, rx - x, 62, 999)
            end if
            x = rx + 16
        end if
    end for
end sub

' A seek (a skip's, or the load's own start) is over: the clock goes back by as long as the picture stood still.
sub seekOver(g as Object)
    g.seeking = false
    if g.seekBegan > 0 then seekLanded(Time_now() - g.seekBegan)
    g.seekBegan = 0
    later("sought", 2, clearSought)
end sub

' Two seconds after a seek landed: `position` says the new spot by now. Not in a pause: nothing may report it then,
' and the spot is exact for as long as the pause lasts.
sub clearSought()
    g = m.watch
    if g = invalid or g.seeking then return
    if m.playback <> invalid and m.playback.paused then
        later("sought", 2, clearSought)
        return
    end if
    g.sought = -1
end sub

' The first frame of a load that starts at an offset: a player that ignored PlayStart (some streams, the simulator) is
' sent there now; true when it was. Shared by the guide's tube and the player.
function startedAtOffset(g as Object) as Boolean
    if g.pendingSeek = invalid then return false
    sent = Abs(g.video.position - g.pendingSeek) > 5
    if sent then g.video.seek = g.pendingSeek
    g.pendingSeek = invalid
    return sent
end function

' ---- The drawn subtitle (the web's Subtitles): a Jellyfin or Emby text subtitle over the picture ----
' Its WebVTT is fetched once per url and parsed on a ServerTask; the cues covering the player's time show, checked five
' times a second. A server pulling a subtitle out of a big file can take seconds the first time, so a fetch still going
' after half a second says so, and a failed one says that for 5 s (the picture plays on, with none).
' The bundled fonts are Latin only (Text rule), so a subtitle tagged with a language in another script is burned in by the
' server instead (MediaTrack_drawable), and music notes are drawn as "#" (parseWebVTT).
' ponytail: a subtitle with no language tag in another script still shows boxes; scan the cues for glyphs the fonts lack
' if that turns up.

' A new subtitle file to draw: `url`, "" for none. One this program fetched before (a replay's span, or ahead of it:
' WatchView_prefetch) draws at once.
sub WatchView_subtitles(url as String)
    g = m.watch
    g.subURL = url
    g.subSerial = g.subSerial + 1
    g.subFailed = false
    g.cues = []
    g.subText = ""
    g.subNotice = invalid
    g.subLoading = url <> ""
    cancelTimer("subtitleNotice")
    if url = "" then return
    kept = g.cueFiles[url]
    if kept <> invalid then
        g.cues = kept
        g.subLoading = false
        return
    end if
    later("subtitleNotice", 0.5, subtitlesSlow)
    if url = g.prefetching then return   ' on its way ahead already: its answer is this one's (onSubtitleCues)
    ' The url too: a fetch from the last visit to the player can still answer, with this visit's serial.
    request("subtitleCues", {url: url}, onSubtitleCues, {serial: g.subSerial, url: url})
end sub

sub subtitlesSlow()
    g = m.watch
    if g <> invalid and g.subLoading then g.subNotice = "Loading subtitles…"
end sub

sub onSubtitleCues(r as Object, ctx as Object)
    g = m.watch
    if g = invalid then return
    if ctx.prefetch = true then   ' fetched ahead (WatchView_prefetch): kept, and drawn if the span opened meanwhile
        if ctx.url <> g.prefetching then return   ' an earlier program's
        g.prefetching = ""
        if r.ok then g.cueFiles[ctx.url] = r.value else g.cueFailed[ctx.url] = true
        if ctx.url <> g.subURL or not g.subLoading then return
    else if ctx.serial <> g.subSerial or ctx.url <> g.subURL then
        return
    end if
    g.subLoading = false
    cancelTimer("subtitleNotice")
    if r.ok then
        g.cues = r.value
        g.cueFiles[ctx.url] = r.value
        g.subNotice = invalid
    else
        print "subtitles: "; r.error
        g.subFailed = true
        g.cueFailed[ctx.url] = true
        g.subNotice = "Subtitles didn’t load"
        later("subtitleNotice", 5, clearSubtitleNotice)
    end if
end sub

sub clearSubtitleNotice()
    g = m.watch
    if g <> invalid then g.subNotice = invalid
end sub

' Five times a second while there are cues: the text at the picture's time (none before its first frame).
sub onSubtitleTick()
    g = m.watch
    if g = invalid then return
    at = -1#
    if g.video.visible then at = g.video.position
    text = cueText(g.cues, at)
    if text <> g.subText then
        g.subText = text
        WatchView_drawSubtitles(g)
    end if
end sub

' The cue's lines (or the notice) centred between x 160 and 1760, each on its own dark box, the last 90 from the bottom,
' or 480 while the banner or the pause is up (clear of the banner); only while a stream is attached. The ticker runs
' while there are cues to read, with the player's position reported as often (every half second by default).
sub WatchView_drawSubtitles(g as Object)
    attached = g.loadedKey <> ""
    ticking = attached and g.cues.Count() > 0
    if ticking <> g.subTicking then
        g.subTicking = ticking
        if ticking then
            g.video.notificationInterval = 0.2
            g.subTimer.control = "start"
        else
            g.video.notificationInterval = 0.5
            g.subTimer.control = "stop"
        end if
    end if
    text = ""
    notice = false
    if attached then
        if g.subText <> "" then
            text = g.subText
        else if g.subNotice <> invalid then
            text = g.subNotice
            notice = true
        end if
    end if
    lines = []
    if text <> "" then lines = text.Split(Chr(10))
    while g.subRows.Count() < lines.Count()
        r = {}
        r.box = UI_rect(g.sub, 0, 0, 100, 60, "0x0000008C", 8)
        r.label = UI_label(g.sub, 0, 0, "", UI_body(46, 600), m.t.white)
        g.subRows.Push(r)
    end while
    if notice then
        font = UI_body(30, 500)
        ink = "0xFFFFFFCC"
        fill = "0x00000073"
        padX = 14
    else   ' in Roku's caption style (certification 4.8)
        st = captionStyle()
        font = UI_body(Int(46 * st.scale + 0.5), 600)
        ink = st.ink
        fill = st.fill
        padX = 18
    end if
    ' Measured at its own width; a line wider than the 1600 between the margins wraps there.
    heights = []
    total = 0
    for i = 0 to lines.Count() - 1
        l = g.subRows[i].label
        l.font = font
        l.color = ink
        l.wrap = false
        l.width = 0
        l.text = lines[i]
        if UI_width(l) > 1600 - padX * 2 then
            l.width = 1600 - padX * 2
            l.wrap = true
            l.maxLines = 3
            l.horizAlign = "center"
        else
            l.horizAlign = "left"
        end if
        h = l.boundingRect().height + 8
        heights.Push(h)
        total = total + h
    end for
    bottom = 1080 - 90
    if m.bannerVisible or (m.playback <> invalid and m.playback.paused) then bottom = 1080 - 480
    y = bottom - total
    for i = 0 to g.subRows.Count() - 1
        r = g.subRows[i]
        show = i < lines.Count()
        r.box.visible = show
        r.label.visible = show
        if show then
            w = UI_width(r.label) + padX * 2
            x = 960 - w / 2
            UI_tint(r.box, fill)
            UI_size(r.box, w, heights[i], 8)
            r.box.translation = [x, y]
            r.label.translation = [x + padX, y + 4]
            y = y + heights[i]
        end if
    end for
end sub
