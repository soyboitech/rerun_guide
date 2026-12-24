package com.rerunguide.core

import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.ZonedDateTime
import java.util.Locale
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.floor

/** Turns a flat library into channel definitions and resolves definitions back into items. */
object ChannelBuilder {
    /**
     * The automatic channel lineup. Up front, when the library has enough for them: New Releases (films from this year and last),
     * New This Season (TV from this year and last), Just Added (anything added in the last 60 days), Unwatched (films the
     * signed-in user hasn't seen), then the classic channels (TV and films from before 1970). After that every genre, theme,
     * marathon, director, actor and year channel, scattered with a fixed seed so the lineup feels like cable, not an
     * alphabetical list, yet is identical on every device.
     * Genre channels get retro names ("Studio Audience", "Gumshoe", "Toon Block"); unknown genres keep their own name.
     * No channel mixes films and TV: a genre gets a films channel with ≥ `minItems` films and a TV channel with
     * ≥ `minItems` episodes, and director, actor and year channels are films. Only the biggest groups make the lineup
     * (`maxSeries` marathons, `maxPeople` directors and actors, 3 years), by the titles that were there when the day began:
     * one added today takes no other channel off the dial before tomorrow. A channel whose episodes are all one show's
     * plays In order, like a marathon (`isOneShow`). `lists` (`automaticLists`) end it, a channel each, In order as the
     * list is.
     */
    fun automaticChannels(from: List<MediaItem>, minItems: Int = 4, maxSeries: Int = 24, maxPeople: Int = 12,
                          now: Instant = Instant.now(), lists: List<RuleChip> = emptyList()): List<ChannelDefinition> {
        val library = from
        val today = GuideGenerator.startOfDay(now, ZoneId.systemDefault()).toInstant()   // the same lineup all day
        fun def(id: String, name: String, tag: String, rule: List<RuleChip>, order: PlayOrder = PlayOrder.shuffle) =
            ChannelDefinition(id = id, number = 0, name = name, tag = tag, rule = rule, order = order)
        fun span(items: List<MediaItem>): List<RuleChip> {
            val years = items.mapNotNull { it.year }
            return if (years.isEmpty()) emptyList() else listOf(RuleChip.years(years.min() / 10 * 10, years.max()))
        }
        fun count(rule: List<RuleChip>): Int = library.count { i -> rule.all { matches(it, i, today) } }

        // Lead channels.
        val year = today.atZone(ZoneId.systemDefault()).year
        val lead = mutableListOf<ChannelDefinition>()
        for ((id, name, tag, rule, order) in listOf(
            Lead("lead:new-movies", "New Releases", "Films from ${year - 1}–$year", listOf(RuleChip.years(year - 1, year), RuleChip.movies), PlayOrder.newestFirst),
            Lead("lead:new-tv", "New This Season", "TV from ${year - 1}–$year", listOf(RuleChip.years(year - 1, year), RuleChip.tv), PlayOrder.shuffle),
            Lead("lead:just-added", "Just Added", "Films new on the server", listOf(RuleChip.addedWithin(days = 60), RuleChip.movies), PlayOrder.shuffle),
            Lead("lead:unwatched", "Unwatched", "Films you haven’t seen", listOf(RuleChip.unwatched, RuleChip.movies), PlayOrder.shuffle),
            Lead("lead:just-added-tv", "Fresh Episodes", "TV new on the server", listOf(RuleChip.addedWithin(days = 60), RuleChip.tv), PlayOrder.shuffle),
            Lead("lead:classic-tv", "Front Porch", "Classic TV, before 1970", listOf(RuleChip.years(1900, 1969), RuleChip.tv), PlayOrder.shuffle),
            Lead("lead:classic-movies", "The Vault", "Classic films, before 1970", listOf(RuleChip.years(1900, 1969), RuleChip.movies), PlayOrder.shuffle),
        )) {
            val items = library.filter { i -> rule.all { matches(it, i, today) } }
            if (items.size >= minItems) lead.add(def(id, name, tag, rule, order = if (isOneShow(items)) PlayOrder.inOrder else order))
        }

        val byGenre = LinkedHashMap<String, MutableList<MediaItem>>()
        val showTitle = HashMap<String, String>()
        val bySeries = HashMap<String, Tally>()
        val byDirector = HashMap<String, Tally>()
        val byActor = HashMap<String, Tally>()
        val byYear = HashMap<Int, Tally>()
        for (item in library) {
            val began = item.addedAt == null || item.addedAt < today
            for (g in item.genres) byGenre.getOrPut(g) { mutableListOf() }.add(item)
            when (item.kind) {
                MediaItem.Kind.episode -> {
                    val key = item.seriesID ?: item.seriesTitle ?: continue
                    showTitle.getOrPut(key) { item.seriesTitle ?: key }
                    bySeries.getOrPut(key, ::Tally).add(began)
                }
                MediaItem.Kind.movie -> {
                    for (d in item.directors) byDirector.getOrPut(d, ::Tally).add(began)
                    for (a in item.actors) byActor.getOrPut(a, ::Tally).add(began)
                    item.year?.let { y -> byYear.getOrPut(y, ::Tally).add(began) }
                }
            }
        }

        var genres = mutableListOf<ChannelDefinition>()
        for ((g, all) in byGenre) {
            if (all.size < minItems) continue
            val items = all.filter { matches(RuleChip.genre(g), it, today) }   // what the channel will really air (kids' titles leave horror)
            val movies = items.filter { it.kind == MediaItem.Kind.movie }
            val eps = items.filter { it.kind == MediaItem.Kind.episode }
            if (movies.size >= minItems) {
                val (mn, md) = retroName(g, ShelfKind.movies)
                genres.add(def("genre:$g:movies", mn, decadeTag(md, movies.mapNotNull { it.year }), listOf(RuleChip.genre(g)) + span(movies) + RuleChip.movies))
            }
            if (eps.size >= minItems) {
                val (tn, td) = retroName(g, ShelfKind.tv)
                val years = span(eps)
                val airs = if (years.isEmpty()) eps else eps.filter { it.year != null }   // a years chip leaves off an episode with no year
                genres.add(def("genre:$g:tv", tn, decadeTag(td, eps.mapNotNull { it.year }), listOf(RuleChip.genre(g)) + years + RuleChip.tv,
                               order = if (isOneShow(airs)) PlayOrder.inOrder else PlayOrder.shuffle))
            }
        }
        // Two channels with the same retro name (two genres mapping to one, or a genre missing from the table) get told apart by what's on them.
        val dupes = genres.groupBy { it.name }.filter { it.value.size > 1 }.keys
        genres = genres.map { gd ->
            if (gd.name !in dupes) return@map gd
            val kind = if (RuleChip.tv in gd.rule) "TV" else if (RuleChip.movies in gd.rule) "Films"
                else gd.id.split(":").filter { it.isNotEmpty() }.drop(1).firstOrNull() ?: ""
            gd.copy(name = gd.name + " ($kind)")
        }.toMutableList()
        // Themed channels: a keyword search within a few related genres, for what no genre tag covers.
        val themes = listOf(
            def("theme:monsters", "Creature Feature", "Monster movies",
                listOf(RuleChip.movies, RuleChip.anyGenre(monsterGenres), RuleChip.keywords(monsterWords))),
        ).filter { count(it.rule) >= minItems }
        // The biggest groups, then those that had too few for a channel when the day began.
        fun <K> biggest(groups: Map<K, Tally>, max: Int, order: Comparator<K>): List<K> =
            groups.entries.filter { it.value.all >= minItems }
                .sortedWith(compareByDescending<Map.Entry<K, Tally>> { if (it.value.began >= minItems) it.value.began else 0 }
                    .thenByDescending { if (it.value.began >= minItems) 0 else it.value.all }.thenBy(order) { it.key })
                .take(max).map { it.key }
        val series = biggest(bySeries, maxSeries, ::swiftCompare).map {
            def("series:$it", showTitle.getValue(it), "Marathon", listOf(RuleChip.series(id = it, title = showTitle.getValue(it))), order = PlayOrder.inOrder)
        }
        val directors = biggest(byDirector, maxPeople, ::swiftCompare).map { def("director:$it", it, "Director", listOf(RuleChip.director(it), RuleChip.movies)) }
        val actors = biggest(byActor, maxPeople, ::swiftCompare).map { def("actor:$it", it, "Actor", listOf(RuleChip.actor(it), RuleChip.movies)) }
        val years = biggest(byYear, 3, naturalOrder())
            .map { def("year:$it", "Class of ’" + String.format(Locale.ROOT, "%02d", it % 100), "Films from $it", listOf(RuleChip.year(it), RuleChip.movies)) }

        // Scatter the rest with a fixed seed: same channels → same order on every device and launch.
        val rng = SeededGenerator(seed = "retro-binge-dial")
        val rest = (genres + themes + series + directors + actors + years).sortedWith { a, b -> swiftCompare(a.id, b.id) }.shuffled(using = rng)
        val all = (lead + rest).toMutableList()
        // Last, so they renumber nothing: the viewer's favorites (`MediaItem.favorite`), films and TV.
        for ((id, name, tag, rule) in listOf(
            Lead("favorites:movies", "Viewer’s Choice", "Your favorite films", listOf(RuleChip.favorite, RuleChip.movies), PlayOrder.shuffle),
            Lead("favorites:tv", "Viewer’s Choice TV", "Your favorite shows", listOf(RuleChip.favorite, RuleChip.tv), PlayOrder.shuffle),
        )) {
            val items = library.filter { i -> rule.all { matches(it, i, today) } }
            if (items.size >= minItems) all.add(def(id, name, tag, rule, order = if (isOneShow(items)) PlayOrder.inOrder else PlayOrder.shuffle))
        }
        for (chip in lists) when (chip) {
            is RuleChip.playlist -> all.add(def("playlist:${chip.id}", chip.title, "Playlist", listOf(chip), order = PlayOrder.inOrder))
            is RuleChip.collection -> all.add(def("collection:${chip.id}", chip.title, "Collection", listOf(chip), order = PlayOrder.inOrder))
            else -> {}
        }
        var n = 0
        for (i in all.indices) {
            n = if (i == 0) 2 else n + 1 + (StableHash.fnv1a(all[i].id) % 3u).toInt()
            if (n == Channel.scrambledNumber) n += 1   // 99 belongs to the scrambled channel
            all[i] = all[i].copy(number = n)
        }
        // Films for the nearest holiday, picked day by day (`Holiday`), after the new arrivals. The tag stays put: a lineup
        // built on February 1 can still be up on the 2nd. Added once the rest are numbered, so only the few channels right
        // behind it step up.
        if (Holiday.airs(library, from = maxOf(minItems, Holiday.minFilms))) {
            val at = all.takeWhile { it.id.startsWith("lead:") && !it.id.startsWith("lead:classic") }.size
            val holiday = def("holiday", "Holiday Special", "Films for the nearest holiday", listOf(RuleChip.holiday))
            all.add(at, holiday.copy(number = if (at == 0) 2 else all[at - 1].number + 1))
            return numberedOnce(all, taken = setOf(Channel.scrambledNumber), kept = emptySet())
        }
        return all
    }

