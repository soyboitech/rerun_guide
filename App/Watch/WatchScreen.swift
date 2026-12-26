import SwiftUI
import AVFoundation
import AVKit
import Combine
import RerunGuideCore

/// Now playing: full-screen AVPlayer, break trailers / station card, stand-by card, channel banner, static flash.
/// The clock is the source of truth (prototype `wInfo`): the player loads the current program at the clock's offset
/// and is reloaded when the (channel, slot, tune, break) key changes; banner/focus/pause changes never touch it.
/// Only the clock of a program started over waits for the picture (`runs`, `AppModel.pictureTurned`).
struct WatchScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var t
    @Environment(\.windowRect) private var window
    @Environment(\.phonePoint) private var pt
    @State private var loaded: Loaded?
    /// The station card on screen (tune-in / break), cleared 1.5 s after it was set.
    @State private var ident: Ident?
    /// What the player last said about its load: first frame shown, stalled (the loader's cue).
    @State private var status = PlayerStatus()
    /// A load under the key on screen: the break's hand-off (the spot or a trailer over or failed) or a skip's
    /// reload in place. A new key, the next such load, or leaving cancels it and its requests.
    @State private var handOff: Task<Void, Never>?
    /// The skips of the load a skip's reload is replacing (`Loaded.seek`): asking the server for the next stream ends the
    /// one that load is playing, so its failure from then on is no news. Always fewer than the model's (the timer's
    /// guard), so no later load has them. Cleared only when a reload gives up with nothing replaced (it does under
    /// Picture in Picture): the load on screen is on its own again.
    @State private var replacing: AppModel.Seek?
    /// What the key on screen has left of loading a lost program again by itself (`checkStream`).
    @State private var retries = StreamRetries()
    /// Counts the players this screen has had: a failed one never plays again (`PlayerView.onLost`).
    @State private var playerID = 0

    var body: some View {
        TimelineView(.periodic(from: .timelineOrigin, by: 1)) { ctx in
            let now = ctx.date
            let info = model.watchInfo(at: now)
            let key = loadKey(info)
            let current = loaded?.key == key ? loaded : nil
            let card = current.flatMap { $0.error?.tries == true && (model.playback?.paused != true || model.playback?.held == true) ? $0 : nil }
            ZStack(alignment: .topLeading) {
                Color.black
                if let info {
                    stage(info, current: current, now: now)
                }
            }
            .backgroundTap(Path(window)) { model.watchTap() }
            .task(id: key) { await load(key) }
            .task(id: ident) {
                guard ident != nil, (try? await Task.sleep(for: .seconds(1.5))) != nil else { return }
                withAnimation(.easeOut(duration: 0.4)) { ident = nil }
            }
            .onChange(of: model.identSerial, initial: true) {   // initial: tune() from the guide bumps it before this view exists
                guard let info, model.rewind == nil else { return }   // a start-over from the guide rewinds instead
                showIdent("YOU’RE WATCHING", sub: info.isBreak ? "Back at \(Clock.time(info.slot.end))" : info.slot.item.subtitle,
                          title: info.isBreak ? nil : info.slot.item.displayTitle, .tune)
            }
            .onChange(of: key) { old, new in   // the program rolled into its break under the same tune
                handOff?.cancel(); retries = StreamRetries()
                if new?.isBreak != false || new?.slot != old?.slot { model.standBy = nil }   // its program is over
                if loaded?.key != new { model.spotChanged(end: nil) }   // a channel change mid-spot: the spot is gone now
                guard let old, let new, let info, new.isBreak, !old.isBreak, new.tune == old.tune,
                      model.settings.trailerBreaks && info.channel.trailerBreaks, !info.channel.isScrambled else { return }
                showIdent("WE’LL BE RIGHT BACK", sub: "\(info.channel.name) · back at \(Clock.time(new.slot.end))", .brk)
            }
            .onChange(of: [runs(info, current), model.pictureRuns], initial: true) { _, v in model.pictureTurned(v[0]) }   // the model's word too: a tune sets it to no, and channel 99's yes here never changes
            .onChange(of: now) { model.watchTick(at: now); checkStream(at: now) }
            // Paused under the stand-by card, before it or since: its stream counts as stale, so Play loads the program again.
            .onChange(of: current?.error != nil && model.playback?.paused == true) { _, on in if on { model.playback?.startedAt = .distantPast } }
            // Nothing to play: tried again by itself, quietly, under the card. A server that gave no answer is asked for a
            // word now and then, and the program loads once it answers; a stream that failed is loaded again, ever later.
            // Paused, Play loads it; away, the way back.
            .task(id: card) {
                guard let l = card else { return }   // paused, `current` is still the card: a look begun then would outlive it and take the next program off
                let wait = l.offline ? StreamRetries.lookAgain : retries.cardWait()
                while (try? await Task.sleep(for: .seconds(wait))) != nil {
                    guard !model.backgrounded, !model.pip else { continue }
                    if l.offline {
                        guard let server = model.server else {   // a dropped plain-http link: its address is picked again
                            await model.networkChanged()
                            if model.server == nil, !Task.isCancelled, let c = model.standBy { model.standBy = model.silent(nil, c.detail) }
                            continue
                        }
                        do { _ = try await server.tracks(for: l.key.slot.item) }
                        catch {
                            guard !Task.isCancelled else { return }
                            if AppModel.isOffline(error) {   // it may have moved, and the card says what is wrong by now
                                let why = model.silent(error, model.serverFailed(error))
                                if model.standBy != nil { model.standBy = why }
                                continue
                            }
                        }
                        guard !Task.isCancelled else { return }   // the viewer moved on as the answer came
                    }
                    reload(l); return
                }
            }
            // A station card and channel 99 play no video for AVPlayer to hold the screen with: off TV, Auto-Lock took the
            // phone mid-break and the way out stopped the stream. Paused (the sleep timer's stop), the device's own sleep
            // takes over, as in `sync`. On TV a break dims and sleeps like any screen without video, as it did. The stand-by
            // card too, while it tries by itself: the phone would lock before its first try.
            // ponytail: iPhone and iPad; a Mac may not honor this flag (not checked). If its display sleeps in a break,
            // hold a ProcessInfo activity (.idleDisplaySleepDisabled) there instead.
            .onChange(of: !Platform.isTV && (model.standByTries || info.map { ($0.isBreak || $0.channel.isScrambled) && model.playback?.paused != true } == true), initial: true) { _, on in
                UIApplication.shared.isIdleTimerDisabled = on
            }
            // VoiceOver names the trailer's film: this key's load only, never one the last channel or break left behind.
            // While the next one is fetched the last name stays: gone and back, the whole line would be read twice.
            .onChange(of: current?.url == nil && current?.trailer != nil ? model.trailerOnAir : current?.trailer, initial: true) { _, film in model.trailerOnAir = film }
            .onChange(of: loaded) { _, l in   // the spot on screen or gone: the remote can skip it, VoiceOver says it's an ad
                guard let l, l.spot else { model.spotChanged(end: nil); return }
                // Ended or skipped: off the air now (station / title card), not frozen on its last frame while the next one loads.
                model.spotChanged {
                    guard loaded?.key == l.key else { return }   // a stale end after a channel change must not clear the new one
                    loaded = Loaded(key: l.key, url: nil, startsAtOffset: false, offset: 0, trailer: nil, loop: false)
                    handOff = Task { await load(l.key, skipSpot: true) }
                }
            }
        }
        .frame(width: 1920, height: 1080)
        .onDisappear {
            handOff?.cancel(); model.cancelTimer("banner"); model.spotChanged(end: nil); loaded = nil; model.trailerOnAir = nil; model.stopWatch()
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    /// A stream with no first frame this long after it attached: "Still waiting on the server…".
    static let slowTune: TimeInterval = 15

    private func loadKey(_ info: WatchInfo?) -> LoadKey? {
        info.map { LoadKey(channelID: $0.channel.id, slot: $0.slot, tune: model.tunes, isBreak: $0.isBreak) }
    }

    @ViewBuilder private func stage(_ info: WatchInfo, current: Loaded?, now: Date) -> some View {
        let ch = info.channel, item = info.slot.item
        let trailerOn = current?.trailer != nil || (current == nil && model.settings.trailerBreaks && ch.trailerBreaks)
        let tv = item.kind == .episode && !info.isBreak
        let station = info.isBreak && current != nil && current?.url == nil && current?.trailer == nil   // not while the next trailer is fetched
        let next = info.next
        let tr = current?.trailer ?? (info.isBreak && trailerOn ? model.breakTrailerCandidate(ch, slot: info.slot) : nil)
        let fx: CGFloat = tv ? 240 : 0, fw: CGFloat = tv ? 1440 : 1920

        // An episode's art in the TV's old 4:3 on the Apple TV and held upright only: elsewhere all art fills the window.
        if !ch.isScrambled { Picture(hue: ch.hue, art: model.server?.backdropURL(for: tr ?? item)).at(Platform.isTV || model.portrait ? CGRect(x: fx, y: 0, width: fw, height: 1080) : window) }
        // Held while a plain-http link is dropped (its return's pick pending): the old item would play on behind the clock.
        // Channel 99 keeps it, empty and silent under the scramble: the TV stays in the last program's mode (Match frame rate).
        // Held for a call or another app's music: not paused as far as the player goes. `sync` keeps asking it to play
        // (not while the other sound plays on), and its playing ends the hold.
        PlayerView(loaded: ch.isScrambled ? nil : current,
                   paused: ((model.playback?.paused ?? false) && model.playback?.held != true) || (model.server == nil && !model.pip),
                   held: model.playback?.held == true,
                   lifted: (model.playback?.paused == true || model.bannerVisible) && !model.portrait && !model.pip,   // clear of the pause bar and the banner
                   liftedTo: (749 - buttonRow(pt) - window.minY) / window.height,
                   match: model.settings.matchContent, seek: model.seek, tune: model.tunes,
                   nowPlaying: ch.isScrambled ? nil : NowPlayingInfo(title: item.displayTitle, channel: "Channel \(ch.number) · \(ch.name)",
                                                                     art: model.server?.artworkURL(path: item.artworkPath), live: info.live || info.isBreak,
                                                                     position: info.position, runtime: item.runtime, paused: info.stands || model.standBy != nil)) { err, started, key, url, seek in
            // Same key, url nil: no reload; the title, stand-by or station card returns and `sync` stops calling play().
            // Only for what is loaded now: a failure of the last item can land after `loaded` moved on, before `sync`. Not
            // while away or while a plain-http link is dropped (a stopped session failing): the way back reloads anyway.
            // Nor for a stream a skip's reload is replacing: asking the server for the next one is what ended it.
            guard !model.backgrounded, model.server != nil, let l = loaded, l.url != nil, l.key == key, l.url == url,
                  seek == nil || seek != replacing else { return }
            // HDR the TV can't show just now, though the device says it can: Plex tone-maps from here on, and the program
            // loads once more (a trailer goes on to the next one below). Refused again, or another server: on below like any
            // failure. Jellyfin and Emby copy HDR as it is, so there the third try has it converted (`StreamRetries.failed`).
            if err == PlayerUIView.hdrRefusal, model.server?.kind == .plex, !PlexClient.hdrRefused {
                PlexClient.hdrRefused = true
                if l.trailer == nil, !l.spot {
                    loaded = Loaded(key: l.key, url: nil, startsAtOffset: false, offset: 0, trailer: nil, loop: false)
                    handOff = Task { await load(l.key, skipSpot: true) }
                    return
                }
            }
            if l.spot { model.spotChanged(end: nil); handOff = Task { await load(l.key, skipSpot: true) }; return }   // the trailers take the break
            // A trailer that failed or never started: quietly the next one, or the station card. Never a word about a trailer.
            if l.trailer != nil { nextTrailer(after: l, tries: started ? l.tries.restarted() : l.tries); return }
            failed(l, err, started: started)
        } onEnd: { url in
            guard let l = loaded, l.trailer != nil else { model.skipSpot(); return }   // the spot is over (skippable by then): as a skip, the trailers (or the program) take the rest
            guard !model.backgrounded, model.server != nil, l.url != nil, l.url == url else { return }   // as a failure above
            nextTrailer(after: l, tries: l.tries.finished())
        } onStatus: {
            guard $0.url == loaded?.url else { return }
            status = $0
            if model.pip, $0.started { model.pictureTurned($0.ended || !$0.waiting || $0.landing) }   // as `runs`: behind the Home screen the views may not update
            if $0.started { model.standBy = nil }   // a picture
        } onPiP: { model.pipChanged($0, paused: $1) } onFocusLoss: {
            model.audioInterrupted(false, resume: false)   // held for a call: what it would play on from afterwards is gone
            guard !model.backgrounded, model.playback?.paused == false else { return }   // one handed over on the way back is too late to matter
            model.togglePause()
            if model.overlay != nil { model.hideBanner() }   // Program info is up: the pause's banner would be stranded under it
        } onInterruption: { model.audioInterrupted($0) } onSeek: { reached in
            // The stream on screen made the skips it owed itself: nothing to ask for. When it cannot, it is asked for
            // again from the new spot, in place (the same key): the old picture stays until the new one is here, with
            // none of the artwork a new tune shows. That reload is pooled, 0.6 s after the last press that missed, and
            // is only for a load that still lacks a skip (a reload that a later press overtook has taken it in), if its
            // program is still the one on screen by then.
            if reached { model.cancelTimer("seek"); return }
            let asked = loaded?.key
            model.later("seek", seconds: 0.6) {
                guard let k = loaded?.key, k == asked, k == loadKey(model.watchInfo()), loaded?.seek != model.seek else { return }
                replacing = loaded?.seek
                handOff?.cancel(); handOff = Task {
                    await load(k, skipSpot: true)
                    if !Task.isCancelled, loaded?.seek == replacing { replacing = nil }
                }
            }
        } onLanded: {
            if loaded?.key == loadKey(model.watchInfo()) { model.seekLanded(behind: $0) }   // not onto a program tuned to since
        } onRemote: { model.remote($0) } onLost: { dead in
            // A load whose failure `onFail` let pass is asked for again anyway: the next player must not take up the old one.
            if let l = loaded, l.url != nil, l.attached == dead {
                status = PlayerStatus(key: l.key)
                loaded = Loaded(key: l.key, url: nil, startsAtOffset: false, offset: 0, trailer: nil, loop: false)
            }
            AppAudio.program(true, active: model.playback?.paused != true)   // the audio session may have gone with the player
            playerID += 1
        }
        .id(playerID)
        .at(window)
        // Its view takes no taps (WatchScreen's do), and so tvOS no longer counts it as covering RemoteCaptureView: a
        // keyboard that closed over a tune (Options › Go to channel) could hand the focus back to nothing, the remote dead.
        .allowsHitTesting(false)
        if ch.isScrambled {
            // A phone stays upright for a moment after Full screen: filling that window takes four times the layer, which
            // could run an older one out of memory.
            ScrambleView(seed: Int(info.slot.start.timeIntervalSince1970 / 60), audio: true)
                .at(model.fullScreen && window.height > window.width ? CGRect(x: 0, y: 0, width: 1920, height: 1080) : window)
        } else {
            // Paused a while with no press: the program's art (a show's own for an episode) over the paused picture.
            let art = model.pauseArtShown(at: now)
            ZStack { if art { Picture(hue: ch.hue, art: model.server?.backdropURL(for: item)).transition(.opacity) } }
                .at(window).animation(.easeInOut(duration: 0.8), value: art)
        }
        // On the picture only, under the Late Show banner (Midnight Movie's draws its own boxes) and the pause bar: the
        // cards and chips drawn next keep their own colors.
        let scrim = !model.portrait && (model.bannerVisible ? t.id != .midnight : model.playback?.paused == true)
        ZStack { if scrim { BottomScrim().transition(.opacity) } }
            .animation(.easeOut(duration: 0.25), value: scrim)
        if !ch.isScrambled {
        // The mockup's stand-in for the picture: only while no stream is attached, never over live video.
        if current?.url == nil && (!info.isBreak || trailerOn) && model.standBy == nil {
            VStack(spacing: 14) {
                Text((info.isBreak ? "Trailer" : "Playing from \(model.server?.serverName ?? "")").uppercased())
                    .font(t.body(24, weight: .semibold)).tracking(em: 0.2, size: 24).foregroundStyle(.white.opacity(0.78))
                Text(info.isBreak ? tr?.titleYear ?? ""
                                  : item.kind == .movie ? item.titleYear : item.displayTitle + ": “\(item.title)”")
                    .font(t.heading(56, weight: .semibold)).lineSpacing(4).foregroundStyle(.white).multilineTextAlignment(.center).frame(maxWidth: 1200)
            }
            .frame(width: fw - 160).position(x: fx + fw / 2, y: 540)
        }
        if station {
            VStack(spacing: 20) {
                Text("\(ch.number)").font(t.heading(220)).frame(height: 220).foregroundStyle(t.accent)   // CSS line-height: 1
                Text(t.heading(ch.name)).font(t.heading(80)).tracking(em: t.headingTracking, size: 80).frame(height: 80)
                // What just ended and what's next, so a channel between programs doesn't look broken.
                VStack(spacing: 8) {
                    if !model.portrait {   // portrait: the card is drawn small, so it keeps the number, name and what's next
                        Text(item.displayTitle + (item.kind == .movie ? "" : ": “\(item.title)”")
                             + (model.justEnded(info) ? " just ended" : " ended at \(Clock.time(info.slot.start.addingTimeInterval(item.runtime)))"))
                            .font(t.body(36)).multilineTextAlignment(.center).frame(maxWidth: 1400)
                    }
                    Text(next.map { "Next: \($0.item.displayTitle) at \(Clock.time($0.start))" } ?? "More after this").font(t.body(36)).foregroundStyle(t.mute).multilineTextAlignment(.center).frame(maxWidth: model.portrait ? 1150 : nil)
                }
                .padding(.top, 16)
                if !model.portrait {   // portrait: Now playing's buttons do these
                    HStack(spacing: 48) {
                        if let next {
                            KeyHint(symbol: "button.programmable", touch: "play.fill", label: "Watch \(next.item.displayTitle) now") { model.startNextFromBreak() }
                        }
                        if model.playback?.paused == true {   // a paused break: Play goes back to live (togglePause)
                            KeyHint(symbol: "playpause.fill", touch: "play.fill", label: "Play") { model.togglePause() }
                        } else {
                            KeyHint(symbol: "playpause.fill", touch: "backward.end.fill", label: "Watch \(item.displayTitle) again") { model.restartFromBreak() }
                        }
                    }
                    .padding(.top, 24)
                }
            }
            .scaleEffect(model.portrait ? 1.6 : 1).offset(y: 52 - buttonRow(pt))   // up with the pause bar and the banner
            .foregroundStyle(t.ink).frame(maxWidth: .infinity, maxHeight: .infinity).background { t.bg.at(window) }
        }
        if let card = model.standBy, !info.isBreak { standByCard(card, info, now: now) }
        // Portrait: Now playing's status chip says Ad and its first button skips (App/Portrait/PortraitWatch).
        if current?.spot == true, !model.portrait, let started = SpotOnAir.shared.started { spotChips(started: started, now: now) }
        // A stream attached with no first frame yet (the title card covers the fetch before it), or one that stalled.
        // A reload of the program that was on (a skip, Start over, a track change) is buffering, not tuning in. No first
        // frame after `slowTune`: the server is the one keeping it (a transcode that won't start), and the caption says
        // so. Never while paused (the Paused chip says it), nor under the station ident, nor over the stand-by card, which
        // stays up while the program is tried again by itself.
        let s = status.key == current?.key && status.url == current?.url ? status : PlayerStatus()
        let tuning = current?.url != nil && !s.started
        if ident == nil && model.standBy == nil && model.playback?.paused != true && (tuning || s.stalled) && !model.showsPictureControls(at: now) {   // nor under the picture's buttons
            let same = status.key?.channelID == current?.key.channelID && status.key?.slot == current?.key.slot
            let slow = tuning && now.timeIntervalSince(current?.attached ?? now) >= Self.slowTune
            RerunLoader(width: 320, captions: [slow ? "Still waiting on the server…" : tuning && !same ? "Tuning in…" : "Buffering…"], delay: 1)
                .position(x: 960, y: 400)   // clear of the banner
        }
        // Over the loader: a tall card covers its antenna instead of the antenna drawing over the card's lines.
        if info.isBreak, current?.url != nil, let film = current?.trailer, let next {   // trailers only: the spot draws its own UI in that corner
            VStack(alignment: .trailing, spacing: 6) {
                Text("Coming attractions".uppercased()).font(t.body(24, weight: .bold)).tracking(em: 0.16, size: 24).foregroundStyle(t.accent)
                // What's playing. A long title wraps rather than widening the card over the picture.
                MaxWidth(width: 900) { Text(film.titleYear).font(t.body(30, weight: .semibold)).foregroundStyle(.white).lineLimit(2).multilineTextAlignment(.trailing) }
                if !model.portrait {   // portrait: Now playing says when and what's next, and its buttons do this
                    Text("Back at \(Clock.time(next.start)) with \(next.item.displayTitle)").font(t.body(30)).foregroundStyle(.white)
                    // Named: "it" under the film's name would read as that film, and this starts the next program.
                    KeyHint(symbol: "button.programmable", touch: "play.fill", label: "Watch \(next.item.displayTitle) now") { model.startNextFromBreak() }
                        .padding(.top, 10)
                }
            }
            .multilineTextAlignment(model.portrait ? .trailing : .leading)
            .padding(.vertical, 18).padding(.horizontal, 26).background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: t.radius))
            .scaleEffect(model.portrait ? 2 : 1, anchor: .topTrailing)   // portrait draws the stage a fifth of its size
            .padding(.leading, model.portrait ? 924 : 0)                 // so doubled, it still fits the picture
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(.trailing, 72).padding(.top, 64)
        }
        }
        if let r = model.rewind { RewindEffect(rewind: r, bands: !ch.isScrambled).id(r.started) }
        if model.playback?.paused == true && !model.portrait {   // portrait: the status chip says Paused
            HStack(spacing: 22) {
                HStack(spacing: 8) { Rectangle().frame(width: 10, height: 36); Rectangle().frame(width: 10, height: 36) }
                Text("Paused")
            }
            .font(t.body(32, weight: .semibold)).foregroundStyle(.white)
            .padding(.vertical, 18).padding(.horizontal, 28).background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: t.radius))
            .padding(.leading, 80).padding(.top, 72)
        }
        // Paused with the banner down, its progress bar stays up (portrait: Now playing's panel always has one).
        if model.playback?.paused == true && !model.bannerVisible && !model.portrait { PauseBar(info: info, now: now) }
        ZStack {
            if model.bannerVisible && !model.portrait {   // portrait: Now playing's panel under the picture
                Banner(d: BannerData(info: info, model: model, t: t, now: now, trailerOn: trailerOn))
                    .transition(.opacity.combined(with: .offset(y: 14)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom).padding(.horizontal, 72).padding(.bottom, 56)
        .animation(.easeOut(duration: t.id == .midnight ? 0.2 : 0.25), value: model.bannerVisible)
        if let ident {
            // Tuning in to a program: its title big, then its year or episode, then the channel; in a break, the channel.
            StationIdentCard(number: ch.number, name: ident.title ?? ch.name, tag: ident.title == nil ? ch.tag : ident.sub,
                             kicker: ident.kicker,
                             sub: ident.title == nil ? ident.sub : [ch.name, ch.tag].filter { !$0.isEmpty }.joined(separator: " · "))
                .transition(.asymmetric(insertion: UIAccessibility.isReduceMotionEnabled ? .opacity : .opacity.combined(with: .scale(scale: 0.96)), removal: .opacity))
        }
        if model.flips > 0 { StaticFlash().at(window).id(model.flips) }
    }

    /// The stand-by card, the station card's sibling, for a program with no picture (`AppModel.standBy`): what is wrong in
    /// a sentence, whether the app is on it, what is on next, and the press that tries again.
    private func standByCard(_ card: StandBy, _ info: WatchInfo, now: Date) -> some View {
        VStack(spacing: 20) {
            Text("\(info.channel.number)").font(t.heading(220)).frame(height: 220).foregroundStyle(t.accent)   // CSS line-height: 1
            Text(t.heading(info.channel.name)).font(t.heading(80)).tracking(em: t.headingTracking, size: 80).frame(height: 80)
            VStack(spacing: 8) {
                Text(card.sentence).multilineTextAlignment(.center).frame(maxWidth: model.portrait ? 1150 : 1400)
                if !model.portrait {   // portrait: the card is drawn small, and Now playing's panel says and does the rest
                    if model.standByTries { Text("Trying again by itself.").foregroundStyle(t.mute) }
                    // A program behind the clock waits: nothing follows it by the clock.
                    if info.live, let next = info.next, next.start > now {
                        Text("Next: \(next.item.displayTitle) at \(Clock.time(next.start))").foregroundStyle(t.mute).multilineTextAlignment(.center)
                    }
                }
            }
            .font(t.body(36)).padding(.top, 16)
            if !model.portrait {
                KeyHint(symbol: "playpause.fill", touch: "arrow.clockwise", label: "Try again") { model.tryAgain() }.padding(.top, 24)
                    .opacity(model.bannerVisible ? 0 : 1)   // it would touch the banner, whose first button does this
            }
        }
        .scaleEffect(model.portrait ? 1.6 : 1).offset(y: 52 - buttonRow(pt))   // as the station card
        .foregroundStyle(t.ink).frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottom) {   // where the banner and the pause bar go
            if let why = card.detail, !model.portrait, !model.bannerVisible, model.playback?.paused != true {
                Text(why).font(t.body(22)).foregroundStyle(t.dim).lineLimit(2).multilineTextAlignment(.center).frame(maxWidth: 1400).padding(.bottom, 60)
            }
        }
        .background { t.bg.at(window) }
    }

    /// The house spot is an ad (App Store 2.5.18): an "Ad" label top left (below a Paused chip), and a Skip chip bottom
    /// right (above the banner or the pause bar) counting down 5 s, then naming the press that skips it; on touch the chip is the button.
    @ViewBuilder private func spotChips(started: Date, now: Date) -> some View {
        let mm = t.id == .midnight, paused = model.playback?.paused == true
        HStack(spacing: 14) {
            Text("Ad".uppercased()).font(mm ? t.heading(24) : t.body(24, weight: .bold)).tracking(em: 0.1, size: 24).foregroundStyle(t.accentInk)
                .padding(.top, 3).padding(.bottom, 2).padding(.horizontal, 12).background(t.accent, in: RoundedRectangle(cornerRadius: mm ? 0 : 8))
            Text("Message from Soyboi")
        }
        .font(t.body(32, weight: .semibold)).foregroundStyle(.white)
        .padding(.vertical, 18).padding(.horizontal, 28).background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: t.radius))
        .padding(.leading, 80).padding(.top, paused ? 160 : 72)
        let skippable = SpotOnAir.shared.skippable
        let left = min(Int(AppModel.spotSkipDelay), max(1, Int((AppModel.spotSkipDelay - now.timeIntervalSince(started)).rounded(.up))))
        let label: Text = !skippable ? Text("Skip in \(left)")
            : Platform.isTV ? Text("Press ") + Text(Image(systemName: "button.programmable")) + Text(" to skip  ›") : Text("Skip  ›")
        label.font(t.body(32, weight: .semibold)).foregroundStyle(.white.opacity(skippable ? 1 : 0.72))
            .padding(.vertical, 18).padding(.horizontal, 28).background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: t.radius))
            .onTouch { model.skipSpot() }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .padding(.trailing, 72).padding(.bottom, model.bannerVisible || paused ? 248 + buttonRow(pt) : 64)
    }

    private func showIdent(_ kicker: String, sub: String, title: String? = nil, _ sting: StationSting.Kind) {
        guard model.settings.stationIdents else { return }
        withAnimation(.easeOut(duration: 0.25)) { ident = Ident(kicker: kicker, sub: sub, title: title, n: model.identSerial) }
        StationSting.shared.play(sting)
    }

    /// Whether the picture runs, for the clock of a program started over: its stream's first frame is up and it isn't
    /// waiting for data, or it has played out. A skip's landing counts as running (`AppModel.seekLanded` gives its wait
    /// back). Not a skip's reload on its way (the old picture is up until it is here), nor the old stream of a dropped
    /// plain-http link, held until the link is checked. A break and channel 99 always run.
    private func runs(_ info: WatchInfo?, _ current: Loaded?) -> Bool {
        guard let info, !info.isBreak, !info.channel.isScrambled else { return true }
        guard let l = current, l.url != nil, status.key == l.key, status.url == l.url, l.seek == nil || l.seek != replacing,
              model.server != nil || model.pip else { return false }
        return status.ended || (status.started && (!status.waiting || status.landing))
    }

    /// Whether a lost stream is loaded again by the clock (`checkStream`): a program's, not the demo's loop. Not away or in
    /// picture in picture (the way back does it, or the next tick after it).
    private func recovers(_ l: Loaded) -> Bool {
        l.trailer == nil && !l.spot && !l.loop && !model.backgrounded && !model.pip && model.server != nil
    }

    /// The program once more, from where the clock is, under the same key.
    private func reload(_ l: Loaded) {
        model.cancelTimer("seek")   // a skip the lost stream did not make: the new one starts from there
        status = PlayerStatus(key: l.key)   // a file played as it is comes back under the same url: not started yet, nor ended
        loaded = Loaded(key: l.key, url: nil, startsAtOffset: false, offset: 0, trailer: nil, loop: false)
        handOff?.cancel(); handOff = Task { await load(l.key, skipSpot: true) }
    }

    /// The program's stream failed, or (no url) the request for it: again, its video converted, without its subtitle, or the
    /// stand-by card (`StreamRetries.failed`). Paused too, or a program held for a call would have nothing left to play when it ends.
    /// `why`: the technical text. The card at once in picture in picture, where nothing is asked for, for a refusal, and
    /// for the sample's loop once it had played.
    private func failed(_ l: Loaded, _ why: String, started: Bool = false) {
        let converted = model.convertedSlot == l.key.slot
        let answer = model.pip || l.error?.tries == false || (started && l.loop) ? .card
            : retries.failed(started: started, offline: l.offline, late: why == PlayerUIView.late, tried: model.retriedSlot == l.key.slot,
                             converted: l.url == nil || converted, subtitle: l.subtitleRisk)
        model.convertedSlot = retries.converts(after: answer, started: started, now: converted) ? l.key.slot : nil
        switch answer {
        case .again: reload(l)
        case .second, .converted:
            model.retriedSlot = l.key.slot
            let was = status.key
            reload(l); status.key = was   // the loader's caption: still tuning in, if it was
        case .withoutSubtitle:   // asks for .off, so it can't come back here
            loaded = Loaded(key: l.key, url: nil, startsAtOffset: false, offset: 0, trailer: nil, loop: false)
            model.dropSubtitles(itemID: l.key.slot.item.id)
        case .card:
            let title = l.key.slot.item.displayTitle
            let card = l.error ?? StandBy(sentence: why == PlayerUIView.noNetwork ? StandBy.offline : started || retries.used > 0 ? "\(title) stopped." : "\(title) didn’t start.", detail: why)
            loaded = Loaded(key: l.key, url: nil, startsAtOffset: false, offset: 0, trailer: nil, loop: false, error: card, offline: l.offline)
            model.standBy = card
            // The player never says whether the server was unreachable: look for it anyway (at most once a minute), and
            // reload there if it moved, as `serverFailed` does for the app's own requests.
            if l.url != nil { Task { if await model.recoverPlexAddress() { model.tunes += 1; model.foregroundSerial += 1 } } }
        }
    }

    /// Each second a program is meant to play: its stream is over long before it is, or has stood still for too long, and is
    /// loaded again (`StreamRetries`). A failure comes to `onFail`, but not a stream over with no picture in it (empty
    /// segments, no error): it counts as failed here. Not while a skip's reload is on its way.
    private func checkStream(at now: Date) {
        guard let l = loaded, l.url != nil, recovers(l), model.playback?.paused == false, let info = model.watchInfo(at: now), l.key == loadKey(info),
              status.key == l.key, status.url == l.url, status.started || status.ended, l.seek == nil || l.seek != replacing else { return }
        let left = min(info.slot.item.runtime, info.slot.duration) - info.position
        // One tried again (`used`) may be past the end of a file shorter than listed: that one runs on to its break.
        if status.ended, !status.started, left > StreamRetries.early, retries.used == 0 || model.standBy != nil { return failed(l, "The stream was empty.") }
        if retries.tick(waiting: status.waiting, ended: status.ended ? left : nil) { reload(l) }
    }

    /// The trailer `l` ended or failed: the break's next one, or the station card when no film is left to try.
    private func nextTrailer(after l: Loaded, tries: TrailerTries) {
        status = PlayerStatus(key: l.key)   // the same trailer can come round again, under the same url: not started yet (nor by a late word of its last round: `onStatus`)
        loaded = Loaded(key: l.key, url: nil, startsAtOffset: false, offset: 0, trailer: l.trailer, loop: false)
        handOff = Task { await load(l.key, skipSpot: true, tries: tries) }
    }

    /// Fetch the stream for `key`: the program at the clock's offset, or for a break the next trailer the server has
    /// (`breakTrailerCandidates`: the guide's film first); none → station card (url nil). A trailer that ends or fails
    /// carries on here with its `tries` (`TrailerTries`).
    private func load(_ key: LoadKey?, skipSpot: Bool = false, tries: TrailerTries = TrailerTries()) async {
        // The last program's progress report ends first if this is no longer it (`endReport`), and the reports land, then
        // the last stream's stop (`stopWatch`), whichever load put them there; then a load cancelled meanwhile goes no
        // further, not even to spend the house spot's turn.
        model.endReport()
        if let reports = model.reportTail { await reports.value }
        if let stop = model.watchStop { await stop.value; if model.watchStop == stop { model.watchStop = nil } }
        guard !Task.isCancelled, let key, let ch = model.channel(key.channelID) else { return }
        var result = Loaded(key: key, url: nil, startsAtOffset: false, offset: 0, trailer: nil, loop: false), why: String?   // no stream because
        if ch.isScrambled { model.playbackTracks = []; loaded = result; return }   // channel 99 draws itself
        guard let server = model.server else {   // dropped: no address of a plain-http link checked out on this network
            if model.backgrounded || model.pickingFirst || model.pip { return }   // or none asked yet: the way back does, then reloads
            result.error = model.silent(nil, "Could not connect to the server."); result.offline = true
            loaded = result
            if !key.isBreak { model.standBy = result.error }
            return
        }
        // Not for a paused player (the sleep timer's pause in a break): the rotation is not spent on an ad nobody sees.
        if !skipSpot, key.isBreak || model.spotOverride, model.playback?.paused != true, let spot = model.dueSpot(ch, slot: key.slot) {
            model.playbackTracks = []
            loaded = Loaded(key: key, url: spot, startsAtOffset: false, offset: 0, trailer: nil, loop: false, spot: true)
            return
        }
        if key.isBreak {
            model.playbackTracks = []
            if model.settings.trailerBreaks && ch.trailerBreaks {
                let candidates = model.breakTrailerCandidates(ch, slot: key.slot)
                var tries = tries
                while let m = tries.next(candidates) {
                    tries = tries.adding(m)
                    loaded = Loaded(key: key, url: nil, startsAtOffset: false, offset: 0, trailer: m, loop: false)   // the title card names it
                    do {
                        if let src = try await server.trailer(for: m, session: "watch") { result = Loaded(key: key, url: src.url, startsAtOffset: false, offset: 0, trailer: m, loop: true, tries: tries); break }
                    } catch { _ = model.serverFailed(error) }   // a sign-in to check or a server to look for, then the others: no toast for a trailer
                    if Task.isCancelled || model.server == nil { return }
                }
            }
        } else {
            // Another item: the banner's Audio/Subtitles must not build its pick from the last one's stream indices meanwhile.
            if loaded?.key.slot.item.id != key.slot.item.id { model.playbackTracks = [] }
            var tracks: [MediaTrack] = [], unanswered: URLError?, refusal: Error?
            var from = model.watchInfo()?.position ?? 0, seek = server.kind == .demo ? nil : model.seek   // the skips `from` has in it
            for first in [true, false] {   // no answer: once more, a moment later (a network that is just waking up)
                do { tracks = try await server.tracks(for: key.slot.item); unanswered = nil; result.offline = false }
                catch {
                    unanswered = error as? URLError; result.offline = AppModel.isOffline(error)
                    switch error as? MediaServerError {
                    case .unauthorized, .http(401, _), .http(403, _): refusal = error   // the card's: a Plex stream is asked for by the player, which can't tell
                    default: break
                    }
                }
                if first, unanswered != nil { try? await Task.sleep(for: .seconds(3)) }
                // Away meanwhile, or the link dropped: the next request would carry the token, maybe to an unchecked address.
                guard !Task.isCancelled, !model.backgrounded, !model.pip, model.server != nil else { return }
                if unanswered == nil { break }
            }
            model.playbackTracks = tracks
            var sel = model.trackSelection(for: tracks, itemID: key.slot.item.id)
            sel.convert = model.convertedSlot == key.slot
            // The tracks can take a minute, and a live program has moved on by then. A started-over one keeps its place.
            if model.playback?.mode == .live, server.kind != .demo { from = model.watchInfo()?.position ?? 0; seek = model.seek }
            let offset = max(0, min(from, key.slot.item.runtime))
            do {
                // Still none: the stand-by card, which looks for the server. A stream that came through now would play to the
                // program's end without the viewer's audio and subtitles, and with none to pick.
                if let error = refusal ?? unanswered { throw error }
                let src = try await server.playbackSource(for: key.slot.item, startingAt: offset, session: "watch", tracks: sel)
                // The demo's fixed sample is shorter than any slot, so it loops instead of seeking.
                result = Loaded(key: key, url: src.url, startsAtOffset: src.startsAtOffset, offset: offset, trailer: nil, loop: server.kind == .demo,
                                subtitleInPlaylist: src.subtitleInPlaylist, tracks: sel,
                                subtitleRisk: src.subtitleInPlaylist || { if case .track = sel.subtitle { true } else { false } }(),
                                subtitle: { if case .track(let id) = sel.subtitle { tracks.first { $0.id == id } } else { nil } }(),
                                seek: seek, offline: result.offline)
            } catch {
                let line = model.serverFailed(error)
                why = line
                if case .track = sel.subtitle { result.subtitleRisk = true }
                if error is URLError { result.offline = true }
                if result.offline { result.error = model.silent(error, line) }
                switch error as? MediaServerError {
                case .refused:   // it says why itself, for the viewer
                    if !sel.convert { result.error = StandBy(sentence: line, tries: false) }   // only the conversion: the card tries it as it is
                    // A refusal never reaches the player, whose failure starts the address search: start it here. A Plex link
                    // left on the public or relay address counts as away from home, and the server can refuse it for that.
                    Task { if await model.recoverPlexAddress() { model.tunes += 1; model.foregroundSerial += 1 } }
                case .unauthorized: result.error = StandBy(sentence: line, tries: false)
                case .http(401, _), .http(403, _): result.error = StandBy(sentence: "\(server.kind.displayName) refused this request.", detail: line, tries: false)
                default: break
                }
            }
        }
        // Away meanwhile (Home, picture in picture), or a plain-http link dropped: the way back reloads. Attached now, it
        // would start a transcode that nothing plays, and a never-started subtitle load would take the drop path below.
        guard !Task.isCancelled, !model.backgrounded, !model.pip, model.server != nil else { return }
        if skipSpot, loaded?.key != key { return }   // the hand-off finished after the viewer had already moved on
        // A skip while the stream was being fetched: it would start where the program was before it. Once more, from where it is.
        if let s = result.seek, s.n != model.seek.n { return await load(key, skipSpot: skipSpot, tries: tries) }
        if let why { return failed(result, why) }
        // The address on screen again, for a stream the server starts anew (a skip's reload to the same second): not started yet.
        if result.startsAtOffset, result.url == loaded?.url { status = PlayerStatus(key: key) }
        loaded = result
        // A fresh stream while paused (a track pick, the subtitle retry, the way back from Home): Play needs no second one.
        if model.playback?.paused == true, result.url != nil { model.playback?.startedAt = .now }
    }
}

