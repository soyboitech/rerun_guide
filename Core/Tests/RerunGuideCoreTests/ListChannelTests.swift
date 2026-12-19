import XCTest
@testable import RerunGuideCore

/// Channels from a server's playlists and collections: what a list airs (`listItems`, `resolve` with the table), the chips
/// as they are saved, saved definitions read one at a time, and the server calls through `PlexAddressTests.Stub`.
final class ListChannelTests: XCTestCase {
    typealias Stub = PlexAddressTests.Stub
    let demo = DemoMediaServer.items
    override func setUp() { URLProtocol.registerClass(Stub.self); Stub.seen = [] }
    override func tearDown() { URLProtocol.unregisterClass(Stub.self) }

    /// By id, a copy by its key, a show as its episodes in order (by title when its id is another library's), nothing
    /// unknown and nothing twice; In order keeps the list's order, and the rule's other chips still narrow it.
    func testListItemsAndResolve() throws {
        let m1 = try XCTUnwrap(demo.first { $0.id == "m1" }), m3 = try XCTUnwrap(demo.first { $0.id == "m3" })
        let members: [ListMember] = [
            .item(m3), .show(id: "cds", title: "Cul-de-Sac Confidential"),
            .item(MediaItem(id: "elsewhere", kind: .movie, title: m1.title, year: m1.year, runtime: 60)),
            .item(MediaItem(id: "nowhere", kind: .movie, title: "Not Here", year: 1999, runtime: 60)),
            .item(m3), .show(id: "another-library", title: "Strip Mall Heroes")]
        func episodes(_ show: String) -> [String] { demo.filter { $0.seriesID == show }.sorted(by: ChannelBuilder.episodeOrder).map(\.id) }
        let ids = ChannelBuilder.listItems(members, in: demo)
        XCTAssertEqual(ids, ["m3"] + episodes("cds") + ["m1"] + episodes("smh"))
        XCTAssertEqual(ChannelBuilder.listItems(members, in: demo.reversed()), ids)   // a show in episode order, however the library holds it
        let def = ChannelDefinition(id: "custom:l", number: 60, name: "Mix", tag: "Playlist", rule: [.playlist(id: "pl", title: "Mix")],
                                    order: .inOrder, isCustom: true)
        XCTAssertEqual(ChannelBuilder.resolve(def, in: demo, lists: ["pl": ids]).map(\.id), ids)   // not re-sorted
        var films = def; films.rule.append(.movies)
        XCTAssertEqual(ChannelBuilder.resolve(films, in: demo, lists: ["pl": ids]).map(\.id), ["m3", "m1"])
        XCTAssertFalse(ChannelBuilder.matches(.playlist(id: "pl", title: "Mix"), m3))
        XCTAssertTrue(ChannelBuilder.channels([def], in: demo).isEmpty)   // no row in the table: nothing to air
        XCTAssertEqual(ChannelBuilder.channels([def], in: demo, lists: ["pl": ids]).first?.items.count, ids.count)
        // A title added since the last full load airs on a list made of it, as on Just Added; not on another custom channel.
        let new = MediaItem(id: "new", kind: .movie, title: "New", year: 2026, runtime: 6000)
        let mixed = ChannelBuilder.channels([def], in: demo, fresh: [new], lists: ["pl": ["new"] + ids])
        XCTAssertEqual(mixed.first?.items.first?.id, "new")
        let actor = ChannelDefinition(id: "custom:a", number: 61, name: "New", tag: "Actor", rule: [.movies], isCustom: true)
        XCTAssertFalse(ChannelBuilder.channels([actor], in: demo, fresh: [new]).first?.items.contains { $0.id == "new" } ?? true)
    }