    private data class Lead(val id: String, val name: String, val tag: String, val rule: List<RuleChip>, val order: PlayOrder)

    /** How many titles a show, a person or a year has, and how many of them were there when the day began. */
    private class Tally {
        var all = 0; var began = 0
        fun add(early: Boolean) { all += 1; if (early) began += 1 }
    }

    /** `defs` (the automatic channels, with the viewer's edits on them) with no number twice: a typed number reaches one
     *  channel only. Those in `kept`, whose number the viewer set, choose first; then each steps past `taken` (the custom
     *  channels' numbers, and 99) and past the ones before it. */
    fun numberedOnce(defs: List<ChannelDefinition>, taken: Set<Int>, kept: Set<String>): List<ChannelDefinition> {
        val out = defs.toMutableList(); val used = taken.toMutableSet()
        for (first in listOf(true, false)) for (i in out.indices) if ((out[i].id in kept) == first) {
            while (!used.add(out[i].number)) out[i] = out[i].copy(number = out[i].number + 1)
        }
        return out
    }

    /** Episodes, all of one show (`GuideGenerator.showKey`). An automatic channel of them plays In order, like the show's
     *  marathon: on Shuffle they would air at random, since shows take turns only from two. */
    internal fun isOneShow(items: List<MediaItem>): Boolean {
        val show = GuideGenerator.showKey(items.firstOrNull() ?: return false)
        return items.all { it.kind == MediaItem.Kind.episode && GuideGenerator.showKey(it) == show }
    }

    internal enum class ShelfKind { movies, tv, mixed }

    private data class Names(val movies: Pair<String, String>, val tv: Pair<String, String>, val mixed: Pair<String, String>)
    private fun n(mn: String, md: String, tn: String, td: String, xn: String, xd: String) = Names(mn to md, tn to td, xn to xd)

    private val retroTable: Map<String, Names> = mapOf(
        "action" to n("Adrenaline", "Action films", "Stunt Hour", "Action TV", "Adrenaline", "Action"),
        "action & adventure" to n("Thrill Ride", "Action & adventure films", "Thrill Ride", "Action & adventure TV", "Thrill Ride", "Action & adventure"),
        "adventure" to n("The Matinee", "Adventure films", "Wide World", "Adventure TV", "The Matinee", "Adventure"),
        "animation" to n("The Big Cartoon", "Animated films", "Toon Block", "Cartoons", "Toon Block", "Animation"),
        "anime" to n("Anime Features", "Anime films", "Anime Block", "Anime", "Anime Block", "Anime"),
        "biography" to n("Life Stories", "Biopics", "Portraits", "Biographies", "Life Stories", "Biographies"),
        "children" to n("Kids’ Matinee", "Kids’ films", "After School", "Kids’ TV", "After School", "Kids"),
        "kids" to n("Kids’ Matinee", "Kids’ films", "After School", "Kids’ TV", "After School", "Kids"),
        "comedy" to n("Funny Business", "Comedy films", "Studio Audience", "Sitcoms", "Studio Audience", "Comedy"),
        "crime" to n("Mean Streets", "Crime films", "Gumshoe", "Detectives", "Gumshoe", "Crime"),
        "documentary" to n("True Stories", "Documentaries", "Field Notes", "Documentary TV", "True Stories", "Documentaries"),
        "drama" to n("The Picture Show", "Drama films", "Prime Time", "Drama series", "Prime Time", "Drama"),
        "family" to n("Family Hour", "Family films", "Family Room", "Family TV", "Family Hour", "Family"),
        "fantasy" to n("Once Upon", "Fantasy films", "The Realm", "Fantasy TV", "Once Upon", "Fantasy"),
        "food" to n("Dinner Bell", "Food", "Dinner Bell", "Food TV", "Dinner Bell", "Food"),
        "game show" to n("Game Night", "Game shows", "Game Night", "Game shows", "Game Night", "Game shows"),
        "history" to n("Days Gone By", "History films", "The Archive", "History TV", "Days Gone By", "History"),
        "holiday" to n("Yule Log", "Holiday films", "Tinsel Time", "Holiday TV", "Yule Log", "Holiday"),
        "home and garden" to n("Open House", "Home & garden", "Open House", "Home & garden", "Open House", "Home & garden"),
        "horror" to n("Fright Night", "Horror films", "Chiller", "Horror TV", "Fright Night", "Horror"),
        "martial arts" to n("Kung Fu Theater", "Martial arts", "Kung Fu Theater", "Martial arts", "Kung Fu Theater", "Martial arts"),
        "mini-series" to n("The Miniseries", "Mini-series", "The Miniseries", "Mini-series", "The Miniseries", "Mini-series"),
        "music" to n("The Jukebox", "Music films", "Video Hour", "Music TV", "The Jukebox", "Music"),
        "musical" to n("Showtunes", "Musicals", "Showtunes", "Musicals", "Showtunes", "Musicals"),
        "mystery" to n("Whodunit", "Mystery films", "Case Files", "Mystery TV", "Whodunit", "Mysteries"),
        "news" to n("Newsroom", "News", "Newsroom", "News", "Newsroom", "News"),
        "reality" to n("Real Life", "Reality TV", "Real Life", "Reality TV", "Real Life", "Reality TV"),
        "romance" to n("Date Night", "Romance films", "Love Lines", "Romance TV", "Date Night", "Romance"),
        "sci-fi" to n("Final Frontier", "Sci-fi films", "Space Age", "Sci-fi TV", "Space Age", "Sci-fi"),
        "science fiction" to n("Final Frontier", "Sci-fi films", "Space Age", "Sci-fi TV", "Space Age", "Sci-fi"),
        "soap" to n("Daytime", "Soaps", "Daytime", "Soaps", "Daytime", "Soaps"),
        "sport" to n("Game Day", "Sports films", "Sports Desk", "Sports TV", "Game Day", "Sports"),
        "sports" to n("Game Day", "Sports films", "Sports Desk", "Sports TV", "Game Day", "Sports"),
        "superhero" to n("Capes & Cowls", "Superhero films", "Secret Identity", "Superhero TV", "Capes & Cowls", "Superheroes"),
        "suspense" to n("Nail Biter", "Suspense films", "Held Breath", "Suspense TV", "Nail Biter", "Suspense"),
        "talk show" to n("Late Night", "Talk shows", "Late Night", "Talk shows", "Late Night", "Talk shows"),
        "thriller" to n("Edge of Your Seat", "Thrillers", "Cliffhanger", "Thriller TV", "Edge of Your Seat", "Thrillers"),
        "travel" to n("Passport", "Travel films", "Road Trip", "Travel TV", "Passport", "Travel"),
        "war" to n("The Front", "War films", "War Room", "War TV", "The Front", "War"),
        "western" to n("Dusty Trails", "Westerns", "The Frontier", "Western TV", "Dusty Trails", "Westerns"),
    )

    /**
     * Retro channel names for the common genres ("Studio Audience", "Gumshoe"). Returns (name, descriptor);
     * the descriptor becomes the tag with the decade span appended. Unknown genres fall back to the genre itself.
     */
    internal fun retroName(genre: String, kind: ShelfKind): Pair<String, String> {
        val e = retroTable[genre.lowercase()]
        if (e != null) return when (kind) { ShelfKind.movies -> e.movies; ShelfKind.tv -> e.tv; ShelfKind.mixed -> e.mixed }
        return when (kind) {
            ShelfKind.movies -> "$genre Movies" to "$genre films"
            ShelfKind.tv -> "$genre TV" to "$genre TV"
            ShelfKind.mixed -> genre to genre
        }
    }