private struct LoadKey: Equatable { let channelID: String; let slot: Slot; let tune: Int; let isBreak: Bool }
/// `waiting`: for its stream, its first frame up; `stalled`: that, once it had played. `landing`: a skip's seek is on its
/// way (`PlayerUIView.sought`). `ended`: a program's stream is over.
private struct PlayerStatus: Equatable { var key: LoadKey?; var url: URL?; var started = false; var stalled = false; var waiting = false; var landing = false; var ended = false }
private struct Ident: Equatable { let kicker: String, sub: String; let title: String?; let n: Int }
private struct Loaded: Equatable {
    let key: LoadKey; let url: URL?; let startsAtOffset: Bool; let offset: TimeInterval; let trailer: MediaItem?; let loop: Bool
    /// What was asked of the server, so the player can finish the subtitle choice (see `PlayerUIView.selectLegible`).
    var subtitleInPlaylist = false; var tracks = TrackSelection()
    /// A subtitle track was picked, or the server put its own choice in the playlist (Plex's selected text subtitle): the
    /// last thing a failure before the first frame is blamed on (`StreamRetries.failed`). The retry's Off writes nothing to
    /// Plex when the Settings or the server chose the subtitle (`TrackSelection.bySettings`, which the retry keeps).
    var subtitleRisk = false
    var subtitle: MediaTrack? = nil
    /// Why there is no stream: the stand-by card, for a program (a break has its station card).
    var error: StandBy? = nil
    /// The bundled Soyboi spot: plays once, then `onEnd` loads what the key really calls for.
    var spot = false
    /// In a break, the trailers tried up to this one: its end or failure carries on from them.
    var tries = TrailerTries()
    /// The model's skips (`AppModel.seek`) that `offset` has in it: a later one is the player's to make (`PlayerUIView.sync`).
    /// Nil for what no skip moves: a trailer, the spot, the looped sample, a card.
    var seek: AppModel.Seek? = nil
    /// The server gave one of this load's requests no answer (`AppModel.isOffline`): under its card it is looked for again.
    var offline = false
    /// When the load got here, its stream with it: the loader's slow-tune caption counts from then.
    var attached = Date.now
}

