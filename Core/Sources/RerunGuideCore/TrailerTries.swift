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

    /// Whether `rating` is PG-13 or below: no age in it over 13 (PG-13, TV-Y7, FSK-12, gb/12A) or, with no age in it, a word
    /// that says so in any country (TV-PG, gb/U, nl/AL) or in its own (br/L, mx/B: elsewhere L and A mark adult ones too).
    /// Never TV-14, R, TV-MA, Not Rated or no rating.
    /// shortcut: Approved and Passed (old US films, some rated R since) and other countries' words (ar/ATP, gr/K) count as no
    /// rating: a film with one gets no trailer after such a program, and after a program with one any film can come. Add them
    /// with their country.
    public static func upTo13(_ rating: String?) -> Bool {
        let (words, ages) = parts(rating)
        guard ages.isEmpty else { return ages.allSatisfy { $0 <= 13 } }
        return words.contains { ["G", "PG", "U", "Y", "T", "AL", "TP", "BTL", "TOUS", "TOUT", "LIVRE"].contains($0) }
            || ["BR-L", "DK-A", "ES-A", "ES-AI", "ES-APTA", "FI-S", "IN-UA", "KR-ALL", "MX-A", "MX-AA", "MX-B", "NO-A"].contains(words.joined(separator: "-"))
    }

    /// Whether `rating` is for ages 12 and up: an age in it says so (PG-13, TV-14, gb/15, FSK-16) or, with no age in it, a word
    /// (R, TV-MA, au/M, X). Not Rated and no rating don't.
    public static func from12(_ rating: String?) -> Bool {
        let (words, ages) = parts(rating)
        return ages.isEmpty ? words.contains { ["R", "MA", "M", "X"].contains($0) } : ages.contains { $0 >= 12 }
    }

    /// The words and the ages in a rating: TV-MA is TV and MA, FSK-16 is FSK and 16. Of a whole sentence (Rated R for
    /// language (parts 1 & 2)) only those before its "for".
    private static func parts(_ rating: String?) -> (words: [String], ages: [Int]) {
        let r = (rating ?? "").uppercased().components(separatedBy: " FOR ")[0]
        return (r.split { !$0.isLetter }.map(String.init), r.split { !$0.isASCII || !$0.isNumber }.map { Int($0) ?? .max })
    }
}