    /**
     * Items matching every chip of the rule, in the sequence the channel's `order` wants
     * (`inOrder`: season/episode then year; `newestFirst`: year descending; `shuffle`: library order, shuffled per day by the scheduler,
     * or on the tape with the shows taking turns when it is episodes of two or more shows).
     * A playlist or collection chip takes its items from `lists` (the list's library ids, `listItems`), and In order is
     * the list's own order; the rule's other chips still narrow them.
     */
    fun resolve(definition: ChannelDefinition, library: List<MediaItem>, now: Instant = Instant.now(),
                lists: Map<String, List<String>> = emptyMap()): List<MediaItem> {
        val today = GuideGenerator.startOfDay(now, ZoneId.systemDefault()).toInstant()   // a title leaves an Added chip's days at midnight, not in mid-day
        // A marathon whose show's copies were merged under another library's (`Duplicates`) follows it by title.
        // ponytail: a show gone from the library hands its chip to another of the same name, if any; say so if it bites.
        val rule = definition.rule.map { chip ->
            if (chip !is RuleChip.series || library.any { it.seriesID == chip.id }) return@map chip
            val moved = library.firstOrNull { it.seriesTitle == chip.title && it.seriesID != null }?.seriesID ?: return@map chip
            RuleChip.series(id = moved, title = chip.title)
        }
        val list = definition.listID
        val items = if (list != null) {
            val ids = lists[list] ?: emptyList(); val listed = ids.toHashSet()
            val byID = HashMap<String, MediaItem>(); for (i in library) if (i.id in listed) byID.putIfAbsent(i.id, i)
            ids.mapNotNull { byID[it] }.filter { item -> rule.all { it.listID != null || matches(it, item, today) } }
        } else library.filter { item -> rule.all { matches(it, item, today) } }
        return when (definition.order) {
            PlayOrder.shuffle -> items
            PlayOrder.inOrder -> if (list == null) items.sortedWith(::episodeOrder) else items
            PlayOrder.newestFirst -> items.sortedWith { a, b ->
                compareValues(b.year ?: 0, a.year ?: 0).takeIf { it != 0 } ?: swiftCompare(b.title, a.title)
            }
        }
    }

    /** In order: season, episode, then year and title. */
    internal fun episodeOrder(a: MediaItem, b: MediaItem): Int =
        compareValues(a.season ?: 0, b.season ?: 0).takeIf { it != 0 } ?: compareValues(a.episode ?: 0, b.episode ?: 0).takeIf { it != 0 }
            ?: compareValues(a.year ?: 0, b.year ?: 0).takeIf { it != 0 } ?: swiftCompare(a.title, b.title)

    fun matches(chip: RuleChip, item: MediaItem, now: Instant = Instant.now()): Boolean = when (chip) {
        is RuleChip.addedWithin -> item.addedAt?.let { it >= now.plusSeconds(-chip.days.toDouble() * 86_400) } ?: false
        is RuleChip.genre -> chip.value in item.genres && !(chip.value.lowercase() in grownUpGenres && isForKids(item))
        is RuleChip.years -> item.year?.let { it in chip.from..chip.to } ?: false
        is RuleChip.director -> chip.name in item.directors
        is RuleChip.actor -> chip.name in item.actors
        is RuleChip.series -> item.seriesID == chip.id || (item.seriesID == null && item.seriesTitle == chip.title)
        is RuleChip.year -> item.year == chip.value
        RuleChip.movies -> item.kind == MediaItem.Kind.movie
        RuleChip.tv -> item.kind == MediaItem.Kind.episode
        is RuleChip.anyGenre -> item.genres.any { it in chip.genres }
        is RuleChip.keywords -> mentions(item, chip.words)
        RuleChip.unwatched -> !item.watched
        RuleChip.favorite -> item.favorite
        RuleChip.holiday -> Holiday.isGroundhogDay(item) || Holiday.entries.any { it.has(item) }
        is RuleChip.playlist, is RuleChip.collection -> false   // `resolve` takes a list's items from its table, not by matching
    }

    /** Genres whose channels stay grown-up: a kids' title tagged with one (the animated Gremlins series is "Horror") is left off. */
    internal val grownUpGenres = setOf("horror", "thriller")

    /**
     * Made for children: tagged Children, Kids or Family, rated for kids, or animated without a rating for older viewers
     * (an adult animated horror like Love, Death & Robots is TV-MA and stays).
     * ponytail: US ratings only; another country's rating on an animated title counts as not older.
     */
    internal fun isForKids(item: MediaItem): Boolean {
        val genres = item.genres.map { it.lowercase() }.toSet()
        val rating = item.contentRating?.uppercase()
        if (genres.any { it in setOf("children", "kids", "family") }) return true
        if (rating in setOf("TV-Y", "TV-Y7", "TV-Y7-FV", "TV-G", "G")) return true
        return "animation" in genres && rating !in setOf("TV-14", "TV-MA", "PG-13", "R", "NC-17")
    }

    /** Word-start, case-insensitive search of the title and overview: "creature" takes "creatures", not "procreature". */
    internal fun mentions(item: MediaItem, any: List<String>): Boolean {
        val text = (item.title + " " + (item.overview ?: "")).lowercase()
        return any.any { w ->
            if (w.isEmpty()) return@any false   // Foundation finds no range for an empty needle
            var from = 0
            while (true) {
                val r = text.indexOf(w, from)
                if (r < 0) break
                if (r == 0 || !Character.isLetter(text.codePointBefore(r))) return@any true
                from = r + w.length
            }
            false
        }
    }

    /**
     * The keywords for "Creature Feature": lowercase, word-start prefixes ("werewol" takes werewolf and werewolves).
     * "shark" alone matches loan sharks and shark-infested waters; "great white" is the one that eats people.
     */
    internal val monsterWords = listOf("monster", "kaiju", "godzilla", "king kong", "kong:", "creature", "werewol", "vampire", "zombie",
        "frankenstein", "dracula", "mummy", "dinosaur", "great white", "megalodon", "gremlin", "xenomorph",
        "kraken", "leviathan", "cryptid", "sasquatch", "bigfoot", "swamp thing")
    /** The genres searched for those keywords: Fantasy would add Terabithia and Spirited Away; Action/Adventure adds Jurassic Park and Kong. */
    internal val monsterGenres = listOf("Horror", "Science Fiction", "Sci-Fi", "Action", "Adventure")

    /**
     * The "what's new" channels: New Releases, New This Season, Just Added, and any channel with an "Added in the last N
     * days" chip.
     */
    fun isFresh(d: ChannelDefinition): Boolean =
        d.id in setOf("lead:new-movies", "lead:new-tv", "lead:just-added", "lead:just-added-tv") || d.rule.any { it is RuleChip.addedWithin }

    /**
     * The channels that air a title from the day it was added: the `isFresh` ones, which are there to show it, and the
     * list channels, whose rows name what they air (a list made of new titles airs them at once). On every other channel
     * it joins the next day (`GuideGenerator.schedule`).
     */
    internal fun airsSameDay(d: ChannelDefinition): Boolean = isFresh(d) || d.listID != null

    /** Resolve definitions against the library, dropping channels with nothing to air. */
    fun channels(definitions: List<ChannelDefinition>, library: List<MediaItem>, now: Instant = Instant.now(),
                 lists: Map<String, List<String>> = emptyMap()): List<Channel> =
        definitions.mapNotNull { d -> resolve(d, library, now, lists).takeIf { it.isNotEmpty() }?.let { Channel(d, it) } }

    /** Convenience: automatic channels resolved. Used by tests. */
    fun channels(from: List<MediaItem>, minItems: Int = 4): List<Channel> =
        channels(automaticChannels(from, minItems = minItems), from)

    enum class CandidateKind(val rawValue: String) {
        director("Director"), actor("Actor"), series("Show marathon"), playlist("Playlist"), collection("Collection");

        /** Listed by the server (`MediaServer.lists`), not counted in the library. */
        val fromServer: Boolean get() = this == playlist || this == collection
        /** The card's line in the picker's first step. */
        val blurb: String
            get() = when (this) {
                director -> "One filmmaker, back to back."
                actor -> "Follow one face through your library."
                series -> "One series, every episode in order."
                playlist -> "A playlist from your server, in its order."
                collection -> "A collection from your server, start to finish."
            }
        /** The second step's title, and the line under it. */
        val pickTitle: String
            get() = when (this) {
                director -> "Pick a director"
                actor -> "Pick an actor"
                series -> "Pick a show"
                playlist -> "Pick a playlist"
                collection -> "Pick a collection"
            }
        val pickLine: String
            get() = when (this) {
                playlist -> "The video playlists on your server."
                collection -> "The collections on your server."
                else -> "Only names with enough in your library to fill an evening are listed."
            }
        /** A card's line in the second step: "12 films in your library", or "12 titles" for a server's list. */
        fun countLine(n: Int): String = when (this) {
            series -> "$n episodes in your library"
            playlist, collection -> if (n == 1) "1 title" else "$n titles"
            else -> "$n films in your library"
        }
    }
    data class Candidate(val name: String, val id: String?, val count: Int)

    /** Names with enough in the library to fill an evening, for the "New channel" picker. Sorted by count desc, then name. */
    fun candidates(kind: CandidateKind, library: List<MediaItem>, minItems: Int = 3): List<Candidate> {
        val counts = LinkedHashMap<String, Pair<String?, Int>>()
        fun bump(key: String, id: String?) { val c = counts[key]; counts[key] = (c?.first ?: id) to ((c?.second ?: 0) + 1) }
        for (item in library) {
            when (kind) {
                CandidateKind.director -> if (item.kind == MediaItem.Kind.movie) for (d in item.directors) bump(d, null)
                CandidateKind.actor -> if (item.kind == MediaItem.Kind.movie) for (a in item.actors) bump(a, null)
                CandidateKind.series -> { val t = item.seriesTitle; if (item.kind == MediaItem.Kind.episode && t != null) bump(t, item.seriesID) }
                CandidateKind.playlist, CandidateKind.collection -> {}   // the server lists them
            }
        }
        return counts.entries.filter { it.value.second >= minItems }
            .map { Candidate(name = it.key, id = it.value.first, count = it.value.second) }
            .sortedWith { a, b -> if (a.count != b.count) b.count - a.count else swiftCompare(a.name, b.name) }
    }

