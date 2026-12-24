import XCTest
@testable import RerunGuideCore

final class GuideGeneratorTests: XCTestCase {
    let cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return c
    }()
    let block = GuideGenerator.blockLength
    let demo = DemoMediaServer.items

    func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }
    func channel(_ id: String, minutes: Int...) -> Channel {
        Channel(id: id, number: 2, name: id, items: minutes.enumerated().map {
            MediaItem(id: "\(id)-\($0.offset)", kind: .movie, title: "\($0.element)m", runtime: TimeInterval($0.element * 60))
        })
    }
    var lineup: [Channel] { ChannelBuilder.channels(from: demo) }
    var comedy: Channel { lineup.first { $0.id == "genre:Comedy:tv" }! }

    func assertTiles(_ slots: [Slot], _ day: Date, file: StaticString = #filePath, line: UInt = #line) {
        let start = cal.startOfDay(for: day), end = cal.startOfDay(for: cal.date(byAdding: .day, value: 1, to: start)!)
        XCTAssertEqual(slots.first?.start, start, file: file, line: line)
        XCTAssertEqual(slots.last?.end, end, file: file, line: line)
        for (a, b) in zip(slots, slots.dropFirst()) { XCTAssertEqual(a.end, b.start, file: file, line: line) }
        // On the half-hour grid, except short programs sharing a half hour: those stay inside it.
        func offset(_ d: Date) -> TimeInterval { d.timeIntervalSince(start) }
        for s in slots.dropLast() {
            XCTAssertGreaterThan(s.duration, 0, file: file, line: line)
            let half = (offset(s.start) / block).rounded(.down)
            if offset(s.start).truncatingRemainder(dividingBy: block) != 0 || offset(s.end).truncatingRemainder(dividingBy: block) != 0 {
                XCTAssertLessThanOrEqual(offset(s.end), (half + 1) * block, "\(s.item.title) crosses a half hour", file: file, line: line)
            }
        }
        XCTAssertGreaterThan(slots.last!.duration, 0, file: file, line: line)
    }

    // MARK: Scheduler

    func testDeterministicPerChannelDay() {
        XCTAssertGreaterThanOrEqual(comedy.items.count, 8)
        let a = GuideGenerator.schedule(for: comedy, day: date(2026, 1, 5), calendar: cal)
        let b = GuideGenerator.schedule(for: comedy, day: date(2026, 1, 5, 13, 37), calendar: cal)
        XCTAssertEqual(a, b)
        // A shuffle channel of films draws a new day (the two-show Comedy TV tape is three whole rounds a day).
        let films = lineup.first { $0.id == "genre:Comedy:movies" }!
        XCTAssertNotEqual(GuideGenerator.schedule(for: films, day: date(2026, 1, 5), calendar: cal).map(\.item.id),
                          GuideGenerator.schedule(for: films, day: date(2026, 1, 6), calendar: cal).map(\.item.id))
    }

    func testDayTiling() {
        for ch in lineup {
            for d in 0..<5 { assertTiles(GuideGenerator.schedule(for: ch, day: date(2026, 1, 1 + d), calendar: cal), date(2026, 1, 1 + d)) }
        }
        let single = GuideGenerator.schedule(for: channel("x", minutes: 140), day: date(2026, 1, 1), calendar: cal)
        assertTiles(single, date(2026, 1, 1))
        XCTAssertEqual(single.count, 9)                  // 8 × 2.5h, then the 9th film runs to midnight with a 1.5h longer break
        XCTAssertEqual(single.last!.duration, 8 * block)
        // No program is ever cut short: every slot holds its whole item (the leftover before midnight is a break).
        for ch in lineup {
            for d in 0..<14 {
                for s in GuideGenerator.schedule(for: ch, day: date(2026, 1, 1 + d), calendar: cal) {
                    XCTAssertGreaterThanOrEqual(s.duration, s.item.runtime, "\(ch.id) cut \(s.item.title) short")
                }
            }
        }
        // The window is filled with the longest item that fits: a 2h and a 3.5h film, 30 min left after 7 × 3.5h.
        let mixed = Channel(id: "m", number: 2, name: "m", items: [
            MediaItem(id: "long", kind: .movie, title: "Long", runtime: 205 * 60),   // 3.5h slot
            MediaItem(id: "short", kind: .movie, title: "Short", runtime: 100 * 60), // 2h slot
        ], order: .inOrder)
        for d in 0..<7 {
            let day = GuideGenerator.schedule(for: mixed, day: date(2026, 2, 1 + d), calendar: cal)
            assertTiles(day, date(2026, 2, 1 + d))
            XCTAssertTrue(day.allSatisfy { $0.duration >= $0.item.runtime })
        }
    }

    /// Nothing airs twice in a row: not where the day's last slot is re-picked to run to midnight (say, a 3-hour film at
    /// 5:00 PM picked again at 8:30 PM because it alone fills 8:30 to midnight), not a second copy or cut of the same
    /// film, and not across midnight.
    func testNoBackToBackRepeats() {
        let key = GuideGenerator.repeatKey
        var repeats: [String] = []
        func check(_ ch: Channel, days: Int, from start: Date) {
            var previous: Slot?
            for d in 0..<days {
                let day = cal.date(byAdding: .day, value: d, to: start)!
                let slots = GuideGenerator.schedule(for: ch, day: day, calendar: cal)
                assertTiles(slots, day)
                XCTAssertTrue(slots.allSatisfy { $0.duration >= $0.item.runtime })
                for (a, b) in zip(slots, slots.dropFirst()) where key(a.item) == key(b.item) {
                    repeats.append("\(ch.id) day \(d) \(a.item.id)/\(b.item.id)")
                }
                // Never on the tape, unless all that fits a day is one film. Elsewhere only when nothing else fits the
                // last slot: nothing that repeats neither the slot before it nor what opens the next day.
                if let last = previous, key(last.item) == key(slots[0].item), GuideGenerator.isContinuous(ch) {
                    if Set(ch.items.filter { GuideGenerator.slotLength($0) <= 82_800 }.map(key)).count > 1 {
                        repeats.append("\(ch.id) midnight before day \(d) \(last.item.id)/\(slots[0].item.id)")
                    }
                } else if let last = previous, key(last.item) == key(slots[0].item) {
                    let yesterday = GuideGenerator.schedule(for: ch, day: cal.date(byAdding: .day, value: d - 1, to: start)!, calendar: cal)
                    let before = yesterday.dropLast().last.map { key($0.item) }
                    let window = last.end.timeIntervalSince(last.start)
                    if ch.items.contains(where: { key($0) != before && key($0) != key(last.item) && GuideGenerator.slotLength($0) <= window }) {
                        repeats.append("\(ch.id) midnight before day \(d) \(last.item.id)/\(slots[0].item.id)")
                    }
                }
                previous = slots.last
            }
        }
        for n in 2...6 {
            for seed in 0..<40 {
                var rng = SeededGenerator(seed: "repeat|\(n)|\(seed)")
                var items = (0..<n).map { i in
                    MediaItem(id: "f\(i)", kind: .movie, title: "F\(i)", year: 1990, runtime: TimeInterval(80 + Int(rng.next() % 130)) * 60)
                }
                if seed % 2 == 1 {   // a second copy of F0: another item, same title and year
                    items.append(MediaItem(id: "f0-cut", kind: .movie, title: "F0", year: 1990, runtime: items[0].runtime + 1800))
                }
                check(Channel(id: "r\(n)-\(seed)", number: 2, name: "r", items: items, order: seed % 3 == 0 ? .inOrder : .shuffle),
                      days: 4, from: date(2026, 3, 1))
            }
        }
        for ch in lineup where ch.items.count > 1 { check(ch, days: 14, from: date(2026, 1, 1)) }
        XCTAssertEqual(repeats, [])

        // A channel holding nothing but copies of one film still fills the day.
        let cuts = Channel(id: "cuts", number: 2, name: "cuts", items: [
            MediaItem(id: "a", kind: .movie, title: "Alien", year: 1979, runtime: 116 * 60),
            MediaItem(id: "b", kind: .movie, title: "Alien", year: 1979, runtime: 115 * 60),
        ])
        let day = GuideGenerator.schedule(for: cuts, day: date(2026, 3, 1), calendar: cal)
        assertTiles(day, date(2026, 3, 1))
        XCTAssertEqual(day.count, 12)   // 2h slots back to back
        // ...even next to an item too long to ever air, instead of one slot with a 22-hour break.
        let stuck = Channel(id: "stuck", number: 2, name: "stuck", items: [cuts.items[0],
            MediaItem(id: "huge", kind: .movie, title: "Huge", year: 1990, runtime: 30 * 3600)])
        for d in 0..<4 {
            let slots = GuideGenerator.schedule(for: stuck, day: date(2026, 1, 1 + d), calendar: cal)
            assertTiles(slots, date(2026, 1, 1 + d))
            XCTAssertEqual(slots.count, 12)
        }
        // Where a DST change skips midnight (Cairo, 2024-04-26), one day ends exactly where the next begins.
        var cairo = Calendar(identifier: .gregorian); cairo.timeZone = TimeZone(identifier: "Africa/Cairo")!
        for ch in lineup.prefix(6) {
            let a = GuideGenerator.schedule(for: ch, day: cairo.date(from: DateComponents(year: 2024, month: 4, day: 25, hour: 12))!, calendar: cairo)
            let b = GuideGenerator.schedule(for: ch, day: cairo.date(from: DateComponents(year: 2024, month: 4, day: 26, hour: 12))!, calendar: cairo)
            let c = GuideGenerator.schedule(for: ch, day: cairo.date(from: DateComponents(year: 2024, month: 4, day: 27, hour: 12))!, calendar: cairo)
            XCTAssertEqual(a.last?.end, b.first?.start, ch.id)
            XCTAssertEqual(b.last?.end, c.first?.start, ch.id)
        }
    }

    /// A short program doesn't leave most of its half hour empty: the next ones in order that fit play right after it
    /// (8-minute episodes: three to a half hour, the last keeping the rest), and nothing crosses the half hour.
    func testShortProgramsShareTheirHalfHour() {
        let eps = (1...12).map { MediaItem(id: "e\($0)", kind: .episode, title: "E\($0)", seriesTitle: "Toons", seriesID: "toons",
                                           season: 1, episode: $0, runtime: 8 * 60 + 0.4) }
        let toons = Channel(id: "toons", number: 2, name: "Toons", items: eps, order: .inOrder)
        let slots = GuideGenerator.schedule(for: toons, day: date(2026, 3, 1), calendar: cal)
        assertTiles(slots, date(2026, 3, 1))
        XCTAssertEqual(slots.prefix(3).map(\.duration), [480, 480, 840])
        XCTAssertEqual(slots.count, 48 * 3)
        let order = eps.map(\.id)
        for (a, b) in zip(slots, slots.dropFirst()) {   // still in order, episode after episode
            XCTAssertEqual(order.firstIndex(of: b.item.id), (order.firstIndex(of: a.item.id)! + 1) % order.count)
        }
        XCTAssertTrue(slots.allSatisfy { $0.duration >= $0.item.runtime.rounded(.down) })
        // Up to half its half hour (15 minutes, the pad not counted) shares it: 13-minute episodes go two to a half hour.
        let thirteen = Channel(id: "thirteen", number: 2, name: "Thirteen", items: (1...4).map {
            MediaItem(id: "t\($0)", kind: .episode, title: "T\($0)", seriesTitle: "Thirteen", seriesID: "thirteen", season: 1, episode: $0, runtime: 13 * 60)
        }, order: .inOrder)
        XCTAssertEqual(GuideGenerator.schedule(for: thirteen, day: date(2026, 3, 1), calendar: cal).prefix(2).map(\.duration), [780, 1020])
        // 16 minutes is more than half its half hour: it keeps the slot to itself.
        let longer = Channel(id: "longer", number: 2, name: "Longer", items: (1...4).map {
            MediaItem(id: "l\($0)", kind: .episode, title: "L\($0)", seriesTitle: "Longer", seriesID: "longer", season: 1, episode: $0, runtime: 16 * 60)
        }, order: .inOrder)
        XCTAssertTrue(GuideGenerator.schedule(for: longer, day: date(2026, 3, 1), calendar: cal).allSatisfy { $0.duration == block })
    }

    /// Two cuts of a film are two films (titled apart, free to follow each other); two plain copies are one.
    func testEditionsAreDifferentFilms() {
        XCTAssertEqual(MediaItem.title("Watchmen", edition: "Directors Cut"), "Watchmen (Directors Cut)")
        XCTAssertEqual(MediaItem.title("Watchmen", edition: " "), "Watchmen")
        XCTAssertEqual(MediaItem.title("Watchmen", edition: nil), "Watchmen")
        XCTAssertEqual(MediaItem.edition(inPath: "/films/Watchmen (2009) - {imdb-tt0409459}{edition-Ultimate Version}[Bluray-1080p].mkv"), "Ultimate Version")
        XCTAssertNil(MediaItem.edition(inPath: "/films/Watchmen (2009) - {imdb-tt0409459}[Bluray-1080p].mkv"))
        XCTAssertNil(MediaItem.edition(inPath: nil))
        func film(_ id: String, _ edition: String?) -> MediaItem {
            MediaItem(id: id, kind: .movie, title: MediaItem.title("Watchmen", edition: edition), year: 2009, runtime: 186 * 60)
        }
        let key = GuideGenerator.repeatKey
        XCTAssertNotEqual(key(film("a", nil)), key(film("b", "Directors Cut")))
        XCTAssertEqual(key(film("a", nil)), key(film("c", nil)))   // a 4K copy and a 1080p copy
    }

    func testBlockRounding() {
        XCTAssertEqual(GuideGenerator.schedule(for: channel("a", minutes: 22), day: date(2026, 1, 1), calendar: cal).first?.duration, block)
        XCTAssertEqual(GuideGenerator.schedule(for: channel("b", minutes: 95), day: date(2026, 1, 1), calendar: cal).first?.duration, 4 * block)
        // 30 min + the 3-minute pad spills into a second block (a real guide never jams a 30-min show into one 30-min slot).
        XCTAssertEqual(GuideGenerator.schedule(for: channel("c", minutes: 30), day: date(2026, 1, 1), calendar: cal).first?.duration, 2 * block)
        XCTAssertEqual(GuideGenerator.schedule(for: channel("d", minutes: 27), day: date(2026, 1, 1), calendar: cal).first?.duration, block)
    }

    func testDSTDaysTileMidnightToMidnight() {
        for (day, hours) in [(date(2026, 3, 8), 23.0), (date(2026, 11, 1), 25.0)] {
            let slots = GuideGenerator.schedule(for: comedy, day: day, calendar: cal)
            assertTiles(slots, day)
            XCTAssertEqual(slots.reduce(0) { $0 + $1.duration }, hours * 3600)
        }
    }

    func testWindowSpanningMidnight() {
        let from = date(2026, 1, 5, 23), to = date(2026, 1, 6, 1)
        let slots = GuideGenerator.schedule(for: comedy, from: from, to: to, calendar: cal)
        XCTAssertFalse(slots.isEmpty)
        XCTAssertTrue(slots.allSatisfy { $0.end > from && $0.start < to })
        XCTAssertTrue(slots.contains { $0.start < date(2026, 1, 6) })
        XCTAssertTrue(slots.contains { $0.start >= date(2026, 1, 6) })
        XCTAssertLessThanOrEqual(slots.first!.start, from)
        XCTAssertGreaterThanOrEqual(slots.last!.end, to)
        for (a, b) in zip(slots, slots.dropFirst()) { XCTAssertEqual(a.end, b.start) }
        let full = GuideGenerator.schedule(for: comedy, day: from, calendar: cal) + GuideGenerator.schedule(for: comedy, day: to, calendar: cal)
        XCTAssertEqual(slots, full.filter { $0.end > from && $0.start < to })
    }

    func testStatus() {
        let slot = GuideGenerator.schedule(for: channel("a", minutes: 22), day: date(2026, 1, 1), calendar: cal)[0]
        XCTAssertEqual(slot.duration, block)
        XCTAssertEqual(GuideGenerator.status(of: slot, at: date(2025, 12, 31, 23, 59)), .later)
        XCTAssertEqual(GuideGenerator.status(of: slot, at: slot.start), .live)
        XCTAssertEqual(GuideGenerator.status(of: slot, at: date(2026, 1, 1, 0, 21)), .live)
        XCTAssertEqual(GuideGenerator.status(of: slot, at: date(2026, 1, 1, 0, 22)), .break)
        XCTAssertEqual(GuideGenerator.status(of: slot, at: date(2026, 1, 1, 0, 25)), .break)
        XCTAssertEqual(GuideGenerator.status(of: slot, at: slot.end), .past)
        XCTAssertEqual(GuideGenerator.status(of: slot, at: date(2026, 1, 1, 9)), .past)
    }

    /// `ProgramKey` stores a slot's start; the generator must hand the same slot back from it, on every channel and across midnight.
    func testSlotStartRoundTrip() {
        for ch in lineup {
            let from = date(2026, 1, 5, 22), to = date(2026, 1, 6, 3)
            let slots = GuideGenerator.schedule(for: ch, from: from, to: to, calendar: cal)
            XCTAssertGreaterThan(slots.count, 2)
            for s in slots {
                XCTAssertEqual(GuideGenerator.slot(on: ch, startingAt: s.start, calendar: cal), s)
                XCTAssertEqual(GuideGenerator.slot(on: ch, at: s.start, calendar: cal), s)
            }
        }
        let s = GuideGenerator.schedule(for: comedy, day: date(2026, 1, 5), calendar: cal)[3]
        XCTAssertEqual(GuideGenerator.slot(on: comedy, startingAt: s.start.addingTimeInterval(0.25), calendar: cal), s) // survived JSON
        XCTAssertNil(GuideGenerator.slot(on: comedy, startingAt: s.start.addingTimeInterval(60), calendar: cal))
    }

    // MARK: The tape: marathons that keep going, shows taking turns

    func episodes(_ show: String, _ n: Int, minutes: Double) -> [MediaItem] {
        (1...n).map { MediaItem(id: "\(show)\($0)", kind: .episode, title: "\(show) \($0)", seriesTitle: show, seriesID: show,
                                season: 1, episode: $0, runtime: minutes * 60) }
    }
    func days(_ ch: Channel, from start: Date, _ count: Int) -> [[Slot]] {
        (0..<count).map { GuideGenerator.schedule(for: ch, day: cal.date(byAdding: .day, value: $0, to: start)!, calendar: cal) }
    }
    /// Every slot is the next item of `order`, wrapping.
    func assertInSequence(_ ids: [String], _ order: [String], file: StaticString = #filePath, line: UInt = #line) {
        for (a, b) in zip(ids, ids.dropFirst()) {
            XCTAssertEqual(order.firstIndex(of: b), (order.firstIndex(of: a)! + 1) % order.count, "\(a) then \(b)", file: file, line: line)
        }
    }

    func testInOrderContinuesAcrossMidnight() {
        let smh = lineup.first { $0.id == "series:smh" }!
        XCTAssertEqual(smh.order, .inOrder)
        XCTAssertEqual(smh.items.map { "\($0.season!)-\($0.episode!)" }, ["1-1", "1-2", "1-3", "1-4", "2-1", "2-2", "2-3", "2-4"])
        let nine = Channel(id: "nine", number: 2, name: "Nine", items: episodes("N", 9, minutes: 22), order: .inOrder)
        let week = days(nine, from: date(2026, 2, 1), 6)
        XCTAssertTrue(week.allSatisfy { $0.count == 48 })
        assertInSequence(week.flatMap { $0 }.map(\.item.id), nine.items.map(\.id))   // each day carries on from the last
        XCTAssertEqual(Set(week.map { $0[0].item.id }).count, 3)   // 48 a day: three on from the day before
    }

    func testDSTDaysContinue() {
        let nine = Channel(id: "nine", number: 2, name: "Nine", items: episodes("N", 9, minutes: 22), order: .inOrder)
        for (day, count) in [(date(2026, 3, 8), 46), (date(2026, 11, 1), 50)] {
            let three = days(nine, from: cal.date(byAdding: .day, value: -1, to: day)!, 3)
            for (d, slots) in three.enumerated() { assertTiles(slots, cal.date(byAdding: .day, value: d - 1, to: day)!) }
            XCTAssertEqual(three[1].count, count)
            assertInSequence(three.flatMap { $0 }.map(\.item.id), nine.items.map(\.id))
        }
    }

    /// Where a DST change falls at local midnight, every port must agree on when that day starts, or a tape shifts for
    /// the rest of the year. Havana, 2026: March 8 has no 00:00 (it starts at 01:00, 23 hours long) and November 1's
    /// 00:00 hour comes twice (it starts at the first, 25 hours long).
    func testDayLengthsWhereDSTChangesAtMidnight() {
        var havana = Calendar(identifier: .gregorian); havana.timeZone = TimeZone(identifier: "America/Havana")!
        let dec31 = havana.startOfDay(for: havana.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 12))!)
        var want = Array(repeating: 86_400, count: 364); want[66] = 82_800; want[304] = 90_000   // March 8, November 1
        let (year, lengths) = GuideGenerator.dayLengths(dec31, havana)
        XCTAssertEqual(year, 2026); XCTAssertEqual(lengths, want)
        let nine = Channel(id: "nine", number: 2, name: "Nine", items: episodes("N", 9, minutes: 22), order: .inOrder)
        for (m, d, start, end) in [(3, 8, 1_772_946_000, 1_773_028_800), (11, 1, 1_793_505_600, 1_793_595_600)] {
            let slots = GuideGenerator.schedule(for: nine, day: havana.date(from: DateComponents(year: 2026, month: m, day: d, hour: 12))!, calendar: havana)
            XCTAssertEqual(slots.first?.start.timeIntervalSince1970, TimeInterval(start))
            XCTAssertEqual(slots.last?.end.timeIntervalSince1970, TimeInterval(end))
            for (a, b) in zip(slots, slots.dropFirst()) { XCTAssertEqual(a.end, b.start) }
        }
    }

    func testNewYearRestartsTheTape() {
        let ch = Channel(id: "nine", number: 2, name: "Nine", items: episodes("N", 9, minutes: 22), order: .inOrder)
        // The title with the smallest draw for the channel and the year.
        let start = { (y: Int) in ch.items.map(\.id).min { GuideGenerator.draw($0, StableHash.fnv1a("nine|\(y)|")) < GuideGenerator.draw($1, StableHash.fnv1a("nine|\(y)|")) } }
        XCTAssertNotEqual(start(2026), start(2027))
        let dec31 = GuideGenerator.schedule(for: ch, day: date(2026, 12, 31), calendar: cal), jan1 = GuideGenerator.schedule(for: ch, day: date(2027, 1, 1), calendar: cal)
        assertTiles(dec31, date(2026, 12, 31)); assertTiles(jan1, date(2027, 1, 1))
        XCTAssertEqual(jan1[0].item.id, start(2027))
        XCTAssertEqual(GuideGenerator.schedule(for: ch, day: date(2026, 1, 1), calendar: cal)[0].item.id, start(2026))
        // December 31 steers clear of what January 1 opens with, also where 2027 starts on the episode 2026 would end on
        // (its last slot, a program or the last part of a packed half hour, goes, and the one before runs on for it).
        for minutes in [22.0, 8] {
            var ranOn = 0
            for n in 0..<8 {
                let two = Channel(id: "two\(n)", number: 2, name: "Two", items: episodes("T", 2, minutes: minutes), order: .inOrder)
                let eve = GuideGenerator.schedule(for: two, day: date(2026, 12, 31), calendar: cal)
                assertTiles(eve, date(2026, 12, 31))
                XCTAssertNotEqual(eve.last!.item.id, GuideGenerator.schedule(for: two, day: date(2027, 1, 1), calendar: cal)[0].item.id, "\(minutes) \(n)")
                if eve.last!.duration > eve[eve.count - 3].duration { ranOn += 1 }
            }
            XCTAssertTrue((1..<8).contains(ranOn), "\(minutes): \(ranOn)")
        }
    }

    /// What the tape can't fit before midnight is an encore of the day, else the last slot runs on; the rest stays in order.
    func testEncoreFillsTheEveningGap() {
        let items = episodes("L", 7, minutes: 85) + [MediaItem(id: "L8", kind: .episode, title: "L 8", seriesTitle: "L", seriesID: "L",
                                                                season: 1, episode: 8, runtime: 22 * 60)]
        let ch = Channel(id: "encore", number: 2, name: "Encore", items: items, order: .inOrder), order = items.map(\.id)
        let week = days(ch, from: date(2026, 3, 5), 6)
        var aired: [String] = [], encores = 0
        for (d, slots) in week.enumerated() {
            assertTiles(slots, cal.date(byAdding: .day, value: d, to: date(2026, 3, 5))!)
            XCTAssertTrue(slots.allSatisfy { $0.duration >= $0.item.runtime })
            let ids = slots.map(\.item.id), n = ids.count
            if order.firstIndex(of: ids[n - 1]) != (order.firstIndex(of: ids[n - 2])! + 1) % order.count {   // an encore
                encores += 1
                XCTAssertTrue(ids.dropLast().contains(ids[n - 1]))
                if d + 1 < week.count { XCTAssertNotEqual(ids[n - 1], week[d + 1][0].item.id) }
                aired += ids.dropLast()
            } else { aired += ids }
        }
        XCTAssertGreaterThan(encores, 0)
        assertInSequence(aired, order)
        // Nothing short enough for the gap: the last slot runs on.
        let eight = Channel(id: "eight", number: 2, name: "Eight", items: episodes("E", 8, minutes: 85), order: .inOrder)
        let dst = GuideGenerator.schedule(for: eight, day: date(2026, 3, 8), calendar: cal)
        XCTAssertEqual(dst.count, 15)
        XCTAssertEqual(dst.last!.duration, 120 * 60)
    }

    func testLongItemsAreSkippedOnTheTape() {
        let alien = MediaItem(id: "a", kind: .movie, title: "Alien", year: 1979, runtime: 116 * 60)
        let cuts = Channel(id: "cuts", number: 2, name: "cuts", items: [alien, MediaItem(id: "b", kind: .movie, title: "Alien", year: 1979, runtime: 115 * 60)], order: .inOrder)
        let stuck = Channel(id: "stuck", number: 2, name: "stuck", items: [alien, MediaItem(id: "huge", kind: .movie, title: "Huge", year: 1990, runtime: 30 * 3600)], order: .inOrder)
        for ch in [cuts, stuck] {
            for (d, slots) in days(ch, from: date(2026, 1, 1), 4).enumerated() {
                assertTiles(slots, date(2026, 1, 1 + d))
                XCTAssertEqual(slots.count, 12, ch.id)
            }
        }
    }

    /// Shuffle on episodes of two or more shows: A, B, C, D, A, B... (shows by name), each show in order, across days.
    func testShowsTakeTurns() {
        let a = episodes("A", 5, minutes: 22), b = episodes("B", 2, minutes: 22), c = episodes("C", 1, minutes: 44), d = episodes("D", 3, minutes: 8)
        let ch = Channel(id: "turns", number: 2, name: "Turns", items: [a[3], d[2], b[1], a[0], c[0], d[0], a[4], b[0], a[1], d[1], a[2]])
        XCTAssertTrue(GuideGenerator.takesTurns(ch))
        let next = ["A": "B", "B": "C", "C": "D", "D": "A"], show = { (s: Slot) in s.item.seriesID! }
        var all: [Slot] = []
        for (n, day) in days(ch, from: date(2026, 3, 1), 6).enumerated() {
            assertTiles(day, date(2026, 3, 1 + n))
            XCTAssertTrue([47, 48].contains(day.count), "\(day.count) slots")
            // An encore ends a day out of turn.
            all += day.count > 1 && next[show(day[day.count - 2])] != show(day[day.count - 1]) ? Array(day.dropLast()) : day
        }
        for (x, y) in zip(all, all.dropFirst()) { XCTAssertEqual(show(y), next[show(x)], "\(x.item.id) then \(y.item.id)") }
        for (x, y) in zip(all, all.dropFirst()) where show(x) == "D" { XCTAssertEqual(x.duration, 8 * 60); XCTAssertEqual(y.start, x.end) }   // D's shorts share with A
        for (sh, eps) in [("A", a), ("B", b), ("C", c), ("D", d)] { assertInSequence(all.filter { show($0) == sh }.map(\.item.id), eps.map(\.id)) }
    }

    func testTakesTurnsNeedsTwoShowsOfEpisodes() {
        var shuffle = lineup.first { $0.id == "genre:Drama:tv" }!.definition; shuffle.order = .shuffle
        let drama = ChannelBuilder.channels([shuffle], in: demo)[0]
        XCTAssertFalse(GuideGenerator.takesTurns(drama))   // one show on Shuffle: the daily shuffle
        XCTAssertNotEqual(GuideGenerator.schedule(for: drama, day: date(2026, 1, 5), calendar: cal).map(\.item.id),
                          GuideGenerator.schedule(for: drama, day: date(2026, 1, 6), calendar: cal).map(\.item.id))
        XCTAssertFalse(lineup.filter(\.isMovies).contains(where: GuideGenerator.takesTurns))
        // The holiday channel never runs on the tape, In order or not: Christmas Day airs Christmas films only.
        let films = (0..<4).flatMap { i in [MediaItem(id: "x\(i)", kind: .movie, title: "X\(i)", runtime: 5400, overview: "Santa Claus is stuck in the chimney."),
                                            MediaItem(id: "h\(i)", kind: .movie, title: "H\(i)", genres: ["Horror"], runtime: 5400)] }
        let festive = Channel(definition: ChannelDefinition(id: "holiday", number: 2, name: "Holiday", tag: "", rule: [.holiday], order: .inOrder), items: films)
        XCTAssertTrue(GuideGenerator.schedule(for: festive, day: date(2026, 12, 25), calendar: cal).allSatisfy { $0.item.id.hasPrefix("x") })
    }

    /// An automatic channel whose episodes are all one show's plays them In order, round and round like a marathon: a
    /// genre shelf only that show has, and the TV lead channels. Two shows still take turns on Shuffle, films still
    /// shuffle, and the viewer's own Shuffle (an edit) still airs one show at random.
    func testOneShowChannelsPlayInOrder() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)   // 2027-01-15
        let y = Calendar(identifier: .gregorian).component(.year, from: now)
        func ep(_ show: String, _ n: Int, year: Int, added: Date?, _ genres: [String]) -> MediaItem {
            MediaItem(id: "\(show)\(n)", kind: .episode, title: "\(show) \(n)", seriesTitle: show, seriesID: show, season: 1, episode: n,
                      year: year, genres: genres, runtime: 1320, addedAt: added)
        }
        let bowl = [2, 5, 3, 1, 4].map { ep("Bowl", $0, year: y, added: now, ["Mini-Series", "Sport"]) }   // handed over out of order
        let pins = (1...4).map { ep("Pins", $0, year: 1962, added: nil, ["Sport"]) }
        let films = (1...4).map { MediaItem(id: "f\($0)", kind: .movie, title: "F\($0)", year: 1990, genres: ["Sport"], runtime: 5400) }
        let lib = bowl + pins + films
        let chans = ChannelBuilder.channels(ChannelBuilder.automaticChannels(from: lib, now: now), in: lib, now: now)
        func ch(_ id: String) -> Channel { chans.first { $0.id == id } ?? { XCTFail("missing \(id)"); return chans[0] }() }
        // One show: the Mini-Series shelf, New This Season and Fresh Episodes (Bowl), Front Porch (Pins).
        for id in ["genre:Mini-Series:tv", "lead:new-tv", "lead:just-added-tv", "lead:classic-tv"] { XCTAssertEqual(ch(id).order, .inOrder, id) }
        XCTAssertEqual(ch("genre:Sport:tv").order, .shuffle)   // two shows: they take turns
        XCTAssertTrue(GuideGenerator.takesTurns(ch("genre:Sport:tv")))
        for id in ["genre:Sport:movies", "lead:unwatched", "year:1990"] { XCTAssertEqual(ch(id).order, .shuffle, id) }
        // Episode after episode, across midnight: E1, E2, E3, E4, E5, E1...
        let mini = ch("genre:Mini-Series:tv"), eps = (1...5).map { "Bowl\($0)" }
        XCTAssertEqual(mini.items.map(\.id), eps)
        let week = days(mini, from: date(2027, 1, 15), 3)
        XCTAssertTrue(week.allSatisfy { $0.count == 48 })
        assertInSequence(week.flatMap { $0 }.map(\.item.id), eps)
        // The demo's Drama and Crime TV shelves are Precinct 9 alone; Comedy's are two shows.
        XCTAssertEqual(["genre:Drama:tv", "genre:Crime:tv", "genre:Comedy:tv"].map { id in lineup.first { $0.id == id }?.order }, [.inOrder, .inOrder, .shuffle])

        // The viewer's Shuffle wins: a new draw each day. A rename alone leaves the order automatic (the app stores an
        // edit's order only once the viewer sets it, `AppModel.updateChannel`).
        var shuffle = mini.definition; shuffle.order = .shuffle
        let mine = ChannelBuilder.channels([shuffle], in: lib, now: now)[0]
        XCTAssertFalse(GuideGenerator.isContinuous(mine))
        let two = days(mine, from: date(2027, 1, 15), 2).map { $0.map(\.item.id) }
        XCTAssertNotEqual(two[0], two[1])
        var renamed = mini.definition; renamed.name = "Ten Pins"
        XCTAssertEqual(ChannelBuilder.channels([renamed], in: lib, now: now)[0].order, .inOrder)
    }

    // MARK: New titles: a day depends only on what was there when it began

    /// A film, or episode `n` of `show`, added at `added`.
    func title(_ id: String, _ show: String? = nil, _ n: Int = 0, minutes: Int = 22, _ added: Date?) -> MediaItem {
        MediaItem(id: id, kind: show == nil ? .movie : .episode, title: id, seriesTitle: show, seriesID: show, season: show.map { _ in 1 }, episode: show.map { _ in n },
                  year: 1980 + n, genres: ["G"], runtime: TimeInterval(minutes * 60), addedAt: added)
    }

    /// Up to 30 titles more, dated from the day's first second on, change no slot of it on any channel but the ones that are
    /// there to show them, whatever the library: one show or five, a second one that turns a marathon into shows taking
    /// turns, films, short programs, episodes in the middle of a show. From the day after, a pool is what it would be had
    /// they always been there, and the tape comes round to each.
    func testNewTitlesMoveNothingToday() {
        for seed in 0..<40 {
            var g = SeededGenerator(seed: "new titles \(seed)")
            func some(_ r: ClosedRange<Int>) -> Int { Int.random(in: r, using: &g) }
            let day = [date(2026, 1, 1), date(2026, 3, 8), date(2026, 5, 17), date(2026, 12, 31)][seed % 4], shows = 1 + seed % 5
            func old() -> Date? { some(0...2) == 0 ? nil : day.addingTimeInterval(-TimeInterval(some(1...300 * 86_400))) }
            var lib = (0..<some(4...20)).map { title("f\($0)", minutes: some(60...170), old()) }
            for s in 0..<shows { let m = [7, 22, 44][some(0...2)]; lib += (1...some(4...12)).map { title("S\(s)e\($0)", "S\(s)", $0 * 2, minutes: m, old()) } }
            var all = lib
            for k in 0..<some(1...30) {
                let at = k == 0 ? day : day.addingTimeInterval(TimeInterval(some(0...40 * 3600))), s = "S\(some(0...shows))"
                all.insert(some(0...1) == 0 ? title("n\(k)", minutes: some(60...170), at) : title("n\(k)", s, some(1...25), minutes: some(5...50), at), at: some(0...all.count))
            }
            func lineup(_ lib: [MediaItem]) -> [Channel] {
                let rules: [(String, [RuleChip], PlayOrder)] = [
                    ("lead:just-added", [.addedWithin(days: 60), .movies], .shuffle), ("lead:unwatched", [.unwatched, .movies], .shuffle), ("newest", [.movies], .newestFirst),
                    ("films", [.movies], .shuffle), ("genre:G:tv", [.tv], .shuffle), ("custom:mix", [.genre("G")], .shuffle), ("series:S0", [.series(id: "S0", title: "S0")], .inOrder)]
                return rules.enumerated().compactMap { n, r in
                    var d = ChannelDefinition(id: r.0, number: n, name: r.0, tag: "", rule: r.1, order: r.2, isCustom: r.0.hasPrefix("custom:"))
                    if r.0 == "genre:G:tv", ChannelBuilder.isOneShow(lib.filter { $0.kind == .episode }) { d.order = .inOrder }   // as `automaticChannels` has it
                    return ChannelBuilder.channels([d], in: lib, now: day.addingTimeInterval(20 * 3600)).first
                }
            }
            let was = GuideGenerator.schedule(lineup: lineup(lib), day: day, calendar: cal), lineup = lineup(all)
            let today = GuideGenerator.schedule(lineup: lineup, day: day, calendar: cal), later = cal.date(byAdding: .day, value: 2, to: day)!
            for ch in lineup {
                assertTiles(today[ch.id]!, day)
                if ChannelBuilder.airsSameDay(ch.definition) { continue }
                XCTAssertEqual(today[ch.id], was[ch.id], "\(seed) \(ch.id)")
                if GuideGenerator.isContinuous(ch) {
                    let turns = Dictionary(grouping: ch.items, by: \.seriesID).values.map(\.count).max()! * (ch.order == .inOrder ? 1 : shows + 1)
                    XCTAssertEqual(Set(days(ch, from: later, turns / 24 + 1).joined().map(\.item.id)), Set(ch.items.map(\.id)), "\(seed) \(ch.id)")
                } else {
                    let undated = Channel(definition: ch.definition, items: ch.items.map { $0.with(watched: false, addedAt: nil, seriesID: $0.seriesID, favorite: false) })
                    XCTAssertEqual(days(ch, from: later, 1)[0].map(\.item.id), days(undated, from: later, 1)[0].map(\.item.id), "\(seed) \(ch.id)")
                }
            }
        }
    }

    /// A new last episode follows the last there was, before the show starts over, from the day after it came: on a marathon
    /// and where shows take turns, also when the old last one had just aired at midnight.
    func testNewLastEpisodeAirsInItsPlace() {
        let day = date(2026, 5, 17)
        for others in [[], episodes("A", 5, minutes: 22)] {
            var atTheEnd = 0
            for n in 4...30 {
                let eps = (1...n + 1).map { title("N\($0)", "N", $0, $0 > n ? day.addingTimeInterval(15 * 3600) : nil) }, order = eps.map(\.id)
                let ch = { Channel(id: "n\(n)", number: 2, name: "N", items: others + $0, order: others.isEmpty ? .inOrder : .shuffle) }
                let three = days(ch(eps), from: day, 3), ids = three.map { $0.filter { $0.item.seriesID == "N" }.map(\.item.id) }
                XCTAssertEqual(three[0], days(ch(eps.dropLast()), from: day, 1)[0])
                assertInSequence([ids[0].last!] + ids[1] + ids[2], order)
                if ids[0].last == order[n - 1] { atTheEnd += 1; XCTAssertEqual(ids[1][0], order[n]) }
            }
            XCTAssertGreaterThan(atTheEnd, 0)
        }
    }

    /// A new show joins the turns the day after it came, with its first episode; the others go on where they were. So does
    /// the one show of a channel that turns from a marathon into shows taking turns that way.
    func testNewShowJoinsTheTurnsNextDay() {
        let day = date(2026, 5, 17), a = episodes("A", 7, minutes: 22), d = episodes("D", 5, minutes: 22)
        let c = (1...6).map { title("C\($0)", "C", $0, day.addingTimeInterval(15 * 3600)) }
        for old in [a + d, a] {
            let two = days(Channel(id: "t", number: 2, name: "T", items: c + old), from: day, 2)
            XCTAssertEqual(two[0], days(Channel(id: "t", number: 2, name: "T", items: old, order: old == a ? .inOrder : .shuffle), from: day, 1)[0])
            for show in [a, d] where old.contains(show[0]) { assertInSequence(two.joined().map(\.item.id).filter(show.map(\.id).contains), show.map(\.id)) }
            let tomorrow = two[1].map(\.item), next = old == a ? ["A": "C", "C": "A"] : ["A": "C", "C": "D", "D": "A"]
            for (x, y) in zip(tomorrow, tomorrow.dropFirst()) { XCTAssertEqual(y.seriesID, next[x.seriesID!], "\(x.id) then \(y.id)") }
            let new = tomorrow.filter { $0.seriesID == "C" }.map(\.id)
            XCTAssertEqual(new[0], "C1"); assertInSequence(new, c.map(\.id))
        }
    }

    /// A server set up today has a full guide today, and goes on from it tomorrow. A channel with fewer than four titles this
    /// morning airs a new one the same day too, as do the "what's new" channels and the lists; one with four doesn't. And
    /// two channels of one new show (its marathon, a genre's) don't both begin at its first episode, also when it came one
    /// episode a day: they would air the same all year.
    func testNewLibraryAirsToday() {
        let day = date(2026, 5, 17), now = day.addingTimeInterval(20 * 3600)
        let lib = (1...8).flatMap { n in [title("f\(n)", minutes: 100, day.addingTimeInterval(Double(n) * 3600)), title("N\(n)", "N", n, day.addingTimeInterval(Double(n) * 3600))] }
        let chans = ChannelBuilder.channels(ChannelBuilder.automaticChannels(from: lib, now: now), in: lib, now: now), out = GuideGenerator.schedule(lineup: chans, day: day, calendar: cal)
        XCTAssertGreaterThan(chans.count, 4)
        for ch in chans { assertTiles(out[ch.id]!, day); XCTAssertGreaterThanOrEqual(Set(out[ch.id]!.map(\.item.id)).count, 4, ch.id) }
        assertInSequence(days(chans.first { $0.id == "series:N" }!, from: day, 3).joined().map(\.item.id), (1...8).map { "N\($0)" })
        for (old, rule, airs) in [(3, [], true), (4, [], false), (4, [RuleChip.addedWithin(days: 60)], true), (4, [.playlist(id: "p", title: "P")], true)] {
            let ch = Channel(definition: ChannelDefinition(id: "c", number: 2, name: "C", tag: "", rule: rule), items: Array(lib.prefix(1)) + (0..<old).map { title("old\($0)", minutes: 100, nil) })
            XCTAssertEqual(days(ch, from: day, 1)[0].contains { $0.item.id == "f1" }, airs, "\(old) \(rule)")
            XCTAssertTrue(days(ch, from: day, 2)[1].contains { $0.item.id == "f1" })
        }
        let daily = (1...8).map { title("N\($0)", "N", $0, day.addingTimeInterval(Double($0 - 9) * 86_400)) }
        XCTAssertGreaterThan(Set((0..<20).map { days(Channel(id: "n\($0)", number: 2, name: "N", items: daily, order: .inOrder), from: day, 1)[0][0].item.id }).count, 1)
    }

    /// Neither a new channel nor another number moves what the others air.
    func testNewChannelMovesNothingToday() {
        let day = date(2026, 5, 17), old = conflictLineup, was = GuideGenerator.schedule(lineup: old, day: day, calendar: cal)
        let new = Channel(id: "a", number: 2, name: "A", items: old[0].items.prefix(3) + [title("n", minutes: 95, day.addingTimeInterval(36_000))])
        let now = GuideGenerator.schedule(lineup: [new] + old.enumerated().map { n, ch in
            var d = ch.definition; d.number = 40 - n
            return Channel(definition: d, items: ch.items)
        }, day: day, calendar: cal)
        for ch in old { XCTAssertEqual(now[ch.id], was[ch.id], ch.id) }
    }

    /// On Shuffle a film more or less moves only what airs after it that day.
    func testAFilmMovesOnlyWhatFollows() {
        let films = (0..<40).map { title("f\($0)", minutes: 60 + $0, nil) }
        for n in 0..<20 {
            let two = [films, films.filter { $0.id != "f\(n)" }].map { days(Channel(id: "films", number: 2, name: "F", items: $0), from: date(2026, 5, 17), 1)[0] }
            let at = two[0].firstIndex { $0.item.id == "f\(n)" } ?? two[0].count - 1   // (the last slot steers clear of tomorrow's openers)
            XCTAssertEqual(two[0].prefix(at), two[1].prefix(at))
        }
    }

    // MARK: One program on one channel at a time

    /// For every pair of slots on different channels with the same film or episode, the airing windows don't overlap.
    func overlaps(_ out: [String: [Slot]]) -> [String] {
        var byKey: [String: [(ch: String, s: Slot)]] = [:]
        for (id, slots) in out { for s in slots { byKey[GuideGenerator.repeatKey(s.item), default: []].append((id, s)) } }
        var found: [String] = []
        for (k, ws) in byKey {
            for i in ws.indices { for j in ws.indices where j > i && ws[i].ch != ws[j].ch
                && ws[i].s.start < ws[j].s.itemEnd && ws[j].s.start < ws[i].s.itemEnd { found.append("\(k) on \(ws[i].ch) and \(ws[j].ch)") } }
        }
        return found
    }
    /// Five films: a shuffle day's last slot steers clear of the one before it and of tomorrow's two openers, so four
    /// would leave it only the film the other channel may be airing then.
    var conflictLineup: [Channel] {
        let films = (1...5).map { MediaItem(id: "f\($0)", kind: .movie, title: "F\($0)", year: 1990, runtime: 95 * 60) }
        return [Channel(id: "x1", number: 10, name: "X1", items: films), Channel(id: "x2", number: 11, name: "X2", items: films),
                lineup.first { $0.id == "series:smh" }!, comedy]
    }

    func testLineupNeverAirsOneThingTwiceAtOnce() {
        for d in 0..<7 { XCTAssertEqual(overlaps(GuideGenerator.schedule(lineup: conflictLineup, day: date(2026, 1, 5 + d), calendar: cal)), []) }
        // The demo library is too small for every channel to find a free film every hour (its year, people and holiday
        // channels hold a handful, all on other channels at once, and then the first blocked one airs): the lineup pass
        // still takes out most of what the channels' own days would overlap.
        var solo = 0, shared = 0
        for d in 0..<7 {
            let day = date(2026, 1, 5 + d)
            shared += overlaps(GuideGenerator.schedule(lineup: lineup, day: day, calendar: cal)).count
            solo += overlaps(Dictionary(uniqueKeysWithValues: lineup.map { ($0.id, GuideGenerator.schedule(for: $0, day: day, calendar: cal)) })).count
        }
        XCTAssertLessThan(shared * 2, solo, "\(shared) overlaps in the lineup, \(solo) solo")
        // Two In order marathons of one show that start alike both air it: neither gives way.
        let smh = lineup.first { $0.id == "series:smh" }!
        let twin = (0..<200).map { Channel(id: "custom:\($0)", number: 90, name: "Twin", items: smh.items, order: .inOrder) }.first { twin in
            let first = [smh, twin].map { GuideGenerator.schedule(for: $0, day: date(2026, 1, 1), calendar: cal)[0].item.id }
            return first[0] == first[1]
        }!
        let two = [smh, twin]
        XCTAssertFalse(overlaps(GuideGenerator.schedule(lineup: two, day: date(2026, 1, 5), calendar: cal)).isEmpty)
    }

    /// Through the lineup too, nothing airs twice in a row across midnight while a channel has anything else that fits:
    /// not where another channel airs a shuffle day's first pick at midnight, not where every other film that fits the
    /// re-picked last slot is on another channel, and not where a turns channel swaps in its day's first episode.
    func testLineupNeverRepeatsAcrossMidnight() {
        let key = GuideGenerator.repeatKey, lineup = self.lineup
        func day(_ d: Int) -> [String: [Slot]] { GuideGenerator.schedule(lineup: lineup, day: cal.date(byAdding: .day, value: d, to: date(2026, 1, 1))!, calendar: cal) }
        var repeats: [String] = [], tonight = day(0)
        for d in 1...60 {
            let next = day(d)
            for ch in lineup where Set(ch.items.filter { GuideGenerator.slotLength($0) <= 82_800 }.map(key)).count > 1 {
                if let a = tonight[ch.id]?.last, let b = next[ch.id]?.first, key(a.item) == key(b.item) { repeats.append("\(ch.id) before day \(d) \(b.item.id)") }
            }
            tonight = next
        }
        XCTAssertEqual(repeats, [])
        // The marathon airs the turns channel's first A episode at midnight: C1 can't swap in when it ended the night before.
        let m5 = Channel(id: "m5", number: 2, name: "M5", items: episodes("A", 9, minutes: 22), order: .inOrder)
        let t5 = Channel(id: "t5", number: 3, name: "T5", items: episodes("A", 9, minutes: 22) + episodes("C", 1, minutes: 22))
        let jan2 = GuideGenerator.schedule(lineup: [m5, t5], day: date(2026, 1, 2), calendar: cal)["t5"]!
        let jan3 = GuideGenerator.schedule(lineup: [m5, t5], day: date(2026, 1, 3), calendar: cal)["t5"]!
        XCTAssertNotEqual(jan2.last!.item.id, jan3.first!.item.id)
        // Two films: the last slot steers clear of tomorrow's first only (both would leave it nothing), so it never repeats.
        for order in [PlayOrder.shuffle, .newestFirst] {
            let films = (1...2).map { MediaItem(id: "f\($0)", kind: .movie, title: "F\($0)", year: 1990, runtime: 95 * 60) }
            let two = Channel(id: "two", number: 4, name: "Two", items: films, order: order)
            let nights = (0...30).map { GuideGenerator.schedule(for: two, day: cal.date(byAdding: .day, value: $0, to: date(2026, 1, 1))!, calendar: cal) }
            XCTAssertEqual(zip(nights, nights.dropFirst()).filter { $0.last!.item.id == $1.first!.item.id }.count, 0, "\(order)")
        }
    }

    func testTurnsSwapKeepsEachShowInOrder() {
        for d in 0..<7 {
            let day = date(2026, 1, 5 + d)
            let alone = GuideGenerator.schedule(for: comedy, day: day, calendar: cal)
            let shared = GuideGenerator.schedule(lineup: conflictLineup, day: day, calendar: cal)[comedy.id]!
            XCTAssertEqual(alone.map(\.item.id).sorted(), shared.map(\.item.id).sorted())
            let body = Array(shared.dropLast())   // the encore, if any, excluded
            for show in Set(comedy.items.map(GuideGenerator.showKey)) {
                let order = comedy.items.filter { GuideGenerator.showKey($0) == show }.sorted(by: ChannelBuilder.episodeOrder).map(\.id)
                assertInSequence(body.filter { GuideGenerator.showKey($0.item) == show }.map(\.item.id), order)
            }
        }
    }

    func testFreshChannelsComeLast() {
        let director = lineup.first { $0.id.hasPrefix("director:") }!
        let fresh = Channel(definition: ChannelDefinition(id: "custom:new", number: 1, name: "New", tag: "", rule: [.addedWithin(days: 30)]), items: [director.items[0]])
        // Unwatched too: its items are the signed-in user's watched state.
        let unseen = Channel(definition: ChannelDefinition(id: "custom:unseen", number: 1, name: "Unseen", tag: "", rule: [.unwatched, .movies]), items: [director.items[1]])
        for d in 0..<3 {
            let day = date(2026, 1, 5 + d)
            XCTAssertEqual(GuideGenerator.schedule(lineup: [director, fresh, unseen], day: day, calendar: cal)[director.id],
                           GuideGenerator.schedule(for: director, day: day, calendar: cal))
        }
    }

    /// The guide finds a lineup-day's slots by exact start and by instant, across midnight.
    func testLineupLookupsAgree() {
        let lineup = self.lineup, from = date(2026, 1, 5, 22), to = date(2026, 1, 6, 3)
        let days = [date(2026, 1, 5), date(2026, 1, 6)].map { GuideGenerator.schedule(lineup: lineup, day: $0, calendar: cal) }
        func lookup(_ ch: Channel, _ t: Date) -> [Slot] { days[cal.startOfDay(for: t) < date(2026, 1, 6) ? 0 : 1][ch.id] ?? [] }
        for ch in lineup {
            let slots = (days[0][ch.id]! + days[1][ch.id]!).filter { $0.end > from && $0.start < to }
            XCTAssertGreaterThan(slots.count, 2)
            for (a, b) in zip(slots, slots.dropFirst()) { XCTAssertEqual(a.end, b.start, ch.id) }
            for s in slots {
                XCTAssertEqual(lookup(ch, s.start).first { abs($0.start.timeIntervalSince(s.start)) < 1 }, s)
                XCTAssertEqual(lookup(ch, s.start).first { $0.start <= s.start && s.start < $0.end }, s)
            }
        }
    }

    // MARK: ChannelBuilder

    func testAutomaticLineup() {
        let defs = ChannelBuilder.automaticChannels(from: demo)
        XCTAssertEqual(defs, ChannelBuilder.automaticChannels(from: demo))
        XCTAssertEqual(defs.map(\.id), lineup.map(\.id))            // every automatic channel has something to air

        // Numbers: each once and in order, the front channels' always the same, the rest from 10.
        let nums = defs.map(\.number)
        XCTAssertEqual(nums, nums.sorted()); XCTAssertEqual(Set(nums).count, nums.count)
        XCTAssertEqual(nums.filter { $0 < 10 }, [4, 5, 7])   // Just Added, Unwatched and the holiday's films
        XCTAssertLessThan(nums.last!, 310)

        // Lead channels first (the demo library is 1978–1999 with movies added over the last ~120 days, none watched →
        // only Just Added and Unwatched).
        XCTAssertEqual(defs.first?.id, "lead:just-added")
        XCTAssertEqual(defs.first?.name, "Just Added")
        XCTAssertEqual(defs[1].id, "lead:unwatched")
        XCTAssertFalse(defs.contains { $0.id == "lead:new-movies" })
        // The rest is scattered, not alphabetical, but identical on every call.
        let restNames = defs.dropFirst().map(\.name)
        XCTAssertNotEqual(restNames, restNames.sorted())
        XCTAssertEqual(restNames, ChannelBuilder.automaticChannels(from: demo).dropFirst().map(\.name))

        func def(_ id: String) -> ChannelDefinition { defs.first { $0.id == id } ?? { XCTFail("missing \(id)"); return defs[0] }() }
        // Split genre with retro names: lots of comedy films and lots of comedy episodes.
        let cm = def("genre:Comedy:movies"), ct = def("genre:Comedy:tv")
        XCTAssertEqual([cm.name, cm.tag], ["Funny Business", "Comedy films, 80s–90s"])
        XCTAssertEqual(cm.rule, [.genre("Comedy"), .years(1980, 1999), .movies])
        XCTAssertEqual([ct.name, ct.tag], ["Studio Audience", "Sitcoms, 80s–90s"])
        XCTAssertEqual(ct.rule, [.genre("Comedy"), .years(1980, 1994), .tv])   // decade floor to the latest year
        XCTAssertFalse(defs.contains { $0.id == "genre:Comedy" })
        // Never mixed: Sci-Fi is films only (a films shelf); Crime is episodes plus two films, too few for a films shelf.
        let sf = def("genre:Sci-Fi:movies"), crime = def("genre:Crime:tv")
        XCTAssertEqual([sf.name, sf.tag], ["Final Frontier", "Sci-fi films, 80s–90s"])
        XCTAssertEqual(sf.rule, [.genre("Sci-Fi"), .years(1980, 1997), .movies])
        XCTAssertEqual(crime.name, "Gumshoe")
        XCTAssertFalse(defs.contains { ["genre:Crime", "genre:Crime:movies", "genre:Sci-Fi", "genre:Sci-Fi:tv"].contains($0.id) })
        XCTAssertTrue(ChannelBuilder.resolve(crime, in: demo).allSatisfy { $0.kind == .episode })
        for d in defs {   // no automatic channel airs films and TV together
            let kinds = Set(ChannelBuilder.resolve(d, in: demo).map(\.kind))
            XCTAssertEqual(kinds.count, 1, d.id)
        }
        // Marathons, directors, actors, years.
        let smh = def("series:smh")
        XCTAssertEqual([smh.name, smh.tag], ["Strip Mall Heroes", "Marathon"]); XCTAssertEqual(smh.order, .inOrder)
        XCTAssertEqual(smh.rule, [.series(id: "smh", title: "Strip Mall Heroes")])
        XCTAssertEqual(defs.filter { $0.id.hasPrefix("series:") }.count, 3)
        XCTAssertEqual(Set(defs.filter { $0.id.hasPrefix("director:") }.map(\.name)), ["Dusty Calhoun", "Len Okonkwo", "Marguerite Vole"])
        XCTAssertEqual(def("director:Marguerite Vole").rule, [.director("Marguerite Vole"), .movies]); XCTAssertEqual(def("director:Marguerite Vole").tag, "Director")
        XCTAssertEqual(Set(defs.filter { $0.id.hasPrefix("actor:") }.map(\.name)), ["Dolores Finch", "Kip Navarro", "Rex Tallow"])
        XCTAssertEqual(def("actor:Rex Tallow").rule, [.actor("Rex Tallow"), .movies]); XCTAssertEqual(def("actor:Rex Tallow").tag, "Actor")
        XCTAssertEqual(defs.filter { $0.id.hasPrefix("year:") }.map { [$0.id, $0.name, $0.tag] }, [["year:1985", "Class of ’85", "Films from 1985"]])
        XCTAssertEqual(def("year:1985").rule, [.year(1985), .movies])
        XCTAssertTrue(defs.allSatisfy { !$0.isCustom && $0.trailerBreaks })

        // Thresholds and edge cases.
        XCTAssertEqual(ChannelBuilder.channels(from: demo, minItems: 10).map(\.id).filter { !$0.hasPrefix("genre:") }, ["lead:just-added", "lead:unwatched"])   // all 20 films
        XCTAssertTrue(ChannelBuilder.channels(from: demo, minItems: 10).contains { $0.id == "genre:Comedy:tv" })   // too few films for a films shelf: TV only
        XCTAssertEqual(ChannelBuilder.channels(from: demo, minItems: 1000), [])
        XCTAssertEqual(ChannelBuilder.channels(from: []), [])
        let noID = (1...4).map { (i: Int) in MediaItem(id: "n\(i)", kind: .episode, title: "e\(i)", seriesTitle: "Orphan Show", episode: i, runtime: 1) }
        XCTAssertEqual(ChannelBuilder.channels(from: noID).map(\.id), ["series:Orphan Show"])
    }

    /// A channel that comes or goes leaves the others their numbers, but for a few that met on one.
    func testNumbersStayPut() {
        let lib = (0..<440).map { MediaItem(id: "f\($0)", kind: .movie, title: "Film \($0)", genres: ["Genre \($0 / 4)"], runtime: 5400) }
        func numbers(_ items: [MediaItem]) -> [String: Int] {
            Dictionary(uniqueKeysWithValues: ChannelBuilder.automaticChannels(from: items).map { ($0.id, $0.number) })
        }
        let all = numbers(lib)
        XCTAssertEqual(all.count, 111)   // 110 genres and Unwatched
        let moved = (0..<110).map { g in numbers(lib.filter { $0.genres != ["Genre \(g)"] }).filter { all[$0.key] != $0.value }.count }
        XCTAssertLessThan(moved.reduce(0, +), 110)
        XCTAssertLessThan(moved.max()!, 10)
    }

    func testYearChannelsCappedAtThreeBiggest() {
        var lib: [MediaItem] = []
        for (y, n) in [(1979, 4), (1985, 6), (1988, 5), (1992, 4), (2005, 7)] {
            for i in 0..<n { lib.append(MediaItem(id: "\(y)-\(i)", kind: .movie, title: "\(y) \(i)", year: y, runtime: 5400)) }
        }
        let years = ChannelBuilder.automaticChannels(from: lib).filter { $0.id.hasPrefix("year:") }
        XCTAssertEqual(Set(years.map(\.id)), ["year:1985", "year:1988", "year:2005"])
        XCTAssertEqual(Set(years.map(\.name)), ["Class of ’05", "Class of ’85", "Class of ’88"])   // scattered, so compare as a set
    }

    func testResolveHonoursEveryChip() {
        func items(_ rule: [RuleChip], order: PlayOrder = .shuffle) -> [MediaItem] {
            ChannelBuilder.resolve(ChannelDefinition(id: "t", number: 1, name: "t", tag: "", rule: rule, order: order), in: demo)
        }
        XCTAssertEqual(Set(items([.genre("Horror")]).map(\.id)), ["m1", "m6", "m11", "m15", "m19"])
        let nineties: Set<String> = ["m5", "m7", "m8", "m12", "m17", "m18"]
        let ninetiesEps = Set(demo.filter { $0.seriesID == "smh" || $0.seriesID == "p9" }.map(\.id))
        XCTAssertEqual(Set(items([.years(1990, 1995)]).map(\.id)), nineties.union(ninetiesEps))
        XCTAssertEqual(Set(items([.director("Len Okonkwo")]).map(\.id)), ["m3", "m9", "m14", "m20"])
        XCTAssertEqual(items([.actor("Bea Saltonstall")]).map(\.id), ["m2", "m5", "m9"])
        XCTAssertEqual(items([.series(id: "p9", title: "Precinct 9 at Nine")]).count, 8)
        XCTAssertEqual(Set(items([.series(id: "smh", title: "Precinct 9 at Nine")]).compactMap(\.seriesID)), ["smh"])   // id wins when an item has it
        XCTAssertEqual(items([.series(id: "nope", title: "Precinct 9 at Nine")]).count, 8)       // an id no item has (its show merged) follows the title
        XCTAssertEqual(items([.year(1985)]).map(\.id), ["m1", "m4", "m10", "m15"])
        XCTAssertEqual(items([.movies]).count, 20); XCTAssertEqual(items([.tv]).count, 24)
        XCTAssertEqual(items([.genre("Comedy"), .tv, .years(1990, 1999)]).count, 8)             // every chip must match
        XCTAssertEqual(items([.genre("Comedy"), .movies], order: .newestFirst).map(\.year), [1999, 1995, 1992, 1991, 1985, 1985, 1985])
        XCTAssertEqual(items([.series(id: "smh", title: "")], order: .inOrder).map(\.seasonEpisode), ["S1 E1", "S1 E2", "S1 E3", "S1 E4", "S2 E1", "S2 E2", "S2 E3", "S2 E4"])
        XCTAssertEqual(ChannelBuilder.channels([ChannelDefinition(id: "x", number: 1, name: "x", tag: "", rule: [.year(1900)])], in: demo), [])
    }

    func testCandidates() {
        let directors = ChannelBuilder.candidates(.director, in: demo)
        XCTAssertEqual(directors.map { "\($0.name) \($0.count)" }, ["Marguerite Vole 7", "Dusty Calhoun 6", "Len Okonkwo 4", "Priya Marsh 3"])
        let actors = ChannelBuilder.candidates(.actor, in: demo)
        XCTAssertEqual(actors.prefix(3).map { "\($0.name) \($0.count)" }, ["Dolores Finch 9", "Kip Navarro 8", "Rex Tallow 8"])
        XCTAssertEqual(actors.dropFirst(3).map(\.count), Array(repeating: 3, count: 5))
        XCTAssertEqual(ChannelBuilder.candidates(.actor, in: demo, minItems: 4).count, 3)
        let series = ChannelBuilder.candidates(.series, in: demo)
        XCTAssertEqual(series.map { "\($0.name) \($0.count)" }, ["Cul-de-Sac Confidential 8", "Precinct 9 at Nine 8", "Strip Mall Heroes 8"])
        XCTAssertEqual(series.map(\.id), ["cds", "p9", "smh"])
        XCTAssertTrue(directors.allSatisfy { $0.id == nil })
    }

    // MARK: Demo server

    func testDemoLibraryFiltersBySection() async throws {
        let server = DemoMediaServer()
        let sections = try await server.libraries()
        XCTAssertEqual(sections.map(\.id), ["demo-movies", "demo-tv"])
        let all = try await server.libraryItems(in: nil)
        XCTAssertEqual(all.count, 44)
        let movies = try await server.libraryItems(in: [sections[0]])
        XCTAssertEqual(movies.count, 20); XCTAssertTrue(movies.allSatisfy { $0.kind == .movie && $0.libraryID == "demo-movies" })
        let tv = try await server.libraryItems(in: [sections[1]])
        XCTAssertEqual(tv.count, 24); XCTAssertTrue(tv.allSatisfy { $0.kind == .episode && $0.libraryID == "demo-tv" })
        XCTAssertTrue(all.allSatisfy { $0.overview?.isEmpty == false && $0.contentRating != nil && !$0.genres.isEmpty })
        XCTAssertTrue(movies.allSatisfy { $0.directors.count == 1 && $0.actors.count == 2 })
        let trailer = try await server.trailer(for: all[0], session: "test")
        XCTAssertNil(trailer)
    }
}

