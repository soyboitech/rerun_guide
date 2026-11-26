' The app: the model (app/Model.brs and the *Model.brs handlers, the web's AppModel*.ts) and the 1920x1080 stage its
' views draw. The remote's keys become the app's commands (the web's Remote.ts); render() redraws after every press,
' timer, tick and server answer.

sub init()
    m.top.backgroundColor = "0x14110FFF"
    m.top.backgroundURI = ""
    m.t = Theme_late()
    m.fonts = {}
    m.timers = {}
    m.timerActions = {}
    m.pending = {}
    m.requestSerial = 0
    m.linkSerial = 0
    m.launched = false
    m.appBlurred = false   ' a system overlay has the remote (onAppFocused, syncFocus)
    ' Since the last page (onKeyEvent, holdPage). Not UpTime: a Float of the device's uptime, coarse after weeks up.
    m.sincePage = CreateObject("roTimespan")
    Model_init()
    m.stage = UI_group(m.top)
    m.screenLayer = UI_group(m.stage)
    m.overlayLayer = UI_group(m.stage)
    m.toastLayer = UI_group(m.stage)
    ToastView_build(m.toastLayer)
    m.shownScreen = ""
    m.shownOverlay = ""
    m.tick = m.top.CreateChild("Timer")
    m.tick.repeat = true
    m.tick.duration = 1
    m.tick.ObserveField("fire", "onTick")
    m.tick.control = "start"
    Worker_init()
    Model_start()
    if Store_get("replayCaptions") <> invalid then restoreReplayCaptions()   ' closed in a replay's span (instantReplay)
    render()
end sub

' Roku's keys as the app's commands. In the player rewind, fast forward and instant replay are themselves, whatever the
' banner shows (pressWatch); off it rewind and fast forward, Roku's own list paging keys, page (page). The * button
' opens Options on the guide, and over the picture Roku's own (PlayerVideo).
function remoteCommand(key as String) as Dynamic
    if key = "up" or key = "down" or key = "left" or key = "right" or key = "back" then return key
    if key = "OK" then return "select"
    if key = "play" or key = "playonly" then return "play"
    inPlayer = m.screen = "watch" and m.overlay = invalid
    if inPlayer then
        if key = "rewind" or key = "fastforward" or key = "replay" then return key
        if key = "channelup" then return "up"
        if key = "channeldown" then return "down"
        return invalid
    end if
    if key = "options" then return "options"
    if key = "rewind" then return "pageup"
    if key = "fastforward" then return "pagedown"
    return invalid
end function

' A press the player's Video (PlayerVideo) passed on, so the Video itself never acts on it.
sub remoteKey(key as String)
    onKeyEvent(key, true)
end sub