    /**
     * The library ids a playlist or collection airs, in its order: a member by its id, else by `Duplicates.key` (the copy
     * the merge kept, maybe another library's); a show as its episodes in order (by its id, else its title). What is not
     * in the libraries on the air is left out, and nothing airs twice.
     */
    fun listItems(members: List<ListMember>, library: List<MediaItem>): List<String> = listRows(mapOf("" to members), library).getValue("")

    /** `listItems` of many lists, by list id: the library is indexed once for all of them. */
    fun listRows(lists: Map<String, List<ListMember>>, library: List<MediaItem>): Map<String, List<String>> {
        val byID = HashMap<String, MediaItem>(); for (i in library) byID.putIfAbsent(i.id, i)
        val byKey = HashMap<String, MediaItem>(); for (i in library) Duplicates.key(i)?.let { byKey.putIfAbsent(it, i) }
        val byShow = library.filter { it.kind == MediaItem.Kind.episode }.groupBy { it.seriesID }
        return lists.mapValues { (_, members) ->
            val seen = HashSet<String>()
            members.flatMap { m ->
                when (m) {
                    is ListMember.item -> listOfNotNull(byID[m.item.id] ?: Duplicates.key(m.item)?.let { byKey[it] })
                    is ListMember.show ->
                        (byShow[m.id] ?: library.filter { it.kind == MediaItem.Kind.episode && it.seriesTitle == m.title }).sortedWith(::episodeOrder)
                }
            }.map { it.id }.filter { seen.add(it) }
        }
    }

    /** The server's playlists or collections to look into for channels of their own: the biggest, by name.
     *  shortcut: 24 of a kind, as many as marathons; a server full of collections gets the rest by hand in New channel. */
    fun biggest(found: List<Candidate>, max: Int = 24): List<Candidate> {
        val byName = Comparator<Candidate> { a, b -> swiftCompare(a.name, b.name).takeIf { it != 0 } ?: swiftCompare(a.id!!, b.id!!) }
        return found.filter { it.id != null }.sortedWith(compareByDescending<Candidate> { it.count }.then(byName)).take(max).sortedWith(byName)
    }

    /** Those of them that become channels: `rows` (`listRows`) has `minItems` titles or more, as for every automatic
     *  channel, and no list before airs the same (a film library and its 4K twin each keep the collection). */
    fun automaticLists(kind: CandidateKind, found: List<Candidate>, rows: Map<String, List<String>>, minItems: Int = 4): List<RuleChip> {
        val seen = HashSet<List<String>>()
        return found.mapNotNull { c ->
            val id = c.id ?: return@mapNotNull null
            val ids = rows[id] ?: return@mapNotNull null
            if (ids.size < minItems || !seen.add(ids)) null
            else if (kind == CandidateKind.playlist) RuleChip.playlist(id = id, title = c.name) else RuleChip.collection(id = id, title = c.name)
        }
    }

    internal fun decadeTag(genre: String, years: List<Int>): String {
        val lo = years.minOrNull() ?: return genre
        val hi = years.max()
        // "80s" for the 1900s, "2010s" from 2000 on, so "50s–2020s" can't be read as the 1920s.
        val d = { y: Int -> if (y < 2000) "${y % 100 / 10 * 10}s" else "${y / 10 * 10}s" }
        return "$genre, " + (if (lo / 10 == hi / 10) d(lo) else "${d(lo)}–${d(hi)}")
    }
}

/** FNV-1a 64 of a string seeding SplitMix64. Stable across processes and devices. */
class SeededGenerator(private var state: ULong) {
    constructor(seed: String) : this(StableHash.fnv1a(seed))

    fun next(): ULong {
        state += 0x9e3779b97f4a7c15uL
        var z = state
        z = (z xor (z shr 30)) * 0xbf58476d1ce4e5b9uL
        z = (z xor (z shr 27)) * 0x94d049bb133111ebuL
        return z xor (z shr 31)
    }

    /** Swift's `RandomNumberGenerator.next(upperBound:)`: Lemire's nearly divisionless method, same draws, same result. */
    fun next(upperBound: ULong): ULong {
        require(upperBound != 0uL) { "upperBound cannot be zero." }
        var random = next()
        var low = random * upperBound
        if (low < upperBound) {
            val t = (0uL - upperBound) % upperBound
            while (low < t) {
                random = next()
                low = random * upperBound
            }
        }
        return multiplyHighUnsigned(random, upperBound)
    }

    /** Swift's `Int.random(in: 0..<until, using:)`. */
    fun nextInt(until: Int): Int {
        require(until > 0) { "Can't get random value with an empty range" }
        return next(until.toULong()).toInt()
    }

    private fun multiplyHighUnsigned(a: ULong, b: ULong): ULong {
        val aLo = a and 0xffffffffuL
        val aHi = a shr 32
        val bLo = b and 0xffffffffuL
        val bHi = b shr 32
        val lh = aLo * bHi
        val hl = aHi * bLo
        val mid = ((aLo * bLo) shr 32) + (lh and 0xffffffffuL) + (hl and 0xffffffffuL)
        return aHi * bHi + (lh shr 32) + (hl shr 32) + (mid shr 32)
    }
}

/** Swift's `shuffled(using:)`: Fisher–Yates front to back, each swap partner from `Int.random(in: 0..<remaining)`. */
fun <T> List<T>.shuffled(using: SeededGenerator): List<T> {
    val result = toMutableList()
    var amount = result.size
    var i = 0
    while (amount > 1) {
        val r = using.nextInt(amount)
        amount -= 1
        java.util.Collections.swap(result, i, i + r)
        i += 1
    }
    return result
}

/** Deterministic scheduler. Same (lineup, day) → identical schedule on every device, every launch. No server state. */
object GuideGenerator {
    /** Guide grid resolution. Slots are (runtime + `pad`) rounded UP to a multiple of this. */
    const val blockLength: Double = 30.0 * 60
    /** Breathing room so a 28-minute episode isn't jammed into one block: ceil((runtime + 3 min) / 30 min) blocks. */
    const val pad: Double = 3.0 * 60
    /** A channel with fewer titles than this when a day begins (the automatic channels' `minItems`) is a new one. */
    internal const val few = 4

    internal fun startOfDay(t: Instant, zone: ZoneId): ZonedDateTime = t.atZone(zone).toLocalDate().atStartOfDay(zone)

    /**
     * Every channel of `lineup` tiling `day` from local midnight to the next local midnight, by channel id (the Swift
     * `schedule(lineup:day:calendar:)`). A day depends only on the titles that were there when it began
     * (`MediaItem.addedAt`; one with no date always was): a title added during the day joins at midnight, so it moves
     * nothing that is on. Two kinds of channel air it the same day: the ones that are there to show it
     * (`ChannelBuilder.airsSameDay`), and those with fewer than `few` titles when the day began, or a new library's guide
     * would be empty until midnight. They are scheduled again with it, last, and give way to all the others, which gave
     * way to what they aired without it. In order channels, and Shuffle channels of two or more shows' episodes (the shows
     * take turns), run on a tape that carries on across midnight through the calendar year (`Tape`, `tileRun`); the
     * others draw a pool per day (`pool`, `tile`). Channels go in `dependencyOrder`, and each passes over a film or episode that
     * a channel scheduled before it is airing, while anything else will do (`Busy`): a shuffle channel takes its next
     * free item, a turns channel swaps in another show's next episode. So one can still air on two channels at once: an
     * In order channel never gives way; a shuffle channel with nothing free airs the first it passed over, opens with its
     * first item when another channel airs its first two, and re-picks its last slot from aired films before it repeats
     * one; a turns channel airs a packed half hour, or an episode with no partner, where it falls. Nothing airs twice in
     * a row (`repeatKey`), across midnight too, unless the channel has nothing else that fits: an overlap goes before a
     * repeat. Across midnight a few still can (`tile`, `tileRun`): on a small shuffle channel, around programs half a day
     * long or more, and where a turns channel swaps its first episode.
     */
    fun schedule(lineup: List<Channel>, day: Instant, calendar: ZoneId = ZoneId.systemDefault()): Map<String, List<Slot>> {
        val start = startOfDay(day, calendar)
        // Tile by time: a DST day is 23 or 25 hours, never assume 48 blocks.
        // (Start of the next day, not 24h on: where a DST change skips midnight, a day starts at 1:00.)
        val next = start.toLocalDate().plusDays(1).atStartOfDay(calendar)
        // The lineup as the day began, and the channels that air what came since.
        val began = mutableListOf<Channel>(); val late = mutableListOf<Channel>()
        for (ch in lineup) {
            val early = there(ch, start.toInstant())
            // Too few for a channel this morning: of titles, or for the holiday channel of films for any one holiday.
            val new = early.items.size < few ||
                (RuleChip.holiday in ch.definition.rule && early.items.size < ch.items.size && !Holiday.airs(early.items))
            var today = if (new || ChannelBuilder.airsSameDay(ch.definition)) there(ch, next.toInstant()) else early
            // Nothing all day (a server's clock is ahead, or a day before the channel's first title): all of it, never an empty row.
            if (today.items.isEmpty()) today = ch
            // An automatic channel with so few was not in the lineup when the day began: nothing gives way to it.
            if (new && !ch.isCustom) { late.add(today); continue }
            began.add(early)
            if (today.items.size > early.items.size) late.add(today)
        }
        val (year, lengths) = if ((began + late).any(::isContinuous)) dayLengths(start) else 0 to emptyList<Int>()
        // On December 31, January 1's length: the tapes look ahead to what they open the new year with (`tileRun`).
        val jan1 = if (year != 0 && next.year != year)
            (epoch(next.toLocalDate().plusDays(1).atStartOfDay(calendar).toInstant()) - epoch(next.toInstant())).toInt() else null
        var busy = Busy()
        val out = HashMap<String, List<Slot>>()
        fun place(lineup: List<Channel>) {
            for (ch in dependencyOrder(lineup)) {
                val s = scheduleOne(ch, start, next, year, lengths, jan1, busy)
                out[ch.id] = s; busy.add(s)
            }
        }
        place(began)
        if (late.any { it.id in out }) {   // what those aired without today's titles goes
            for (ch in late) out.remove(ch.id)
            busy = Busy(); out.values.forEach { busy.add(it) }
        }
        place(late)
        return out
    }

