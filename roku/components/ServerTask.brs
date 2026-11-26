' A ServerTask runs one request (app/Server.brs `request`) off the render thread and sets `response` to {ok, value} or
' {ok: false, error, kind}. args.server is the client's settings (Server_make); args.deviceID this device's client id.
sub init()
    m.top.functionName = "runRequest"
end sub

sub runRequest()
    req = m.top.request
    r = invalid
    try
        r = Server_dispatch(req.op, req.args)
    catch e
        r = {ok: false, error: "The operation couldn’t be completed.", kind: "invalid", detail: e.message}
    end try
    if r = invalid then r = {ok: false, error: "The operation couldn’t be completed.", kind: "invalid"}
    m.top.response = r
end sub

function Server_dispatch(op as String, args as Object) as Object
    dev = args.deviceID
    s = args.server
    ' Sign-in: plex.tv, Emby Connect, and a Jellyfin or Emby server's own.
    if op = "plexSignIn" then return Plex_signIn(args.username, args.password, dev)
    if op = "plexRequestPIN" then return Plex_requestPIN(dev)
    if op = "plexPollPIN" then return Plex_pollPIN(args.pin, dev)
    if op = "plexServers" then return Plex_servers(args.token, dev)
    if op = "plexServerAt" then return Plex_serverAt(args.url, args.account, dev)
    if op = "embyRequestPIN" then return EC_requestPIN(dev)
    if op = "embyPollPIN" then return EC_pollPIN(args.pin)
    if op = "embyServers" then return EC_servers(args.account)
    if op = "embyExchange" then return JF_connectExchange(args.server, args.connectUserID, dev)
    if op = "jfLogin" then return JF_login(args.url, args.username, args.password, dev)
    if op = "jfQuickConnectStart" then return JF_quickConnectStart(args.url, dev)
    if op = "jfQuickConnectCheck" then return JF_quickConnectCheck(args.url, args.secret, dev)
    if op = "jfQuickConnectLogin" then return JF_quickConnectLogin(args.url, args.secret, dev)
    if s = invalid then return {ok: false, error: "Could not connect to the server.", kind: "unreachable"}
    ' The signed-in server.
    if op = "libraries" then
        if s.kind = "plex" then return Plex_libraries(s, true)
        return JF_libraries(s, true)
    end if
    if op = "tracks" then
        if s.kind = "plex" then return Plex_tracks(s, args.item.id)
        return JF_tracks(s, args.item.id)
    end if
    if op = "playbackSource" then
        sel = args.tracks
        if sel = invalid then sel = TrackSelection_new()   ' the server's defaults (the guide's preview)
        if s.kind = "plex" then return Plex_playbackSource(s, args.item.id, args.session, sel, args.sourceID, args.captionTrack, args.pickBack)
        return JF_playbackSource(s, args.item.id, args.offset, args.session, args.stopID, sel, args.sourceID, args.textSubtitles)
    end if
    if op = "subtitleCues" then   ' a Jellyfin or Emby subtitle as WebVTT (drawnSubtitleURL), parsed here, off the render thread
        ' The server answers once it has pulled the subtitle out of the file, which for a big one read the first time can
        ' take minutes; the web's fetch waits with no limit.
        r = Http_send("GET", args.url, {}, invalid, 600)
        if not r.ok then return r
        return {ok: true, value: parseWebVTT(r.value)}
    end if
    if op = "stopPlayback" then
        if s.kind = "plex" then return Plex_stopPlayback(s, args.session)
        return JF_stopPlayback(s, args.stopID)
    end if
    if op = "markWatched" then
        if s.kind = "plex" then return Plex_markWatched(s, args.item)
        return JF_markWatched(s, args.item)
    end if
    if op = "pickSubtitle" then return Plex_pickSubtitle(s, args.partID, args.subtitleID)
    return {ok: false, error: "The operation couldn’t be completed.", kind: "invalid"}
end function
