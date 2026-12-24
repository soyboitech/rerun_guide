import AVFoundation
import Combine
import MediaPlayer
import UIKit

/// What the system's Now Playing shows for the program on the player (`NowPlaying`).
struct NowPlayingInfo: Equatable {
    var title: String, channel: String, art: URL?
    /// Live, or a break: no place or length to show.
    var live: Bool
    /// `paused`: the place stands, paused or waiting for the picture (`WatchInfo.stands`), or the stand-by card is up,
    /// where Play tries again.
    var position: TimeInterval, runtime: TimeInterval, paused: Bool
}

/// The commands that reach the player from outside the app's own remote handling (`AppModel.remote`).
enum MediaCommand: Equatable { case play, pause, toggle, skip(TimeInterval), channel(Int) }

/// Now Playing for the program player: the program, its channel and art on the lock screen, in Control Center and the
/// Mac's menu bar, and the commands those, headphones, a TV's own remote (HDMI-CEC, a learned infrared one) and the
/// Mac's media keys send. Owned by the player view, for its player alone (the guide's preview is in no session).
/// iPhone, iPad and Apple TV publish through a session of their own; the Mac has none (the SDK leaves it out there), so
/// it uses the default centers, and every way out takes its handlers and info off them again (`drop`).
@MainActor final class NowPlaying {
    var onCommand: (MediaCommand) -> Void = { _ in }
    /// From picture in picture's will start to its did stop. Only Play and Pause act there, on the player itself as the
    /// window's own buttons do: a skip or a channel change would leave the window on the old picture (`load` gives up in
    /// it), so the rest are off, and the lock screen shows no buttons that do nothing.
    var inPiP = false { didSet { for t in targets where !t.inPiP { t.command.isEnabled = !inPiP } } }
    private let player: AVPlayer
    private var session: MPNowPlayingSession?
    private var center: MPNowPlayingInfoCenter?
    private var targets: [(command: MPRemoteCommand, target: Any, inPiP: Bool)] = []
    /// What was set last, and when: the system runs the place on from the rate, so it is set again only for a change.
    private var shown: NowPlayingInfo?, shownAt = Date.distantPast
    private var art: (url: URL, artwork: MPMediaItemArtwork)?, artLoading: (url: URL, task: Task<Void, Never>)?
    private var rate: AnyCancellable?

    init(player: AVPlayer) { self.player = player }

    /// The program on the player, or nil: nothing to show, and no command taken. In picture in picture the player rules
    /// what is shown (`followPlayer`): the views that say it here may not update behind the Home screen.
    func show(_ i: NowPlayingInfo?) {
        guard let i else { return drop() }
        if center == nil { start() }
        if !inPiP || shown == nil { put(i) }
    }

    private func put(_ i: NowPlayingInfo) {
        if let s = shown, Self.same(s, at: shownAt, as: i) { return }
        shown = i; shownAt = .now
        var d: [String: Any] = [MPMediaItemPropertyTitle: i.title, MPMediaItemPropertyArtist: i.channel,
                                MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
                                MPNowPlayingInfoPropertyIsLiveStream: i.live,
                                MPNowPlayingInfoPropertyPlaybackRate: i.paused ? 0.0 : 1.0]
        if !i.live { d[MPMediaItemPropertyPlaybackDuration] = i.runtime; d[MPNowPlayingInfoPropertyElapsedPlaybackTime] = max(0, i.position) }
        // The poster once it is in, and another program's on its way is called off. In picture in picture the one up stays:
        // nothing is asked for from the window (a plain-http link is gone there, `pipChanged`).
        if let a = art, a.url == i.art { d[MPMediaItemPropertyArtwork] = a.artwork; loadArt(nil) }
        else if inPiP { d[MPMediaItemPropertyArtwork] = center?.nowPlayingInfo?[MPMediaItemPropertyArtwork] }
        else { loadArt(i.art) }
        center?.nowPlayingInfo = d
        #if targetEnvironment(macCatalyst)
        center?.playbackState = i.paused ? .paused : .playing
        #endif
    }

    /// The same as what is up, its place where the rate has taken it (a second and a half off is a skip).
    private static func same(_ s: NowPlayingInfo, at t: Date, as i: NowPlayingInfo) -> Bool {
        var a = s, b = i
        a.position = 0; b.position = 0
        return a == b && (i.live || abs(s.position + (s.paused ? 0 : Date.now.timeIntervalSince(t)) - i.position) < 1.5)
    }

    /// Behind the Home screen (unless picture in picture plays on), and with the player gone: nothing for the system to
    /// show, and no command to wake the app with (its audio background mode would let a headset's Play do that).
    func drop() {
        for t in targets { t.command.removeTarget(t.target) }
        targets = []; rate = nil
        #if targetEnvironment(macCatalyst)
        center?.playbackState = .stopped
        #endif
        center?.nowPlayingInfo = nil; center = nil; session = nil; shown = nil
        artLoading?.task.cancel(); artLoading = nil
    }