    /**
     * `ch` with the titles added before `time` only. An automatic channel with one show there plays it In order, as it
     * did until its second show came (`ChannelBuilder.isOneShow`).
     * shortcut: one that the viewer set to Shuffle while it had a single show plays In order too on the day the second
     * comes; tell the two apart (the definition would have to say it was edited) if that ever bites.
     */
    internal fun there(ch: Channel, time: Instant): Channel {
        if (ch.items.none { it.addedAt != null && it.addedAt >= time }) return ch
        val day = Channel(ch.definition, ch.items.filter { it.addedAt == null || it.addedAt < time })
        if (ch.isCustom || ch.order != PlayOrder.shuffle || !ChannelBuilder.isOneShow(day.items) || !takesTurns(ch)) return day
        return Channel(ch.definition.copy(order = PlayOrder.inOrder), day.items.sortedWith(ChannelBuilder::episodeOrder))
    }

    /** One channel's day on its own (no other channel in the way). */
    fun schedule(channel: Channel, day: Instant, calendar: ZoneId = ZoneId.systemDefault()): List<Slot> =
        schedule(listOf(channel), day, calendar)[channel.id] ?: emptyList()

    private fun scheduleOne(ch: Channel, start: ZonedDateTime, end: ZonedDateTime, year: Int, lengths: List<Int>, jan1: Int?, busy: Busy): List<Slot> {
        if (ch.items.isEmpty()) return emptyList()
        if (isContinuous(ch)) {
            val t = Tape(ch, yearStart = epoch(start.toInstant()) - lengths.sum())
            return tileRun(t, start.toInstant(), end.toInstant(), stateAt(t, year, lengths), year, busy, swaps = ch.order == PlayOrder.shuffle, jan1 = jan1)
        }
        // A day opens with one of its pool's first two items (`tile`), so tonight's last slot steers clear of both of
        // tomorrow's without scheduling tomorrow; of the first only when the pool has only two, where both would leave
        // it nothing. (A title that joins tomorrow can open it too: it did not air today.) Not an In order holiday
        // channel: its films are the day's own.
        val tomorrow = pool(ch, end); val two = tomorrow.take(2).map(::repeatKey)
        val opens = if (ch.order == PlayOrder.inOrder) emptyList() else if (tomorrow.any { repeatKey(it) !in two }) two else two.take(1)
        return tile(pool(ch, start), start.toInstant(), end.toInstant(), opens, busy)
    }

    // MARK: The tape (marathons that keep going, shows taking turns)

    /** The show an episode belongs to; a film, or an episode with no show, is its own. */
    internal fun showKey(item: MediaItem): String = item.seriesID ?: item.seriesTitle ?: item.id

    /** Episodes of two or more shows: on Shuffle the shows take turns, each in order. One show's air at random on
     *  Shuffle, so an automatic channel of one show is In order (`ChannelBuilder.isOneShow`). */
    fun takesTurns(ch: Channel): Boolean =
        ch.items.isNotEmpty() && ch.items.all { it.kind == MediaItem.Kind.episode } && !ChannelBuilder.isOneShow(ch.items)

    /** Runs on the tape. Never the holiday channel: its films are the day's holiday's. */
    internal fun isContinuous(ch: Channel): Boolean =
        RuleChip.holiday !in ch.definition.rule && (ch.order == PlayOrder.inOrder || (ch.order == PlayOrder.shuffle && takesTurns(ch)))

    /** Who gives way to whom: In order channels never do, then turns channels, then shuffle and newest first, then the
     *  "what's new" channels and any with an Unwatched chip, then Viewer’s Choice, and last the automatic playlist and
     *  collection channels: their items are this device's own finds and the signed-in user's watched state, favorites and
     *  lists, so a new find, a finished film, a new favorite or a new playlist moves nothing before them. */
    internal fun tier(ch: Channel): Int {
        val d = ch.definition
        if (d.listID != null && !d.isCustom) return 5
        if (RuleChip.favorite in d.rule) return 4
        if (ChannelBuilder.isFresh(d) || RuleChip.unwatched in d.rule) return 3
        return if (!isContinuous(ch)) 2 else if (ch.order == PlayOrder.inOrder) 0 else 1
    }

    /** The lineup by tier, in it the viewer's own channels last, then by id, hidden channels and channel 99 included. What a
     *  channel airs can move only the channels after it, so the ones whose items differ by device or by user go last (`tier`).
     *  Never by number: one new channel gives most of the others another. */
    internal fun dependencyOrder(channels: List<Channel>): List<Channel> =
        channels.map { tier(it) to it }.sortedWith { a, b ->
            if (a.first != b.first) a.first - b.first else if (a.second.isCustom != b.second.isCustom) a.second.isCustom.compareTo(b.second.isCustom)
            else swiftCompare(a.second.id, b.second.id)
        }.map { it.second }

    /** Whole epoch seconds (slot bounds are whole seconds); the tape and the busy index count in these. */
    internal fun epoch(t: Instant): Long = Math.round(t.epochSeconds)

    /** A title's draw for a channel's year or day, whose hash `seed` is: the smallest of a channel starts, and Shuffle goes
     *  by it. It is the title's own, so one title more or less changes nobody else's. Through `SeededGenerator`, because
     *  FNV-1a of ids that differ in their last digits alone comes out close together. 40 bits of it, so that the title's
     *  index (23 bits, eight million titles) fits below it in one number: those sort fast, and a tie goes by the index. */
    internal fun draw(id: String, seed: ULong): Long = (SeededGenerator(StableHash.fnv1a(id, seed)).next() shr 24).toLong()

    /** The index below a draw, or below a date (`Tape.arrivals`). */
    private fun index(packed: Long): Int = (packed and 0x7fffff).toInt()

    /** The channel's items in the order they come round (`order`, by index). In order: as they are, one round. Turns: a
     *  round per show (shows by name, each in order), and show A's next episode airs, then B's, then C's. How far each
     *  round is, and what is there to air: `TapeState`. */
    internal class Tape(ch: Channel, val yearStart: Long) {   // when the year began
        val id = ch.id
        private val items = ch.items
        private val order: IntArray
        // By place in `order`: slot length and packed length (seconds), whether it shares its half hour, its `repeatKey` as
        // a number, its show.
        val len: IntArray; val part: IntArray; val short: BooleanArray; val keyID: IntArray; val showOf: IntArray
        /** When each place's item came, above the place (as in `draw`), the earliest first. Those there as the year began
         *  count as one date. */
        val arrivals: LongArray
        /** Airs a title the day it comes (`ChannelBuilder.airsSameDay`). */
        val sameDay = ChannelBuilder.airsSameDay(ch.definition)

        init {
            val shows = if (ch.order == PlayOrder.shuffle) {
                val groups = LinkedHashMap<String, MutableList<Int>>()
                for (i in items.indices) groups.getOrPut(showKey(items[i])) { mutableListOf() }.add(i)
                groups.entries.map { (items[it.value[0]].seriesTitle ?: "") to it }
                    .sortedWith { a, b -> swiftCompare(a.first, b.first).takeIf { it != 0 } ?: swiftCompare(a.second.key, b.second.key) }
                    .map { e -> e.second.value.sortedWith { a, b -> ChannelBuilder.episodeOrder(items[a], items[b]).takeIf { it != 0 } ?: a.compareTo(b) } }
            } else listOf(items.indices.toList())
            order = shows.flatten().toIntArray()
            showOf = shows.flatMapIndexed { s, g -> g.map { s } }.toIntArray()
            len = IntArray(order.size) { slotLength(item(it)).toInt() }
            part = IntArray(order.size) { partLength(item(it)).toInt() }
            short = BooleanArray(order.size) { item(it).runtime * 2 <= len[it].toDouble() }   // tile's packing test
            val ids = HashMap<String, Int>()
            keyID = IntArray(order.size) { ids.getOrPut(repeatKey(item(it))) { ids.size } }
            arrivals = LongArray(order.size) { (maxOf(yearStart - 1, item(it).addedAt?.epochSecond ?: 0) shl 23) or it.toLong() }; arrivals.sort()
        }

        fun item(place: Int): MediaItem = items[order[place]]
    }

    /** A show's episodes that are there, or the shows with any, in order, and which comes next. */
    internal class Round {
        var list = IntArray(0)
        /** The place of the next in `list`. After the last it stays past the end: the first is next, unless something has
         *  joined there by the time it is asked for (a new last episode airs before the show starts over). */
        var at = 0
        val next: Int get() = list[if (at < list.size) at else 0]
        fun pass() { at = if (at < list.size) at + 1 else 1 }
        /** Newcomers take their places; what is next is still what follows the one that went last. */
        fun join(new: IntArray) {
            val gone = if (at == 0) -1 else list[at - 1]
            val old = list; var i = 0; var j = 0
            list = IntArray(old.size + new.size) { if (j == new.size || i < old.size && old[i] < new[j]) old[i++] else new[j++] }
            at = list.indexOfFirst { it > gone }.let { if (it < 0) list.size else it }
        }
    }