    /// The server's lists as channels of their own: the biggest of them, by name; from 4 titles, and the same titles once;
    /// last in the lineup, so no other channel moves, in number or in what it airs; In order.
    func testAutomaticLists() throws {
        typealias C = ChannelBuilder.Candidate
        let found = [C(name: "B", id: "b", count: 9), C(name: "Small", id: "s", count: 1), C(name: "A", id: "a", count: 5), C(name: "None", id: nil, count: 99)]
        XCTAssertEqual(ChannelBuilder.biggest(found, max: 2).map(\.name), ["A", "B"])
        let films = demo.filter { $0.kind == .movie }.map(\.id)
        let rows = ["a": Array(films.prefix(4).reversed()), "b": Array(films.prefix(3)), "twin": Array(films.prefix(4).reversed())]
        let some = [C(name: "A", id: "a", count: 4), C(name: "A", id: "twin", count: 4), C(name: "B", id: "b", count: 3), C(name: "Unread", id: "u", count: 8)]
        XCTAssertEqual(ChannelBuilder.automaticLists(.playlist, some, rows: rows), [.playlist(id: "a", title: "A")])
        let chips = ChannelBuilder.automaticLists(.playlist, some, rows: rows) + [.collection(id: "c", title: "C")]
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let plain = ChannelBuilder.automaticChannels(from: demo, now: now), defs = ChannelBuilder.automaticChannels(from: demo, now: now, lists: chips)
        XCTAssertEqual(Array(defs.dropLast(2)), plain)
        XCTAssertEqual(defs.suffix(2).map { [$0.id, $0.name, $0.tag] }, [["playlist:a", "A", "Playlist"], ["collection:c", "C", "Collection"]])
        XCTAssertTrue(defs.suffix(2).allSatisfy { $0.order == .inOrder && !$0.isCustom })
        let table = ["a": rows["a"]!, "c": films]
        let before = GuideGenerator.schedule(lineup: ChannelBuilder.channels(plain, in: demo, now: now), day: now)
        let channels = ChannelBuilder.channels(defs, in: demo, now: now, lists: table), after = GuideGenerator.schedule(lineup: channels, day: now)
        XCTAssertEqual(channels[channels.count - 2].items.map(\.id), rows["a"])
        for (id, slots) in before { XCTAssertEqual(after[id], slots, id) }
    }