// MARK: - Player

/// One AVQueuePlayer behind an AVPlayerLayer. Trailers and the demo sample loop (AVPlayerLooper), but a trailer's end
/// brings the next one except in picture in picture; programs seek to the offset unless the server already started the
/// stream there.
private struct PlayerView: UIViewRepresentable {
    let loaded: Loaded?
    let paused: Bool
    /// The system took the sound and the model holds the program for it (`AppModel.audioInterrupted`).
    let held: Bool
    /// Paused or with the banner up, on the stage: the subtitles rise clear of the pause bar and the banner, two lines of
    /// them ending `liftedTo` of the way down the window (see `PlayerUIView.lift`).
    let lifted: Bool, liftedTo: CGFloat
    /// Settings › Match frame rate and HDR (Apple TV).
    let match: Bool
    /// The model's skips (`AppModel.seek`).
    let seek: AppModel.Seek
    /// The model's tunes: another one is the viewer's, and gives a program held for other audio the sound back.
    let tune: Int
    /// What the system's Now Playing shows (`NowPlaying`): nil on channel 99.
    let nowPlaying: NowPlayingInfo?
    /// A stream the player could not play (item status .failed / failed to play to end, or no first frame in time: see
    /// `watchdog`), with the error's text, whether its first frame had shown, and the key, url and skips (`Loaded.seek`)
    /// it was loaded for.
    let onFail: (String, Bool, LoadKey?, URL?, AppModel.Seek?) -> Void
    /// The spot, or the trailer at this url, reached its end.
    var onEnd: (URL?) -> Void = { _ in }
    /// The first frame showed, or the stream stalled, got going again or ended.
    var onStatus: (PlayerStatus) -> Void = { _ in }
    /// Picture in picture started (true) or stopped (iPhone, iPad), and whether it left the player paused or a call
    /// stopped it in the window: behind the clock either way.
    var onPiP: (Bool, Bool) -> Void = { _, _ in }
    /// The system paused the player because its output went away: headphones pulled (Android's becoming noisy, which
    /// shares this name with its audio focus loss).
    var onFocusLoss: () -> Void = {}
    /// The system took the sound and stopped the player (a call, an alarm, Siri, another app's music: true), a program came
    /// on while that sound plays on (true), or a held player plays again (false).
    var onInterruption: (Bool) -> Void = { _ in }
    /// Whether the stream on screen made the skips it owed itself (see `sync`).
    var onSeek: (Bool) -> Void = { _ in }
    /// A skip's seek is over and the picture runs again, so many seconds further behind the model's clock than before.
    var onLanded: (TimeInterval) -> Void = { _ in }
    /// A command from Control Center, the lock screen, headphones, a TV's own remote or the Mac's media keys (`NowPlaying`).
    var onRemote: (MediaCommand) -> Void = { _ in }
    /// The player itself failed (the system's media service died, say of a file it can't take) and will play nothing more:
    /// it takes a new one. After `onFail`, with the load it had (`Loaded.attached`).
    /// ponytail: a program held for another app's music plays over it then, as the new player doesn't know of that music
    /// (`PlayerUIView.systemStopped`). Hand it on if that ever shows.
    var onLost: (Date?) -> Void = { _ in }
    func makeUIView(context: Context) -> PlayerUIView { PlayerUIView() }
    func updateUIView(_ v: PlayerUIView, context: Context) { v.onFail = onFail; v.onEnd = onEnd; v.onStatus = onStatus; v.onPiP = onPiP; v.onFocusLoss = onFocusLoss; v.onInterruption = onInterruption; v.onSeek = onSeek; v.onLanded = onLanded; v.match = match; v.onRemote = onRemote; v.onLost = onLost; v.sync(loaded, paused: paused, held: held, seek: seek, tune: tune); v.lift(to: lifted ? liftedTo : nil); v.showNowPlaying(nowPlaying) }
    static func dismantleUIView(_ v: PlayerUIView, coordinator: ()) { v.stop() }
}