    /** Where a tape is: whose turn it is and each show's next, among the items that are there, and the key of what aired
     *  last (-1: nothing yet). An item that isn't there yet takes no turn and uses nothing up. */
    internal class TapeState(t: Tape, year: Int) {
        private val shows = Round()
        private val episodes = Array(t.showOf.last() + 1) { Round() }
        var last = -1
        /** How many items are there: the first of `Tape.arrivals`. */
        var count = 0; private set
        /** The shortest slot of them, its key, and the shortest of any other key. */
        private var least = Int.MAX_VALUE; private var leastKey = -1; private var second = Int.MAX_VALUE
        /** Of the channel's draws for the year. */
        private val seed = StableHash.fnv1a("${t.id}|$year|")

        val next: Int get() = episodes[shows.next].next
        fun pass() { episodes[shows.next].pass(); shows.pass() }

        /** For a day `length` seconds long: how many keys have something that fits it (0: nothing does; 2: two or more). */
        fun fit(length: Int): Int = (if (least <= length) 1 else 0) + (if (second <= length) 1 else 0)

        /** The items that came before `time` join. January 1's start the channel's year: each show at its smallest `draw`,
         *  and first the show that holds the smallest of all. So do any that find fewer than `few` there: if a new channel
         *  began at its first episode, two channels of one new show (its marathon, a genre's) would air the same all year.
         *  A show that joins others does begin at its first. */
        fun join(t: Tape, time: Long) {
            val start = count < few; val from = count
            while (count < t.arrivals.size && t.arrivals[count] shr 23 < time) {
                val i = index(t.arrivals[count])
                count += 1
                if (t.keyID[i] == leastKey) least = minOf(least, t.len[i])
                else if (t.len[i] < least) { second = least; least = t.len[i]; leastKey = t.keyID[i] }
                else second = minOf(second, t.len[i])
            }
            if (count == from) return
            val new = IntArray(count - from) { index(t.arrivals[from + it]) }; new.sort()   // show by show
            var a = 0
            while (a < new.size) {
                val s = t.showOf[new[a]]
                var b = a; while (b < new.size && t.showOf[new[b]] == s) b += 1
                if (episodes[s].list.isEmpty()) shows.join(intArrayOf(s))
                episodes[s].join(new.copyOfRange(a, b)); a = b
            }
            if (!start) return
            val smallest = shows.list.map { s ->
                val draws = episodes[s].list.map { draw(t.item(it).id, seed) }
                episodes[s].at = draws.indices.minBy { draws[it] }
                draws[episodes[s].at]
            }
            shows.at = smallest.indices.minBy { smallest[it] }
        }
    }

    /** One day of the tape from `s`, which moves on to where it stops: the slots it airs (the program, then any packed
     *  parts). An item longer than the day is passed over, the same thing twice running too when anything else fits, and
     *  the first one that doesn't fit what is left of the day opens the next. */
    internal fun walk(t: Tape, s: TapeState, day: Int, collect: Boolean): MutableList<List<Int>> {
        var used = 0; val plan = mutableListOf<List<Int>>(); val slot = ArrayList<Int>()
        val fit = s.fit(day)
        if (fit == 0) { val i = s.next; s.pass(); s.last = t.keyID[i]; return mutableListOf(listOf(i)) }   // longer than the whole day: airs cut
        while (true) {
            val i = s.next
            if (t.len[i] > day) { s.pass(); continue }
            if (fit >= 2 && t.keyID[i] == s.last) { s.pass(); continue }
            if (used + t.len[i] > day) return plan
            slot.clear(); slot.add(i)   // (one list for the year's walk)
            s.pass(); used += t.len[i]; s.last = t.keyID[i]
            if (t.short[i]) {
                var room = t.len[i] - t.part[i]
                while (true) {
                    val j = s.next
                    if (t.part[j] > room || t.keyID[j] == s.last || j in slot) break
                    slot.add(j); s.pass(); room -= t.part[j]; s.last = t.keyID[j]
                }
            }
            if (collect) plan.add(slot.toList())
        }
    }

    /** The tape as the day begins: every day of the year before it (`lengths`) walks on from the one before, each with the
     *  items that counted on it.
     *  ponytail: the chain re-walks the year on every lineup-day call; memoize the furthest (day, state) per channel if
     *  an Order press stalls. */
    internal fun stateAt(t: Tape, year: Int, lengths: List<Int>): TapeState {
        var day = t.yearStart; val s = TapeState(t, year)
        for (l in lengths) {
            s.join(t, day)
            day += l
            if (t.sameDay || s.count < few) s.join(t, day)
            if (s.count > 0) walk(t, s, l, collect = false)
        }
        s.join(t, day); s.join(t, Long.MAX_VALUE)   // the day itself: the tape holds only what counts on it (`there`)
        return s
    }

    /** The day's year and the length in seconds of each day of it before `dayStart`. */
    internal fun dayLengths(dayStart: ZonedDateTime): Pair<Int, List<Int>> {
        val year = dayStart.year
        var d = LocalDate.of(year, 1, 1).atStartOfDay(dayStart.zone)
        val lengths = mutableListOf<Int>()
        while (d.toInstant() < dayStart.toInstant()) {
            val n = d.toLocalDate().plusDays(1).atStartOfDay(dayStart.zone)
            lengths.add((epoch(n.toInstant()) - epoch(d.toInstant())).toInt()); d = n
        }
        return year to lengths
    }

    /** Tiles the day from the tape at `state` (the Swift `tileRun`): a turns channel (`swaps`) whose next episode is on
     *  another channel airs another show's next episode from the same round instead; what the tape can't fit before
     *  midnight is an encore of the longest program aired earlier that day, else the last slot runs on. */
    internal fun tileRun(t: Tape, start: Instant, end: Instant, state: TapeState, year: Int, busy: Busy, swaps: Boolean, jan1: Int?): List<Slot> {
        val s0 = epoch(start); val e0 = epoch(end)
        val yesterday = state.last; val fit = state.fit((e0 - s0).toInt())
        val plan = walk(t, state, (e0 - s0).toInt(), collect = true)
        // What opens tomorrow: the next one, or a title added today, which did not air. On December 31 (`jan1`: January
        // 1's length) it is what January 1's walk places first, from the new year's start with nothing aired before it;
        // when tonight's plan ends with that too, that part goes. In a packed half hour the part before it keeps the rest
        // of the half hour; a program's gap is filled below with an encore or by the slot before running on (neither
        // repeats it). Not on a day of one entry, and a turns channel's January 1 can swap in another first episode (below).
        var opener = t.keyID[state.next]
        if (jan1 != null) {
            val newYear = TapeState(t, year + 1); newYear.join(t, Long.MAX_VALUE)
            opener = t.keyID[walk(t, newYear, jan1, collect = true)[0][0]]
            if (plan.size > 1 && fit >= 2 && t.keyID[plan.last().last()] == opener) {
                if (plan.last().size > 1) plan[plan.size - 1] = plan.last().dropLast(1) else plan.removeAt(plan.size - 1)
            }
        }
        fun key(i: Int) = repeatKey(t.item(i))
        var cursor = s0; var prev = -1; var idx = 0
        val slots = mutableListOf<Slot>(); val whole = mutableListOf<Int>()
        while (idx < plan.size) {
            var first = plan[idx][0]
            // ponytail: a packed half hour never swaps, so two turns cartoon channels sharing a short can overlap for a
            // few minutes. Upgrade: swap whole packs.
            if (swaps && plan[idx].size == 1 && busy.conflicts(key(first), Busy.airs(t.item(first), cursor))) {
                val seen = HashSet<Int>()   // shows with an entry between idx and u
                for (u in idx + 1 until plan.size) {
                    val showsU = plan[u].map { t.showOf[it] }.toSet()
                    if (t.showOf[first] in showsU) break   // never past its own show's next episode
                    val cand = plan[u][0]
                    if (plan[u].size == 1 && t.showOf[cand] !in seen && t.keyID[cand] != t.keyID[first] &&
                        !busy.conflicts(key(cand), Busy.airs(t.item(cand), cursor))) {
                        val q = plan.toMutableList(); q[idx] = plan[u]; q[u] = plan[idx]
                        // Each moved entry against what airs before it: the entry before, or for the day's first what
                        // the tape placed last yesterday (nothing on January 1). Yesterday's own swaps and
                        // encore aside: when it ended in one, this can pass a swap that repeats it across midnight, or
                        // refuse a good one, which can leave the blocked episode on two channels.
                        val repeats = listOf(idx, idx + 1, u, u + 1).any { x ->
                            x < q.size && t.keyID[q[x][0]] == (if (x == 0) yesterday else t.keyID[q[x - 1].last()])
                        }
                        if (!repeats && !(u == plan.size - 1 && t.keyID[first] == opener)) { plan.clear(); plan.addAll(q); first = cand; break }
                    }
                    seen.addAll(showsU)
                }
            }
            val slotEnd = minOf(cursor + t.len[first], e0)
            val parts = plan[idx]
            if (parts.size == 1 && slotEnd - cursor == t.len[first].toLong()) whole.add(first)
            for ((m, i) in parts.withIndex()) {
                val partEnd = if (m == parts.size - 1) slotEnd else cursor + t.part[i]
                slots.add(Slot(t.item(i), Instant.ofEpochSecond(cursor), Instant.ofEpochSecond(partEnd))); cursor = partEnd
            }
            prev = t.keyID[parts.last()]; idx += 1
        }
        if (cursor < e0) {   // the time the next one didn't fit
            var encore: Int? = null
            for (i in whole) {
                if (t.len[i] <= e0 - cursor && t.keyID[i] != prev && t.keyID[i] != opener && !busy.conflicts(key(i), Busy.airs(t.item(i), cursor))) {
                    if (encore == null || t.len[i] > t.len[encore]) encore = i   // the longest, the earliest on ties
                }
            }
            if (encore != null) slots.add(Slot(t.item(encore), Instant.ofEpochSecond(cursor), end))   // its leftover is its break
            else { val l = slots.removeAt(slots.size - 1); slots.add(Slot(l.item, l.start, end)) }
        }
        return slots
    }

