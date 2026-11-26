import XCTest
@testable import RerunGuideCore

final class OrderMigrationTests: XCTestCase {
    /// The parts of the app's ChannelEdit the migration reads, saved the same way (synthesized Codable: no key for nil).
    struct Edit: Codable, Equatable { var name: String? = nil; var order: PlayOrder? = nil }

    /// An older build saved the order with every edit: a rename's Shuffle goes, so a one-show channel is In order again.
    /// The viewer's In order or Newest first stays, and so does a Shuffle where it wasn't the default (a marathon, New
    /// Releases). Saved and read back, the result is the same and migrates no further.
    func testVersion1DropsDefaultShuffles() throws {
        var edits: [String: Edit] = [
            "genre:Drama:tv": Edit(name: "Night Shift", order: .shuffle),   // renamed only
            "lead:just-added-tv": Edit(name: "Fresh", order: .shuffle),
            "genre:Comedy:tv": Edit(order: .inOrder),
            "director:Ann Lee": Edit(order: .newestFirst),
            "series:s1": Edit(name: "Columbo", order: .shuffle),
            "lead:new-movies": Edit(order: .shuffle),
        ]
        let want: [String: Edit] = [
            "genre:Drama:tv": Edit(name: "Night Shift"),
            "lead:just-added-tv": Edit(name: "Fresh"),
            "genre:Comedy:tv": Edit(order: .inOrder),
            "director:Ann Lee": Edit(order: .newestFirst),
            "series:s1": Edit(name: "Columbo", order: .shuffle),
            "lead:new-movies": Edit(order: .shuffle),
        ]
        XCTAssertTrue(OrderMigration.migrate(version: 1, edits: &edits, order: \.order))
        XCTAssertEqual(edits, want)
        var back = try JSONDecoder().decode([String: Edit].self, from: JSONEncoder().encode(edits))
        XCTAssertEqual(back, want)
        XCTAssertFalse(OrderMigration.migrate(version: OrderMigration.version, edits: &back, order: \.order))
        XCTAssertEqual(back, want)
    }

    /// Version 2 saves the order only once the viewer sets it: its Shuffle stays.
    func testVersion2IsUntouched() {
        var edits: [String: Edit] = ["genre:Drama:tv": Edit(name: "Night Shift", order: .shuffle)]
        XCTAssertFalse(OrderMigration.migrate(version: 2, edits: &edits, order: \.order))
        XCTAssertEqual(edits, ["genre:Drama:tv": Edit(name: "Night Shift", order: .shuffle)])
    }
}
