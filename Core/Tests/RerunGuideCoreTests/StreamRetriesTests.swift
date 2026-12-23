import XCTest
@testable import RerunGuideCore

final class StreamRetriesTests: XCTestCase {
    /// A stand counts in a row, an end only well before the program's, three tries in all until it has played well.
    func testLostStreams() {
        var r = StreamRetries()
        for _ in 1..<StreamRetries.stall { XCTAssertFalse(r.tick(waiting: true)) }
        XCTAssertFalse(r.tick(waiting: false))   // it plays again: the next stand counts from nothing
        for _ in 1..<StreamRetries.stall { XCTAssertFalse(r.tick(waiting: true)) }
        XCTAssertTrue(r.tick(waiting: true))
        XCTAssertEqual(r.used, 1)

        XCTAssertFalse(r.tick(waiting: false, ended: 30))   // over, give or take
        XCTAssertTrue(r.tick(waiting: false, ended: 31))
        XCTAssertTrue(r.take())
        XCTAssertFalse(r.take())
        for _ in 0..<1000 { XCTAssertFalse(r.tick(waiting: false, ended: 600)); XCTAssertFalse(r.tick(waiting: true)) }   // a short file: no loop

        for _ in 1..<StreamRetries.settled { XCTAssertFalse(r.tick(waiting: false)) }
        XCTAssertEqual(r.used, 3)
        XCTAssertFalse(r.tick(waiting: false))
        XCTAssertEqual(r.used, 0)
        XCTAssertTrue(r.take())
    }
}