private final class PlayerUIView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    private var player: AVQueuePlayer?
    /// The system's Now Playing for this player alone (`showNowPlaying`).
    private let nowPlaying: NowPlaying
    private var looper: AVPlayerLooper?
    private var key: LoadKey?, url: URL?
    /// The spot's item while it plays; its end calls `onEnd`.
    private var spotItem: AVPlayerItem?
    /// No first frame by then counts as a failure: `StreamRetries.subtitleStart` after a program with a subtitle risk loads
    /// (a burn-in that never starts), `TrailerTries.startTimeout` after a trailer does (the next one takes over).
    private var watchdog: Task<Void, Never>?
    /// The current item has shown its first frame (AVPlayerLayer.isReadyForDisplay since it was attached).
    private var started = false
    /// It has played since: only then is waiting a stall (a slow tune's first frame can show before playback starts).
    private var played = false
    /// A program's stream has played to its end, wherever the program is.
    private var ended = false
    /// The subtitle choice to apply once the first frame shows (see `selectLegible`).
    private var pendingLegible: Loaded?
    /// The items this load put in the queue (the looper's copies too). AVQueuePlayer drops a failed item at once, so by the
    /// time a failure reaches main `currentItem` is already nil: failures are matched against these instead.
    private var items: [AVPlayerItem] = []
    /// This load's failure was reported (once per load: the status KVO and the notification can both see it).
    private var reported = false
    /// The looper's own status: a template that never loads fails the looper without queueing any item to observe.
    private var looperStatus: AnyCancellable?
    /// A trailer's looper coming round: its end (`onEnd`).
    private var looperEnd: AnyCancellable?
    private var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    /// The items to match a failure against: the looper's copies exist only once it is ready (new objects), so read them live.
    private var loadItems: [AVPlayerItem] { looper?.loopingPlayerItems ?? items }
    var onFail: ((String, Bool, LoadKey?, URL?, AppModel.Seek?) -> Void)?
    var onEnd: ((URL?) -> Void)?
    var onStatus: ((PlayerStatus) -> Void)?
    var onPiP: ((Bool, Bool) -> Void)?
    var onFocusLoss: (() -> Void)?
    var onInterruption: ((Bool) -> Void)?
    var onSeek: ((Bool) -> Void)?
    var onLanded: ((TimeInterval) -> Void)?
    var onRemote: ((MediaCommand) -> Void)?
    var onLost: ((Date?) -> Void)?
    /// The model's skips (`AppModel.seek`) the picture has in it: the load's own (`loadSeek`), then every one the stream
    /// followed. Nil while nothing on screen follows them. `seekAsked`: the last press a miss was reported for (once each).
    private var seekSeen: AppModel.Seek?, loadSeek: AppModel.Seek?, seekAsked = 0
    /// The load on screen, by when it got here (`Loaded.attached`).
    private var loadedAt: Date?
    /// When this player was made (`onLost`).
    private let born = Date.now
    /// Where the last skip sent the player, until it is there: the next one counts on from it, not from where the
    /// picture still is. Only the newest seek (`seeks` counts them) may say it has landed: two can share a spot, at
    /// either end of the film, and the older one reports after the newer has begun.
    private var seeking: CMTime?, seeks = 0
    /// For `landed`: where the last skip sent the picture, and since when the model's clock has run with that landing
    /// still to come (paused or held for a call, that clock stands still too).
    private var sought: CMTime?, seekBegan: Date?
    /// Where in the file the item starts playing, when the server did not start the stream there itself.
    private var offset: TimeInterval = 0
    /// Where a held player stood, in seconds, when `sync` first saw the hold; half a second on from there it plays again.
    private var heldAt: Double?
    /// The system stopped the player while it was in picture in picture: it comes back behind the clock (`onPiP`).
    private var interruptedInPiP = false
    /// When another sound took the player (its rate change, or the session's own notice while nothing played), until it
    /// plays again. While another app's non-mixable sound plays on (`otherAudio`), `sync` does not ask it to play: a call
    /// or Siri leaves nothing playing when it ends, so its hold ends as before, while music the viewer started holds the
    /// program until it stops. The viewer's own Play (the model's pause or hold ending) and another tune give the program
    /// the sound back.
    private var systemStopped: Date?
    /// Read from 1.5 s after the stop (`pollOtherAudio`), and true until the other sound has been quiet for 2 s: music
    /// still buffering, or a gap in it, is not its end.
    private var otherAudio = false, quietSince: Date?
    /// What the model last asked for: not to play (paused, or held for the system). And its last tune (`sync`).
    private var waited = false, lastTune: Int?
    #if DEBUG
    /// Test hook (`-interruptOverride`): the stand-in call has the sound, so `sync` cannot play, as in a real one.
    private var standIn = false
    /// Test hook (`-otherAudioOverride M`): the stand-in is music that plays on M seconds from when it began.
    private var standInMusicUntil: Date?
    #endif
    var match = false
    #if os(tvOS)
    /// The manager the criteria went to and the program whose they are: a same-item reload sets nothing, and the release
    /// never needs `window`.
    private var matched: AVDisplayManager?, appliedItemID: String?
    /// The loads so far: a criteria Task queues its item only while its load is the newest. Key and url alone do not
    /// say so, as a skip's reloads can bring both back.
    private var loads = 0
    #endif
    #if os(iOS) && !targetEnvironment(macCatalyst)
    private var pip: AVPictureInPictureController?
    #endif
    /// From picture in picture's will start to its did stop: the window's own play/pause rules the player meanwhile.
    private var inPiP = false
    private var observers = Set<AnyCancellable>()
    /// What `onFail` says for an item's error. An HDR stream the screen turned down (AVPlayer gives up before any
    /// segment loads) has a sentence of its own, which WatchScreen answers with a tone-mapped reload.
    static let hdrRefusal = "This TV can’t show HDR right now."
    /// Two more that WatchScreen tells apart (`failed`): no first frame in time, and no network on this device at all.
    static let late = "The stream didn’t start.", noNetwork = "The Internet connection appears to be offline."
    static func failure(_ error: Error?) -> String {
        if (error as? URLError)?.code == .notConnectedToInternet { return noNetwork }
        return (error as? AVError)?.code == .noCompatibleAlternatesForExternalDisplay ? hdrRefusal : error?.localizedDescription ?? "unknown error"
    }
    private func report() {
        let waiting = player?.timeControlStatus == .waitingToPlayAtSpecifiedRate || inPiP && player?.timeControlStatus == .paused   // the window's own pause: the picture stands
        onStatus?(PlayerStatus(key: key, url: url, started: started, stalled: played && waiting, waiting: waiting, landing: sought != nil, ended: ended))
    }

    /// The current item's first frame is up.
    private func begun() {
        started = true; watchdog?.cancel(); watchdog = nil
        if let l = pendingLegible, let item = player?.currentItem { pendingLegible = nil; selectLegible(item, l) }   // a looper's copy too
    }

    override init(frame: CGRect) {
        let p = AVQueuePlayer()
        player = p; nowPlaying = NowPlaying(player: p)
        super.init(frame: frame)
        nowPlaying.onCommand = { [weak self] in self?.onRemote?($0) }
        // Behind the Home screen it goes, unless picture in picture plays on (`showNowPlaying`): with the audio background
        // mode, a headset's Play would wake the app otherwise.
        NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
            .sink { [weak self] _ in guard let self, !inPiP else { return }; nowPlaying.drop() }
            .store(in: &observers)
        isUserInteractionEnabled = false   // taps on the picture reach WatchScreen (Play/Pause), never this layer
        playerLayer.player = player
        playerLayer.videoGravity = .resizeAspect
        #if os(iOS) && !targetEnvironment(macCatalyst)
        // Home while a stream plays carries it on in a picture-in-picture window (live TV: no skipping in there), and coming
        // back to the app by any way brings it back full screen.
        if AVPictureInPictureController.isPictureInPictureSupported(), let c = AVPictureInPictureController(playerLayer: playerLayer) {
            c.canStartPictureInPictureAutomaticallyFromInline = true; c.requiresLinearPlayback = true; c.delegate = self
            pip = c
            NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
                .sink { [weak self] _ in self?.pip?.stopPictureInPicture() }
                .store(in: &observers)
        }
        #endif
        // One KVO on the player covers every item, the looper's copies included; delivered on main like the guide preview's.
        player?.publisher(for: \.currentItem?.status).receive(on: DispatchQueue.main)
            .sink { [weak self] s in   // this load's items only: a late .failed of the last load finds nothing here
                guard s == .failed, let self, !reported, let item = loadItems.first(where: { $0.status == .failed }) else { return }
                reported = true; landed(over: true)
                onFail?(Self.failure(item.error), started, key, url, loadSeek)
            }
            .store(in: &observers)
        player?.publisher(for: \.status).receive(on: DispatchQueue.main)
            .sink { [weak self] s in
                guard s == .failed, let self, let player else { return }
                let dead = loadedAt
                if !reported { reported = true; landed(over: true); onFail?(Self.failure(player.error), started, key, url, loadSeek) }
                // At once, but one new player a second at most: the media service may not be back yet.
                DispatchQueue.main.asyncAfter(deadline: .now() + max(0, 1 + born.timeIntervalSinceNow)) { [weak self] in
                    if let self, self.player != nil { onLost?(dead) }   // nil: stopped meanwhile, the viewer has left
                }
            }
            .store(in: &observers)
        // App-wide too (the guide preview's items post it), so only this load's items.
        NotificationCenter.default.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification).receive(on: DispatchQueue.main)
            .sink { [weak self] n in
                guard let self, !reported, let obj = n.object as AnyObject?, loadItems.contains(where: { $0 === obj }) else { return }
                reported = true; landed(over: true)
                onFail?((n.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error).map(Self.failure) ?? "playback stopped", started, key, url, loadSeek)
            }
            .store(in: &observers)
        // Re-read live: a `true` queued for the last item must not count for the next one (`sync` detaches the layer).
        playerLayer.publisher(for: \.isReadyForDisplay).receive(on: DispatchQueue.main)
            .sink { [weak self] ready in
                guard ready, let self, url != nil, !started, playerLayer.isReadyForDisplay, player?.currentItem != nil else { return }
                begun(); report()
            }
            .store(in: &observers)
        player?.publisher(for: \.timeControlStatus).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in   // a stall, or playing again
                guard let self else { return }
                if player?.timeControlStatus == .playing { played = true; systemStopped = nil; landed() }   // a direct-play file often plays before its first frame shows
                if started { report() }
            }
            .store(in: &observers)
        // The notification is app-wide (the guide preview posts it too), so match the spot's or the program's own item.
        NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification).receive(on: DispatchQueue.main)
            .sink { [weak self] n in
                guard let self, let obj = n.object as AnyObject?, items.contains(where: { $0 === obj }) else { return }
                if spotItem != nil { spotItem = nil; onEnd?(url) } else { ended = true; report() }
            }
            .store(in: &observers)
        // The output went away (headphones pulled, a Bluetooth speaker gone): the system has paused the player. The model
        // must pause with it, or the next `sync` plays on from the speaker. Not in picture in picture or away, where
        // `sync` never plays and the window's own pause rules.
        NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification).receive(on: DispatchQueue.main)
            .sink { [weak self] n in
                guard let self, !inPiP, UIApplication.shared.applicationState != .background,
                      (n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init) == .oldDeviceUnavailable else { return }
                onFocusLoss?()
            }
            .store(in: &observers)
        // A call, an alarm, Siri or another app's music took the sound: the player says the system stopped it for that.
        // The model holds the program until it plays again (`sync`), or it would play on behind the clock. The player's
        // own word, not the audio session's notices: those may never say when the sound is back. Not away. In picture
        // in picture the window rules, and the way back rejoins the clock (`pictureInPictureControllerDidStopPictureInPicture`).
        NotificationCenter.default.publisher(for: AVPlayer.rateDidChangeNotification, object: player).receive(on: DispatchQueue.main)
            .sink { [weak self] n in
                guard let self, n.userInfo?[AVPlayer.rateDidChangeReasonKey] as? String == AVPlayer.RateDidChangeReason.audioSessionInterrupted.rawValue else { return }
                if inPiP { interruptedInPiP = true } else if UIApplication.shared.applicationState != .background {
                    systemStopped = .now; otherAudio = true; quietSince = nil   // until read: the other sound has only just begun
                    onInterruption?(true)
                }
            }
            .store(in: &observers)
        // The same when the player had nothing to stop (a station card, a load, a pause): the session's own notice, so
        // the program that comes on next waits too.
        NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification).receive(on: DispatchQueue.main)
            .sink { [weak self] n in
                guard let self, !inPiP, UIApplication.shared.applicationState != .background,
                      (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init) == .began else { return }
                systemStopped = .now; otherAudio = true; quietSince = nil
            }
            .store(in: &observers)
        #if DEBUG
        // Test hook, debug builds only (`-interruptOverride N`): a stand-in for a call. N seconds after the player
        // appeared it is stopped and says the system did it, and `sync` cannot play it; N seconds later it can again.
        let n = UserDefaults.standard.integer(forKey: "interruptOverride")
        if n > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(n)) { [weak self] in
                guard let self, let player else { return }
                standIn = true; player.pause()
                let m = UserDefaults.standard.integer(forKey: "otherAudioOverride")
                if m > 0 { standInMusicUntil = .now + TimeInterval(m) }
                NotificationCenter.default.post(name: AVPlayer.rateDidChangeNotification, object: player,
                                                userInfo: [AVPlayer.rateDidChangeReasonKey: AVPlayer.RateDidChangeReason.audioSessionInterrupted.rawValue])
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(2 * n)) { [weak self] in self?.standIn = false }
        }
        #endif
    }
    required init?(coder: NSCoder) { fatalError() }

    func sync(_ l: Loaded?, paused: Bool, held: Bool, seek: AppModel.Seek, tune: Int) {
        guard let player, player.status != .failed else { return }   // failed: the next player's to load (`onLost`)
        // Another tune gives the program the sound back, unless the model waits on (a reload while held, the way back from
        // Home): seen when it happens, before its stream lands, and on channel 99 too.
        if let k = lastTune, tune != k, !(paused || held) { systemStopped = nil }
        lastTune = tune
        // Same key, new url: the spot handing over, a failed stream cleared, a skip's reload. The same url with other
        // skips in it is a reload too (Plex's url for the same whole second, a plain file's always). A stream the server
        // starts is started again, picture or not: asking Plex for a stream ends the one it was sending under that
        // session (its segments are 404 from the next /decision on, seen on PMS 1.43). So is a file that has played out
        // or has failed (the screen was not told while its reload was on the way).
        let anew = l?.url != nil && l?.seek != loadSeek
        // The same url and skips from another load: a trailer's next round, a lost program once more. The screen without a
        // stream in between never gets here when the server answers within a frame.
        let replay = l?.url != nil && !anew && l?.attached != loadedAt
        if l?.key != key || l?.url != url || replay || (anew && (l?.startsAtOffset == true || reported || (started && player.currentItem == nil))) {
            loadedAt = l?.attached; loadSeek = l?.seek; seekSeen = l?.seek; seeking = nil; sought = nil; seekBegan = nil; offset = l?.offset ?? 0
            key = l?.key; url = l?.url; spotItem = nil; watchdog?.cancel(); watchdog = nil; started = false; played = false; ended = false; pendingLegible = nil; heldAt = nil
            items = []; reported = false; looperStatus = nil; looperEnd = nil
            looper?.disableLooping(); looper = nil; player.pause(); player.removeAllItems()
            playerLayer.player = nil; playerLayer.player = player   // isReadyForDisplay back to false for the next item
            if let l, let url = l.url {
                let asset = AVURLAsset(url: url), item = AVPlayerItem(asset: asset)
                item.preferredForwardBufferDuration = StreamRetries.ahead(url)
                pendingLegible = l
                if l.loop {
                    let lp = AVPlayerLooper(player: player, templateItem: item)
                    looper = lp
                    looperStatus = lp.publisher(for: \.status).receive(on: DispatchQueue.main).sink { [weak self, weak lp] s in
                        guard s == .failed, let self, !reported, let lp, lp === looper else { return }
                        reported = true
                        onFail?(Self.failure(lp.error), started, key, self.url, loadSeek)
                    }
                    // In picture in picture it plays round again: the window closes when the player empties for the next.
                    // An end without a first frame (empty segments: no error at all) is the watchdog's.
                    if l.trailer != nil {
                        looperEnd = lp.publisher(for: \.loopCount).receive(on: DispatchQueue.main).sink { [weak self, weak lp] n in
                            guard n > 0, let self, started, !inPiP, !reported, let lp, lp === looper else { return }
                            onEnd?(self.url)
                        }
                    }
                }
                else {
                    #if os(tvOS)
                    // Settings › Match frame rate and HDR: the program's criteria go to the TV before its item is queued
                    // (Apple's order). Programs only, never the spot (trailers and the demo loop take the branch above); a
                    // same-item reload sets nothing. With Match Content off on the Apple TV the TV would ignore it: no wait.
                    // ponytail: the ident is not held through a switch; observe isDisplayModeSwitchInProgress and hold the
                    // card, capped, if viewers miss the channel name.
                    loads += 1
                    if match, !l.spot, let d = window?.avDisplayManager, d.isDisplayCriteriaMatchingEnabled, l.key.slot.item.id != appliedItemID {
                        let k = l.key, id = l.key.slot.item.id, mine = loads
                        Task { @MainActor [weak self] in   // the item's own asset: one playlist fetch for both
                            let c = try? await asset.load(.preferredDisplayCriteria)   // a playlist that says nothing: nil, the TV's own mode
                            // Moved on, stopped (`player` is nil after stop()), or away (Home: nothing may start a transcode).
                            guard let self, self.player != nil, key == k, self.url == url, loads == mine, UIApplication.shared.applicationState != .background else { return }
                            matched = d; appliedItemID = c == nil ? nil : id   // none read (a server that was away): asked for again with the next load
                            d.preferredDisplayCriteria = c
                            queue(item, l)
                        }
                    } else { queue(item, l) }
                    #else
                    queue(item, l)
                    #endif
                }
                if l.trailer != nil || (!l.loop && !l.spot && l.subtitleRisk) {
                    let k = l.key, wait = l.trailer != nil ? TrailerTries.startTimeout : StreamRetries.subtitleStart
                    watchdog = Task { [weak self] in   // already awake when `sync` cancels it: the key says whose it was
                        guard (try? await Task.sleep(for: .seconds(wait))) != nil, let self, !started, key == k else { return }
                        onFail?(Self.late, false, key, self.url, loadSeek)
                    }
                }
            }
        }
        // Otherwise a plain file: nothing to load, only to seek.
        else if anew, let l {
            loadedAt = l.attached; loadSeek = l.seek; seekSeen = l.seek; sought = nil; seekBegan = nil
            offset = l.offset; go(to: CMTime(seconds: offset, preferredTimescale: 600))
        }
        // On another screen (AirPlay) the layer here may never get a frame: playing there counts as the first one, or a
        // program started over would wait for it until its stream ends. So do ten seconds of sound alone: AVPlayer shows
        // nothing, and reports no error, for HEVC marked hev1 in an MP4 the server sends as it is.
        if !started, let l, l.url != nil, player.timeControlStatus == .playing,
           player.isExternalPlaybackActive || l.trailer == nil && !l.startsAtOffset && player.currentTime().seconds > offset + 10 {
            begun(); DispatchQueue.main.async { [weak self] in self?.report() }   // not from inside the view update
        }
        // Skips (`AppModel.skip`) the picture does not have yet: it moves as far as the program did, inside the stream on
        // screen. From where the picture is, not from the model's clock, which a slow start leaves ahead of it. Not
        // before the first frame (where the item stands is not known until then), nor in a stream paused so long that
        // the server has likely dropped it. What cannot be done is still owed: looked at again at every update (the
        // first frame brings one), and the stream is asked for again from the new spot meanwhile (`onSeek(false)`).
        // ponytail: the stream's own seekable range is trusted. Plex lists the whole film however far in it was started,
        // and serves what lies before that point too (seen on PMS 1.43). A server that lists what it cannot serve costs
        // the wait in `go` before the stream is asked for again; if one does, miss at once before `l.offset` there.
        if let seen = seekSeen, seek.n != seen.n {
            var reaches = false
            if started, !seek.stale, let item = player.currentItem {
                let at = CMTimeMaximum(.zero, (seeking ?? item.currentTime()) + CMTime(seconds: seek.moved - seen.moved, preferredTimescale: 600))
                reaches = at.isNumeric && item.seekableTimeRanges.contains { $0.timeRangeValue.containsTime(at) }
                if reaches {
                    seekSeen = seek; sought = at
                    go(to: at)
                }
            }
            if reaches || seekAsked != seek.n {
                if !reaches { seekAsked = seek.n }
                DispatchQueue.main.async { [weak self] in   // not from inside the view update
                    if reaches { self?.report() }   // the picture is landing: it counts as running, a stalled one too
                    self?.onSeek?(reaches)
                }
            }
        }
        // Black letterbox/pillarbox bars once a stream is attached; the Picture backdrop shows through until then.
        playerLayer.backgroundColor = l?.url != nil ? UIColor.black.cgColor : nil
        let waiting = paused || held
        if waited, !waiting { systemStopped = nil }   // the viewer's own Play, or the hold's end
        waited = waiting
        if systemStopped != nil { pollOtherAudio() }   // a station card and a load too: the next program needs it
        guard l?.url != nil else { return }
        // Another app's sound has the player (`systemStopped`): not asked to play while it plays on. A held program waits
        // on behind the screen saver or Control Center once it stops (the viewer's own Play, which clears it, plays
        // anywhere); one that isn't held plays on the clock.
        let quiet = systemStopped == nil || (!otherAudio && (!held || UIApplication.shared.applicationState == .active))
        // Never in picture in picture or from the background: the window's own pause, and its close, must hold (a play() as
        // the window goes keeps the sound on with no picture). The window shows one item: it closes when the player empties for the next.
        var canPlay = !inPiP && UIApplication.shared.applicationState != .background && quiet
        #if DEBUG
        if standIn { canPlay = false }
        #endif
        if paused { player.pause() } else if player.timeControlStatus == .paused, canPlay { player.play() }
        if paused || held { seekBegan = nil } else if sought != nil, seekBegan == nil { seekBegan = .now }
        player.preventsDisplaySleepDuringVideoPlayback = !paused   // paused (the sleep timer's stop), the device's own screen saver and sleep take over
        // Held for a call: asked to play above like any program that isn't paused, and refused while the system has the
        // sound. Playing, and half a second on from where it stood, it is back: the model's clock starts again with it.
        // ponytail: seen on the next tick, so the model starts up to a second and a half after the picture did (the
        // program's last frame then waits that long for its break). Hand the model how far it got if that ever shows.
        let at = player.currentTime().seconds
        if !held { heldAt = nil }
        else if heldAt == nil { if at.isFinite { heldAt = at } }
        else if let from = heldAt, at.isFinite, abs(at - from) > 0.5, player.timeControlStatus == .playing {
            heldAt = nil
            DispatchQueue.main.async { [weak self] in self?.onInterruption?(false) }   // not from inside the view update
        }
        // ponytail: no drift correction after a stall; the picture may lag the banner's clock. Add a periodic-time-observer resync if it shows.
    }

    /// Whether another app's sound still has the session (`systemStopped`), read from 1.5 s after it took it. A program
    /// that came on meanwhile (the break before it ran out) is held as the one before it was, so it doesn't fall behind
    /// the clock: only on a reading that says the other sound plays now.
    private func pollOtherAudio() {
        guard let at = systemStopped, Date.now.timeIntervalSince(at) >= 1.5 else { return }
        AppAudio.otherAudio { [weak self] playing in
            guard let self, systemStopped != nil else { return }
            var playing = playing
            #if DEBUG
            if let until = standInMusicUntil { playing = Date.now < until }
            #endif
            if playing { quietSince = nil } else if quietSince == nil { quietSince = .now }
            otherAudio = playing || Date.now.timeIntervalSince(quietSince ?? .now) < 2
            if playing, !waited, key?.isBreak == false, url != nil { onInterruption?(true) }
        }
    }

    /// A seek whose spot the next skip counts on from until the player is there (`seeking`). Not there after 10 s, the
    /// server is not serving that part, or has dropped the stream while it played: AVPlayer would wait on, so it is
    /// a miss after all, and the stream is asked for again. A picture still waiting for data by then has not landed: the
    /// model's clock gets back the time it has run with it, and stands until the picture runs.
    private func go(to at: CMTime) {
        seeking = at; seeks += 1
        let mine = seeks, near = CMTime(value: 300, timescale: 600)   // half a second: a key frame that close will do
        player?.seek(to: at, toleranceBefore: near, toleranceAfter: near) { [weak self] _ in   // weak here too: the player holds this until the seek ends
            DispatchQueue.main.async { [weak self] in if let self, seeks == mine { seeking = nil; landed() } }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, seeks == mine else { return }
            if sought != nil, player?.timeControlStatus == .waitingToPlayAtSpecifiedRate { landed(over: true); report() }
            if seeking != nil { onSeek?(false) }
        }
    }

    /// A skip's seek is over and the picture runs again: the model hears how much further behind its clock the picture
    /// is than before the skip (`AppModel.seekLanded`): as long as it stood still, less what it came back ahead of where
    /// it was sent (a stream the server starts anew begins at a key frame). Asked when the seek ends and when the
    /// player plays, whichever comes last: only a playing player's clock says where the picture really is. `over`: no
    /// picture came of it (too late, or the stream failed), so all the time it stood.
    private func landed(over: Bool = false) {
        guard let player, let to = sought, over || (seeking == nil && player.timeControlStatus == .playing) else { return }
        let stood = seekBegan.map { Date.now.timeIntervalSince($0) } ?? 0
        sought = nil; seekBegan = nil
        onLanded?(over ? stood : stood - (player.currentTime().seconds - to.seconds))
    }

    private func queue(_ item: AVPlayerItem, _ l: Loaded) {
        guard let player else { return }
        player.insert(item, after: nil); items = [item]
        if l.spot { spotItem = item }
        if !l.startsAtOffset, offset > 0 { player.seek(to: CMTime(seconds: offset, preferredTimescale: 600)) }   // `offset`: asked for again after a skip, it has moved since `sync`
    }

    /// Paused or with the banner up: the cues rise clear of the pause bar and the banner and of the dark part of
    /// `BottomScrim` under them, as the web's and Android's do. Two lines end `end` of the way down this view, where it is
    /// about 20% black, and a third still ends above the banner. AVPlayer takes the text's top, in percent of the picture
    /// from the picture's own top, and draws a line a sixteenth of the picture's shorter side high: so the taller the
    /// picture, the higher up. 52 at most, what any picture gets on a TV, and 0 at least: a window with no height gives
    /// minus infinity, which `Int` can't take. Set on whatever item is current, every update,
    /// so a new item gets it too, and a turned device or another window size its own. A cue already on screen keeps its
    /// place until it's drawn again, so while paused the frame is drawn again where it is, up or down (playing, the next
    /// cue goes up or comes back down).
    func lift(to end: CGFloat?) {
        guard let player, let item = player.currentItem else { return }
        let v = playerLayer.videoRect, r = v.isEmpty ? bounds : v   // no picture yet: as if it filled the view
        let top = end.map { r.isEmpty ? 52 : Int(max(0, min(52, 100 * ($0 * bounds.height - r.minY - min(r.width, r.height) / 8) / r.height))) }
        guard item.textStyleRules?.first?.textMarkupAttributes[Self.cueTop] as? Int != top else { return }
        // Never nil: on a plain file (a film, a house spot), AVPlayer crashes taking the rules away. An empty list clears them too.
        item.textStyleRules = top.flatMap { AVTextStyleRule(textMarkupAttributes: [Self.cueTop: $0]) }.map { [$0] } ?? []
        // A tick past where it is (a seek to that very time is skipped); only once the picture is up, so a load's own seek
        // to its offset is never undone. Nor a skip's on its way: that one draws the frame anew where it lands.
        // On the way up, not playing rather than paused: a held player is asked to play and waits, and its cue has to
        // move as well. On the way down only a paused one: a seek into a player that is just starting would hold it up.
        if started, seeking == nil, top != nil ? player.timeControlStatus != .playing : player.timeControlStatus == .paused {
            player.seek(to: item.currentTime() + CMTime(value: 1, timescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        }
    }
    private static let cueTop = kCMTextMarkupAttribute_OrthogonalLinePositionPercentageRelativeToWritingDirection as String

    /// The servers carry a chosen subtitle as an HLS text rendition (Emby marks none DEFAULT, so AVPlayer shows nothing
    /// unless told): pick it by its name (the server's DisplayTitle), else by its language (as forced as the pick first),
    /// else the only one there is (Plex sends one, named "Default"), else none. Plex's own choice under Auto comes the same
    /// way: its one rendition (by itself AVPlayer shows only a forced one). "Off" or a burned-in pick clears whatever
    /// AVPlayer picked on its own; Auto with nothing in the playlist leaves AVPlayer's default alone.
    /// Runs only once the first frame shows: AVPlayer holds the picture for a selected forced rendition, and Emby holds a
    /// new session's first subtitle segment 4–12 s (30–88 s cold); selected after it, the picture starts in under a second.
    private func selectLegible(_ item: AVPlayerItem, _ l: Loaded) {
        guard l.tracks.subtitle != .auto || l.subtitleInPlaylist else { return }
        Task { @MainActor in
            guard let g = try? await item.asset.loadMediaSelectionGroup(for: .legible) else { return }
            let only = g.options.count == 1 ? g.options.first : nil
            guard l.subtitleInPlaylist else { item.select(nil, in: g); return }
            guard let want = l.subtitle else { item.select(only, in: g); return }
            let lang = g.options.filter { o in
                let c = o.locale?.language.languageCode
                return [o.extendedLanguageTag, c?.identifier, c?.identifier(.alpha3)].contains { MediaTrack.sameLanguage($0, want.language) }
            }
            let pick = g.options.first { $0.displayName == want.title }
                ?? lang.first { $0.hasMediaCharacteristic(.containsOnlyForcedSubtitles) == want.isForced } ?? lang.first ?? only
            item.select(pick, in: g)
        }
    }

    /// The program for the system's Now Playing, while the app is in front or picture in picture plays on.
    func showNowPlaying(_ i: NowPlayingInfo?) {
        nowPlaying.show(inPiP || UIApplication.shared.applicationState != .background ? i : nil)
    }

    /// Picture in picture ends here too: a window still up (a sign-out while away) may close with this view unannounced.
    func stop() {
        nowPlaying.drop()
        #if os(tvOS)
        matched?.preferredDisplayCriteria = nil   // the TV's own mode on every way out
        #endif
        observers = []; looperStatus = nil; looperEnd = nil; watchdog?.cancel(); watchdog = nil; pendingLegible = nil; items = []; reported = true; looper?.disableLooping(); looper = nil; player?.pause(); player?.removeAllItems(); player = nil; playerLayer.player = nil; onPiP?(false, false) }
}

#if os(iOS) && !targetEnvironment(macCatalyst)
extension PlayerUIView: @preconcurrency AVPictureInPictureControllerDelegate {
    // Will start, the earliest word: `enteredBackground` must see it when the scene reaches the background (did start lands
    // only about 0.2 s before that).
    func pictureInPictureControllerWillStartPictureInPicture(_: AVPictureInPictureController) {
        inPiP = true; interruptedInPiP = false; nowPlaying.inPiP = true; onPiP?(true, false)
    }
    // Paused: the window's own pause (`sync` left the player alone until now), which to the model is no pause. A call
    // that stopped it in the window for a while counts the same, playing again or not: a live picture is behind the clock.
    func pictureInPictureControllerDidStopPictureInPicture(_: AVPictureInPictureController) {
        inPiP = false; onPiP?(false, player?.timeControlStatus == .paused || interruptedInPiP); interruptedInPiP = false; pipEnded()
    }
    func pictureInPictureController(_: AVPictureInPictureController, failedToStartPictureInPictureWithError _: Error) { inPiP = false; onPiP?(false, false); pipEnded() }
    /// The window closed from the Home screen, or never opened, with the app still away: its Now Playing goes as the app
    /// goes Home (nothing else tells this view; a headset's Play would pause a live program there).
    private func pipEnded() {
        nowPlaying.inPiP = false
        if UIApplication.shared.applicationState == .background { nowPlaying.drop() }
    }
}
#endif

// MARK: - Picture backdrop

/// Hue gradient (the prototype's `wv.bg`) with the item's backdrop on top while the stream loads or is absent.
private struct Picture: View {
    let hue: Double
    let art: URL?
    var body: some View {
        ZStack {
            RadialGradient(stops: [.init(color: .channel(hue: hue, lightness: 0.42, chroma: 0.09), location: 0),
                                   .init(color: .channel(hue: hue, lightness: 0.2, chroma: 0.05), location: 0.55),
                                   .init(color: .channel(hue: hue, lightness: 0.1, chroma: 0.02), location: 1)],
                           center: UnitPoint(x: 0.3, y: 0.25), startRadius: 0, endRadius: 1700)
            AsyncImage(url: art) { $0.resizable().scaledToFill() } placeholder: { Color.clear }
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)   // cropped around its middle
            RadialGradient(stops: [.init(color: .clear, location: 0.45), .init(color: .black.opacity(0.5), location: 1)],
                           center: .center, startRadius: 0, endRadius: 1100)
        }
        .clipped()
    }
}