extension GuideGeneratorTests {
    func testDecadeTagsPast1999() {
        XCTAssertEqual(ChannelBuilder.decadeTag("Action", years: [1955, 2024]), "Action, 50s–2020s")
        XCTAssertEqual(ChannelBuilder.decadeTag("Drama", years: [2001, 2009]), "Drama, 2000s")
        XCTAssertEqual(ChannelBuilder.decadeTag("Comedy", years: [1983, 1991]), "Comedy, 80s–90s")
    }

    func testPeopleAndSeriesChannelsAreCapped() {
        // 30 directors with 4 movies each, 30 series with 4 episodes each.
        var lib: [MediaItem] = []
        for d in 0..<30 {
            for m in 0..<4 { lib.append(MediaItem(id: "d\(d)m\(m)", kind: .movie, title: "M\(d)-\(m)", year: 1990, runtime: 5400, directors: ["Dir \(d)"])) }
            for e in 0..<4 { lib.append(MediaItem(id: "s\(d)e\(e)", kind: .episode, title: "E\(e)", seriesTitle: "Show \(d)", seriesID: "s\(d)", season: 1, episode: e + 1, runtime: 1320)) }
        }
        let defs = ChannelBuilder.automaticChannels(from: lib, maxSeries: 5, maxPeople: 3)
        XCTAssertEqual(defs.filter { $0.tag == "Marathon" }.count, 5)
        XCTAssertEqual(defs.filter { $0.tag == "Director" }.count, 3)
        XCTAssertEqual(ChannelBuilder.automaticChannels(from: lib).filter { $0.tag == "Marathon" }.count, 24)
        // The biggest as the day began: three films more take another director's place tomorrow, not today.
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        lib += (4..<7).map { MediaItem(id: "d9m\($0)", kind: .movie, title: "M9-\($0)", year: 1990, runtime: 5400, directors: ["Dir 9"], addedAt: now) }
        for (days, name) in [(0, "Dir 0"), (2, "Dir 9")] {
            let defs = ChannelBuilder.automaticChannels(from: lib, maxPeople: 1, now: now.addingTimeInterval(Double(days) * 86_400))
            XCTAssertEqual(defs.filter { $0.tag == "Director" }.map(\.name), [name])
        }
    }