    // MARK: One program on one channel at a time

    /** The airing windows of everything placed so far today, by `repeatKey`, in whole epoch seconds. */
    internal class Busy {
        private val windows = HashMap<String, MutableList<LongArray>>()
        fun conflicts(key: String, w: LongArray): Boolean = windows[key]?.any { it[0] < w[1] && w[0] < it[1] } ?: false
        fun add(slots: List<Slot>) {
            for (s in slots) {
                val a = epoch(s.start)
                windows.getOrPut(repeatKey(s.item)) { mutableListOf() }.add(longArrayOf(a, a + minOf(epoch(s.end) - a, s.item.runtime.toLong())))
            }
        }
        companion object {
            /** When `item` would air if it started at `at`. */
            fun airs(item: MediaItem, at: Long) = longArrayOf(at, at + item.runtime.toLong())
        }
    }

    /**
     * What mustn't air twice in a row: the item, or for a film any copy of it (same title and year; a library often
     * holds a 4K copy as a second item). A cut is part of the title, so two cuts are two films. Episodes go by item, so a show's next episode, or the
     * next segment sharing its episode number, still follows.
     * ponytail: Swift compares and hashes strings by canonical equivalence, Kotlin by UTF-16 units, so an NFC and an NFD
     * spelling of one title (titles read from filenames) are one key in Swift and two here (`showKey` too), and that
     * library's schedule differs from Swift's. Upgrade: normalize titles to NFC where MediaItems are built.
     */
    internal fun repeatKey(item: MediaItem): String =
        if (item.kind == MediaItem.Kind.movie) "film:${item.title}|${item.year ?: 0}" else "item:${item.id}"

    /** The day's play order: every item has its `draw` for the channel and the date. Shuffle goes by it, so an item more or
     *  less moves only what airs after it; the others keep their order and start at the smallest. The holiday channel's is
     *  the day's holiday's films only. */
    internal fun pool(channel: Channel, day: ZonedDateTime): List<MediaItem> {
        val seed = StableHash.fnv1a(channel.id + String.format(Locale.ROOT, "|%04d-%02d-%02d|", day.year, day.monthValue, day.dayOfMonth))
        val items = if (RuleChip.holiday in channel.definition.rule) Holiday.pick(channel.items, on = day.toInstant(), calendar = day.zone).films else channel.items
        val draws = LongArray(items.size) { (draw(items[it].id, seed) shl 23) or it.toLong() }
        return when (channel.order) {
            PlayOrder.shuffle -> { draws.sort(); draws.map { items[index(it)] } }
            PlayOrder.inOrder, PlayOrder.newestFirst -> {
                val r = index(draws.min())
                items.subList(r, items.size) + items.subList(0, r)
            }
        }
    }

    /**
     * Tiles [start, end) from `pool` as `schedule` describes. The day opens with `pool[0]`, or `pool[1]` when another
     * channel airs `pool[0]` at `start`, or `pool[0]` anyway when both are aired (an overlap before a repeat); one
     * longer than the whole day counts as one of the two and can't open. `opens`: the `repeatKey`s of tomorrow's two,
     * which the last slot and the packed parts of the last half hour steer clear of while anything else fits. With only
     * two (`opens` is tomorrow's first), or too few for both (three), the last slot steers clear of tomorrow's first
     * only, and repeats if another channel airs that one at midnight; a day of one program keeps its opener whatever
     * tomorrow opens with; and when tomorrow's two are both longer than the day, the first free one that fits opens
     * unforeseen. `opens` is empty on an In order holiday channel, which opens with its first free item. `busy`: what
     * other channels air; an item on one of them is passed over while anything else will do, before any repeat.
     */
    internal fun tile(pool: List<MediaItem>, start: Instant, end: Instant, opens: List<String>, busy: Busy = Busy()): List<Slot> {
        val slots = mutableListOf<Slot>()
        var cursor = start
        var next = 0
        while (cursor < end) {
            val previous = slots.lastOrNull()?.let { repeatKey(it.item) }
            var pick: Int? = null
            var blocked: Int? = null
            var again: Int? = null
            for (k in pool.indices) {
                if (k == 2 && slots.isEmpty() && opens.isNotEmpty() && blocked != null) break   // the day's first slot: one of the first two
                val i = (next + k) % pool.size
                val slotEnd = cursor.plusSeconds(slotLength(pool[i]))
                if (slotEnd > end) continue
                val key = repeatKey(pool[i])
                if (slots.isEmpty() || key != previous && (slotEnd < end || key !in opens)) {
                    if (!busy.conflicts(key, Busy.airs(pool[i], epoch(cursor)))) { pick = i; break }
                    if (blocked == null) blocked = i
                } else if (again == null) again = i
            }
            if (pick == null) pick = blocked
            // Only the same thing again fits: fine on a channel with nothing else that could air today (one film, or
            // copies of it). Otherwise it's the end of the day, below.
            val day = end.secondsSince(start)
            if (pick == null && again != null && pool.none { repeatKey(it) != previous && slotLength(it) <= day }) pick = again
            if (pick == null) {
                var last = slots.removeLastOrNull()
                // A half hour of short programs goes as a whole, so the re-picked slot starts on the half-hour grid.
                while (last != null && last.start.secondsSince(start) % blockLength != 0.0) last = slots.removeLastOrNull() ?: break
                if (last != null) {
                    val window = end.secondsSince(last.start)
                    var best = last.item   // fits by construction; a longer one that also fits leaves a shorter break
                    val before = slots.lastOrNull()?.let { repeatKey(it.item) }
                    if (before != null) {   // (the day's opener itself never changes)
                        // The longest that fits and repeats neither the slot before nor tomorrow's openers: one no other
                        // channel airs then, else one that one does (an overlap before a repeat). Too few films for that
                        // (three): one clear of tomorrow's first at least, which opens unless another channel airs it
                        // then. Else the slot as it was.
                        fun longest(clear: List<String>, free: Boolean): MediaItem? {
                            fun ok(it: MediaItem) = repeatKey(it) != before && repeatKey(it) !in clear &&
                                !(free && busy.conflicts(repeatKey(it), Busy.airs(it, epoch(last.start))))
                            var found: MediaItem? = if (ok(last.item)) last.item else null
                            for (k in pool.indices) {
                                val it = pool[(next + k) % pool.size]
                                if (slotLength(it) <= window && slotLength(it) > (found?.let { f -> slotLength(f) } ?: 0.0) && ok(it)) found = it
                            }
                            return found
                        }
                        best = longest(opens, free = true) ?: longest(opens, free = false) ?: longest(opens.take(1), free = false) ?: last.item
                    }
                    slots.add(Slot(best, last.start, end))
                } else {
                    slots.add(Slot(pool[next], cursor, end))   // longer than the whole day
                }
                break
            }
            val slotEnd = cursor.plusSeconds(slotLength(pool[pick]))
            // A short program (15 minutes or less: half its half hour, the pad not counted) doesn't leave the rest of it empty: the next ones in order that
            // fit play right after it, each in its own slot, the way cartoon blocks did. Nothing crosses the half hour.
            val parts = mutableListOf(pool[pick])
            var used = partLength(pool[pick])
            next = (pick + 1) % pool.size
            if (pool[pick].runtime <= slotEnd.secondsSince(cursor) / 2) {
                while (pool.size > 1) {
                    val it = pool[next]
                    if (used + partLength(it) > slotEnd.secondsSince(cursor) || parts.any { p -> p.id == it.id } ||
                        repeatKey(it) == repeatKey(parts.last()) || !(slotEnd < end || repeatKey(it) !in opens) ||
                        busy.conflicts(repeatKey(it), Busy.airs(it, epoch(cursor) + used.toLong()))) break
                    parts.add(it); used += partLength(it); next = (next + 1) % pool.size
                }
            }
            for ((n, it) in parts.withIndex()) {   // the last one keeps whatever is left of the half hour as its break
                val partEnd = if (n == parts.size - 1) slotEnd else cursor.plusSeconds(partLength(it))
                slots.add(Slot(it, cursor, partEnd))
                cursor = partEnd
            }
        }
        return slots
    }

    /** A packed program's slot: its runtime in whole seconds, so the next one starts as it ends (no break in between). */
    internal fun partLength(item: MediaItem): Double = maxOf(1.0, floor(item.runtime))

    /** Slots on `channel` intersecting [from, to]. Spans days as needed. */
    fun schedule(channel: Channel, from: Instant, to: Instant, calendar: ZoneId = ZoneId.systemDefault()): List<Slot> {
        val slots = mutableListOf<Slot>()
        var day = startOfDay(from, calendar)
        while (day.toInstant() < to) {
            slots += schedule(channel, day.toInstant(), calendar)
            day = day.plusDays(1)
        }
        return slots.filter { it.end > from && it.start < to }
    }

