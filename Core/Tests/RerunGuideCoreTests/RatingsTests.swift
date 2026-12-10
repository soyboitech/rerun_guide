import XCTest
@testable import RerunGuideCore

/// Ratings and favorites as the servers send them, through `PlexAddressTests.Stub`. One body answers every request to its
/// path (the stub ignores the query), so it holds a show, a film and an episode at once.
final class RatingsTests: XCTestCase {
    typealias Stub = PlexAddressTests.Stub
    override func setUp() { URLProtocol.registerClass(Stub.self); Stub.seen = [] }
    override func tearDown() { URLProtocol.unregisterClass(Stub.self) }

    func testPlex() async throws {
        // A rating sent as a string still counts; any other odd value is no rating, never a failed page.
        Stub.routes = ["plex.test/library/sections/1/all": #"""
            {"MediaContainer":{"size":4,"totalSize":4,"Metadata":[
              {"ratingKey":"s1","title":"Show","userRating":8},
              {"ratingKey":"m1","title":"Rated","duration":6000000,"audienceRating":7.9,"rating":6.1,"userRating":10},
              {"ratingKey":"m2","title":"Odd","duration":6000000,"audienceRating":"7.5","userRating":"Infinity"},
              {"ratingKey":"m3","title":"Critics","duration":6000000,"audienceRating":{"x":1},"rating":5,"userRating":7.9},
              {"ratingKey":"e1","title":"Pilot","duration":1320000,"audienceRating":8.2,"grandparentRatingKey":"s1","grandparentTitle":"Show"}]}}
            """#]
        let plex = PlexClient(baseURL: URL(string: "https://plex.test:32400")!, token: "tok", clientID: "dev")
        let films = try await plex.libraryItems(in: [LibrarySection(id: "1", title: "Films", kind: .movies)])
        XCTAssertEqual(films.map(\.id), ["m1", "m2", "m3", "e1"])   // as a film section reads them; the show has no duration
        XCTAssertEqual(films.map(\.rating), [7.9, 7.5, 5, 8.2] as [Double?])   // m3: an odd audienceRating, so the critics' rating
        XCTAssertEqual(films.map(\.favorite), [true, false, false, false])
        let shows = try await plex.libraryItems(in: [LibrarySection(id: "1", title: "TV", kind: .shows)])
        let pilot = try XCTUnwrap(shows.first { $0.id == "e1" })
        XCTAssertTrue(pilot.favorite)   // the show is rated four stars
        XCTAssertNil(pilot.rating)   // films only, though the episode has one
    }

    func testJellyfinAndEmby() async throws {
        Stub.routes = ["jf.test/Users/u1/Items": #"""
            {"TotalRecordCount":4,"Items":[
              {"Id":"s1","Name":"Show","Type":"Series","UserData":{"IsFavorite":true}},
              {"Id":"m1","Name":"Rated","Type":"Movie","RunTimeTicks":60000000000,"CommunityRating":7.4,"UserData":{"IsFavorite":true}},
              {"Id":"m2","Name":"Odd","Type":"Movie","RunTimeTicks":60000000000,"CommunityRating":"8","UserData":{"Played":true}},
              {"Id":"e1","Name":"Pilot","Type":"Episode","SeriesId":"s1","SeriesName":"Show","RunTimeTicks":13200000000,"CommunityRating":9}]}
            """#]
        for kind in [ServerKind.jellyfin, .emby] {
            let items = try await JellyfinClient(baseURL: URL(string: "https://jf.test")!, token: "tok", userID: "u1", deviceID: "dev", kind: kind)
                .libraryItems(in: [LibrarySection(id: "v1", title: "All", kind: .movies)])
            func item(_ id: String) throws -> MediaItem { try XCTUnwrap(items.first { $0.id == id }, "\(kind) \(id)") }
            XCTAssertEqual(try item("m1").rating, 7.4)
            XCTAssertTrue(try item("m1").favorite)
            XCTAssertEqual(try item("m2").rating, 8)
            XCTAssertFalse(try item("m2").favorite)
            XCTAssertNil(try item("e1").rating)   // films only
            XCTAssertTrue(try item("e1").favorite)   // its show is a favorite
            let fields = Stub.seen.compactMap { URLComponents(url: $0.url!, resolvingAgainstBaseURL: false)?.queryItems }
                .filter { $0.contains(URLQueryItem(name: "IncludeItemTypes", value: "Movie")) }.compactMap { $0.first { $0.name == "Fields" }?.value }
            XCTAssertTrue(fields.allSatisfy { $0.contains("CommunityRating") } && !fields.isEmpty, "\(kind)")
        }
    }
}
