import XCTest
@testable import RerunGuideCore

final class ScrambledTests: XCTestCase {
    /// Automatic numbering steps over 99, so the scrambled channel always has its number to itself.
    func testNinetyNineIsReserved() {
        let numbers = ChannelBuilder.automaticChannels(from: DemoMediaServer.items).map(\.number)
        XCTAssertFalse(numbers.contains(Channel.scrambledNumber))
        XCTAssertEqual(numbers, numbers.sorted(), "numbers stay increasing around the gap")
        XCTAssertEqual(Set(numbers).count, numbers.count)
    }

    /// Hour-long slots with no trailer break, a few programs to rotate, and nothing the scheduler can't tile.
    func testScrambledChannelShape() {
        let ch = Channel.scrambled
        XCTAssertEqual(ch.number, 99)
        XCTAssertTrue(ch.isScrambled)
        XCTAssertFalse(ch.definition.trailerBreaks)
        XCTAssertGreaterThanOrEqual(ch.items.count, 4)
        for s in GuideGenerator.schedule(for: ch, day: Date(timeIntervalSince1970: 1_800_000_000)) {
            XCTAssertEqual(s.duration, 3600, "\(s.item.title) should fill exactly one hour")
            XCTAssertEqual(s.duration, s.item.runtime, "no pad, so never a break on channel 99")
        }
    }

    /// No number twice, whatever the library did to the automatic ones: the viewer's numbers stay (`kept`), the rest step
    /// past them, past a custom channel's (50) and 99, and past each other.
    func testNumberedOnce() {
        func defs(_ numbers: [(String, Int)]) -> [ChannelDefinition] {
            numbers.map { ChannelDefinition(id: $0.0, number: $0.1, name: $0.0, tag: "", rule: []) }
        }
        let out = ChannelBuilder.numberedOnce(defs([("a", 7), ("b", 8), ("c", 50), ("d", 51), ("mine", 7), ("e", 98), ("f", 98), ("g", 120)]),
                                              taken: [50, 99], kept: ["mine"])
        XCTAssertEqual(out.map(\.id), ["a", "b", "c", "d", "mine", "e", "f", "g"])
        XCTAssertEqual(out.map(\.number), [8, 9, 51, 52, 7, 98, 100, 120])
        // Two saved numbers that meet (from older lineups), and one that meets a custom channel's.
        XCTAssertEqual(ChannelBuilder.numberedOnce(defs([("a", 12), ("b", 12), ("c", 50)]), taken: [50, 99], kept: ["a", "b", "c"]).map(\.number), [12, 13, 51])
        // A lineup that clashes with nothing is left alone.
        let auto = ChannelBuilder.automaticChannels(from: DemoMediaServer.items)
        XCTAssertEqual(ChannelBuilder.numberedOnce(auto, taken: [99], kept: []), auto)
    }
}
