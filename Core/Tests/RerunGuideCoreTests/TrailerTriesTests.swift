import XCTest
@testable import RerunGuideCore

final class TrailerTriesTests: XCTestCase {
    private let films = ["a", "b", "c"].map { MediaItem(id: $0, kind: .movie, title: $0, runtime: 90 * 60) }
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    /// Each candidate once, in order, then none: the station card.
    func testEachCandidateOnce() {
        var t = TrailerTries()
        var order: [String] = []
        while let m = t.next(films, at: t0) { order.append(m.id); t = t.adding(m, at: t0) }
        XCTAssertEqual(order, ["a", "b", "c"])
        XCTAssertEqual(t.tried, ["a", "b", "c"])
        XCTAssertNil(TrailerTries().next([], at: t0))
    }

    /// The clock starts at the first try: a failure 19 s in still gets the next trailer, one 20 s in gets none.
    func testBudget() {
        let t = TrailerTries().adding(films[0], at: t0)
        XCTAssertEqual(t.since, t0)
        XCTAssertEqual(t.next(films, at: t0 + 19)?.id, "b")
        let t2 = t.adding(films[1], at: t0 + 19)
        XCTAssertEqual(t2.since, t0)   // later tries keep the first one's clock
        XCTAssertNil(t2.next(films, at: t0 + TrailerTries.budget))
        XCTAssertEqual(t2.restarted().next(films, at: t0 + 90)?.id, "c")   // one that had played: a new clock, the same tries
        XCTAssertEqual(TrailerTries.startTimeout, 10)
        XCTAssertEqual(TrailerTries.budget, 20)
    }

    /// A trailer that ends gives way to the next film's; once each has played, the one that played longest ago is next.
    func testPlaysOnThenRoundAgain() {
        var t = TrailerTries(), order: [String] = []
        for i in 0..<7 {
            let now = t0 + Double(i) * 120, m = t.next(films, at: now)!
            order.append(m.id); t = t.adding(m, at: now).finished()
        }
        XCTAssertEqual(order, ["a", "b", "c", "a", "b", "c", "a"])
    }

    /// However many films in a row have no trailer, the search goes on for 20 s; then a trailer that has played comes
    /// round, the longest ago first, until 40 s. One that played and dropped starts a new clock.
    func testMisses() {
        let films = (0..<9).map { MediaItem(id: "\($0)", kind: .movie, title: "", runtime: 5400) }
        var t = TrailerTries().adding(films[0], at: t0)
        for i in 1...3 { t = t.adding(films[i], at: t0).finished() }
        for i in 4...7 { XCTAssertEqual(t.next(films, at: t0 + 19)?.id, "\(i)"); t = t.adding(films[i], at: t0) }
        XCTAssertEqual(t.next(films, at: t0 + 19)?.id, "8")
        XCTAssertEqual(t.next(films, at: t0 + 20)?.id, "1")
        t = t.adding(films[1], at: t0 + 20)
        XCTAssertEqual(t.next(films, at: t0 + 39)?.id, "2")
        XCTAssertNil(t.next(films, at: t0 + 40))
        XCTAssertEqual(t.restarted().next(films, at: t0 + 90)?.id, "8")
        XCTAssertEqual(t.finished().next(films, at: t0 + 90)?.id, "8")
    }

