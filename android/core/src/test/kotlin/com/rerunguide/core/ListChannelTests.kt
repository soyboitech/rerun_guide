package com.rerunguide.core

import com.sun.net.httpserver.HttpServer
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONException
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.InetSocketAddress
import java.util.Collections
import java.util.concurrent.ConcurrentHashMap

/** Channels from a server's playlists and collections: what a list airs (`listItems`, `resolve` with the table), the chips
 *  as they are saved, saved definitions read one at a time, and the server calls through a local stand-in. */
class ListChannelTests {
    private val demo = DemoMediaServer.items
    /** Canned answers by path, or "path#start" for one page of a Plex list; the query of every request, in order. */
    private val routes = ConcurrentHashMap<String, String>()
    private val queries = Collections.synchronizedList(mutableListOf<String>())
    private val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0).apply {
        createContext("/") { ex ->
            queries.add(ex.requestURI.rawQuery ?: "")
            val page = ex.requestHeaders.getFirst("X-Plex-Container-Start")?.let { "#$it" } ?: ""
            val body = routes[ex.requestURI.path + page] ?: routes[ex.requestURI.path]
            if (body == null) { ex.sendResponseHeaders(404, -1); ex.close() }
            else { val b = body.toByteArray(); ex.sendResponseHeaders(200, b.size.toLong()); ex.responseBody.use { it.write(b) } }
        }
        start()
    }
    private val base = "http://127.0.0.1:${server.address.port}"

    @After fun stop() { server.stop(0) }

    /** By id, a copy by its key, a show as its episodes in order (by title when its id is another library's), nothing
     *  unknown and nothing twice; In order keeps the list's order, and the rule's other chips still narrow it. */
    @Test fun testListItemsAndResolve() {
        val m1 = demo.first { it.id == "m1" }; val m3 = demo.first { it.id == "m3" }
        val members = listOf(
            ListMember.item(m3), ListMember.show("cds", "Cul-de-Sac Confidential"),
            ListMember.item(MediaItem(id = "elsewhere", kind = MediaItem.Kind.movie, title = m1.title, year = m1.year, runtime = 60.0)),
            ListMember.item(MediaItem(id = "nowhere", kind = MediaItem.Kind.movie, title = "Not Here", year = 1999, runtime = 60.0)),
            ListMember.item(m3), ListMember.show("another-library", "Strip Mall Heroes"))
        fun episodes(show: String) = demo.filter { it.seriesID == show }.sortedWith(ChannelBuilder::episodeOrder).map { it.id }
        val ids = ChannelBuilder.listItems(members, demo)
        assertEquals(listOf("m3") + episodes("cds") + "m1" + episodes("smh"), ids)
        assertEquals(ids, ChannelBuilder.listItems(members, demo.reversed()))   // a show in episode order, however the library holds it
        val def = ChannelDefinition(id = "custom:l", number = 60, name = "Mix", tag = "Playlist", rule = listOf(RuleChip.playlist("pl", "Mix")),
                                    order = PlayOrder.inOrder, isCustom = true)
        assertEquals(ids, ChannelBuilder.resolve(def, demo, lists = mapOf("pl" to ids)).map { it.id })   // not re-sorted
        val films = def.copy(rule = def.rule + RuleChip.movies)
        assertEquals(listOf("m3", "m1"), ChannelBuilder.resolve(films, demo, lists = mapOf("pl" to ids)).map { it.id })
        assertFalse(ChannelBuilder.matches(RuleChip.playlist("pl", "Mix"), m3))
        assertTrue(ChannelBuilder.channels(listOf(def), demo).isEmpty())   // no row in the table: nothing to air
        assertEquals(ids.size, ChannelBuilder.channels(listOf(def), demo, lists = mapOf("pl" to ids)).first().items.size)
        // A title added since the last full load airs on a list made of it, as on Just Added; not on another custom channel.
        val new = MediaItem(id = "new", kind = MediaItem.Kind.movie, title = "New", year = 2026, runtime = 6000.0)
        val mixed = ChannelBuilder.channels(listOf(def), demo, fresh = listOf(new), lists = mapOf("pl" to listOf("new") + ids))
        assertEquals("new", mixed.first().items.first().id)
        val actor = ChannelDefinition(id = "custom:a", number = 61, name = "New", tag = "Actor", rule = listOf(RuleChip.movies), isCustom = true)
        assertFalse(ChannelBuilder.channels(listOf(actor), demo, fresh = listOf(new)).first().items.any { it.id == "new" })
    }

    /** The server's lists as channels of their own: the biggest of them, by name; from 4 titles, and the same titles once;
     *  last in the lineup, so no other channel moves, in number or in what it airs; In order. */
    @Test fun testAutomaticLists() {
        fun c(name: String, id: String?, count: Int) = ChannelBuilder.Candidate(name, id, count)
        val found = listOf(c("B", "b", 9), c("Small", "s", 1), c("A", "a", 5), c("None", null, 99))
        assertEquals(listOf("A", "B"), ChannelBuilder.biggest(found, max = 2).map { it.name })
        val films = demo.filter { it.kind == MediaItem.Kind.movie }.map { it.id }
        val rows = mapOf("a" to films.take(4).reversed(), "b" to films.take(3), "twin" to films.take(4).reversed())
        val some = listOf(c("A", "a", 4), c("A", "twin", 4), c("B", "b", 3), c("Unread", "u", 8))
        val lists = ChannelBuilder.automaticLists(ChannelBuilder.CandidateKind.playlist, some, rows)
        assertEquals(listOf(RuleChip.playlist("a", "A")), lists)
        val now = instantOf(1_800_000_000.0)
        val plain = ChannelBuilder.automaticChannels(demo, now = now)
        val defs = ChannelBuilder.automaticChannels(demo, now = now, lists = lists + RuleChip.collection("c", "C"))
        assertEquals(plain, defs.dropLast(2))
        assertEquals(listOf(listOf("playlist:a", "A", "Playlist"), listOf("collection:c", "C", "Collection")), defs.takeLast(2).map { listOf(it.id, it.name, it.tag) })
        assertTrue(defs.takeLast(2).all { it.order == PlayOrder.inOrder && !it.isCustom })
        val before = GuideGenerator.schedule(ChannelBuilder.channels(plain, demo, now = now), now)
        val channels = ChannelBuilder.channels(defs, demo, now = now, lists = mapOf("a" to rows.getValue("a"), "c" to films))
        val after = GuideGenerator.schedule(channels, now)
        assertEquals(rows["a"], channels[channels.size - 2].items.map { it.id })
        for ((id, slots) in before) assertEquals(id, slots, after[id])
    }

    /** The chips save as `series` does; saved definitions read one at a time skip one with a chip this build cannot read,
     *  where reading them all at once fails whole. */
    @Test fun testChipsAndLenientDefinitions() {
        val chips = listOf(RuleChip.playlist("p1", "Bond"), RuleChip.collection("c1", "Pixar"))
        val json = JSONArray(chips.map { it.toJson() })
        assertTrue(json.toString(), JSONArray("""[{"playlist":{"id":"p1","title":"Bond"}},{"collection":{"id":"c1","title":"Pixar"}}]""").similar(json))
        assertEquals(chips, JSONArray(json.toString()).objects().map { RuleChip.fromJson(it) })
        assertEquals(listOf("Playlist: Bond", "Collection: Pixar"), chips.map { it.label })
        val a = ChannelDefinition(id = "custom:a", number = 50, name = "Bond", tag = "Playlist", rule = listOf(chips[0]), order = PlayOrder.inOrder, isCustom = true)
        val b = ChannelDefinition(id = "custom:b", number = 51, name = "Pixar", tag = "Collection", rule = listOf(chips[1]), order = PlayOrder.inOrder, isCustom = true)
        assertEquals(listOf("p1", "c1"), listOf(a.listID, b.listID))
        val saved = JSONArray(listOf(a, a, b).map { it.toJson() })
        saved.getJSONObject(1).put("rule", JSONArray("""[{"teleport":{}}]"""))   // a chip from a newer build
        assertEquals(listOf(a, b), ChannelDefinition.lenient(JSONArray(saved.toString())))
        assertThrows(JSONException::class.java) { saved.objects().map { ChannelDefinition.fromJson(it) } }
    }

    /** Plex: the video playlists and a library's collections, and what one holds, page after page from where the last one
     *  ended (a page may come back short before the end): with `totalSize` until it is reached, without it until a page
     *  comes back empty. A show is a show; a season is left out. */
    @Test fun testPlex() {
        fun films(r: IntRange) = r.joinToString(",") { """{"ratingKey":"f$it","type":"movie","title":"F$it","year":1990,"duration":6000000}""" }
        routes += mapOf(
            "/playlists" to """{"MediaContainer":{"size":1,"Metadata":[{"ratingKey":"7","title":"Bond","type":"playlist","leafCount":501}]}}""",
            "/playlists#1" to """{"MediaContainer":{"size":0}}""",
            "/library/sections/1/collections" to """{"MediaContainer":{"size":2,"totalSize":2,"Metadata":[{"ratingKey":"9","title":"Pixar","childCount":12},
                {"ratingKey":"10","title":"Empty","childCount":0}]}}""",
            "/playlists/7/items#0" to """{"MediaContainer":{"size":500,"totalSize":801,"Metadata":[${films(0 until 500)}]}}""",
            "/playlists/7/items#500" to """{"MediaContainer":{"size":200,"totalSize":801,"Metadata":[${films(500 until 700)}]}}""",
            "/playlists/7/items#700" to """{"MediaContainer":{"size":101,"totalSize":801,"Metadata":[${films(700 until 800)},{"ratingKey":"e1","type":"episode","title":"Pilot",
                "grandparentTitle":"Show","grandparentRatingKey":"s1","parentIndex":1,"index":1,"duration":1320000}]}}""",
            "/library/collections/9/children#0" to """{"MediaContainer":{"size":500,"Metadata":[${films(1000 until 1500)}]}}""",
            "/library/collections/9/children#500" to """{"MediaContainer":{"size":300,"Metadata":[${films(1500 until 1800)}]}}""",
            "/library/collections/9/children#800" to """{"MediaContainer":{"size":2,"Metadata":[{"ratingKey":"s1","type":"show","title":"Show"},
                {"ratingKey":"x","type":"season","title":"Season 1"}]}}""",
            "/library/collections/9/children#802" to """{"MediaContainer":{"size":0,"Metadata":[]}}""",
        )
        val plex = PlexClient(base, "tok", "dev")
        assertEquals(listOf(ChannelBuilder.Candidate(name = "Bond", id = "7", count = 501)), runBlocking { plex.lists(ChannelBuilder.CandidateKind.playlist, null) })
        assertTrue(queries.last(), "playlistType=video" in queries.last())
        val collections = runBlocking { plex.lists(ChannelBuilder.CandidateKind.collection, listOf(LibrarySection("1", "Films", LibrarySection.Kind.movies))) }
        assertEquals(listOf(12, 0), collections.map { it.count })
        val playlist = runBlocking { plex.members("7", ChannelBuilder.CandidateKind.playlist) }
        assertEquals(801, playlist.size)
        val first = (playlist.first() as ListMember.item).item; val pilot = (playlist.last() as ListMember.item).item
        val f600 = (playlist[600] as ListMember.item).item
        assertEquals(listOf("f0", "f600", "e1", "Show"), listOf(first.id, f600.id, pilot.id, pilot.seriesTitle))
        val collection = runBlocking { plex.members("9", ChannelBuilder.CandidateKind.collection) }
        assertEquals(801, collection.size)   // 800 films and the show; the season is left out
        assertEquals(ListMember.show("s1", "Show"), collection.last())
        assertEquals(emptyList<ChannelBuilder.Candidate>(), runBlocking { plex.lists(ChannelBuilder.CandidateKind.director, null) })
    }

    /** Emby and Jellyfin: playlists (not a music one) and collections, and what one holds in the list's own order (no sort,
     *  no `Recursive`): films and episodes as items, a show as a show, anything else left out. */
    @Test fun testJellyfinAndEmby() {
        val listsJSON = """{"TotalRecordCount":2,"Items":[{"Id":"p1","Name":"Bond","Type":"Playlist","MediaType":"Video","ChildCount":3},
            {"Id":"p2","Name":"Songs","Type":"Playlist","MediaType":"Audio","ChildCount":9}]}"""
        val membersJSON = """{"TotalRecordCount":4,"Items":[{"Id":"m2","Name":"B","Type":"Movie","ProductionYear":1990,"RunTimeTicks":60000000000},
            {"Id":"e1","Name":"Pilot","Type":"Episode","SeriesId":"s1","SeriesName":"Show","ParentIndexNumber":1,"IndexNumber":1,"RunTimeTicks":13200000000},
            {"Id":"s1","Name":"Show","Type":"Series"},{"Id":"x","Name":"Season 1","Type":"Season"}]}"""
        fun ids(m: List<ListMember>) = m.map { when (it) { is ListMember.item -> it.item.id; is ListMember.show -> "show " + it.id } }
        fun query() = queries.last()
        for (kind in listOf(ServerKind.jellyfin, ServerKind.emby)) {
            val jf = JellyfinClient(base, "tok", "u1", "dev", kind)
            routes += mapOf("/Users/u1/Items" to listsJSON, "/Playlists/p1/Items" to membersJSON)
            assertEquals("$kind", listOf(ChannelBuilder.Candidate(name = "Bond", id = "p1", count = 3)),
                         runBlocking { jf.lists(ChannelBuilder.CandidateKind.playlist, null) })
            assertTrue(query(), "IncludeItemTypes=Playlist" in query() && "ChildCount" in query())
            runBlocking { jf.lists(ChannelBuilder.CandidateKind.collection, null) }
            assertTrue(query(), "IncludeItemTypes=BoxSet" in query())
            assertEquals("$kind", listOf("m2", "e1", "show s1"), ids(runBlocking { jf.members("p1", ChannelBuilder.CandidateKind.playlist) }))
            assertTrue(query(), "UserId=u1" in query() && "SortBy" !in query() && "ProductionYear" in query())
            routes["/Users/u1/Items"] = membersJSON
            assertEquals("$kind", listOf("m2", "e1", "show s1"), ids(runBlocking { jf.members("c1", ChannelBuilder.CandidateKind.collection) }))
            assertTrue(query(), "ParentId=c1" in query() && "Recursive" !in query() && "SortBy" !in query())
        }
    }
}