// MARK: - Static

/// ~0.5 s of noise fading out on channel change (the prototype's rbStatic), re-created per `flips`.
struct StaticFlash: View {
    @State private var opacity = 1.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// One 220×220 grey noise tile (the prototype's feTurbulence tile, grayscale, contrast 1.6), built once.
    fileprivate static let tile: Image = {
        let n = 220, bytes = Data((0..<n * n).map { _ in UInt8.random(in: 13...191) })
        let cg = CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: n,
                         space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                         provider: CGDataProvider(data: bytes as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        return Image(decorative: cg, scale: 1).interpolation(.none)
    }()
    var body: some View {
        Group {
            if reduceMotion { Color.black }   // Reduce Motion: a 0.2 s crossfade instead of the noise (iOS handoff, Motion)
            else { Canvas { g, size in g.fill(Path(CGRect(origin: .zero, size: size)), with: .tiledImage(Self.tile)) } }
        }
        .opacity(opacity)
        .allowsHitTesting(false)
        // ponytail: one linear fade instead of the prototype's 5 stepped grain shifts; add a phaseAnimator if the steps matter.
        .onAppear { withAnimation(.linear(duration: reduceMotion ? 0.2 : 0.5)) { opacity = 0 } }
    }
}

// MARK: - Rewind

/// Start over on the program on screen, as a VCR rewinding its tape: two bands of static rolling up the picture (none
/// with Reduce Motion or on channel 99), and the OSD's ◀◀ REW over a counter running back to 0:00:00 (eased, 1.1 s), then a fade.
private struct RewindEffect: View {
    let rewind: AppModel.Rewind
    /// Not on channel 99: redrawn every frame, they keep several large buffers on top of the scramble's own, and an older
    /// phone that is turned meanwhile could run out of memory.
    let bands: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.windowRect) private var window

