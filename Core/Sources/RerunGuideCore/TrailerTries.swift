import Foundation

/// A trailer break's trailers: its candidates in order, one after another until the program is back, then the ones that
/// played over again. A row of tries that show nothing starts no new film after `budget` seconds and no replay after
/// twice that, so a server whose trailers all fail gives the station card the rest of the break.
public struct TrailerTries: Equatable, Sendable {
    /// A trailer that shows no first frame within this many seconds is given up for the next one.
    public static let startTimeout: TimeInterval = 10
    /// No untried film starts this many seconds after the first try, and no replay after twice as many.
    /// ponytail: a try started just inside it still gets its whole timeout (some 60 s in all at worst, for a server that
    /// stops answering); clamp the timeouts to what is left of the budget if that shows.
    public static let budget: TimeInterval = 20
    /// The films tried, the latest last.
    public private(set) var tried: [String] = []
    /// The ones whose trailer played to its end, the longest ago first.
    public private(set) var played: [String] = []
    public private(set) var since: Date?

    public init() {}

    /// The first of `candidates` not tried yet. Once each was, or the budget is spent, the one that played longest ago;
    /// nil when none did, or when those fail too.
    public func next(_ candidates: [MediaItem], at now: Date = .now) -> MediaItem? {
        let row = since.map { now.timeIntervalSince($0) } ?? 0
        if row < Self.budget, let new = candidates.first(where: { !tried.contains($0.id) }) { return new }
        guard row < 2 * Self.budget else { return nil }
        return played.lazy.compactMap { id in candidates.first { $0.id == id } }.first
    }

    /// These tries with `item` tried at `now` (the first one starts the clock).
    public func adding(_ item: MediaItem, at now: Date = .now) -> TrailerTries {
        var t = self
        t.tried.removeAll { $0 == item.id }; t.played.removeAll { $0 == item.id }
        t.tried.append(item.id); t.since = since ?? now
        return t
    }

    /// These tries once the last one's trailer has played to its end: the next film's turn, on a new clock.
    public func finished() -> TrailerTries {
        var t = self
        if let id = tried.last { t.played.append(id) }
        t.since = nil
        return t
    }

    /// These tries with the clock stopped, for a trailer that had started before it failed: the time it played was no
    /// failed attempt, so the next try starts the clock again.
    /// ponytail: the stall before that failure isn't counted either; still bounded, by the candidates.
    public func restarted() -> TrailerTries { var t = self; t.since = nil; return t }

    /// The films a break can trail, at most `limit` of them: about as many as fill the longest break (33 minutes). First
    /// the channel's `own`, then the `library`'s: of those only the ones with a rating that `own` has, so six family films
    /// don't bring in an R one, unless there is no `own` or the library's are `safe` as they are. Each list from a spot
    /// `seed` picks and spread over it, the first four a quarter apart, the next ones between: neighbours are often one
    /// series, or share a library section and its lack of trailers.
    /// shortcut: an own film without a rating lets in every library film without one, and an own rating that no other film
    /// has leaves the channel its own trailers alone; rank the ratings if either shows.
    public static func candidates(own: [MediaItem], library: () -> [MediaItem], safe: Bool, seed: UInt64, limit: Int = 16) -> [MediaItem] {
        var out: [MediaItem] = [], seen = Set<String>()
        func take(_ pool: [MediaItem]) {
            guard !pool.isEmpty else { return }
            let start = Int(seed % UInt64(pool.count)), step = max(1, pool.count / 4), then = max(1, pool.count / 16)
            for k in 0..<(4 * pool.count) {
                if out.count >= limit { return }
                let m = pool[(start + k % 4 * step + k / 4 * then) % pool.count]
                if seen.insert(m.id).inserted { out.append(m) }   // the holiday channel can air a film twice a day
            }
        }
        take(own)
        if out.count < limit {
            let aired = Set(own.map(\.contentRating))
            take(own.isEmpty || safe ? library() : library().filter { aired.contains($0.contentRating) })
        }
        return out
    }
}