    /// The channel's own films first, then the library's, each once, both spread over their list; the library is not read
    /// for a first film the channel has.
    func testCandidates() {
        let library = (0..<160).map { MediaItem(id: "\($0)", kind: .movie, title: "", runtime: 5400) }
        XCTAssertEqual(TrailerTries.candidates(own: [], library: { library }, safe: false, seed: 0).prefix(5).map(\.id), ["0", "40", "80", "120", "10"])
        XCTAssertEqual(TrailerTries.candidates(own: library, library: { [] }, safe: false, seed: 0).prefix(5).map(\.id), ["0", "40", "80", "120", "10"])
        XCTAssertEqual(Set(TrailerTries.candidates(own: [], library: { library }, safe: false, seed: 159).map(\.id)).count, 16)
        XCTAssertEqual(TrailerTries.candidates(own: films, library: { [films[0]] + library }, safe: false, seed: 1).prefix(3).map(\.id), ["b", "c", "a"])
        XCTAssertEqual(TrailerTries.candidates(own: films + films, library: { library }, safe: false, seed: 1).count, 16)
        XCTAssertEqual(TrailerTries.candidates(own: films, library: { XCTFail(); return [] }, safe: false, seed: 1, limit: 1).map(\.id), ["b"])
        XCTAssertEqual(TrailerTries.candidates(own: [], library: { Array(library.prefix(7)) }, safe: false, seed: 3).count, 7)
        XCTAssertTrue(TrailerTries.candidates(own: [], library: { [] }, safe: false, seed: 3).isEmpty)
    }

    /// A channel with films of its own borrows only films with a rating it airs; one without takes any.
    func testBorrowedRatings() {
        func film(_ id: String, _ rating: String?) -> MediaItem { MediaItem(id: id, kind: .movie, title: "", runtime: 5400, contentRating: rating) }
        let library = [film("r", "R"), film("pg", "PG"), film("none", nil), film("g", "G"), film("18", "de/18")]
        func ids(_ own: [MediaItem], safe: Bool = false) -> Set<String> { Set(TrailerTries.candidates(own: own, library: { library }, safe: safe, seed: 1).map(\.id)) }
        XCTAssertEqual(ids([film("a", "PG"), film("b", "G")]), ["a", "b", "pg", "g"])
        XCTAssertEqual(ids([film("a", "PG-13")]), ["a"])
        XCTAssertEqual(ids([film("a", "PG-13")], safe: true).count, 6)   // the library's films for kids: whatever their rating
        XCTAssertEqual(ids([]), ["r", "pg", "none", "g", "18"])
    }

    /// PG-13 and below in the ways the servers write it. A film without a rating could be anything.
    func testUpTo13() {
        for r in ["G", "PG", "PG-13", "TV-Y", "TV-Y7-FV", "TV-G", "TV-PG", "tv-pg", "gb/U", "gb/PG", "gb/12A", "FSK-0", "DE-12", "nl/AL", "FR-TP", "fr/Tous publics", "it/T", "se/Btl", "br/L", "br/Livre", "dk/A", "ES-Ai", "FI-S", "IN-UA", "kr/All", "mx/B", "no/11 \u{E5}r", "nz/R13", "Rated PG for mild language"] {
            XCTAssertTrue(TrailerTries.upTo13(r), r)
        }
        for r in [nil, "", "R", "TV-14", "TV-MA", "NC-17", "X", "NR", "Not Rated", "Unrated", "18+", "gb/15", "FSK-16", "au/M", "TV-MA-L", "in/A", "ca/A", "MX-C", "MX-B-15", "UA-R", "Rated R for language (parts 1 & 2)", "Approved", "99999999999999999999"] {
            XCTAssertFalse(TrailerTries.upTo13(r), r ?? "none")
        }
    }

    /// Ages 12 and up: no film with such a rating is one for kids, however the server writes it.
    func testFrom12() {
        for r in ["PG-13", "TV-14", "gb/12A", "gb/15", "FSK-16", "R", "ca/R", "Rated R", "Rated R for language (parts 1 & 2)", "TV-MA", "TV-MA-L", "au/M", "X", "NC-17"] {
            XCTAssertTrue(TrailerTries.from12(r), r)
        }
        for r in [nil, "", "G", "PG", "TV-Y7", "TV-PG", "gb/U", "FSK-6", "PT-M/6", "se/7 \u{E5}r", "ar/ATP", "Not Rated", "Approved"] {
            XCTAssertFalse(TrailerTries.from12(r), r ?? "none")
        }
    }
}
