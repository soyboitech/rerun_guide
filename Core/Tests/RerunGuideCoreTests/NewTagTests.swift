import XCTest
@testable import RerunGuideCore

/// The guide's NEW tag: added in the last 14 days and not watched yet.
final class NewTagTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 2_000_000_000)
    private func item(daysAgo: Double?, watched: Bool = false) -> MediaItem {
        MediaItem(id: "1", kind: .movie, title: "Night Shift", year: 1982, runtime: 6360,
                  addedAt: daysAgo.map { now.addingTimeInterval(-$0 * 86_400) }, watched: watched)
    }

    func testNewIsRecentAndUnwatched() {
        XCTAssertTrue(item(daysAgo: 0).isNew(at: now))
        XCTAssertTrue(item(daysAgo: 13.9).isNew(at: now))
        XCTAssertFalse(item(daysAgo: 14.1).isNew(at: now))
        XCTAssertFalse(item(daysAgo: 1, watched: true).isNew(at: now))
        XCTAssertFalse(item(daysAgo: nil).isNew(at: now))   // the server never said when
    }

    /// Stars in half steps, floor(rating + 0.5) in every port; the cast line names the first three.
    func testStarsAndCast() {
        func film(_ r: Double?, actors: [String] = []) -> MediaItem {
            MediaItem(id: "f", kind: .movie, title: "F", year: 1999, runtime: 5820, actors: actors, rating: r)
        }
        XCTAssertEqual([8.5, 6.5, 0.4, 9.75, 10, 11, Double.infinity, Double.nan, 1e19].map { film($0).halfStars },
                       [9, 7, nil, 10, 10, 10, 10, nil, 10])
        XCTAssertNil(film(nil).halfStars)
        XCTAssertEqual([6.5, 4].map { film($0).stars }, ["★★★½", "★★"])
        XCTAssertEqual([6.5, 2, 1, 3, 4].map { film($0).spokenStars },
                       ["3 and a half stars", "1 star", "Half a star", "1 and a half stars", "2 stars"])
        XCTAssertEqual(film(8.5).ratedInfoLine, "1999 · 97 min · ★★★★½")
        XCTAssertEqual(film(8.5).spokenInfoLine, "1999 · 97 min, 4 and a half stars")
        XCTAssertEqual(film(nil).ratedInfoLine, "1999 · 97 min")
        XCTAssertEqual(film(nil, actors: ["A", "B", "C", "D"]).castLine, "With A, B, C")
        XCTAssertEqual(film(nil, actors: ["A"]).castLine, "With A")
        XCTAssertNil(film(nil).castLine)
    }

    func testTagGoesInFrontOfTheLine() {
        XCTAssertEqual(item(daysAgo: 1).withNewTag("1982 · 106 min", at: now), "NEW · 1982 · 106 min")
        XCTAssertEqual(item(daysAgo: 1).withNewTag("", at: now), "NEW")
        XCTAssertEqual(item(daysAgo: 30).withNewTag("1982 · 106 min", at: now), "1982 · 106 min")
    }
}