' Who has the remote, set after every render so no screen change leaves it with a node that is gone: the player's
' Video while its picture is up with nothing of the app's over it (Roku opens its Options panel on * only over a
' focused Video, and takes the * itself; PlayerVideo passes every other key on), else the scene, so * reaches the app's
' Options and Program info over the picture (remoteCommand). Not while the Roku keyboard (m.editingField) or a system
' overlay (appFocused) has it. On a Roku (OS 16.0.4) the scene's SetFocus(true) answers true but leaves the focus on a
' focused Video, so the Video lets go first: before this, Back from the player removed the still-focused Video and the
' guide got no keys.
sub syncFocus()
    if m.editingField <> invalid or m.appBlurred then return
    want = m.top
    if m.watch <> invalid and m.overlay = invalid then
        if m.watch.video.visible then want = m.watch.video
    end if
    if want.HasFocus() then return
    if m.watch <> invalid then m.watch.video.SetFocus(false)
    want.SetFocus(true)
end sub

' A system overlay took the remote, or gave it back (main.brs). Roku's caption panel over the picture is one: a replay's
' span that turned Roku's captions On ends as it opens, so the panel shows the viewer's own setting (instantReplay).
sub onAppFocused()
    m.appBlurred = not m.top.appFocused
    if not m.appBlurred then syncFocus()   ' a screen change while the overlay was up left nothing focused
    r = m.replay
    if m.top.appFocused or r = invalid then return
    if r.wrote then endReplay()
end sub

' Back at the app's top level leaves the app: the drifting guide and Welcome.
function backExitsApp() as Boolean
    if m.overlay <> invalid or m.editingField <> invalid then return false
    return (m.screen = "guide" and not m.remoteHeld) or m.screen = "welcome"
end function

function onKeyEvent(key as String, press as Boolean) as Boolean
    cancelTimer("hold")   ' a release, or any other key, ends a held Up or Down's pages (holdPage)
    if not press then return false
    cmd = remoteCommand(key)
    if cmd = invalid then return false
    if cmd = "back" and backExitsApp() then return false   ' unhandled, so Roku closes the app
    if cmd = "pageup" or cmd = "pagedown" then   ' one page per holdRepeat() at most, as a hold pages
        ' Seconds first: the 32-bit millisecond count wraps after about 25 days with no page.
        if (m.sincePage.TotalSeconds() >= 1 or m.sincePage.TotalMilliseconds() >= holdRepeat() * 1000) and page(cmd = "pagedown") then m.sincePage.Mark()
    else
        pressRemote(cmd)
    end if
    if cmd = "up" or cmd = "down" then   ' the press has acted; still down holdDelay() from now, it pages
        m.hold = {down: cmd = "down", n: 0}
        later("hold", holdDelay(), holdPage)
    end if
    render()
    return true
end function

' Up or Down still down holdDelay() after its press: a page, then one every holdRepeat() until its release or another
' key (onKeyEvent), while there is something to page (page) and no system overlay has the remote.
' ponytail: Roku has no key state and an IR remote's made-up release can be lost, so 30 pages at most.
sub holdPage()
    h = m.hold
    if h.n >= 30 or m.appBlurred or not page(h.down) then return
    m.sincePage.Mark()
    h.n = h.n + 1
    later("hold", holdRepeat(), holdPage)
end sub

' A held Up or Down's timing, the knobs to tune on real remotes: the first page this long after the press...
function holdDelay() as Float
    return 0.5
end function

' ...then one page this often.
function holdRepeat() as Float
    return 0.4
end function

' Once a second: the clocks, the progress bars, and the player's tick (the sleep timer, catching up to live).
sub onTick()
    if m.screen = "watch" then watchTick(Time_now())
    prefetchDays()
    render()
end sub

sub render()
    if m.shownScreen <> m.screen then switchScreen()
    s = m.screen
    if s = "guide" then
        GuideView_update()
    else if s = "watch" then
        WatchView_update()
    else if s = "settings" then
        SettingsView_update()
    else if s = "channels" then
        ChannelsView_update()
    else if s = "profiles" then
        ProfilesView_update()
    else if s = "search" then
        SearchView_update()
    else
        OnboardingView_update()
    end if
    applyDeepLink()
    renderOverlay()
    ToastView_update()
    syncFocus()
    if not m.launched and (s <> "guide" or m.guideReady) then
        m.launched = true
        m.top.signalBeacon("AppLaunchComplete")   ' the home screen is up (certification 3.2)
    end if
end sub

' The screen changed: drop the old screen's nodes (its player stopped first) and build the new one's.
sub switchScreen()
    old = m.shownScreen
    if old = "guide" then
        GuideView_stopPreview()
        GuideView_stopDrift()
        stopPlayback("preview")
        Loader_show(m.guide.loader, false)   ' no loader Animation outlives its screen
        m.guide = invalid
    else if old = "watch" then
        if m.watch <> invalid then m.watch.video.SetFocus(false)   ' never remove a focused node: syncFocus gives the scene the remote
        endReplay()
        WatchView_stop()   ' its loader too: no loader Animation outlives its screen
        stopPlayback("watch")
        m.watch = invalid
    else if old = "building" and m.onboardingView <> invalid and m.onboardingView.loader <> invalid then
        Loader_show(m.onboardingView.loader, false)
        Loader_show(m.onboardingView.smallLoader, false)
    end if
    m.screenLayer.RemoveChildrenIndex(m.screenLayer.GetChildCount(), 0)
    m.shownScreen = m.screen
    s = m.screen
    if s = "guide" then
        GuideView_build(m.screenLayer)
    else if s = "watch" then
        WatchView_build(m.screenLayer)
    else if s = "settings" then
        SettingsView_build(m.screenLayer)
    else if s = "channels" then
        ChannelsView_build(m.screenLayer)
    else if s = "profiles" then
        ProfilesView_build(m.screenLayer)
    else if s = "search" then
        SearchView_build(m.screenLayer)
    else
        OnboardingView_build(m.screenLayer)
    end if
end sub

sub renderOverlay()
    o = m.overlay
    key = ""
    if o <> invalid then
        key = o.kind
        if o.kind = "info" then key = key + "|" + o.key.channelID + "|" + iStr(o.key.start)
    end if
    if key <> m.shownOverlay then
        m.overlayLayer.RemoveChildrenIndex(m.overlayLayer.GetChildCount(), 0)
        m.shownOverlay = key
        if o <> invalid then
            if o.kind = "options" then OptionsView_build(m.overlayLayer)
            if o.kind = "info" then InfoView_build(m.overlayLayer)
        end if
    end if
    if o = invalid then return
    if o.kind = "options" then OptionsView_update()
    if o.kind = "info" then InfoView_update()
end sub

' Roku's memory warning (main.brs): every day's projection but today's and tomorrow's goes, here and in the worker.
sub onLowMemory()
    pruneDays(Time_startOfDay(Time_now()))
    workerAsk({op: "trim"})
end sub

' ---- Deep links (certification 5.1): contentId is a channel id (the Sample station's too), mediaType "live"/"livefeed"
' or any other; a channel that isn't there leaves the app on its home screen (or in the player), saying so. ----