    private func start() {
        let commands: MPRemoteCommandCenter
        #if targetEnvironment(macCatalyst)
        center = .default(); commands = .shared()
        #else
        let s = MPNowPlayingSession(players: [player])
        s.automaticallyPublishesNowPlayingInfo = false   // the stream's own clock isn't the program's: set by hand (`show`)
        session = s; center = s.nowPlayingInfoCenter; commands = s.remoteCommandCenter
        s.becomeActiveIfPossible()
        #endif
        add(commands.playCommand, inPiP: true) { _ in .play }
        add(commands.pauseCommand, inPiP: true) { _ in .pause }
        add(commands.togglePlayPauseCommand, inPiP: true) { _ in .toggle }
        commands.skipForwardCommand.preferredIntervals = [10]; commands.skipBackwardCommand.preferredIntervals = [10]
        add(commands.skipForwardCommand) { _ in .skip(10) }
        add(commands.skipBackwardCommand) { _ in .skip(-10) }
        // A held key: one skip as it goes down.
        add(commands.seekForwardCommand) { ($0 as? MPSeekCommandEvent)?.type == .beginSeeking ? .skip(10) : nil }
        add(commands.seekBackwardCommand) { ($0 as? MPSeekCommandEvent)?.type == .beginSeeking ? .skip(-10) : nil }
        #if os(tvOS)
        // A TV remote's FF and RW are said to come as a change of rate, which only ever carries a rate listed here (the
        // SDK's MPChangePlaybackRateCommandEvent): one each way, and its sign is the skip's direction.
        commands.changePlaybackRateCommand.supportedPlaybackRates = [-2, 2]
        add(commands.changePlaybackRateCommand) { (($0 as? MPChangePlaybackRateCommandEvent)?.playbackRate ?? 1) < 0 ? .skip(-10) : .skip(10) }
        #endif
        add(commands.nextTrackCommand) { _ in .channel(1) }
        add(commands.previousTrackCommand) { _ in .channel(-1) }
        commands.changePlaybackPositionCommand.isEnabled = false   // no scrubbing: a program behind the clock skips 10 s at a time
        // In the window its own Play/Pause rules the player (`sync` stays out): the rate shown follows the player there.
        rate = player.publisher(for: \.rate).receive(on: DispatchQueue.main).sink { [weak self] r in self?.followPlayer(r) }
    }

    /// The handlers run off the main thread, with nothing that says so: `@Sendable` keeps them from being taken for the
    /// main actor's (a trap), and they hop to it. A command maps to nil when it asks for nothing (a held key's release).
    private func add(_ c: MPRemoteCommand, inPiP keep: Bool = false, _ map: @escaping @Sendable (MPRemoteCommandEvent) -> MediaCommand?) {
        c.isEnabled = keep || !inPiP
        let t = c.addTarget { @Sendable [weak self] e in
            if let m = map(e) { Task { @MainActor in self?.handle(m) } }
            return .success
        }
        targets.append((c, t, keep))
    }

    private func handle(_ c: MediaCommand) {
        #if DEBUG
        NSLog("NowPlaying: %@%@", "\(c)", inPiP ? " (picture in picture)" : "")
        #endif
        guard inPiP else { return onCommand(c) }
        switch c {
        case .play: player.play()
        case .pause: player.pause()
        case .toggle: if player.rate == 0 { player.play() } else { player.pause() }
        default: break
        }
    }

    /// In picture in picture the player is the truth: its pause or play moves what is shown.
    private func followPlayer(_ r: Float) {
        guard inPiP, var s = shown, !s.live, s.paused != (r == 0) else { return }
        s.position += s.paused ? 0 : Date.now.timeIntervalSince(shownAt)
        s.paused = r == 0
        put(s)
    }

    private func loadArt(_ url: URL?) {
        guard artLoading?.url != url else { return }
        artLoading?.task.cancel(); artLoading = nil
        guard let url else { return }
        artLoading = (url, Task { [weak self] in
            let image = (try? await URLSession.shared.data(from: url)).flatMap { UIImage(data: $0.0) }
            guard !Task.isCancelled, let self else { return }
            artLoading = nil   // one that failed is asked for again at the next change (a pause, a play, a skip)
            guard let image else { return }
            art = (url, MPMediaItemArtwork(boundsSize: image.size) { @Sendable _ in image })
            // Set again whole, with the place the rate has taken it to: the system runs the place on from each write.
            if var s = shown, s.art == url { s.position += s.paused ? 0 : Date.now.timeIntervalSince(shownAt); shown = nil; put(s) }
        })
    }
}