    /// The chips save as `series` does; saved definitions read one at a time skip one with a chip this build cannot read,
    /// where the plain array fails whole.
    func testChipsAndLenientDefinitions() throws {
        let e = JSONEncoder(); e.outputFormatting = .sortedKeys
        let chips: [RuleChip] = [.playlist(id: "p1", title: "Bond"), .collection(id: "c1", title: "Pixar")]
        let data = try e.encode(chips)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), #"[{"playlist":{"id":"p1","title":"Bond"}},{"collection":{"id":"c1","title":"Pixar"}}]"#)
        XCTAssertEqual(try JSONDecoder().decode([RuleChip].self, from: data), chips)
        XCTAssertEqual(chips.map(\.label), ["Playlist: Bond", "Collection: Pixar"])
        let a = ChannelDefinition(id: "custom:a", number: 50, name: "Bond", tag: "Playlist", rule: [chips[0]], order: .inOrder, isCustom: true)
        let b = ChannelDefinition(id: "custom:b", number: 51, name: "Pixar", tag: "Collection", rule: [chips[1]], order: .inOrder, isCustom: true)
        XCTAssertEqual([a.listID, b.listID], ["p1", "c1"])
        var array = try XCTUnwrap(JSONSerialization.jsonObject(with: e.encode([a, a, b])) as? [[String: Any]])
        array[1]["rule"] = [["teleport": [String: Any]()]]   // a chip from a newer build
        let saved = try JSONSerialization.data(withJSONObject: array)
        XCTAssertEqual(try JSONDecoder().decode(LenientDefinitions.self, from: saved).definitions, [a, b])
        XCTAssertThrowsError(try JSONDecoder().decode([ChannelDefinition].self, from: saved))
    }

    /// Plex: the video playlists and a library's collections, and what one holds, page after page from where the last one
    /// ended (a page may come back short before the end): with `totalSize` until it is reached, without it until a page
    /// comes back empty. A show is a show; a season is left out.
    func testPlex() async throws {
        func films(_ r: Range<Int>) -> String {
            r.map { #"{"ratingKey":"f\#($0)","type":"movie","title":"F\#($0)","year":1990,"duration":6000000}"# }.joined(separator: ",")
        }
        Stub.routes = [
            "plex.test/playlists": #"{"MediaContainer":{"size":1,"Metadata":[{"ratingKey":"7","title":"Bond","type":"playlist","leafCount":501}]}}"#,
            "plex.test/playlists#1": #"{"MediaContainer":{"size":0}}"#,
            "plex.test/library/sections/1/collections": #"""
                {"MediaContainer":{"size":2,"totalSize":2,"Metadata":[{"ratingKey":"9","title":"Pixar","childCount":12},
                 {"ratingKey":"10","title":"Empty","childCount":0}]}}
                """#,
            "plex.test/playlists/7/items#0": #"{"MediaContainer":{"size":500,"totalSize":801,"Metadata":["# + films(0..<500) + "]}}",
            "plex.test/playlists/7/items#500": #"{"MediaContainer":{"size":200,"totalSize":801,"Metadata":["# + films(500..<700) + "]}}",
            "plex.test/playlists/7/items#700": #"{"MediaContainer":{"size":101,"totalSize":801,"Metadata":["# + films(700..<800) + #"""
                ,{"ratingKey":"e1","type":"episode","title":"Pilot",
                 "grandparentTitle":"Show","grandparentRatingKey":"s1","parentIndex":1,"index":1,"duration":1320000}]}}
                """#,
            "plex.test/library/collections/9/children#0": #"{"MediaContainer":{"size":500,"Metadata":["# + films(1000..<1500) + "]}}",
            "plex.test/library/collections/9/children#500": #"{"MediaContainer":{"size":300,"Metadata":["# + films(1500..<1800) + "]}}",
            "plex.test/library/collections/9/children#800": #"""
                {"MediaContainer":{"size":2,"Metadata":[{"ratingKey":"s1","type":"show","title":"Show"},{"ratingKey":"x","type":"season","title":"Season 1"}]}}
                """#,
            "plex.test/library/collections/9/children#802": #"{"MediaContainer":{"size":0,"Metadata":[]}}"#,
        ]
        let plex = PlexClient(baseURL: URL(string: "https://plex.test:32400")!, token: "tok", clientID: "dev")
        let playlists = try await plex.lists(.playlist, in: nil)
        XCTAssertEqual(playlists, [ChannelBuilder.Candidate(name: "Bond", id: "7", count: 501)])
        XCTAssertTrue(Stub.seen.last?.url?.query?.contains("playlistType=video") == true)
        let collections = try await plex.lists(.collection, in: [LibrarySection(id: "1", title: "Films", kind: .movies)])
        XCTAssertEqual(collections.map(\.count), [12, 0])
        let playlist = try await plex.members(of: "7", .playlist)
        XCTAssertEqual(playlist.count, 801)
        guard case .item(let pilot) = playlist.last, case .item(let first) = playlist.first, case .item(let f600) = playlist[600]
        else { return XCTFail("\(playlist.prefix(1))") }
        XCTAssertEqual([first.id, f600.id, pilot.id, pilot.seriesTitle], ["f0", "f600", "e1", "Show"])
        let collection = try await plex.members(of: "9", .collection)
        XCTAssertEqual(collection.count, 801)   // 800 films and the show; the season is left out
        XCTAssertEqual(collection.last, .show(id: "s1", title: "Show"))
        let none = try await plex.lists(.director, in: nil)
        XCTAssertEqual(none, [])
    }

    /// Emby and Jellyfin: playlists (not a music one) and collections, and what one holds in the list's own order (no sort,
    /// no `Recursive`): films and episodes as items, a show as a show, anything else left out.
    func testJellyfinAndEmby() async throws {
        let lists = #"""
            {"TotalRecordCount":2,"Items":[{"Id":"p1","Name":"Bond","Type":"Playlist","MediaType":"Video","ChildCount":3},
             {"Id":"p2","Name":"Songs","Type":"Playlist","MediaType":"Audio","ChildCount":9}]}
            """#
        let members = #"""
            {"TotalRecordCount":4,"Items":[{"Id":"m2","Name":"B","Type":"Movie","ProductionYear":1990,"RunTimeTicks":60000000000},
             {"Id":"e1","Name":"Pilot","Type":"Episode","SeriesId":"s1","SeriesName":"Show","ParentIndexNumber":1,"IndexNumber":1,"RunTimeTicks":13200000000},
             {"Id":"s1","Name":"Show","Type":"Series"},{"Id":"x","Name":"Season 1","Type":"Season"}]}
            """#
        func ids(_ m: [ListMember]) -> [String] { m.map { if case .item(let i) = $0 { i.id } else if case .show(let id, _) = $0 { "show " + id } else { "" } } }
        func query() -> String { Stub.seen.last?.url?.query ?? "" }
        for kind in [ServerKind.jellyfin, .emby] {
            let jf = JellyfinClient(baseURL: URL(string: "https://jf.test")!, token: "tok", userID: "u1", deviceID: "dev", kind: kind)
            Stub.routes = ["jf.test/Users/u1/Items": lists, "jf.test/Playlists/p1/Items": members]
            let found = try await jf.lists(.playlist, in: nil)
            XCTAssertEqual(found, [ChannelBuilder.Candidate(name: "Bond", id: "p1", count: 3)], "\(kind)")
            XCTAssertTrue(query().contains("IncludeItemTypes=Playlist") && query().contains("ChildCount"), query())
            _ = try await jf.lists(.collection, in: nil)
            XCTAssertTrue(query().contains("IncludeItemTypes=BoxSet"), query())
            let playlist = try await jf.members(of: "p1", .playlist)
            XCTAssertEqual(ids(playlist), ["m2", "e1", "show s1"], "\(kind)")
            XCTAssertTrue(query().contains("UserId=u1") && !query().contains("SortBy") && query().contains("ProductionYear"), query())
            Stub.routes["jf.test/Users/u1/Items"] = members
            let collection = try await jf.members(of: "c1", .collection)
            XCTAssertEqual(ids(collection), ["m2", "e1", "show s1"], "\(kind)")
            XCTAssertTrue(query().contains("ParentId=c1") && !query().contains("Recursive") && !query().contains("SortBy"), query())
        }
    }
}