    /** The slot containing `at` on `channel`. */
    fun slot(on: Channel, at: Instant, calendar: ZoneId = ZoneId.systemDefault()): Slot? =
        schedule(on, at, calendar).firstOrNull { it.start <= at && at < it.end }

    /**
     * Swift `slot(on:startingAt:)`. The slot by its exact start (what `ProgramKey` stores), if the generator still produces it.
     * Sub-second tolerance so a start that went through JSON (persisted key) still matches.
     */
    fun slotStartingAt(on: Channel, startingAt: Instant, calendar: ZoneId = ZoneId.systemDefault()): Slot? =
        schedule(on, startingAt, calendar).firstOrNull { abs(it.start.secondsSince(startingAt)) < 1 }

    /** later: before start · live: item playing · break: item over, slot not · past: slot over. */
    fun status(of: Slot, at: Instant): ProgramStatus {
        if (at < of.start) return ProgramStatus.later
        if (at >= of.end) return ProgramStatus.past
        return if (at >= of.itemEnd) ProgramStatus.`break` else ProgramStatus.live
    }

    fun slotLength(item: MediaItem): Double {
        // Channel 99's programs fill their slots exactly: no pad, so the scramble never drops into a station break.
        val padded = if (item.id.startsWith(Channel.scrambledID)) item.runtime else item.runtime + pad
        return maxOf(1.0, ceil(padded / blockLength)) * blockLength
    }
}

/**
 * The holiday channel's calendar (US holidays). Each day airs the films of the nearest holiday that has at least
 * `minFilms` of them: the one whose season the day falls in (all October is Halloween, Christmas runs from the day after
 * Thanksgiving), else the one whose season is closest. Groundhog Day is the one-day exception: the film, back to back.
 */
enum class Holiday(val rawValue: String) {
    newYear("New Year’s"), valentines("Valentine’s Day"), stPatricks("St. Patrick’s Day"), easter("Easter"),
    july4("Fourth of July"), halloween("Halloween"), thanksgiving("Thanksgiving"), christmas("Christmas");

    /** Days before the holiday that its season starts. Where two seasons overlap, the nearer holiday has the day. */
    internal val lead: Int
        get() = when (this) {
            newYear -> 6            // from the day after Christmas
            valentines -> 13
            stPatricks, easter, july4 -> 7
            halloween -> 30         // all October
            thanksgiving -> 27      // all November up to it, even on the 28th
            christmas -> 33         // from the day after Thanksgiving, the 22nd at the earliest
        }

    /** Its (month, day) in `year`. */
    internal fun date(year: Int): Pair<Int, Int> = when (this) {
        newYear -> 1 to 1
        valentines -> 2 to 14
        stPatricks -> 3 to 17
        easter -> easter(year)
        july4 -> 7 to 4
        halloween -> 10 to 31
        thanksgiving -> 11 to (22 + (11 - weekday(year, 11, 1)) % 7)   // the fourth Thursday
        christmas -> 12 to 25
    }

    /** Word starts in a film's title or overview that make it this holiday's (as `ChannelBuilder.mentions` reads them). */
    internal val words: List<String>
        get() = when (this) {
            newYear -> listOf("new year", "auld lang syne")
            valentines -> listOf("valentine")
            stPatricks -> listOf("st. patrick", "st patrick", "saint patrick", "leprechaun", "ireland")
            easter -> listOf("easter bunny", "easter egg", "easter parade", "easter sunday", "jesus", "ten commandments", "ben-hur")
            july4 -> listOf("fourth of july", "4th of july", "july 4", "july fourth", "independence day")
            halloween -> listOf("halloween", "trick or treat", "trick-or-treat")
            thanksgiving -> listOf("thanksgiving")
            christmas -> listOf("christmas", "xmas", "santa claus", "north pole", "yuletide", "scrooge", "grinch", "nutcracker", "kris kringle", "reindeer")
        }

    /** Genres that make a film this holiday's: a date for Valentine's, a scare for Halloween (not a kids' one: `RuleChip.genre`,
     *  nor a Christmas film: `has`). */
    internal val genres: List<String>
        get() = when (this) {
            valentines -> listOf("Romance")
            halloween -> listOf("Horror")
            else -> emptyList()
        }

    /** Films that are this holiday's by name, title and year, though their title and overview may never say so. */
    internal val named: List<Pair<String, Int>>
        get() = when (this) {
            newYear -> listOf("When Harry Met Sally..." to 1989)
            christmas -> listOf("Die Hard" to 1988, "Gremlins" to 1984)
            else -> emptyList()
        }

    /** Films that aren't this holiday's, title and year, though their overview says one of its words ("a bizarre Christmas
     *  present", a man called Jesus) or they have its genre (a war film tagged Horror). */
    internal val notNamed: List<Pair<String, Int>>
        get() = when (this) {
            newYear -> listOf("Fruitvale Station" to 2013)
            valentines -> listOf("Leprechaun 3" to 1995)
            easter -> listOf("The Coffee Table" to 2022, "The Jesus Rolls" to 2019, "Ready Player One" to 2018)
            july4 -> listOf("Vengeance: A Love Story" to 2017)
            halloween -> listOf("Come and See" to 1985, "Salò, or the 120 Days of Sodom" to 1976)
            christmas -> listOf("Hardware" to 1990, "Frozen" to 2013)
            else -> emptyList()
        }

    /** A film for this holiday. `notNamed`'s years are a year either way: servers disagree on a film's year. */
    internal fun has(item: MediaItem): Boolean =
        item.kind == MediaItem.Kind.movie && notNamed.none { (title, year) -> abs((item.year ?: 0) - year) <= 1 && titled(item, title) }
            && (ChannelBuilder.mentions(item, words)
            || genres.any { ChannelBuilder.matches(RuleChip.genre(it), item) } && !christmas.has(item)
            || named.any { (title, year) -> item.year == year && titled(item, title) })

    /** What the holiday channel airs on a day, and its holiday's name (Swift's `(name, films)` tuple). */
    data class Pick(val name: String, val films: List<MediaItem>)

    companion object {
        /** Fewer and the holiday sits the year out: four films are about as few as a day can repeat. */
        const val minFilms = 4
        const val groundhogDay = "Groundhog Day"

        /** The film by its title, any cut of it ("Groundhog Day (Remastered)": `MediaItem.title(title, edition)`). */
        internal fun titled(item: MediaItem, title: String): Boolean {
            val t = item.title.lowercase()
            val w = title.lowercase()
            return t == w || t.startsWith("$w (")
        }

        /** Whether some holiday has `from` of `films`: what it takes for a holiday channel. */
        internal fun airs(films: List<MediaItem>, from: Int = minFilms): Boolean = entries.any { h -> films.count(h::has) >= from }

        /** Groundhog Day's own film, any cut of it. */
        internal fun isGroundhogDay(item: MediaItem): Boolean = item.kind == MediaItem.Kind.movie && titled(item, "groundhog day")

        /**
         * What the holiday channel airs on the day of `on` in `calendar`, and its holiday's name: on February 2 the film
         * Groundhog Day if `films` has it, else the nearest holiday's films. All of `films` if no holiday has `minFilms`
         * (then there is no channel, or not before today).
         */
        internal fun pick(films: List<MediaItem>, on: Instant, calendar: ZoneId): Pick {
            val c = on.atZone(calendar)
            if (c.monthValue == 2 && c.dayOfMonth == 2) {
                val g = films.filter { isGroundhogDay(it) }
                if (g.isNotEmpty()) return Pick(groundhogDay, g)
            }
            val y = c.year
            val today = dayNumber(y, c.monthValue, c.dayOfMonth)
            // In its season (0), else how far from it; then the nearer holiday (halfway between two seasons, the one just gone:
            // its season ends on its day). No two holidays tie, so nearest first and the first with enough films has the day:
            // only the holidays tried get their films sorted out.
            val byKey = compareBy<Pair<Int, Int>>({ it.first }, { it.second })
            fun key(h: Holiday): Pair<Int, Int> = (y - 1..y + 1).map { year ->
                val (m, d) = h.date(year)
                val at = dayNumber(year, m, d)
                val start = at - h.lead
                Pair(if (today < start) start - today else maxOf(0, today - at), abs(at - today))
            }.minWith(byKey)
            for (h in entries.sortedWith(compareBy(byKey, ::key))) {
                val mine = films.filter(h::has)
                if (mine.size >= minFilms) return Pick(h.rawValue, mine)
            }
            return Pick("Holiday", films)
        }

        /** Days from 1970-01-01 to a calendar date (`LocalDate.toEpochDay`, the same count as Swift's days_from_civil). */
        internal fun dayNumber(y: Int, m: Int, d: Int): Int = LocalDate.of(y, m, d).toEpochDay().toInt()

        /** 0 = Sunday. */
        internal fun weekday(y: Int, m: Int, d: Int): Int = LocalDate.of(y, m, d).dayOfWeek.value % 7

        /** Western Easter Sunday as (month, day) (the anonymous Gregorian algorithm). */
        internal fun easter(y: Int): Pair<Int, Int> {
            val a = y % 19; val b = y / 100; val c = y % 100; val d = b / 4; val e = b % 4; val f = (b + 8) / 25; val g = (b - f + 1) / 3
            val h = (19 * a + b - d - g + 15) % 30; val i = c / 4; val k = c % 4; val l = (32 + 2 * e + 2 * i - h - k) % 7
            val m = (a + 11 * h + 22 * l) / 451
            val n = h + l - 7 * m + 114
            return n / 31 to n % 31 + 1
        }
    }
}
