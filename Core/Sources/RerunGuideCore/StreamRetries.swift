import Foundation

/// A program whose stream is lost (it ended long before the program does, failed once it had started, or stands still)
/// is loaded again at the clock's position. How long a stand is one, and how often: `limit` times, and as often again
/// once it has played well for a while, so a file that really is shorter than its listed runtime is not loaded forever.
/// Also what a stream that fails gets next (`failed`), and how long the stand-by card waits to try by itself (`cardWait`).
public struct StreamRetries: Equatable, Sendable {
    public static let limit = 3
    /// Seconds a stream may stand still, once its first frame has shown.
    public static let stall = 20
    /// A stream that ends with at most this much of the program left has simply ended.
    public static let early: TimeInterval = 30
    /// Seconds of playing, since the last retry, that earn the tries back.
    public static let settled = 120
    /// A program asked for with a subtitle that shows no picture within this many seconds is loaded without it. A server
    /// that burns the subtitle in needs time to start.
    public static let subtitleStart: TimeInterval = 35
    /// Under the stand-by card, a server that gave no answer is asked again this often.
    public static let lookAgain: TimeInterval = 30
    /// Seconds of the stream at `url` the player loads ahead: 50, what it keeps by itself of one over 6 Mbit/s. Of a
    /// smaller one it loads 35 MB at once and asks for no more until 50 s are left, but Plex ends a stream 180 s after
    /// its last request: under about 1.2 Mbit/s the picture stood still, every five minutes at 1 Mbit/s (seen on an
    /// Apple TV, 2026-12-26). A plain file has no such stream to lose: 0, the player's own choice.
    /// shortcut: a stream under 5 Mbit/s rides out 50 s without the server now, not minutes; if phones miss that, ping Plex.
    public static func ahead(_ url: URL) -> TimeInterval { url.pathExtension == "m3u8" ? 50 : 0 }
    public private(set) var used = 0
    private var stood = 0, played = 0, waits = 0

    public init() {}

    /// Another second of a program that is meant to play: `waiting` for its stream or playing, or `ended` with so many
    /// seconds of the program left. True: load it again, one try spent.
    public mutating func tick(waiting: Bool, ended left: TimeInterval? = nil) -> Bool {
        if let left { return left > Self.early && take() }
        if waiting { stood += 1; return stood >= Self.stall && take() }
        stood = 0; played += 1
        if played >= Self.settled { used = 0; waits = 0 }
        return false
    }

    /// The stream failed. True: load it again, one try spent.
    public mutating func take() -> Bool {
        guard used < Self.limit else { return false }
        used += 1; stood = 0; played = 0
        return true
    }

    /// What a program's failed stream gets: one of the tries above, its quiet second try, its video converted by the
    /// server, a load without its subtitle, or the stand-by card.
    public enum Answer: Equatable, Sendable { case again, second, converted, withoutSubtitle, card }

    /// The stream, or the request for it, failed. Once the picture had `started` it is loaded again while there are tries,
    /// and so is such a retry that shows none, unless the server is not there at all (`offline`). Before the first picture
    /// an error gets a second try with the same subtitle, once per program tuned (`tried`: it has had it); a stream that
    /// was only too `late` gets none. Refused twice, the video may be one this device can't start as it is: the server
    /// converts it (`converted`: it has, or there was no stream at all). An Apple TV refuses HEVC whose header lacks the
    /// decoder's set-up data, which Plex copies as it is (about 100 files of one library, 2026-12-24). Then its `subtitle`
    /// is to blame, if it has one.
    public mutating func failed(started: Bool, offline: Bool, late: Bool, tried: Bool, converted: Bool, subtitle: Bool) -> Answer {
        if started || (used > 0 && !offline), take() { return .again }
        if started || offline { return .card }
        if used == 0, !late, !tried { return .second }
        if used == 0, !late, !converted { return .converted }
        return subtitle ? .withoutSubtitle : .card
    }

    /// Whether the server converts the program's video from here on, `failed` having given `answer`. Once its picture has
    /// shown it is loaded the way that gave it (`now`), from the stand-by card too: an outage doesn't change what plays.
    public func converts(after answer: Answer, started: Bool, now: Bool) -> Bool { started || used > 0 ? now : answer == .converted }

    /// Under the card for a stream that failed: seconds until the program is loaded again by itself, twice as long each
    /// time, five minutes at most.
    public mutating func cardWait() -> TimeInterval {
        waits += 1
        return min(300, 30 * pow(2, Double(waits - 1)))
    }
}

/// The clock of a program started over: `offset` seconds into it at `since`, and on from there with the time of day. It
/// stands while the program is `paused`, and while its picture doesn't run (`runs`: a stream still to come, a stall, the
/// stand-by card), so an outage costs the viewer nothing. With at most `StreamRetries.early` left it runs on without a
/// picture: a file a little shorter than listed has none there, and the break must come.
/// shortcut: a file much shorter than listed whose server fails past its end holds the program at the stand-by card until
/// the viewer moves on, let it run on from there if one is ever met.
public struct ProgramClock: Equatable, Sendable {
    public private(set) var offset: TimeInterval, since: Date
    private let paused: Bool, end: TimeInterval
    private var runs: Bool

    /// `end`: where in it the program is over.
    public init(offset: TimeInterval, since: Date, paused: Bool, runs: Bool, end: TimeInterval) {
        self.offset = offset; self.since = since; self.paused = paused; self.runs = runs; self.end = end
    }

    public var stands: Bool { paused || (!runs && end - offset > StreamRetries.early) }
    public func place(at now: Date) -> TimeInterval { offset + (stands ? 0 : now.timeIntervalSince(since)) }

    /// The picture runs from `now` on, or doesn't: the place so far is kept. Not while paused: `since` says how fresh the
    /// stream is then.
    public mutating func turn(_ on: Bool, at now: Date) {
        if !paused { offset = place(at: now); since = now }
        runs = on
    }
}