sub onLaunchArgs()
    takeDeepLink(m.top.launchArgs)
end sub

sub onDeepLink()
    takeDeepLink(m.top.deepLink)
end sub

sub takeDeepLink(args as Dynamic)
    if type(args) <> "roAssociativeArray" then return
    id = invalid
    for each k in args
        if LCase(k) = "contentid" then id = args[k]
    end for
    if id = invalid or id = "" then return
    m.pendingDeepLink = id
    ' Nothing linked yet (a reviewer's first launch): the Sample station's channel ids are valid content ids.
    if m.persisted.serverConfig = invalid and (m.screen = "welcome" or m.shownScreen = "") then
        m.serviceKind = "demo"
        connect({kind: "demo", baseURL: "demo://local", name: "Demo library"}, "")
        loadLibrary(false, true)
        go("guide")
    end if
    render()
end sub

' Tune to a pending deep link once the lineup is in, from whatever screen is up, in the Apple app's order
' (applyPendingTune): the channel already in the player stays as it is, any screen but the guide and the player is left
' for the guide, and a channel that isn't there says so. A first setup (sign-in, the library pick, the build) and a
' Settings re-pick's build keep the link until they end; signed in with no lineup and none on its way, it goes.
sub applyDeepLink()
    id = m.pendingDeepLink
    if id = invalid or m.screen = "building" or (m.screen = "libraries" and m.librariesOrigin <> "settings") then return
    if m.channels.Count() = 0 then   ' a failed or empty load: not tuned by a Rebuild minutes later
        ' ponytail: Back off a Settings re-pick's board clears libraryLoading though that load still lands, so with no
        ' lineup a link held on the board is dropped; make that Back stop the worker's load if it matters.
        if m.server <> invalid and not m.libraryLoading then m.pendingDeepLink = invalid
        return
    end if
    if not dayReady(Time_now()) then return
    m.pendingDeepLink = invalid
    ch = findChannel(id)
    if ch = invalid then
        for each c in m.channels
            if iStr(c.number) = id then ch = c
        end for
    end if
    if ch <> invalid and m.screen = "watch" and m.playback <> invalid and m.playback.channelID = ch.id then return
    if m.editingField <> invalid then   ' a keyboard (Go to channel, Search, a name) goes with what it was for
        m.editingField = invalid
        if m.top.dialog <> invalid then m.top.dialog.close = true
    end if
    if m.screen <> "guide" and m.screen <> "watch" then go("guide")   ' go() ends what that screen had going
    if ch = invalid then toast("That channel is off the air.") else tune(ch.id, "live")
    render()
end sub