    var body: some View {
        TimelineView(.animation) { ctx in
            let t = ctx.date.timeIntervalSince(rewind.started)
            let left = 1 - pow(1 - min(1, t / 1.1), 3)   // ease-out
            let s = Int((rewind.from * (1 - left)).rounded())
            ZStack(alignment: .topTrailing) {
                if bands && !reduceMotion {
                    Canvas { g, size in
                        for k in 0..<2 {   // 90 tall, up the screen every 0.7 s, shaking sideways
                            let y = (size.height + 90) * (1 - (t / 0.7 + Double(k) * 0.55).truncatingRemainder(dividingBy: 1)) - 90
                            let shade = GraphicsContext.Shading.tiledImage(StaticFlash.tile, origin: CGPoint(x: .random(in: 0..<220), y: .random(in: 0..<220)))
                            g.fill(Path(CGRect(x: .random(in: -60...0), y: y, width: size.width + 60, height: 90)), with: shade)
                        }
                    }
                    .opacity(0.85).at(window)
                }
                VStack(alignment: .trailing, spacing: 6) {
                    HStack(spacing: 16) { Image(systemName: "backward.fill"); Text("REW") }
                    Text(String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60))
                }
                .font(.system(size: 56, weight: .bold, design: .monospaced)).foregroundStyle(.white)
                .shadow(color: .black.opacity(0.7), radius: 0, x: 3, y: 3)
                .padding(.trailing, 96).padding(.top, 72)
            }
            .frame(width: 1920, height: 1080, alignment: .topTrailing)
            .opacity(max(0, min(1, (AppModel.rewindLength - t) / 0.25)))
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Banner

/// Port of vWatch: every string/color the banner shows.
@MainActor private struct BannerData {
    let number: Int, name: String, tag: String, title: String, sub: String
    /// The progress bar's labels (WatchInfo.bar): the time into the program and when it ends.
    let elapsed: String, ends: String, timeRange: String, progress: CGFloat
    let status: String, statusColor: Color
    /// Midnight Movie's status badge (LIVE / BREAK / START OVER / PAUSED) and its color.
    let badge: String, badgeBg: Color
    let nextTime: String, nextTitle: String
    let actions: [String], focus: Int, skipCue: Int
    /// OK would bring up the buttons, so the status ends " · Press ⓢ for options": not over the spot (OK skips it), nor
    /// in a break with a next program (OK is the card's "Watch <next> now"), as `pressWatch` decides.
    let options: Bool
    /// The progress bar has the remote's focus (no button does then).
    let bar: Bool
    /// The open Audio or Subtitles list: the button it's over, its rows, the one on and the one focused.
    struct Menu { let anchor: Int, rows: [String], on: Int, focus: Int }
    let menu: Menu?
    /// The lineup strip: this slot plus the next three, "9:30 PM" then "10:00" until the meridiem changes.
    let tonight: [(time: String, title: String, isNow: Bool)]

    init(info: WatchInfo, model: AppModel, t: Theme, now: Date, trailerOn: Bool) {
        let ch = info.channel, s = info.slot, item = s.item, pos = info.position, paused = model.playback?.paused == true
        let behind = !info.live && now >= s.start && now < s.end ? now.timeIntervalSince(s.start) - pos : 0
        number = ch.number; name = ch.name; tag = ch.tag; title = item.displayTitle; sub = Self.sub(item)
        let b = info.bar(at: now)
        elapsed = b.elapsed; ends = b.ends; timeRange = Clock.range(s.start, s.end); progress = b.progress
        badge = paused ? "PAUSED" : info.live ? (info.isBreak ? "BREAK" : "LIVE") : "START OVER"
        badgeBg = paused ? t.dim : info.live ? (info.isBreak ? t.breakBadge : t.accent) : t.startOverBadge
        status = (paused ? "Paused"   // the time into the program is the bar's own label
            : info.live ? (info.isBreak ? "\(trailerOn ? "Trailers" : "Station break") · back at \(Clock.time(s.end))" : "Live")
            : behind >= 60 ? "\(Int((behind / 60).rounded())) min behind live" : behind >= 3 ? "\(Int(behind.rounded())) s behind live" : "From the beginning")
            + (model.sleepText(at: now).map { " · " + $0 } ?? "")
        statusColor = !paused && info.live && !info.isBreak ? t.accent : t.mute
        let next = info.next
        nextTitle = next?.item.displayTitle ?? "More after this"
        nextTime = next.map { "\(Clock.time($0.start)) \(Clock.ap($0.start))" } ?? ""
        actions = model.watchActions().map(\.label); focus = model.bannerFocus; skipCue = model.skipCue
        options = model.bannerFocus < 0 && SpotOnAir.shared.started == nil && !(info.isBreak && next != nil)
        bar = model.barFocused && model.bannerFocus >= 0
        menu = model.trackMenu.flatMap { m in
            let c = model.trackChoices(m.kind)
            return c.isEmpty ? nil : Menu(anchor: model.bannerFocus, rows: c.map(\.label), on: c.firstIndex(where: \.on) ?? -1, focus: min(m.focus, c.count - 1))
        }
        var strip: [(time: String, title: String, isNow: Bool)] = [], prevAP = ""
        for x in [s] + model.slots(ch, from: s.start, to: s.start + 4 * 3600).filter({ $0.start >= s.end }).prefix(3) {
            let ap = Clock.ap(x.start)
            strip.append((Clock.time(x.start) + (ap == prevAP ? "" : " " + ap), x.item.displayTitle, x.start == s.start))
            prevAP = ap
        }
        tonight = strip
    }

    /// "1987 · PG" for a film, "“Pilot” · S1 E1" for an episode.
    static func sub(_ item: MediaItem) -> String {
        item.kind == .movie ? [item.year.map(String.init), item.contentRating].compactMap { $0 }.joined(separator: " · ")
                            : (["“\(item.title)”", item.seasonEpisode.isEmpty ? nil : item.seasonEpisode].compactMap { $0 }).joined(separator: " · ")
    }
}

/// The height of the banner's row of buttons: the design's 52, or on a phone held sideways a finger's 44 points.
private func buttonRow(_ phonePoint: CGFloat) -> CGFloat { max(52, 44 * phonePoint) }

/// On a phone, the button whose track list is open: `Banner.buttons` puts the list over it.
private struct ListAnchor: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}

private struct Banner: View {
    let d: BannerData
    @Environment(\.theme) private var t
    @Environment(\.phonePoint) private var pt
    @Environment(AppModel.self) private var model