    func testLeadChannelsAndRelativeChip() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)   // 2027-01-15
        let y = Calendar(identifier: .gregorian).component(.year, from: now)   // as automaticChannels reads it, whatever the Mac's calendar
        var lib: [MediaItem] = []
        for i in 0..<5 { lib.append(MediaItem(id: "nm\(i)", kind: .movie, title: "New \(i)", year: y - (i % 2), runtime: 5400)) }
        for i in 0..<5 { lib.append(MediaItem(id: "nt\(i)", kind: .episode, title: "Ep \(i)", seriesTitle: "Fresh", seriesID: "fresh", season: 1, episode: i, year: y, runtime: 1320)) }
        for i in 0..<5 { lib.append(MediaItem(id: "old\(i)", kind: .episode, title: "Old \(i)", seriesTitle: "Vintage", seriesID: "vin", year: 1962, runtime: 1500, addedAt: now.addingTimeInterval(-Double(i) * 86_400)) ) }
        let ids = ChannelBuilder.automaticChannels(from: lib, now: now).map(\.id)
        XCTAssertEqual(Array(ids.prefix(5)), ["lead:new-movies", "lead:new-tv", "lead:unwatched", "lead:just-added-tv", "lead:classic-tv"])   // only episodes were added
        XCTAssertEqual(ChannelBuilder.resolve(ChannelDefinition(id: "x", number: 0, name: "", tag: "", rule: [.addedWithin(days: 60)]), in: lib, now: now).count, 5)
        XCTAssertEqual(ChannelBuilder.resolve(ChannelDefinition(id: "x", number: 0, name: "", tag: "", rule: [.addedWithin(days: 2)]), in: lib, now: now).count, 3)   // today, yesterday, two days ago
        // Added 60 days ago in the afternoon: on the channel all of today, off it tomorrow.
        let today = Calendar.current.startOfDay(for: now), old = MediaItem(id: "o", kind: .movie, title: "O", runtime: 5400, addedAt: today.addingTimeInterval(-60 * 86_400 + 50_000))
        let added = [1, 80_000, 87_000].map { ChannelBuilder.resolve(ChannelDefinition(id: "x", number: 0, name: "", tag: "", rule: [.addedWithin(days: 60)]), in: [old], now: today.addingTimeInterval($0)).count }
        XCTAssertEqual(added, [1, 1, 0])
        XCTAssertEqual(RuleChip.years(1900, 1969).label, "Before 1970")
    }

    /// Unwatched airs the films this account hasn't seen, never a watched one or an episode, right after Just Added,
    /// once there are `minItems` of them.
    func testUnwatchedChannel() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func film(_ id: String, watched: Bool, added: Date? = nil) -> MediaItem {
            MediaItem(id: id, kind: .movie, title: id, year: 1990, runtime: 5400, addedAt: added, watched: watched)
        }
        let seen = (0..<5).map { film("seen\($0)", watched: true) }, unseen = (0..<4).map { film("new\($0)", watched: false) }
        let eps = (0..<6).map { MediaItem(id: "e\($0)", kind: .episode, title: "E\($0)", seriesTitle: "Show", seriesID: "show", season: 1, episode: $0, runtime: 1320) }
        XCTAssertEqual(RuleChip.unwatched.label, "Unwatched")
        XCTAssertTrue(ChannelBuilder.matches(.unwatched, unseen[0])); XCTAssertFalse(ChannelBuilder.matches(.unwatched, seen[0]))
        let ch = ChannelBuilder.channels(from: seen + unseen + eps).first { $0.id == "lead:unwatched" }
        XCTAssertEqual([ch?.name, ch?.tag], ["Unwatched", "Films you haven’t seen"])
        XCTAssertEqual(ch?.definition.rule, [.unwatched, .movies]); XCTAssertEqual(ch?.order, .shuffle)
        XCTAssertEqual(ch?.items.map(\.id), unseen.map(\.id))
        let day = GuideGenerator.schedule(for: ch!, day: now)
        XCTAssertFalse(day.isEmpty); XCTAssertTrue(day.allSatisfy { $0.item.kind == .movie && !$0.item.watched })
        XCTAssertFalse(ChannelBuilder.channels(from: seen + unseen.dropLast() + eps).contains { $0.id == "lead:unwatched" })   // 3 is too few
        let ids = ChannelBuilder.automaticChannels(from: seen + unseen + (0..<4).map { film("add\($0)", watched: true, added: now) }, now: now).map(\.id)
        XCTAssertEqual(Array(ids.prefix(2)), ["lead:just-added", "lead:unwatched"])
    }

    /// Viewer’s Choice: the viewer's favorites on two channels, films and TV, from 4 items as every automatic channel. They
    /// come last, and no other channel's number moves; one show's episodes play In order, and
    /// both give way to every other channel, as Unwatched does.
    func testViewersChoice() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func fav(_ lib: [MediaItem], _ ids: Set<String>) -> [MediaItem] {
            lib.map { ids.contains($0.id) || ids.contains($0.seriesID ?? "") ? $0.with(watched: $0.watched, addedAt: $0.addedAt, seriesID: $0.seriesID, favorite: true) : $0 }
        }
        let base = DemoMediaServer.items + (0..<4).map {
            MediaItem(id: "xmas\($0)", kind: .movie, title: "Film \($0)", runtime: 5400, overview: "Santa Claus is stuck in the chimney.")
        }
        let plain = ChannelBuilder.automaticChannels(from: base, now: now)
        XCTAssertEqual(ChannelBuilder.automaticChannels(from: fav(base, ["m1", "m2", "m3"]), now: now).map(\.id), plain.map(\.id))   // 3 is too few
        let lib = fav(base, ["m1", "m2", "m3", "m4", "smh"])
        let defs = ChannelBuilder.automaticChannels(from: lib, now: now)
        XCTAssertEqual(defs.suffix(2).map(\.id).sorted(), ["favorites:movies", "favorites:tv"])
        let before = Dictionary(uniqueKeysWithValues: plain.map { ($0.id, $0.number) })
        for d in defs where before[d.id] != nil { XCTAssertEqual(d.number, before[d.id], d.id) }   // the holiday channel's too
        let films = try XCTUnwrap(defs.first { $0.id == "favorites:movies" }), tv = try XCTUnwrap(defs.first { $0.id == "favorites:tv" })
        XCTAssertEqual([films.name, films.tag, tv.name, tv.tag], ["Viewer’s Choice", "Your favorite films", "Viewer’s Choice TV", "Your favorite shows"])
        XCTAssertEqual(films.rule, [.favorite, .movies]); XCTAssertEqual(tv.rule, [.favorite, .tv])
        XCTAssertEqual([films.order, tv.order], [.shuffle, .inOrder])   // one show's episodes, as a marathon
        let chans = ChannelBuilder.channels([films, tv], in: lib, now: now)
        XCTAssertEqual(chans[0].items.map(\.id).sorted(), ["m1", "m2", "m3", "m4"])
        XCTAssertEqual(chans[1].items.count, 8); XCTAssertTrue(chans[1].items.allSatisfy { $0.seriesID == "smh" })
        XCTAssertEqual(chans.map(GuideGenerator.tier), [4, 4])   // after Unwatched and Just Added (3), before the server's lists (5)
        XCTAssertEqual(RuleChip.favorite.label, "Favorites")
        XCTAssertEqual(String(decoding: try JSONEncoder().encode([RuleChip.favorite]), as: UTF8.self), #"[{"favorite":{}}]"#)
    }

    /// `watched` is required when decoding, so a library cache written before it existed is unreadable (and refetched)
    /// instead of reading as all unwatched. The chip saves as {"unwatched":{}}, like the Kotlin and web ports.
    func testWatchedAndUnwatchedChipCoding() throws {
        let item = MediaItem(id: "m", kind: .movie, title: "M", runtime: 5400, watched: true)
        let data = try JSONEncoder().encode(item)
        XCTAssertEqual(try JSONDecoder().decode(MediaItem.self, from: data), item)
        for key in ["watched", "favorite"] {   // `favorite` too: a cache from before it is loaded afresh once, which fills in the stars
            var old = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            old[key] = nil
            XCTAssertThrowsError(try JSONDecoder().decode(MediaItem.self, from: JSONSerialization.data(withJSONObject: old)), key)
        }
        let chips = try JSONEncoder().encode([RuleChip.unwatched, .movies])
        XCTAssertEqual(String(decoding: chips, as: UTF8.self), #"[{"unwatched":{}},{"movies":{}}]"#)
        XCTAssertEqual(try JSONDecoder().decode([RuleChip].self, from: chips), [.unwatched, .movies])
    }

    /// Horror and thriller shelves stay grown-up: a kids' title tagged Horror (the animated Gremlins series, Gravity Falls)
    /// is left off; an adult animated one (Love, Death & Robots) and an unrated live-action one stay. Other shelves keep them.
    func testKidsTitlesStayOffHorror() {
        func ep(_ id: String, _ genres: [String], _ rating: String?) -> MediaItem {
            MediaItem(id: id, kind: .episode, title: id, seriesTitle: id, seriesID: id, season: 1, episode: 1, year: 2023,
                      genres: genres, runtime: 1320, contentRating: rating)
        }
        let gremlins = ep("gremlins", ["Horror", "Animation", "Comedy"], "TV-PG"), falls = ep("falls", ["Horror", "Animation", "Family"], "TV-Y7")
        let ldr = ep("ldr", ["Horror", "Animation"], "TV-MA"), live = ep("live", ["Horror", "Thriller"], nil)
        let lib = [gremlins, falls, ldr, live]
        XCTAssertEqual(lib.filter { ChannelBuilder.matches(.genre("Horror"), $0) }.map(\.id), ["ldr", "live"])
        XCTAssertEqual(lib.filter { ChannelBuilder.matches(.genre("Thriller"), $0) }.map(\.id), ["live"])
        XCTAssertTrue(ChannelBuilder.matches(.genre("Comedy"), gremlins))
    }

    /// "Creature Feature" is a keyword net inside Horror / Sci-Fi / Action / Adventure: the right word in the wrong genre,
    /// or inside another word, stays out.
    func testThemeChipsAndCreatureFeature() {
        func movie(_ i: Int, _ title: String, _ genres: [String], _ overview: String? = nil) -> MediaItem {
            MediaItem(id: "m\(i)", kind: .movie, title: title, year: 1990, genres: genres, runtime: 5400, overview: overview)
        }
        let lib = [
            movie(1, "Gorgo", ["Horror"], "A sea monster is captured off the Irish coast."),
            movie(2, "Them!", ["Science Fiction"], "Giant ants, the first of the atomic creatures."),
            movie(3, "Monsters, Inc.", ["Animation", "Comedy"], "Scaring is their business."),   // right word, wrong genre
            movie(4, "Monster's Ball", ["Drama"]),                                                 // title only, wrong genre
            movie(5, "Procreature", ["Horror"]),                                                   // not at a word start
            movie(6, "Bloodlines", ["Horror"], "The last vampires of Sarajevo."),
            movie(7, "Kong: Skull Island", ["Adventure"]),
            movie(9, "Kubo", ["Fantasy"], "A boy faces a monster."),                                   // Fantasy is outside the net
            movie(8, "Quiet", ["Horror"], "Nothing to see."),
        ]
        let creature = ChannelBuilder.channels(from: lib).first { $0.id == "theme:monsters" }
        XCTAssertEqual(creature?.name, "Creature Feature")
        XCTAssertEqual(creature?.items.map(\.title).sorted(), ["Bloodlines", "Gorgo", "Kong: Skull Island", "Them!"])
        XCTAssertEqual(RuleChip.anyGenre(["Horror", "Fantasy"]).label, "Genre: Horror / Fantasy")
        XCTAssertEqual(RuleChip.keywords(["monster", "kaiju", "godzilla", "creature", "zombie"]).label, "Mentions: monster, kaiju, godzilla, creature…")
    }

    /// Series chips match by id or by title, years ranges, mixed chips, and an empty rule takes the whole library.
    func testResolveRules() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let noID = (1...4).map { (i: Int) in MediaItem(id: "n\(i)", kind: .episode, title: "e\(i)", seriesTitle: "Orphan Show", episode: i, runtime: 1, addedAt: now) }
        let lib = demo + noID
        func def(_ id: String, _ rule: [RuleChip], order: PlayOrder = .shuffle) -> ChannelDefinition {
            ChannelDefinition(id: id, number: 0, name: id, tag: "", rule: rule, order: order)
        }
        let defs = ChannelBuilder.automaticChannels(from: lib, now: now) + [
            def("orphan", [.series(id: "Orphan Show", title: "Orphan Show")], order: .inOrder),
            def("mixed-series", [.series(id: "smh", title: "Orphan Show")]),
            def("span", [.years(1980, 1989)], order: .newestFirst),
            def("classic", [.years(1900, 1969), .tv]),
            def("added", [.addedWithin(days: 365)]),
            def("added-genre", [.addedWithin(days: 365), .genre("Comedy"), .movies]),
            def("theme", [.anyGenre(["Comedy", "Drama"]), .keywords(["the", "a"])]),
            def("nothing", [.genre("Nope")]),
            def("empty", []),
        ]
        let brute = defs.compactMap { d -> Channel? in
            let items = ChannelBuilder.resolve(d, in: lib, now: now)
            return items.isEmpty ? nil : Channel(definition: d, items: items)
        }
        XCTAssertTrue(brute.contains { $0.id == "orphan" && $0.items.count == 4 })
        XCTAssertTrue(brute.contains { $0.id == "mixed-series" && $0.items.count == 12 })
        XCTAssertFalse(brute.contains { $0.id == "nothing" })
        XCTAssertTrue(brute.contains { $0.id == "empty" && $0.items.count == lib.count })
    }
}
