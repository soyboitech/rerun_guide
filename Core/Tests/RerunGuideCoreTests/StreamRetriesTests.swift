import XCTest
@testable import RerunGuideCore

final class StreamRetriesTests: XCTestCase {
    /// A stream the server makes is loaded 50 s ahead, so it is asked for more while it plays; a plain file isn't limited.
    func testAhead() {
        XCTAssertEqual(StreamRetries.ahead(URL(string: "http://pms:32400/video/:/transcode/universal/start.m3u8?path=/library/metadata/1")!), 50)
        XCTAssertEqual(StreamRetries.ahead(URL(string: "http://jf:8096/videos/1/master.m3u8?api_key=t")!), 50)
        XCTAssertEqual(StreamRetries.ahead(URL(string: "http://jf:8096/Videos/1/stream?Static=true")!), 0)
    }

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

    /// A stream that fails: before the picture a second try, then its video converted, then no subtitle, then the card;
    /// after it the tries first.
    func testFailedStreams() {
        var r = StreamRetries()
        XCTAssertEqual(r.failed(started: false, offline: false, late: false, tried: false, converted: false, subtitle: true), .second)
        XCTAssertEqual(r.failed(started: false, offline: false, late: false, tried: true, converted: false, subtitle: true), .converted)
        XCTAssertEqual(r.failed(started: false, offline: false, late: false, tried: true, converted: true, subtitle: true), .withoutSubtitle)
        XCTAssertEqual(r.failed(started: false, offline: false, late: false, tried: true, converted: true, subtitle: false), .card)
        XCTAssertEqual(r.failed(started: false, offline: false, late: true, tried: false, converted: false, subtitle: true), .withoutSubtitle)   // too late: neither
        XCTAssertEqual(r.failed(started: false, offline: true, late: false, tried: false, converted: false, subtitle: true), .card)   // no server: nothing else to blame
        XCTAssertEqual(r.used, 0)

        XCTAssertEqual(r.failed(started: true, offline: false, late: false, tried: false, converted: false, subtitle: true), .again)
        XCTAssertEqual(r.failed(started: false, offline: false, late: true, tried: false, converted: false, subtitle: true), .again)   // the retry never started
        XCTAssertEqual(r.failed(started: false, offline: true, late: false, tried: false, converted: false, subtitle: true), .card)
        XCTAssertEqual(r.failed(started: true, offline: false, late: false, tried: false, converted: false, subtitle: true), .again)
        XCTAssertEqual(r.failed(started: true, offline: false, late: false, tried: false, converted: false, subtitle: true), .card)
        // Its tries are spent. Its picture had shown, so the way it is loaded was fine (`converts`).
        XCTAssertEqual(r.failed(started: false, offline: false, late: false, tried: false, converted: false, subtitle: true), .withoutSubtitle)
    }

    /// A video that plays only converted comes back converted after an outage. One that started neither way is asked for as
    /// it is again from the card.
    func testStaysConverted() {
        var r = StreamRetries(), converted = false
        func fail(started: Bool = false, offline: Bool = false, tried: Bool = true) -> StreamRetries.Answer {
            let a = r.failed(started: started, offline: offline, late: false, tried: tried, converted: converted, subtitle: false)
            converted = r.converts(after: a, started: started, now: converted)
            return a
        }
        XCTAssertEqual(fail(tried: false), .second); XCTAssertFalse(converted)
        XCTAssertEqual(fail(), .converted); XCTAssertTrue(converted)
        XCTAssertEqual(fail(), .card); XCTAssertFalse(converted)
        XCTAssertEqual(fail(), .converted)                                             // from the card, and now it plays
        for _ in 0..<StreamRetries.settled { XCTAssertFalse(r.tick(waiting: false)) }
        XCTAssertEqual(fail(started: true), .again); XCTAssertTrue(converted)          // the server goes away
        XCTAssertEqual(fail(offline: true), .card); XCTAssertTrue(converted)
        XCTAssertEqual([fail(), fail(), fail()], [.again, .again, .card]); XCTAssertTrue(converted)   // back, but not well yet
    }

    /// The card's own tries come ever later, and from the start again once the program has played well.
    func testCardWaits() {
        var r = StreamRetries()
        XCTAssertEqual((0..<6).map { _ in r.cardWait() }, [30, 60, 120, 240, 300, 300])
        for _ in 0..<StreamRetries.settled { XCTAssertFalse(r.tick(waiting: false)) }
        XCTAssertEqual(r.cardWait(), 30)
    }

    /// A program started over stands while its picture doesn't run, and goes on from the same place.
    func testProgramClock() {
        let t = Date(timeIntervalSinceReferenceDate: 0)
        var c = ProgramClock(offset: 0, since: t, paused: false, runs: false, end: 5400)
        XCTAssertEqual(c.place(at: t + 25), 0)                       // the stream takes 25 s to come
        c.turn(true, at: t + 25)
        XCTAssertEqual(c.place(at: t + 100), 75)
        c.turn(false, at: t + 100)                                   // an outage of five minutes
        XCTAssertTrue(c.stands)
        XCTAssertEqual(c.place(at: t + 400), 75)
        c.turn(true, at: t + 400)
        XCTAssertEqual(c.place(at: t + 410), 85)

        // Paused while it waits: `since` stays, whatever the picture does.
        c = ProgramClock(offset: 75, since: t, paused: true, runs: false, end: 5400)
        c.turn(true, at: t + 10)
        XCTAssertEqual(c, ProgramClock(offset: 75, since: t, paused: true, runs: true, end: 5400))
        XCTAssertEqual(c.place(at: t + 500), 75)

        // Its last half minute isn't waited for.
        XCTAssertEqual(ProgramClock(offset: 5369, since: t, paused: false, runs: false, end: 5400).place(at: t + 10), 5369)
        XCTAssertEqual(ProgramClock(offset: 5370, since: t, paused: false, runs: false, end: 5400).place(at: t + 10), 5380)
    }
}