    /// " · Press ⓢ for options" while OK would bring up the buttons (`BannerData.options`); the remote glyph is tvOS only.
    private var optionsHint: Text {
        guard d.options else { return Text("") }
        return Platform.isTV ? Text(" · Press ") + Text(Image(systemName: "button.programmable")) + Text(" for options")
                             : Text(" · \(Platform.verb) for options")
    }

    /// The remote's way to run a banner button: focus it, then Select (not the number box's OK). An open track list only
    /// goes away, as with a tap beside it: Select would pick the row a finger had scrolled to.
    private func run(_ i: Int) {
        model.closeEntry()
        if model.trackMenu != nil { model.trackMenu = nil; model.bannerLater(); return }
        model.bannerFocus = i; model.barFocused = false; model.press(.select)
    }

    /// The row of buttons, with the open track list over its button. On a phone it is as tall as a finger, so it seldom
    /// fits: it slides sideways then, and keeps the focused button in view. The list is the row's there, not its button's:
    /// what slides is cut off at the row's edges, and a list near the right one stays inside it.
    private func buttons<B: View>(spacing: CGFloat, @ViewBuilder _ button: @escaping (Int, String) -> B) -> some View {
        let row = HStack(spacing: spacing) {
            ForEach(Array(d.actions.enumerated()), id: \.offset) { i, label in
                let open = d.menu?.anchor == i
                button(i, label)
                    .overlay(alignment: .topLeading) { if open, pt == 0, let m = d.menu { TrackList(menu: m) } }
                    .anchorPreference(key: ListAnchor.self, value: .bounds) { open && pt > 0 ? $0 : nil }
            }
        }
        return Group {
            if pt > 0 {
                ScrollViewReader { scroll in
                    ScrollView(.horizontal, showsIndicators: false) {
                        // A finger sliding the row holds the banner up, as a press does, and is no swipe for the player.
                        row.onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .global).minX }) { _ in
                            RemoteCaptureUIView.slid = true; model.bannerLater()
                        }
                    }
                    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                    .onChange(of: d.actions + ["\(d.focus)"], initial: true) { withAnimation(.easeOut(duration: 0.15)) { scroll.scrollTo(d.focus) } }
                }
            } else { row }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlayPreferenceValue(ListAnchor.self) { button in
            GeometryReader { g in
                if let button, let m = d.menu {
                    TrackList(menu: m).offset(x: max(0, min(g[button].minX, g.size.width - TrackList.width(pt))), y: g[button].minY)
                }
            }
        }
    }
    var body: some View {
        Group { if t.id == .midnight { midnight } else { late } }
            // A tap on the banner is not a tap on the picture (Play/Pause). It puts an open track list away, as a tap
            // beside the list does. While the banner shows only the program it is the remote's Select: the buttons, as
            // its hint says (in a break, the card's "Watch <next> now"), never the spot's skip. Between the buttons it
            // does nothing.
            .plainTap {
                if model.trackMenu != nil { model.trackMenu = nil; model.bannerLater() }
                else if d.focus < 0, SpotOnAir.shared.started == nil { model.closeEntry(); model.press(.select) }
            }
    }

    /// No panel: the rows sit on the picture over `BottomScrim`, with a shadow of their own, in four lines (the channel,
    /// the title with its year or episode, the progress, then the strip or the buttons).
    private var late: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    Text("\(d.number)").font(t.body(22, weight: .bold)).foregroundStyle(t.accentInk).padding(.vertical, 2).padding(.horizontal, 12).background(t.accent, in: Capsule())
                    Text(d.name).font(t.body(24, weight: .semibold)).foregroundStyle(t.ink)
                    Text("· \(d.tag)").font(t.body(24)).foregroundStyle(t.mute)
                    Spacer(minLength: 40)
                    // What's next, while the strip doesn't say it: the buttons have its row, or nothing follows tonight.
                    if d.focus >= 0 || d.tonight.count < 2 {
                        Text("Up next · \(d.nextTime)".uppercased()).font(t.body(20, weight: .semibold)).tracking(em: 0.14, size: 20).foregroundStyle(t.dim)
                        Text(d.nextTitle).font(t.body(24, weight: .semibold)).foregroundStyle(t.ink)
                    }
                }
                .lineLimit(1)
                HStack(alignment: .firstTextBaseline, spacing: 20) {
                    Text(d.title).font(t.heading(56, weight: .bold)).tracking(em: -0.025, size: 56).foregroundStyle(t.ink)
                    Text(d.sub).font(t.body(28)).foregroundStyle(t.mute)
                }
                .lineLimit(1).padding(.top, 4)
                HStack(spacing: 20) {
                    Text(d.elapsed).monospacedDigit()
                    Bar(progress: d.progress, height: 6, radius: 3, track: .white.opacity(0.3), fill: t.accent, cue: d.skipCue, focused: d.bar)
                    Text(d.ends)
                    (Text(d.status).foregroundStyle(d.statusColor) + optionsHint.font(t.body(22)).foregroundStyle(t.dim))
                        .frame(minWidth: 300, alignment: .trailing)
                }
                .font(t.body(24, weight: .semibold)).foregroundStyle(t.ink).padding(.top, 14)
            }
            .shadow(color: .black.opacity(0.6), radius: 8, y: 2)
            HStack(spacing: 14) {
                if d.focus >= 0 {
                    buttons(spacing: max(14, 8 * pt)) { i, label in
                        let f = i == d.focus && !d.bar
                        Text(label).font(t.body(max(24, 16 * pt), weight: .semibold)).foregroundStyle(f ? t.focusInk : t.ink)
                            .padding(.vertical, 10).padding(.horizontal, max(24, 16 * pt)).frame(minHeight: pt > 0 ? 44 * pt : nil).background(f ? t.focusBg : t.panel2, in: Capsule())
                            .onTouch { run(i) }
                            .scaleEffect(f && pt == 0 ? 1.05 : 1).animation(.easeOut(duration: 0.15), value: f)   // a phone's row would cut it off
                    }
                } else {
                    // The first of `StripTry.all` that fits (ViewThatFits measures ideal widths, and a cut title's is
                    // 48, a letter or two). So a full row is cut from its end, never ends on a sliver of a title or a
                    // time alone, and names the next program while it can.
                    ViewThatFits(in: .horizontal) {
                        ForEach(StripTry.all(d.tonight.count), id: \.self) { s in
                            HStack(spacing: 14) {
                                Text("Tonight on \(d.name)".uppercased()).font(t.body(20, weight: .semibold)).tracking(em: 0.14, size: 20).foregroundStyle(t.dim).fixedSize()
                                ForEach(0..<s.shown, id: \.self) { i in
                                    let x = d.tonight[i]
                                    HStack(spacing: 10) {
                                        if x.isNow { Circle().fill(t.accent).frame(width: 8, height: 8) }
                                        Text(x.time).font(t.body(22, weight: .semibold)).foregroundStyle(t.accent).fixedSize()
                                        Text(x.title).font(t.body(24)).foregroundStyle(t.ink).lineLimit(1).truncationMode(.tail)
                                            .frame(minWidth: i > s.whole ? 48 : nil, idealWidth: i >= s.whole ? 48 : nil, alignment: .leading)
                                    }
                                    .padding(.vertical, 8).padding(.horizontal, x.isNow ? 18 : 0)
                                    .background(x.isNow ? t.panel2 : .clear, in: Capsule())
                                    .layoutPriority(Double(s.shown - i))   // ahead of the entries after it, so the cut falls on the last ones
                                }
                            }
                        }
                    }
                }
            }
            // Full width for both of SwiftUI's layout passes (the second got only the width the first reported, and cut titles).
            .frame(maxWidth: .infinity, minHeight: buttonRow(pt), alignment: .leading).padding(.top, 18)
        }
        .padding(.horizontal, 8).padding(.bottom, 4)   // 80 from the sides and 60 from the bottom (the pause bar's rows sit on the title and progress rows)
        .background { Color.clear.contentShape(Rectangle()) }   // a tap between the rows is still the banner's (`plainTap`)
    }

    /// The prototype's bCable block: a channel-number block beside a bevelled info box, everything square and in caps.
    /// Drawn at about three quarters of the prototype's size.
    private var midnight: some View {
        HStack(alignment: .top, spacing: 6) {
            VStack(spacing: 6) {
                Text("\(d.number)").font(t.heading(92)).frame(height: 92 * 0.9)   // CSS line-height: .9
                Text(t.heading(d.name)).font(t.heading(22)).tracking(em: 0.06, size: 22).multilineTextAlignment(.center).lineLimit(2)
                    .padding(.vertical, t.lineHeightTrim(22))
            }
            .foregroundStyle(t.accentInk)
            .padding(.vertical, 14).padding(.horizontal, 12).frame(maxWidth: .infinity, maxHeight: .infinity)
            .bevelled(t.accent, light: t.numberBevelLight, dark: t.numberBevelDark).frame(width: 200)
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 28) {
                    Text(t.heading(d.title)).font(t.heading(52)).lineLimit(1).frame(height: 52).frame(maxWidth: .infinity, alignment: .leading)
                    Text(d.timeRange).font(t.body(26, weight: .bold)).foregroundStyle(t.accent).fixedSize()
                }
                HStack(spacing: 18) {
                    Text(d.sub).foregroundStyle(t.mute)
                    Text(d.badge).font(t.heading(20)).tracking(em: 0.1, size: 20).foregroundStyle(t.accentInk)
                        .padding(.top, 2).padding(.bottom, 1).padding(.horizontal, 10).background(d.badgeBg)
                    (Text(d.status) + optionsHint.font(t.body(22, weight: .semibold))).foregroundStyle(t.dim)
                }
                .font(t.body(24, weight: .semibold))
                HStack(spacing: 20) {
                    Text(d.elapsed).monospacedDigit()
                    Bar(progress: d.progress, height: 10, radius: 0, track: t.panel2, fill: t.accent, cue: d.skipCue, focused: d.bar)
                    Text(d.ends.uppercased())
                }
                .font(t.body(22, weight: .bold)).foregroundStyle(t.ink)
                HStack(spacing: 20) {
                    if d.focus >= 0 {
                        // The chips take the whole row: five of them at this size leave no room for the Next line.
                        buttons(spacing: max(8, 8 * pt)) { i, label in
                            let f = i == d.focus && !d.bar, size = max(22, 17 * pt)
                            Text(label.uppercased()).font(t.heading(size)).tracking(em: 0.04, size: size).foregroundStyle(f ? t.focusInk : t.ink).lineLimit(1)
                                .padding(.vertical, 6).padding(.horizontal, max(14, 14 * pt)).frame(minHeight: pt > 0 ? 44 * pt : nil).background(f ? t.focusBg : t.panel2)
                                .onTouch { run(i) }
                        }
                    } else if d.tonight.isEmpty {
                        // The prototype's Next line; the "Tonight on" strip says the same and more, so it takes the row when it has entries.
                        (Text("Next\(d.nextTime.isEmpty ? "" : " " + d.nextTime): ".uppercased()) + Text(d.nextTitle.uppercased()).foregroundStyle(t.ink))
                            .font(t.heading(24, weight: .bold)).tracking(em: 0.04, size: 24).foregroundStyle(t.dim).lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        ViewThatFits(in: .horizontal) {   // as in Late Show
                            ForEach(StripTry.all(d.tonight.count), id: \.self) { s in
                                HStack(spacing: 24) {
                                    Text("Tonight on \(d.name)".uppercased()).foregroundStyle(t.dim).fixedSize()
                                    ForEach(0..<s.shown, id: \.self) { i in
                                        let x = d.tonight[i]
                                        HStack(spacing: 10) {
                                            Text(x.time).foregroundStyle(t.accent).fixedSize()
                                            Text(x.title.uppercased()).foregroundStyle(t.ink).lineLimit(1)
                                                .frame(minWidth: i > s.whole ? 40 : nil, idealWidth: i >= s.whole ? 40 : nil, alignment: .leading)
                                        }
                                        .padding(.vertical, 5).padding(.horizontal, x.isNow ? 12 : 0).background(x.isNow ? t.panel2 : .clear)
                                        .layoutPriority(Double(s.shown - i))
                                    }
                                }
                            }
                        }
                        .font(t.body(22, weight: .semibold)).tracking(em: 0.04, size: 22)
                        .frame(maxWidth: .infinity, alignment: .leading)   // full width for both layout passes, as in Late Show
                    }
                }
                .frame(minHeight: max(44, 44 * pt))
            }
            .padding(.vertical, 16).padding(.horizontal, 28)
            .bevelled(t.bg, light: t.bevelLight, dark: t.bevelDark)
        }
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(t.ink)
    }
}

