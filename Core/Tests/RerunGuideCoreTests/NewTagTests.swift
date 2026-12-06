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

    func testTagGoesInFrontOfTheLine() {
        XCTAssertEqual(item(daysAgo: 1).withNewTag("1982 · 106 min", at: now), "NEW · 1982 · 106 min")
        XCTAssertEqual(item(daysAgo: 1).withNewTag("", at: now), "NEW")
        XCTAssertEqual(item(daysAgo: 30).withNewTag("1982 · 106 min", at: now), "1982 · 106 min")
    }
}