/// A "Tonight on" strip to try: its first `shown` entries, the first `whole` of them whole and the rest cut to what is
/// left, with room for a letter or two of each title.
private struct StripTry: Hashable {
    let shown, whole: Int
    /// Best first: all the entries, then one fewer, down to none, each with its last entry whole and then cut. Before the
    /// program on now alone come the first two both cut, so the next program is named while it can be.
    static func all(_ n: Int) -> [StripTry] {
        stride(from: n, to: 0, by: -1).flatMap { k in
            [StripTry(shown: k, whole: k), StripTry(shown: k, whole: k - 1)] + (k == 2 ? [StripTry(shown: 2, whole: 0)] : [])
        } + [StripTry(shown: 0, whole: 0)]
    }
}

/// The banner's Audio or Subtitles list: a check by the choice that's on, the remote's focus, seven rows at most, or five
/// of a finger's height on a phone (the list slides to keep the focus on the middle row, with a scroll bar when rows are
/// out of view). It sits with its bottom 16 above its button's top. A tap plays a row, as the remote's Select does.
private struct TrackList: View {
    let menu: BannerData.Menu
    @Environment(\.theme) private var t
    @Environment(\.phonePoint) private var pt
    @Environment(AppModel.self) private var model
    /// With the 10 around the rows.
    static func width(_ phonePoint: CGFloat) -> CGFloat { max(560, 300 * phonePoint) + 20 }

    var body: some View {
        // An odd count, so the middle row is whole and so are the rows around it.
        let rowH = max(64, 44 * pt), shown = pt > 0 ? 5 : 7, width = Self.width(pt) - 20
        let n = menu.rows.count, h = CGFloat(min(n, shown)) * rowH, travel = CGFloat(n) * rowH - h
        let ty = max(0, min(travel, CGFloat(menu.focus) * rowH - (h - rowH) / 2))
        let thumb = h * h / (CGFloat(n) * rowH)
        VStack(spacing: 0) {
            ForEach(Array(menu.rows.enumerated()), id: \.offset) { i, label in
                let f = i == menu.focus
                HStack(spacing: 14) {
                    Image(systemName: "checkmark").font(.system(size: max(22, 13 * pt), weight: .bold)).opacity(i == menu.on ? 1 : 0)
                    Text(label).font(t.body(max(28, 16 * pt), weight: .semibold)).lineLimit(1)
                }
                .foregroundStyle(f ? t.focusInk : t.ink)
                .padding(.horizontal, 22).frame(maxWidth: .infinity, minHeight: rowH, maxHeight: rowH, alignment: .leading)
                .background(f ? t.focusBg : .clear, in: RoundedRectangle(cornerRadius: t.radius == 0 ? 0 : 14))
                .onTouch { model.trackMenu?.focus = i; model.press(.select) }
            }
        }
        .frame(width: width, height: CGFloat(n) * rowH, alignment: .top)
        .offset(y: -ty)
        .frame(width: width, height: h, alignment: .top).clipped().contentShape(Rectangle())   // rows out of view take no taps
        .padding(10)
        .overlay(alignment: .topTrailing) {   // the scroll bar, in the right padding
            if travel > 0 {
                Capsule().fill(t.mute).frame(width: 4, height: thumb).offset(x: -3, y: 10 + (h - thumb) * ty / travel)
            }
        }
        .animation(.easeInOut(duration: 0.22), value: ty)
        .background(t.panel, in: RoundedRectangle(cornerRadius: t.radius == 0 ? 0 : 24))
        .shadow(color: .black.opacity(0.5), radius: 30, y: 16)
        .offset(y: -(h + 20 + 16))   // `Banner.buttons` puts this top on the button's top: lift it clear, with a 16 gap
    }
}

/// The fade up from the bottom of the window under the Late Show banner and the pause bar: one view for both, so the
/// banner going away over a pause doesn't darken it twice. 460 of the stage, more with a phone's taller buttons; what the
/// window has below the stage is as dark as its end.
private struct BottomScrim: View {
    @Environment(\.windowRect) private var window
    @Environment(\.phonePoint) private var pt
    var body: some View {
        let top = 672 - buttonRow(pt), h = window.maxY - top
        LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black.opacity(0.55), location: 0.4),
                               .init(color: .black.opacity(0.8), location: 1)], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 460 / h))
            .at(window.minX, top, w: window.width, h: h)
            .allowsHitTesting(false)
    }
}

/// Paused with the banner down: the program and the banner's progress bar, over `BottomScrim`. Its two rows are where
/// the Late Show banner's title and progress rows are (60 from the bottom, plus the strip's row and the 18 above it), so
/// the banner going away leaves the title in place; the bar runs on where the banner's status was.
private struct PauseBar: View {
    let info: WatchInfo, now: Date
    @Environment(\.theme) private var t
    @Environment(\.phonePoint) private var pt
    @Environment(AppModel.self) private var model
    var body: some View {
        let b = info.bar(at: now), item = info.slot.item, mm = t.id == .midnight
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 20) {
                Text(t.heading(item.displayTitle)).font(t.heading(56, weight: .bold)).tracking(em: mm ? 0 : -0.025, size: 56)   // as the Late banner's
                Text(BannerData.sub(item)).font(t.body(28)).foregroundStyle(.white.opacity(0.78))
            }
            .lineLimit(1)
            HStack(spacing: 20) {
                Text(b.elapsed).monospacedDigit()
                Bar(progress: b.progress, height: mm ? 10 : 6, radius: mm ? 0 : 3, track: .white.opacity(0.3), fill: t.accent)
                Text(t.heading(b.ends))
            }
            .font(t.body(24, weight: .semibold))
        }
        .foregroundStyle(.white).shadow(color: .black.opacity(0.6), radius: 8, y: 2)
        .padding(.horizontal, 80).padding(.top, 160).padding(.bottom, 60 + buttonRow(pt) + 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        // A tap on the bar is not a tap on the picture (Play): it brings the banner's buttons and Back, the pause
        // held. In a paused break and on the stand-by card the bar takes no taps: the card's pills and the spot's Skip
        // chip under it keep theirs, and a tap anywhere else is the picture's.
        .backgroundTap { model.closeEntry(); model.press(.select) }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .allowsHitTesting(!info.isBreak && model.standBy == nil)
    }
}

/// The progress bar, with a ⏪ / ⏩ tag over the playhead while `cue` is −1 / +1 (a skip back or ahead), and a 24-pt
/// knob on the playhead while it has the remote's focus.
private struct Bar: View {
    let progress: CGFloat, height: CGFloat, radius: CGFloat, track: Color, fill: Color
    var cue = 0, focused = false
    @Environment(\.theme) private var t
    var body: some View {
        GeometryReader { g in
            RoundedRectangle(cornerRadius: radius).fill(fill).frame(width: g.size.width * progress)
            if focused {
                RoundedRectangle(cornerRadius: radius > 0 ? 12 : 0).fill(t.ink).frame(width: 24, height: 24)
                    .shadow(color: .black.opacity(0.5), radius: 6, y: 2)
                    .position(x: g.size.width * progress, y: height / 2)
            }
            if cue != 0 {
                Image(systemName: cue < 0 ? "backward.fill" : "forward.fill").font(.system(size: 22, weight: .bold)).foregroundStyle(t.accentInk)
                    .frame(width: 60, height: 36).background(fill, in: RoundedRectangle(cornerRadius: radius > 0 ? 18 : 0))
                    .position(x: min(max(g.size.width * progress, 30), g.size.width - 30), y: -24)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: cue)
        .frame(height: height).background(track, in: RoundedRectangle(cornerRadius: radius))
    }
}

/// Midnight Movie's one-off colors (the prototype's bCable block); Late Show never reads them.
private extension Theme {
    var breakBadge: Color { Color(hex: "#ffa94d") }
    var startOverBadge: Color { Color(hex: "#7fd39a") }
    var bevelLight: Color { Color(hex: "#6e3434") }
    var bevelDark: Color { Color(hex: "#050303") }
    var numberBevelLight: Color { Color(hex: "#ff9a8f") }
    var numberBevelDark: Color { Color(hex: "#a8231a") }
}

private extension View {
    /// CSS `border: 6px solid` with mitred light top/left and dark bottom/right edges around a solid fill. Drawn behind the
    /// content, as CSS borders are, so a banner track list rising over the edge stays on top.
    func bevelled(_ fill: Color, light: Color, dark: Color) -> some View {
        padding(6).background {   // back to front: the fill, then the edges
            fill
            GeometryReader { g in
                let w = g.size.width, h = g.size.height, b: CGFloat = 6
                Path { p in p.addLines([.zero, CGPoint(x: w, y: 0), CGPoint(x: w - b, y: b), CGPoint(x: b, y: b), CGPoint(x: b, y: h - b), CGPoint(x: 0, y: h)]); p.closeSubpath() }.fill(light)
                Path { p in p.addLines([CGPoint(x: w, y: h), CGPoint(x: 0, y: h), CGPoint(x: b, y: h - b), CGPoint(x: w - b, y: h - b), CGPoint(x: w - b, y: b), CGPoint(x: w, y: 0)]); p.closeSubpath() }.fill(dark)
            }
        }
    }
}

private extension MediaItem {
    /// "Gremlins (1984)", or the title alone when the year is unknown.
    var titleYear: String { year.map { "\(title) (\($0))" } ?? title }
}

/// Caps the width offered to one view: it wraps at `width` but stays as narrow as its text (`.frame(maxWidth:)` grows to the cap).
private struct MaxWidth: Layout {
    let width: CGFloat
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(ProposedViewSize(width: min(proposal.width ?? width, width), height: proposal.height)) ?? .zero
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
