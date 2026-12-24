import Foundation

/// Turns a flat library into channel definitions and resolves definitions back into items.
public enum ChannelBuilder {
    /// The automatic channel lineup. Up front, when the library has enough for them: New Releases (films from this year and last),
    /// New This Season (TV from this year and last), Just Added (anything added in the last 60 days), Unwatched (films the
    /// signed-in user hasn't seen), the holiday's films, then the classic shelves (TV and films from before 1970). After that
    /// every genre shelf, marathon, director, actor and year channel, scattered (`place`) so the lineup feels like cable rather
    /// than an alphabetical list, yet is identical on every device.
    /// Genre shelves get retro names ("Studio Audience", "Gumshoe", "Toon Block"); unknown genres keep their own name.
    /// No channel mixes films and TV: a genre gets a films shelf with ≥ `minItems` films and a TV shelf with ≥ `minItems`
    /// episodes, and director, actor and year channels are films. Only the biggest groups make the lineup (`maxSeries`
    /// marathons, `maxPeople` directors and actors, 3 years), by the titles that were there when the day began: one added
    /// today takes no other channel off the dial before tomorrow. A channel whose episodes are all one show's plays In
    /// order, like a marathon (`isOneShow`). The viewer's favorites and `lists` (`automaticLists`, a channel each, In order as
    /// the list is) end it.
    public static func automaticChannels(from library: [MediaItem], minItems: Int = 4, maxSeries: Int = 24, maxPeople: Int = 12,
                                         now: Date = .now, lists: [RuleChip] = []) -> [ChannelDefinition] {
        let now = Calendar.current.startOfDay(for: now)   // the same lineup all day
        func def(_ id: String, _ name: String, _ tag: String, _ rule: [RuleChip], order: PlayOrder = .shuffle) -> ChannelDefinition {
            ChannelDefinition(id: id, number: place(id), name: name, tag: tag, rule: rule, order: order)
        }
        func span(_ items: [MediaItem]) -> [RuleChip] {
            let years = items.compactMap(\.year)
            return years.isEmpty ? [] : [.years(years.min()! / 10 * 10, years.max()!)]
        }
        func count(_ rule: [RuleChip]) -> Int { library.lazy.filter { i in rule.allSatisfy { matches($0, i, now: now) } }.count }

        // Lead channels.
        // Gregorian, as the items' years are and as the ports read it: a Buddhist, Persian or Japanese device calendar
        // says 2569, 1405 or 8, and no film is from then.
        var greg = Calendar(identifier: .gregorian); greg.timeZone = .current
        let year = greg.component(.year, from: now)
        var lead: [ChannelDefinition] = []
        for (id, name, tag, rule, order) in [
            ("lead:new-movies", "New Releases", "Films from \(year - 1)–\(year)", [RuleChip.years(year - 1, year), .movies], PlayOrder.newestFirst),
            ("lead:new-tv", "New This Season", "TV from \(year - 1)–\(year)", [.years(year - 1, year), .tv], .shuffle),
            ("lead:just-added", "Just Added", "Films new on the server", [.addedWithin(days: 60), .movies], .shuffle),
            ("lead:unwatched", "Unwatched", "Films you haven’t seen", [.unwatched, .movies], .shuffle),
            ("lead:just-added-tv", "Fresh Episodes", "TV new on the server", [.addedWithin(days: 60), .tv], .shuffle),
            ("lead:classic-tv", "Front Porch", "Classic TV, before 1970", [.years(1900, 1969), .tv], .shuffle),
            ("lead:classic-movies", "The Vault", "Classic films, before 1970", [.years(1900, 1969), .movies], .shuffle),
        ] {
            let items = library.filter { i in rule.allSatisfy { matches($0, i, now: now) } }
            if items.count >= minItems { lead.append(def(id, name, tag, rule, order: isOneShow(items) ? .inOrder : order)) }
        }

        var byGenre: [String: [MediaItem]] = [:], showTitle: [String: String] = [:], bySeries: [String: Tally] = [:]
        var byDirector: [String: Tally] = [:], byActor: [String: Tally] = [:], byYear: [Int: Tally] = [:]
        for item in library {
            let began = item.addedAt.map { $0 < now } ?? true
            for g in item.genres { byGenre[g, default: []].append(item) }
            switch item.kind {
            case .episode:
                guard let key = item.seriesID ?? item.seriesTitle else { continue }
                if showTitle[key] == nil { showTitle[key] = item.seriesTitle ?? key }
                bySeries[key, default: Tally()].add(began)
            case .movie:
                for d in item.directors { byDirector[d, default: Tally()].add(began) }
                for a in item.actors { byActor[a, default: Tally()].add(began) }
                if let y = item.year { byYear[y, default: Tally()].add(began) }
            }
        }

        var genres: [ChannelDefinition] = []
        for (g, all) in byGenre where all.count >= minItems {
            let items = all.filter { matches(.genre(g), $0, now: now) }   // what the shelf will really air (kids' titles leave horror)
            let movies = items.filter { $0.kind == .movie }, eps = items.filter { $0.kind == .episode }
            if movies.count >= minItems {
                let (mn, md) = retroName(g, .movies)
                genres.append(def("genre:\(g):movies", mn, decadeTag(md, years: movies.compactMap(\.year)), [.genre(g)] + span(movies) + [.movies]))
            }
            if eps.count >= minItems {
                let (tn, td) = retroName(g, .tv), years = span(eps)
                let airs = years.isEmpty ? eps : eps.filter { $0.year != nil }   // a years chip leaves off an episode with no year
                genres.append(def("genre:\(g):tv", tn, decadeTag(td, years: eps.compactMap(\.year)), [.genre(g)] + years + [.tv],
                                  order: isOneShow(airs) ? .inOrder : .shuffle))
            }
        }
        // Two shelves with the same retro name (two genres mapping to one, or a table gap) get told apart by what's on them.
        let dupes = Set(Dictionary(grouping: genres, by: \.name).filter { $0.value.count > 1 }.keys)
        for i in genres.indices where dupes.contains(genres[i].name) {
            let rule = genres[i].rule
            let kind = rule.contains(.tv) ? "TV" : rule.contains(.movies) ? "Films" : genres[i].id.split(separator: ":").dropFirst().first.map(String.init) ?? ""
            genres[i].name += " (\(kind))"
        }
        // Themed shelves: a keyword net inside a genre family, for what no genre tag covers.
        let themes = [
            def("theme:monsters", "Creature Feature", "Monster movies",
                [.movies, .anyGenre(monsterGenres), .keywords(monsterWords)]),
        ].filter { count($0.rule) >= minItems }
        /// The biggest groups, then those that had too few for a channel when the day began.
        func biggest<K: Comparable>(_ groups: [K: Tally], _ max: Int) -> [K] {
            func size(_ t: Tally) -> (Int, Int) { t.began >= minItems ? (t.began, 0) : (0, t.all) }
            let sized = groups.filter { $0.value.all >= minItems }.map { (size: size($0.value), key: $0.key) }   // a step of its own: in one, it takes the compiler 7 s
            return sized.sorted { a, b in a.size != b.size ? a.size > b.size : a.key < b.key }.prefix(max).map(\.key)
        }
        let series = biggest(bySeries, maxSeries).map { def("series:\($0)", showTitle[$0]!, "Marathon", [.series(id: $0, title: showTitle[$0]!)], order: .inOrder) }
        let directors = biggest(byDirector, maxPeople).map { def("director:\($0)", $0, "Director", [.director($0), .movies]) }
        let actors = biggest(byActor, maxPeople).map { def("actor:\($0)", $0, "Actor", [.actor($0), .movies]) }
        let years = biggest(byYear, 3).map { def("year:\($0)", "Class of ’" + String(format: "%02d", $0 % 100), "Films from \($0)", [.year($0), .movies]) }

        var all = lead + genres + themes + series + directors + actors + years
        // The viewer's favorites (`MediaItem.favorite`), films and TV.
        for (id, name, tag, rule) in [("favorites:movies", "Viewer’s Choice", "Your favorite films", [RuleChip.favorite, .movies]),
                                      ("favorites:tv", "Viewer’s Choice TV", "Your favorite shows", [RuleChip.favorite, .tv])] {
            let items = library.filter { i in rule.allSatisfy { matches($0, i, now: now) } }
            if items.count >= minItems { all.append(def(id, name, tag, rule, order: isOneShow(items) ? .inOrder : .shuffle)) }
        }
        for chip in lists {
            switch chip {
            case .playlist(let id, let title): all.append(def("playlist:\(id)", title, "Playlist", [chip], order: .inOrder))
            case .collection(let id, let title): all.append(def("collection:\(id)", title, "Collection", [chip], order: .inOrder))
            default: break
            }
        }
        // Films for the nearest holiday, picked day by day (`Holiday`). The tag stays put: a lineup built on February 1 can
        // still be up on the 2nd.
        if Holiday.airs(library, from: max(minItems, Holiday.minFilms)) {
            all.append(def("holiday", "Holiday Special", "Films for the nearest holiday", [.holiday]))
        }
        return numberedOnce(all.sorted { $0.id < $1.id }, taken: [Channel.scrambledNumber], kept: []).sorted { $0.number < $1.number }
    }

    /// The channels up front, in order.
    private static let front = ["lead:new-movies", "lead:new-tv", "lead:just-added", "lead:unwatched", "lead:just-added-tv", "holiday",
                                "lead:classic-tv", "lead:classic-movies"]

    /// An automatic channel's number, from its id alone: 2 to 9 up front, 10 to 309 for the rest, 400 to 499 for the viewer's
    /// favorites and lists. So a channel that comes or goes leaves the others theirs, but for the few beside it that met on
    /// one number and stepped on (`numberedOnce`): of 130 channels 0.4 on average.
    private static func place(_ id: String) -> Int {
        if let i = front.firstIndex(of: id) { return 2 + i }
        let own = Int(StableHash.fnv1a(id) % 300)
        return ["favorites:", "playlist:", "collection:"].contains { id.hasPrefix($0) } ? 400 + own % 100 : 10 + own
    }

    /// How many titles a show, a person or a year has, and how many of them were there when the day began.
    private struct Tally {
        var all = 0, began = 0
        mutating func add(_ early: Bool) { all += 1; if early { began += 1 } }
    }

    /// `defs` (the automatic channels, with the viewer's edits on them) with no number twice: a typed number reaches one
    /// channel only. Those in `kept`, whose number the viewer set, choose first; then each steps past `taken` (the custom
    /// channels' numbers, and 99) and past the ones before it.
    public static func numberedOnce(_ defs: [ChannelDefinition], taken: Set<Int>, kept: Set<String>) -> [ChannelDefinition] {
        var defs = defs, taken = taken
        for first in [true, false] {
            for i in defs.indices where kept.contains(defs[i].id) == first {
                while !taken.insert(defs[i].number).inserted { defs[i].number += 1 }
            }
        }
        return defs
    }

    /// Episodes, all of one show (`GuideGenerator.showKey`). An automatic channel of them plays In order, like the show's
    /// marathon: on Shuffle they would air at random, since shows take turns only from two.
    static func isOneShow(_ items: [MediaItem]) -> Bool {
        guard let first = items.first else { return false }
        let show = GuideGenerator.showKey(first)
        return items.allSatisfy { $0.kind == .episode && GuideGenerator.showKey($0) == show }
    }

    enum ShelfKind { case movies, tv, mixed }

    /// Retro channel names for the common genres ("Studio Audience", "Gumshoe"). Returns (name, descriptor);
    /// the descriptor becomes the tag with the decade span appended. Unknown genres fall back to the genre itself.
    static func retroName(_ genre: String, _ kind: ShelfKind) -> (String, String) {
        let g = genre.lowercased()
        let table: [String: (movies: (String, String), tv: (String, String), mixed: (String, String))] = [
            "action":          (("Adrenaline", "Action films"), ("Stunt Hour", "Action TV"), ("Adrenaline", "Action")),
            "action & adventure": (("Thrill Ride", "Action & adventure films"), ("Thrill Ride", "Action & adventure TV"), ("Thrill Ride", "Action & adventure")),
            "adventure":       (("The Matinee", "Adventure films"), ("Wide World", "Adventure TV"), ("The Matinee", "Adventure")),
            "animation":       (("The Big Cartoon", "Animated films"), ("Toon Block", "Cartoons"), ("Toon Block", "Animation")),
            "anime":           (("Anime Features", "Anime films"), ("Anime Block", "Anime"), ("Anime Block", "Anime")),
            "biography":       (("Life Stories", "Biopics"), ("Portraits", "Biographies"), ("Life Stories", "Biographies")),
            "children":        (("Kids’ Matinee", "Kids’ films"), ("After School", "Kids’ TV"), ("After School", "Kids")),
            "kids":            (("Kids’ Matinee", "Kids’ films"), ("After School", "Kids’ TV"), ("After School", "Kids")),
            "comedy":          (("Funny Business", "Comedy films"), ("Studio Audience", "Sitcoms"), ("Studio Audience", "Comedy")),
            "crime":           (("Mean Streets", "Crime films"), ("Gumshoe", "Detectives"), ("Gumshoe", "Crime")),
            "documentary":     (("True Stories", "Documentaries"), ("Field Notes", "Documentary TV"), ("True Stories", "Documentaries")),
            "drama":           (("The Picture Show", "Drama films"), ("Prime Time", "Drama series"), ("Prime Time", "Drama")),
            "family":          (("Family Hour", "Family films"), ("Family Room", "Family TV"), ("Family Hour", "Family")),
            "fantasy":         (("Once Upon", "Fantasy films"), ("The Realm", "Fantasy TV"), ("Once Upon", "Fantasy")),
            "food":            (("Dinner Bell", "Food"), ("Dinner Bell", "Food TV"), ("Dinner Bell", "Food")),
            "game show":       (("Game Night", "Game shows"), ("Game Night", "Game shows"), ("Game Night", "Game shows")),
            "history":         (("Days Gone By", "History films"), ("The Archive", "History TV"), ("Days Gone By", "History")),
            "holiday":         (("Yule Log", "Holiday films"), ("Tinsel Time", "Holiday TV"), ("Yule Log", "Holiday")),
            "home and garden": (("Open House", "Home & garden"), ("Open House", "Home & garden"), ("Open House", "Home & garden")),
            "horror":          (("Fright Night", "Horror films"), ("Chiller", "Horror TV"), ("Fright Night", "Horror")),
            "martial arts":    (("Kung Fu Theater", "Martial arts"), ("Kung Fu Theater", "Martial arts"), ("Kung Fu Theater", "Martial arts")),
            "mini-series":     (("The Miniseries", "Mini-series"), ("The Miniseries", "Mini-series"), ("The Miniseries", "Mini-series")),
            "music":           (("The Jukebox", "Music films"), ("Video Hour", "Music TV"), ("The Jukebox", "Music")),
            "musical":         (("Showtunes", "Musicals"), ("Showtunes", "Musicals"), ("Showtunes", "Musicals")),
            "mystery":         (("Whodunit", "Mystery films"), ("Case Files", "Mystery TV"), ("Whodunit", "Mysteries")),
            "news":            (("Newsroom", "News"), ("Newsroom", "News"), ("Newsroom", "News")),
            "reality":         (("Real Life", "Reality TV"), ("Real Life", "Reality TV"), ("Real Life", "Reality TV")),
            "romance":         (("Date Night", "Romance films"), ("Love Lines", "Romance TV"), ("Date Night", "Romance")),
            "sci-fi":          (("Final Frontier", "Sci-fi films"), ("Space Age", "Sci-fi TV"), ("Space Age", "Sci-fi")),
            "science fiction": (("Final Frontier", "Sci-fi films"), ("Space Age", "Sci-fi TV"), ("Space Age", "Sci-fi")),
            "soap":            (("Daytime", "Soaps"), ("Daytime", "Soaps"), ("Daytime", "Soaps")),
            "sport":           (("Game Day", "Sports films"), ("Sports Desk", "Sports TV"), ("Game Day", "Sports")),
            "sports":          (("Game Day", "Sports films"), ("Sports Desk", "Sports TV"), ("Game Day", "Sports")),
            "superhero":       (("Capes & Cowls", "Superhero films"), ("Secret Identity", "Superhero TV"), ("Capes & Cowls", "Superheroes")),
            "suspense":        (("Nail Biter", "Suspense films"), ("Held Breath", "Suspense TV"), ("Nail Biter", "Suspense")),
            "talk show":       (("Late Night", "Talk shows"), ("Late Night", "Talk shows"), ("Late Night", "Talk shows")),
            "thriller":        (("Edge of Your Seat", "Thrillers"), ("Cliffhanger", "Thriller TV"), ("Edge of Your Seat", "Thrillers")),
            "travel":          (("Passport", "Travel films"), ("Road Trip", "Travel TV"), ("Passport", "Travel")),
            "war":             (("The Front", "War films"), ("War Room", "War TV"), ("The Front", "War")),
            "western":         (("Dusty Trails", "Westerns"), ("The Frontier", "Western TV"), ("Dusty Trails", "Westerns")),
        ]
        if let e = table[g] {
            switch kind { case .movies: return e.movies; case .tv: return e.tv; case .mixed: return e.mixed }
        }
        switch kind {
        case .movies: return ("\(genre) Movies", "\(genre) films")
        case .tv: return ("\(genre) TV", "\(genre) TV")
        case .mixed: return (genre, genre)
        }
    }

    /// Items matching every chip of the rule, in the sequence the channel's `order` wants
    /// (`inOrder`: season/episode then year; `newestFirst`: year descending; `shuffle`: library order, shuffled per day by the scheduler,
    /// or on the tape with the shows taking turns when it is episodes of two or more shows).
    /// A playlist or collection chip takes its items from `lists` (the list's library ids, `listItems`), and In order is
    /// the list's own order; the rule's other chips still narrow them.
    public static func resolve(_ definition: ChannelDefinition, in library: [MediaItem], now: Date = .now,
                               lists: [String: [String]] = [:]) -> [MediaItem] {
        let now = Calendar.current.startOfDay(for: now)   // a title leaves an Added chip's days at midnight, not in mid-day
        // A marathon whose show's copies were merged under another library's (`Duplicates`) follows it by title.
        // ponytail: a show gone from the library hands its chip to another of the same name, if any; say so if it bites.
        let rule = definition.rule.map { chip -> RuleChip in
            guard case let .series(id, title) = chip, !library.contains(where: { $0.seriesID == id }),
                  let moved = library.first(where: { $0.seriesTitle == title && $0.seriesID != nil })?.seriesID else { return chip }
            return .series(id: moved, title: title)
        }
        let list = definition.listID
        let items: [MediaItem]
        if let list {
            let ids = lists[list] ?? [], listed = Set(ids)
            let byID = Dictionary(library.lazy.filter { listed.contains($0.id) }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            items = ids.compactMap { byID[$0] }.filter { item in rule.allSatisfy { $0.listID != nil || matches($0, item, now: now) } }
        } else {
            items = library.filter { item in rule.allSatisfy { matches($0, item, now: now) } }
        }
        switch definition.order {
        case .shuffle: return items
        case .inOrder: return list == nil ? items.sorted(by: episodeOrder) : items
        case .newestFirst: return items.sorted { ($0.year ?? 0, $0.title) > ($1.year ?? 0, $1.title) }
        }
    }

    /// In order: season, episode, then year and title.
    static func episodeOrder(_ a: MediaItem, _ b: MediaItem) -> Bool {
        (a.season ?? 0, a.episode ?? 0, a.year ?? 0, a.title) < (b.season ?? 0, b.episode ?? 0, b.year ?? 0, b.title)
    }

    public static func matches(_ chip: RuleChip, _ item: MediaItem, now: Date = .now) -> Bool {
        switch chip {
        case .addedWithin(let days): return item.addedAt.map { $0 >= now.addingTimeInterval(-Double(days) * 86_400) } ?? false
        case .genre(let g): return item.genres.contains(g) && !(grownUpGenres.contains(g.lowercased()) && isForKids(item))
        case .years(let a, let b): return item.year.map { (a...b).contains($0) } ?? false
        case .director(let d): return item.directors.contains(d)
        case .actor(let a): return item.actors.contains(a)
        case .series(let id, let title): return item.seriesID == id || (item.seriesID == nil && item.seriesTitle == title)
        case .year(let y): return item.year == y
        case .movies: return item.kind == .movie
        case .tv: return item.kind == .episode
        case .anyGenre(let gs): return item.genres.contains { gs.contains($0) }
        case .keywords(let ws): return mentions(item, any: ws)
        case .unwatched: return !item.watched
        case .favorite: return item.favorite
        case .holiday: return Holiday.isGroundhogDay(item) || Holiday.allCases.contains { $0.has(item) }
        case .playlist, .collection: return false   // `resolve` takes a list's items from its table, not by matching
        }
    }

    /// Genres whose shelves stay grown-up: a kids' title tagged with one (the animated Gremlins series is "Horror") is left off.
    static let grownUpGenres: Set<String> = ["horror", "thriller"]

    /// Made for children: tagged Children, Kids or Family, rated for kids, or animated without a rating for older viewers
    /// (an adult animated horror like Love, Death & Robots is TV-MA and stays).
    /// ponytail: US ratings only; another country's rating on an animated title counts as not older.
    static func isForKids(_ item: MediaItem) -> Bool {
        let genres = Set(item.genres.map { $0.lowercased() }), rating = item.contentRating?.uppercased()
        if !genres.isDisjoint(with: ["children", "kids", "family"]) { return true }
        if let r = rating, ["TV-Y", "TV-Y7", "TV-Y7-FV", "TV-G", "G"].contains(r) { return true }
        return genres.contains("animation") && !(rating.map { ["TV-14", "TV-MA", "PG-13", "R", "NC-17"].contains($0) } ?? false)
    }

    /// Word-start, case-insensitive search of the title and overview: "creature" takes "creatures", not "procreature".
    /// Compared as bytes (as `TitleSearch.contains` does): Foundation's `range(of:)` made the holiday channel's day take
    /// a tenth of a second on a big library.
    static func mentions(_ item: MediaItem, any words: [String]) -> Bool {
        var text = (item.title + " " + (item.overview ?? "")).lowercased()
        return text.withUTF8 { t in
            words.contains { w in
                var w = w
                return w.withUTF8 { p in
                    guard let f = p.first, p.count <= t.count else { return false }
                    var i = 0
                    while i <= t.count - p.count {
                        guard t[i] == f, memcmp(t.baseAddress! + i, p.baseAddress!, p.count) == 0 else { i += 1; continue }
                        // The character before it isn't a letter: back over UTF-8 continuation bytes to its first byte.
                        var s = i - 1
                        while s > 0 && t[s] & 0xC0 == 0x80 { s -= 1 }
                        if i == 0 || !(String(decoding: UnsafeBufferPointer(rebasing: t[s..<i]), as: UTF8.self).first?.isLetter ?? false) { return true }
                        i += p.count   // past this one, as the ports search
                    }
                    return false
                }
            }
        }
    }

    /// The net for "Creature Feature": lowercase, word-start prefixes ("werewol" takes werewolf and werewolves).
    /// "shark" alone nets loan sharks and shark-infested waters; "great white" is the one that eats people.
    static let monsterWords = ["monster", "kaiju", "godzilla", "king kong", "kong:", "creature", "werewol", "vampire", "zombie",
                               "frankenstein", "dracula", "mummy", "dinosaur", "great white", "megalodon", "gremlin", "xenomorph",
                               "kraken", "leviathan", "cryptid", "sasquatch", "bigfoot", "swamp thing"]
    /// Where the net is cast: Fantasy would add Terabithia and Spirited Away; Action/Adventure adds Jurassic Park and Kong.
    static let monsterGenres = ["Horror", "Science Fiction", "Sci-Fi", "Action", "Adventure"]

    /// The "what's new" channels: New Releases, New This Season, Just Added, and any channel with an "Added in the last N
    /// days" chip.
    public static func isFresh(_ d: ChannelDefinition) -> Bool {
        ["lead:new-movies", "lead:new-tv", "lead:just-added", "lead:just-added-tv"].contains(d.id)
            || d.rule.contains { if case .addedWithin = $0 { true } else { false } }
    }

    /// The channels that air a title from the day it was added: the `isFresh` ones, which are there to show it, and the list
    /// channels, whose rows name what they air (a list made of new titles airs them at once). On every other channel it
    /// joins the next day (`GuideGenerator.schedule`).
    static func airsSameDay(_ d: ChannelDefinition) -> Bool { isFresh(d) || d.listID != nil }

    /// Resolve definitions against the library, dropping channels with nothing to air.
    public static func channels(_ definitions: [ChannelDefinition], in library: [MediaItem], now: Date = .now,
                                lists: [String: [String]] = [:]) -> [Channel] {
        definitions.compactMap { d in
            let items = resolve(d, in: library, now: now, lists: lists)
            return items.isEmpty ? nil : Channel(definition: d, items: items)
        }
    }

    /// Convenience: automatic channels resolved. Used by tests.
    public static func channels(from items: [MediaItem], minItems: Int = 4) -> [Channel] {
        channels(automaticChannels(from: items, minItems: minItems), in: items)
    }

    public enum CandidateKind: String, CaseIterable, Sendable {
        case director = "Director", actor = "Actor", series = "Show marathon", playlist = "Playlist", collection = "Collection"
        /// Listed by the server (`MediaServer.lists`), not counted in the library.
        public var fromServer: Bool { self == .playlist || self == .collection }
        /// The card's line in the picker's first step.
        public var blurb: String {
            switch self {
            case .director: "One filmmaker, back to back."
            case .actor: "Follow one face through your library."
            case .series: "One series, every episode in order."
            case .playlist: "A playlist from your server, in its order."
            case .collection: "A collection from your server, start to finish."
            }
        }
        /// The second step's title, and the line under it.
        public var pickTitle: String {
            switch self {
            case .director: "Pick a director"
            case .actor: "Pick an actor"
            case .series: "Pick a show"
            case .playlist: "Pick a playlist"
            case .collection: "Pick a collection"
            }
        }
        public var pickLine: String {
            switch self {
            case .playlist: "The video playlists on your server."
            case .collection: "The collections on your server."
            default: "Only names with enough in your library to fill an evening are listed."
            }
        }
        /// A card's line in the second step: "12 films in your library", or "12 titles" for a server's list.
        public func countLine(_ n: Int) -> String {
            switch self {
            case .series: "\(n) episodes in your library"
            case .playlist, .collection: n == 1 ? "1 title" : "\(n) titles"
            default: "\(n) films in your library"
            }
        }
    }
    public struct Candidate: Hashable, Sendable { public let name: String; public let id: String?; public let count: Int
        public init(name: String, id: String?, count: Int) { self.name = name; self.id = id; self.count = count } }

    /// Names with enough in the library to fill an evening, for the "New channel" picker. Sorted by count desc, then name.
    public static func candidates(_ kind: CandidateKind, in library: [MediaItem], minItems: Int = 3) -> [Candidate] {
        var counts: [String: (id: String?, n: Int)] = [:]
        for item in library {
            switch kind {
            case .director: for d in item.directors where item.kind == .movie { counts[d, default: (nil, 0)].n += 1 }
            case .actor: for a in item.actors where item.kind == .movie { counts[a, default: (nil, 0)].n += 1 }
            case .series: if item.kind == .episode, let t = item.seriesTitle { counts[t, default: (item.seriesID, 0)].n += 1 }
            case .playlist, .collection: break   // the server lists them
            }
        }
        return counts.filter { $0.value.n >= minItems }
            .map { Candidate(name: $0.key, id: $0.value.id, count: $0.value.n) }
            .sorted { ($1.count, $0.name) < ($0.count, $1.name) }
    }

    /// The library ids a playlist or collection airs, in its order: a member by its id, else by `Duplicates.key` (the copy
    /// the merge kept, maybe another library's); a show as its episodes in order (by its id, else its title). What is not
    /// in the libraries on the air is left out, and nothing airs twice.
    public static func listItems(_ members: [ListMember], in library: [MediaItem]) -> [String] { listRows(["": members], in: library)[""]! }

    /// `listItems` of many lists, by list id: the library is indexed once for all of them.
    public static func listRows(_ lists: [String: [ListMember]], in library: [MediaItem]) -> [String: [String]] {
        let byID = Dictionary(library.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let byKey = Dictionary(library.compactMap { i in Duplicates.key(i).map { ($0, i) } }, uniquingKeysWith: { a, _ in a })
        let byShow = Dictionary(grouping: library.filter { $0.kind == .episode }, by: \.seriesID)
        return lists.mapValues { members in
            var seen = Set<String>()
            return members.flatMap { m -> [MediaItem] in
                switch m {
                case .item(let i): return [byID[i.id] ?? Duplicates.key(i).flatMap { byKey[$0] }].compactMap { $0 }
                case .show(let id, let title):
                    return (byShow[id] ?? library.filter { $0.kind == .episode && $0.seriesTitle == title }).sorted(by: episodeOrder)
                }
            }.map(\.id).filter { seen.insert($0).inserted }
        }
    }

    /// The server's playlists or collections to look into for channels of their own: the biggest, by name.
    /// shortcut: 24 of a kind, as many as marathons; a server full of collections gets the rest by hand in New channel.
    public static func biggest(_ found: [Candidate], max: Int = 24) -> [Candidate] {
        found.filter { $0.id != nil }.sorted { ($1.count, $0.name, $0.id!) < ($0.count, $1.name, $1.id!) }.prefix(max)
            .sorted { ($0.name, $0.id!) < ($1.name, $1.id!) }
    }

    /// Those of them that become channels: `rows` (`listRows`) has `minItems` titles or more, as for every automatic channel,
    /// and no list before airs the same (a film library and its 4K twin each keep the collection).
    public static func automaticLists(_ kind: CandidateKind, _ found: [Candidate], rows: [String: [String]], minItems: Int = 4) -> [RuleChip] {
        var seen = Set<[String]>()
        return found.compactMap { c in
            guard let id = c.id, let ids = rows[id], ids.count >= minItems, seen.insert(ids).inserted else { return nil }
            return kind == .playlist ? .playlist(id: id, title: c.name) : .collection(id: id, title: c.name)
        }
    }

    static func decadeTag(_ genre: String, years: [Int]) -> String {
        guard let lo = years.min(), let hi = years.max() else { return genre }
        // "80s" for the 1900s, "2010s" from 2000 on, so "50s–2020s" can't be read as the 1920s.
        let d = { (y: Int) in y < 2000 ? "\(y % 100 / 10 * 10)s" : "\(y / 10 * 10)s" }
        return "\(genre), " + (lo / 10 == hi / 10 ? d(lo) : "\(d(lo))–\(d(hi))")
    }
}

/// FNV-1a 64 of a string seeding SplitMix64. Stable across processes and devices, unlike `Hasher`.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: String) { self.init(state: StableHash.fnv1a(seed)) }
    init(state: UInt64) { self.state = state }
    mutating func next() -> UInt64 {
        state &+= 0x9e37_79b9_7f4a_7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
        z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
        return z ^ (z >> 31)
    }
}

/// Deterministic scheduler. Same (lineup, day) → identical schedule on every device, every launch. No server state.
public enum GuideGenerator {
    /// Guide grid resolution. Slots are (runtime + `pad`) rounded UP to a multiple of this.
    public static let blockLength: TimeInterval = 30 * 60
    /// Breathing room so a 28-minute episode isn't jammed into one block: ceil((runtime + 3 min) / 30 min) blocks.
    public static let pad: TimeInterval = 3 * 60
    /// A channel with fewer titles than this when a day begins (the automatic channels' `minItems`) is a new one.
    static let few = 4

    /// Every channel of `lineup` tiling `day` from local midnight to the next local midnight, by channel id.
    /// A day depends only on the titles that were there when it began (`MediaItem.addedAt`; one with no date always was):
    /// a title added during the day joins at midnight, so it moves nothing that is on. Two kinds of channel air it the
    /// same day: the ones that are there to show it (`ChannelBuilder.airsSameDay`), and those with fewer than `few` titles
    /// when the day began, or a new library's guide would be empty until midnight. They are scheduled again with it, last,
    /// and give way to all the others, which gave way to what they aired without it.
    /// In order channels, and Shuffle channels of two or more shows' episodes (the shows take turns), run on a tape that
    /// carries on across midnight through the calendar year (`Tape`, `tileRun`). The others draw a pool per day (`pool`,
    /// `tile`): shuffle by a draw from channel, date and title; newest first = the channel's item order from the title with
    /// the smallest draw. Channels are scheduled in `dependencyOrder`, and each passes over a film or episode that a channel
    /// scheduled before it is airing, while anything else will do (`Busy`): a shuffle channel takes its next free item, a
    /// turns channel swaps in another show's next episode. So one can still air on two channels at once: an In order
    /// channel never gives way; a shuffle channel with nothing free airs the first it passed over, opens with its first
    /// item when another channel airs its first two, and re-picks its last slot from aired films before it repeats one;
    /// a turns channel airs a packed half hour, or an episode with no partner, where it falls.
    /// No program starts that can't finish: the day's last slot runs on to midnight instead (or an encore of the day fills
    /// the gap), and the time left over becomes its break. Only an item longer than the whole day is cut at midnight. A
    /// short program shares its half hour with the next ones that fit. Nothing airs twice in a row (`repeatKey`), across
    /// midnight too, unless the channel has nothing else that fits: an overlap goes before a repeat. Across midnight a
    /// few still can (`tile`, `tileRun`): on a small shuffle channel, around programs half a day long or more, and where
    /// a turns channel swaps its first episode.
    public static func schedule(lineup: [Channel], day: Date, calendar: Calendar = .current) -> [String: [Slot]] {
        let dayStart = calendar.startOfDay(for: day)
        // Tile by time: a DST day is 23 or 25 hours, never assume 48 blocks.
        // (Start of the next day, not 24h on: where a DST change skips midnight, a day starts at 1:00.)
        let dayEnd = calendar.startOfDay(for: calendar.date(byAdding: .day, value: 1, to: dayStart)!)
        // The lineup as the day began, and the channels that air what came since.
        var began: [Channel] = [], late: [Channel] = []
        for ch in lineup {
            let early = there(ch, before: dayStart)
            // Too few for a channel this morning: of titles, or for the holiday channel of films for any one holiday.
            let new = early.items.count < few
                || (ch.definition.rule.contains(.holiday) && early.items.count < ch.items.count && !Holiday.airs(early.items))
            var today = new || ChannelBuilder.airsSameDay(ch.definition) ? there(ch, before: dayEnd) : early
            // Nothing all day (a server's clock is ahead, or a day before the channel's first title): all of it, never an empty row.
            if today.items.isEmpty { today = ch }
            // An automatic channel with so few was not in the lineup when the day began: nothing gives way to it.
            if new, !ch.isCustom { late.append(today); continue }
            began.append(early)
            if today.items.count > early.items.count { late.append(today) }
        }
        let (year, lengths) = (began + late).contains(where: isContinuous) ? dayLengths(dayStart, calendar) : (0, [])
        // On December 31, January 1's length: the tapes look ahead to what they open the new year with (`tileRun`).
        var greg = Calendar(identifier: .gregorian); greg.timeZone = calendar.timeZone
        let jan1 = year != 0 && greg.component(.year, from: dayEnd) != year
            ? epoch(calendar.startOfDay(for: calendar.date(byAdding: .day, value: 1, to: dayEnd)!)) - epoch(dayEnd) : nil
        var busy = Busy(), out: [String: [Slot]] = [:]
        func place(_ lineup: [Channel]) {
            for ch in dependencyOrder(lineup) {
                let s = scheduleOne(ch, from: dayStart, to: dayEnd, year: year, lengths: lengths, jan1: jan1, busy: busy, calendar: calendar)
                out[ch.id] = s; busy.add(s)
            }
        }
        place(began)
        if late.contains(where: { out[$0.id] != nil }) {   // what those aired without today's titles goes
            for ch in late { out[ch.id] = nil }
            busy = Busy(); for s in out.values { busy.add(s) }
        }
        place(late)
        return out
    }

    /// `ch` with the titles added before `time` only. An automatic channel with one show there plays it In order, as it
    /// did until its second show came (`ChannelBuilder.isOneShow`).
    /// shortcut: one that the viewer set to Shuffle while it had a single show plays In order too on the day the second
    /// comes; tell the two apart (the definition would have to say it was edited) if that ever bites.
    static func there(_ ch: Channel, before time: Date) -> Channel {
        guard ch.items.contains(where: { $0.addedAt.map { $0 >= time } ?? false }) else { return ch }
        let day = Channel(definition: ch.definition, items: ch.items.filter { $0.addedAt.map { $0 < time } ?? true })
        guard !ch.isCustom, ch.order == .shuffle, ChannelBuilder.isOneShow(day.items), takesTurns(ch) else { return day }
        var one = ch.definition; one.order = .inOrder
        return Channel(definition: one, items: day.items.sorted(by: ChannelBuilder.episodeOrder))
    }

    /// One channel's day on its own (no other channel in the way).
    public static func schedule(for channel: Channel, day: Date, calendar: Calendar = .current) -> [Slot] {
        schedule(lineup: [channel], day: day, calendar: calendar)[channel.id] ?? []
    }

    static func scheduleOne(_ ch: Channel, from start: Date, to end: Date, year: Int, lengths: [Int], jan1: Int?, busy: Busy, calendar: Calendar) -> [Slot] {
        guard !ch.items.isEmpty else { return [] }
        if isContinuous(ch) {
            let t = Tape(ch, yearStart: epoch(start) - lengths.reduce(0, +))
            return tileRun(t, from: start, to: end, state: stateAt(t, year, lengths), year: year, busy: busy, swaps: ch.order == .shuffle, jan1: jan1)
        }
        // A day opens with one of its pool's first two items (`tile`), so tonight's last slot steers clear of both of
        // tomorrow's without scheduling tomorrow; of the first only when the pool has only two, where both would leave
        // it nothing. (A title that joins tomorrow can open it too: it did not air today.) Not an In order holiday
        // channel: its films are the day's own.
        let tomorrow = pool(ch, end, calendar), two = tomorrow.prefix(2).map(repeatKey)
        let opens = ch.order == .inOrder ? [] : tomorrow.contains { !two.contains(repeatKey($0)) } ? two : Array(two.prefix(1))
        return tile(pool(ch, start, calendar), from: start, to: end, opens: opens, busy: busy)
    }

    // MARK: The tape (marathons that keep going, shows taking turns)

    /// The show an episode belongs to; a film, or an episode with no show, is its own.
    static func showKey(_ item: MediaItem) -> String { item.seriesID ?? item.seriesTitle ?? item.id }

    /// Episodes of two or more shows: on Shuffle the shows take turns, each in order. One show's air at random on Shuffle,
    /// so an automatic channel of one show is In order (`ChannelBuilder.isOneShow`).
    public static func takesTurns(_ ch: Channel) -> Bool {
        !ch.items.isEmpty && ch.items.allSatisfy { $0.kind == .episode } && !ChannelBuilder.isOneShow(ch.items)
    }

    /// Runs on the tape. Never the holiday channel: its films are the day's holiday's.
    static func isContinuous(_ ch: Channel) -> Bool {
        !ch.definition.rule.contains(.holiday) && (ch.order == .inOrder || (ch.order == .shuffle && takesTurns(ch)))
    }

    /// Who gives way to whom: In order channels never do, then turns channels (they swap), then shuffle and newest first
    /// (they take the next free item), then the "what's new" channels and any with an Unwatched chip, then Viewer’s Choice,
    /// and last the automatic playlist and collection channels: their items are this device's own finds and the signed-in
    /// user's watched state, favorites and lists, so a new find, a finished film, a new favorite or a new playlist moves
    /// nothing before them.
    static func tier(_ ch: Channel) -> Int {
        let d = ch.definition
        if d.listID != nil && !d.isCustom { return 5 }
        if d.rule.contains(.favorite) { return 4 }
        if ChannelBuilder.isFresh(d) || d.rule.contains(.unwatched) { return 3 }
        return !isContinuous(ch) ? 2 : ch.order == .inOrder ? 0 : 1
    }

    /// The lineup by tier, in it the viewer's own channels last, then by id, hidden channels and channel 99 included. What a
    /// channel airs can move only the channels after it, so the ones whose items differ by device or by user go last (`tier`).
    /// Never by number: a new channel can take another's.
    static func dependencyOrder(_ channels: [Channel]) -> [Channel] {
        channels.map { (tier($0), $0) }.enumerated().sorted { a, b in
            let (x, y) = (a.element, b.element)
            if x.0 != y.0 { return x.0 < y.0 }
            if x.1.isCustom != y.1.isCustom { return y.1.isCustom }
            if x.1.id != y.1.id { return x.1.id < y.1.id }
            return a.offset < b.offset
        }.map(\.element.1)
    }

    /// Whole epoch seconds (slot bounds are whole seconds); the tape and the busy index count in these.
    static func epoch(_ d: Date) -> Int { Int(d.timeIntervalSince1970.rounded()) }
    static func date(_ s: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(s)) }

    /// A title's draw for a channel's year or day, whose hash `seed` is: the smallest of a channel starts, and Shuffle goes
    /// by it. It is the title's own, so one title more or less changes nobody else's. Through `SeededGenerator`, because
    /// FNV-1a of ids that differ in their last digits alone comes out close together. 40 bits of it, so that the title's
    /// index (23 bits, eight million titles) fits below it in one number: those sort fast, and a tie goes by the index.
    static func draw(_ id: String, _ seed: UInt64) -> Int {
        var g = SeededGenerator(state: StableHash.fnv1a(id, seed))
        return Int(g.next() >> 24)
    }

    /// The channel's items in the order they come round (`order`, by index). In order: as they are, one round. Turns: a
    /// round per show (shows by name, each in order), and show A's next episode airs, then B's, then C's. How far each
    /// round is, and what is there to air: `TapeState`.
    struct Tape {
        let id: String, items: [MediaItem], order: [Int]
        /// By place in `order`: slot length and packed length (seconds), whether it shares its half hour, its `repeatKey`
        /// as a number, its show.
        let len: [Int], part: [Int], short: [Bool], keyID: [Int], showOf: [Int]
        /// When the year began, and when each place's item came, above the place (as in `draw`), the earliest first. Those
        /// there as it began count as one date.
        let yearStart: Int, arrivals: [Int]
        /// Airs a title the day it comes (`ChannelBuilder.airsSameDay`).
        let sameDay: Bool

        init(_ ch: Channel, yearStart: Int) {
            id = ch.id; sameDay = ChannelBuilder.airsSameDay(ch.definition)
            let items = ch.items
            var shows = [Array(items.indices)]
            if ch.order == .shuffle {
                var groups: [String: [Int]] = [:], firstSeen: [String] = []
                for i in items.indices {
                    let k = GuideGenerator.showKey(items[i])
                    if groups[k] == nil { firstSeen.append(k) }
                    groups[k, default: []].append(i)
                }
                shows = firstSeen.map { k in (items[groups[k]![0]].seriesTitle ?? "", k) }
                    .sorted { $0 < $1 }
                    .map { groups[$0.1]!.sorted { ChannelBuilder.episodeOrder(items[$0], items[$1]) || (!ChannelBuilder.episodeOrder(items[$1], items[$0]) && $0 < $1) } }
            }
            self.items = items; order = Array(shows.joined())
            showOf = shows.enumerated().flatMap { s, g in g.map { _ in s } }
            len = order.map { Int(GuideGenerator.slotLength(items[$0])) }
            part = order.map { Int(GuideGenerator.partLength(items[$0])) }
            short = zip(order, len).map { items[$0].runtime * 2 <= Double($1) }   // tile's packing test
            var ids: [String: Int] = [:], keyID: [Int] = []
            for i in order { let k = GuideGenerator.repeatKey(items[i]); if ids[k] == nil { ids[k] = ids.count }; keyID.append(ids[k]!) }
            self.keyID = keyID
            self.yearStart = yearStart
            arrivals = order.enumerated().map { max(yearStart - 1, Int(items[$1].addedAt?.timeIntervalSince1970 ?? 0)) << 23 | $0 }.sorted()
        }

        func item(_ place: Int) -> MediaItem { items[order[place]] }
    }

    /// A show's episodes that are there, or the shows with any, in order, and which comes next.
    struct Round {
        var list: [Int] = []
        /// The place of the next in `list`. After the last it stays past the end: the first is next, unless something has
        /// joined there by the time it is asked for (a new last episode airs before the show starts over).
        var at = 0
        var next: Int { list[at < list.count ? at : 0] }
        mutating func pass() { at = at < list.count ? at + 1 : 1 }
        /// Newcomers take their places; what is next is still what follows the one that went last.
        mutating func join(_ new: ArraySlice<Int>) {
            let gone = at == 0 ? -1 : list[at - 1]
            list += new; list.sort()
            at = list.firstIndex { $0 > gone } ?? list.count
        }
    }

    /// Where a tape is: whose turn it is and each show's next, among the items that are there, and the key of what aired
    /// last (-1: nothing yet). An item that isn't there yet takes no turn and uses nothing up.
    struct TapeState {
        private var shows = Round(), episodes: [Round]
        var last = -1
        /// How many items are there: the first of `Tape.arrivals`.
        private(set) var count = 0
        /// The shortest slot of them, its key, and the shortest of any other key.
        private var least = Int.max, leastKey = -1, second = Int.max
        /// Of the channel's draws for the year.
        private let seed: UInt64

        init(_ t: Tape, _ year: Int) {
            episodes = Array(repeating: Round(), count: t.showOf.last! + 1)
            seed = StableHash.fnv1a("\(t.id)|\(year)|")
        }

        var next: Int { episodes[shows.next].next }
        mutating func pass() { episodes[shows.next].pass(); shows.pass() }

        /// For a day `length` seconds long: how many keys have something that fits it (0: nothing does; 2: two or more).
        func fit(_ length: Int) -> Int { (least <= length ? 1 : 0) + (second <= length ? 1 : 0) }

        /// The items that came before `time` join. January 1's start the channel's year: each show at its smallest `draw`,
        /// and first the show that holds the smallest of all. So do any that find fewer than `few` there: if a new channel
        /// began at its first episode, two channels of one new show (its marathon, a genre's) would air the same all year.
        /// A show that joins others does begin at its first.
        mutating func join(_ t: Tape, before time: Int) {
            let start = count < few
            var new: [Int] = []
            while count < t.arrivals.count, t.arrivals[count] >> 23 < time {
                let i = t.arrivals[count] & 0x7fffff
                count += 1; new.append(i)
                if t.keyID[i] == leastKey { least = min(least, t.len[i]) }
                else if t.len[i] < least { second = least; least = t.len[i]; leastKey = t.keyID[i] }
                else { second = min(second, t.len[i]) }
            }
            new.sort()   // show by show
            var from = 0
            while from < new.count {
                let s = t.showOf[new[from]], to = new[from...].firstIndex { t.showOf[$0] != s } ?? new.count
                if episodes[s].list.isEmpty { shows.join([s]) }
                episodes[s].join(new[from..<to]); from = to
            }
            guard start, !new.isEmpty else { return }
            var smallest: [Int] = []
            for s in shows.list {
                let draws = episodes[s].list.map { draw(t.item($0).id, seed) }
                episodes[s].at = draws.indices.min { draws[$0] < draws[$1] }!
                smallest.append(draws[episodes[s].at])
            }
            shows.at = smallest.indices.min { smallest[$0] < smallest[$1] }!
        }
    }

    /// One day of the tape from `s`, which moves on to where it stops: the slots it airs (the program, then any packed
    /// parts). An item longer than the day is passed over, the same thing twice running too when anything else fits, and
    /// the first one that doesn't fit what is left of the day opens the next.
    @discardableResult
    static func walk(_ t: Tape, _ s: inout TapeState, _ day: Int, collect: Bool) -> [[Int]] {
        var used = 0, plan: [[Int]] = [], slot: [Int] = []
        let fit = s.fit(day)
        guard fit > 0 else { let i = s.next; s.pass(); s.last = t.keyID[i]; return [[i]] }   // longer than the whole day: airs cut
        while true {
            let i = s.next
            if t.len[i] > day { s.pass(); continue }
            if fit >= 2, t.keyID[i] == s.last { s.pass(); continue }
            if used + t.len[i] > day { return plan }
            slot.removeAll(keepingCapacity: true); slot.append(i)   // (one array for the year's walk)
            s.pass(); used += t.len[i]; s.last = t.keyID[i]
            if t.short[i] {
                var room = t.len[i] - t.part[i]
                while true {
                    let j = s.next
                    if t.part[j] > room || t.keyID[j] == s.last || slot.contains(j) { break }
                    slot.append(j); s.pass(); room -= t.part[j]; s.last = t.keyID[j]
                }
            }
            if collect { plan.append(slot) }
        }
    }

    /// The tape as the day begins: every day of the year before it (`lengths`) walks on from the one before, each with the
    /// items that counted on it.
    /// ponytail: the chain re-walks the year on every lineup-day call (an estimated 1 ms per channel on a 2020 TV in
    /// December, not measured on one); memoize the furthest (day, state) per channel if an Order press stalls.
    static func stateAt(_ t: Tape, _ year: Int, _ lengths: [Int]) -> TapeState {
        var day = t.yearStart, s = TapeState(t, year)
        for l in lengths {
            s.join(t, before: day)
            day += l
            if t.sameDay || s.count < few { s.join(t, before: day) }
            if s.count > 0 { walk(t, &s, l, collect: false) }
        }
        s.join(t, before: day); s.join(t, before: .max)   // the day itself: the tape holds only what counts on it (`there`)
        return s
    }

    /// The day's year (Gregorian, as the ports read it) and the length in seconds of each day of it before `dayStart`.
    /// ponytail: same zone and same time zone database give the same slots; a device with stale DST rules for this year
    /// sits a position or two away from the others until January 1.
    static func dayLengths(_ dayStart: Date, _ calendar: Calendar) -> (year: Int, lengths: [Int]) {
        var greg = Calendar(identifier: .gregorian); greg.timeZone = calendar.timeZone
        let year = greg.component(.year, from: dayStart)
        // From noon: no zone skips noon.
        var d = calendar.startOfDay(for: greg.date(from: DateComponents(year: year, month: 1, day: 1, hour: 12))!)
        var lengths: [Int] = []
        while d < dayStart {
            let n = calendar.startOfDay(for: calendar.date(byAdding: .day, value: 1, to: d)!)
            lengths.append(epoch(n) - epoch(d)); d = n
        }
        return (year, lengths)
    }

    /// Tiles the day from the tape at `state`. A turns channel (`swaps`) whose next episode is on another channel then
    /// airs another show's next episode from the same round instead; each show stays in order. What the tape can't fit
    /// before midnight is filled by an encore of the longest program aired earlier that day, else the last slot runs on.
    static func tileRun(_ t: Tape, from start: Date, to end: Date, state: TapeState, year: Int, busy: Busy, swaps: Bool, jan1: Int?) -> [Slot] {
        let s0 = epoch(start), e0 = epoch(end)
        var after = state
        var plan = walk(t, &after, e0 - s0, collect: true)
        // What opens tomorrow: the next one, or a title added today, which did not air. On December 31 (`jan1`: January
        // 1's length) it is what January 1's walk places first, from the new year's start with nothing aired before it;
        // when tonight's plan ends with that too, that part goes. In a packed half hour the part before it keeps the rest
        // of the half hour; a program's gap is filled below with an encore or by the slot before running on (neither
        // repeats it). Not on a day of one entry, and a turns channel's January 1 can swap in another first episode (below).
        var opener = t.keyID[after.next]
        if let l = jan1 {
            var newYear = TapeState(t, year + 1); newYear.join(t, before: .max)
            opener = t.keyID[walk(t, &newYear, l, collect: true)[0][0]]
            if plan.count > 1, state.fit(e0 - s0) >= 2, t.keyID[plan[plan.count - 1].last!] == opener {
                if plan[plan.count - 1].count > 1 { plan[plan.count - 1].removeLast() } else { plan.removeLast() }
            }
        }
        func key(_ i: Int) -> String { repeatKey(t.item(i)) }
        var cursor = s0, slots: [Slot] = [], whole: [Int] = [], prev = -1, idx = 0
        while idx < plan.count {
            var first = plan[idx][0]
            // ponytail: a packed half hour never swaps, so two turns cartoon channels sharing a short can overlap for a
            // few minutes. Upgrade: swap whole packs.
            if swaps, plan[idx].count == 1, busy.conflicts(key(first), Busy.airs(t.item(first), at: cursor)) {
                var seen = Set<Int>()   // shows with an entry between idx and u
                for u in (idx + 1)..<plan.count {
                    let showsU = Set(plan[u].map { t.showOf[$0] })
                    if showsU.contains(t.showOf[first]) { break }   // never past its own show's next episode
                    let cand = plan[u][0]
                    if plan[u].count == 1, !seen.contains(t.showOf[cand]), t.keyID[cand] != t.keyID[first],
                       !busy.conflicts(key(cand), Busy.airs(t.item(cand), at: cursor)) {
                        var q = plan; q.swapAt(idx, u)
                        // Each moved entry against what airs before it: the entry before, or for the day's first what
                        // the tape placed last yesterday (`state.last`, nothing on January 1). Yesterday's own swaps and
                        // encore aside: when it ended in one, this can pass a swap that repeats it across midnight, or
                        // refuse a good one, which can leave the blocked episode on two channels.
                        let repeats = [idx, idx + 1, u, u + 1].contains { x in
                            x < q.count && t.keyID[q[x][0]] == (x == 0 ? state.last : t.keyID[q[x - 1].last!])
                        }
                        if !repeats, !(u == plan.count - 1 && t.keyID[first] == opener) { plan = q; first = cand; break }
                    }
                    seen.formUnion(showsU)
                }
            }
            let slotEnd = min(cursor + t.len[first], e0)
            let parts = plan[idx]
            if parts.count == 1, slotEnd - cursor == t.len[first] { whole.append(first) }
            for (m, i) in parts.enumerated() {
                let partEnd = m == parts.count - 1 ? slotEnd : cursor + t.part[i]
                slots.append(Slot(item: t.item(i), start: date(cursor), end: date(partEnd))); cursor = partEnd
            }
            prev = t.keyID[parts.last!]; idx += 1
        }
        if cursor < e0 {   // the time the next one didn't fit
            var encore: Int?
            for i in whole where t.len[i] <= e0 - cursor && t.keyID[i] != prev && t.keyID[i] != opener
                && !busy.conflicts(key(i), Busy.airs(t.item(i), at: cursor)) {
                if encore.map({ t.len[i] > t.len[$0] }) ?? true { encore = i }   // the longest, the earliest on ties
            }
            if let e = encore { slots.append(Slot(item: t.item(e), start: date(cursor), end: end)) }   // its leftover is its break
            else { let l = slots.removeLast(); slots.append(Slot(item: l.item, start: l.start, end: end)) }
        }
        return slots
    }

    // MARK: One program on one channel at a time

    /// The airing windows of everything placed so far today, by `repeatKey`, in whole epoch seconds.
    struct Busy {
        private var windows: [String: [(Int, Int)]] = [:]
        /// When `item` would air if it started at `at`.
        static func airs(_ item: MediaItem, at: Int) -> (Int, Int) { (at, at + Int(item.runtime)) }
        func conflicts(_ key: String, _ w: (Int, Int)) -> Bool { windows[key]?.contains { $0.0 < w.1 && w.0 < $0.1 } ?? false }
        mutating func add(_ slots: [Slot]) {
            for s in slots {
                let a = epoch(s.start)
                windows[repeatKey(s.item), default: []].append((a, a + min(epoch(s.end) - a, Int(s.item.runtime))))
            }
        }
    }

    /// What mustn't air twice in a row: the item, or for a film any copy of it (same title and year; a library often
    /// holds a 4K copy as a second item). A cut is part of the title, so two cuts are two films. Episodes go by item, so a show's next episode, or the
    /// next segment sharing its episode number, still follows.
    static func repeatKey(_ item: MediaItem) -> String {
        item.kind == .movie ? "film:\(item.title)|\(item.year ?? 0)" : "item:\(item.id)"
    }

    /// The day's play order: every item has its `draw` for the channel and the date. Shuffle goes by it, so an item more or
    /// less moves only what airs after it; the others keep their order and start at the smallest. The holiday channel's is
    /// the day's holiday's films only.
    static func pool(_ channel: Channel, _ day: Date, _ device: Calendar) -> [MediaItem] {
        // The date as Gregorian, as Android and the web read it, whatever calendar the device uses (Buddhist, Hebrew...).
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = device.timeZone
        let c = calendar.dateComponents([.year, .month, .day], from: day)
        let seed = StableHash.fnv1a(channel.id + String(format: "|%04d-%02d-%02d|", c.year!, c.month!, c.day!))
        let items = channel.definition.rule.contains(.holiday) ? Holiday.pick(channel.items, on: day, calendar: calendar).films : channel.items
        let draws = items.indices.map { draw(items[$0].id, seed) << 23 | $0 }
        switch channel.order {
        case .shuffle: return draws.sorted().map { items[$0 & 0x7fffff] }
        case .inOrder, .newestFirst:
            let r = draws.min()! & 0x7fffff
            return Array(items[r...] + items[..<r])
        }
    }

    /// Tiles [start, end) from `pool` as `schedule` describes. The day opens with `pool[0]`, or `pool[1]` when another
    /// channel airs `pool[0]` at `start`, or `pool[0]` anyway when both are aired (an overlap before a repeat); one
    /// longer than the whole day counts as one of the two and can't open. `opens`: the `repeatKey`s of tomorrow's two,
    /// which the last slot and the packed parts of the last half hour steer clear of while anything else fits. With
    /// only two (`opens` is tomorrow's first), or too few for both (three), the last slot steers clear of tomorrow's
    /// first only, and repeats if another channel airs that one at midnight; a day of one program keeps its opener
    /// whatever tomorrow opens with; and when tomorrow's two are both longer than the day, the first free one that fits
    /// opens unforeseen. `opens` is empty on an In order holiday channel, which opens with its first free item. `busy`:
    /// what other channels air; an item on one of them is passed over while anything else will do, before any repeat.
    static func tile(_ pool: [MediaItem], from start: Date, to end: Date, opens: [String], busy: Busy = Busy()) -> [Slot] {
        var slots: [Slot] = []
        var cursor = start
        var next = 0
        while cursor < end {
            let previous = slots.last.map { repeatKey($0.item) }
            var pick: Int?, blocked: Int?, again: Int?
            for k in 0..<pool.count {
                if k == 2, slots.isEmpty, !opens.isEmpty, blocked != nil { break }   // the day's first slot: one of the first two
                let i = (next + k) % pool.count
                let slotEnd = cursor.addingTimeInterval(slotLength(pool[i]))
                guard slotEnd <= end else { continue }
                let key = repeatKey(pool[i])
                if slots.isEmpty || key != previous && (slotEnd < end || !opens.contains(key)) {
                    if !busy.conflicts(key, Busy.airs(pool[i], at: epoch(cursor))) { pick = i; break }
                    if blocked == nil { blocked = i }
                } else if again == nil { again = i }
            }
            if pick == nil { pick = blocked }
            // Only the same thing again fits: fine on a channel with nothing else that could air today (one film, or
            // copies of it). Otherwise it's the end of the day, below.
            let day = end.timeIntervalSince(start)
            if pick == nil, let again, !pool.contains(where: { repeatKey($0) != previous && slotLength($0) <= day }) { pick = again }
            guard let pick else {
                if var last = slots.popLast() {
                    // A half hour of short programs goes as a whole, so the re-picked slot starts on the half-hour grid.
                    while last.start.timeIntervalSince(start).truncatingRemainder(dividingBy: blockLength) != 0, let p = slots.popLast() { last = p }
                    let window = end.timeIntervalSince(last.start)
                    var best = last.item   // fits by construction; a longer one that also fits leaves a shorter break
                    if let before = slots.last.map({ repeatKey($0.item) }) {   // (the day's opener itself never changes)
                        // The longest that fits and repeats neither the slot before nor tomorrow's openers: one no other
                        // channel airs then, else one that one does (an overlap before a repeat). Too few films for that
                        // (three): one clear of tomorrow's first at least, which opens unless another channel airs it
                        // then. Else the slot as it was.
                        func longest(clear: [String], free: Bool) -> MediaItem? {
                            func ok(_ it: MediaItem) -> Bool {
                                repeatKey(it) != before && !clear.contains(repeatKey(it))
                                    && !(free && busy.conflicts(repeatKey(it), Busy.airs(it, at: epoch(last.start))))
                            }
                            var found = ok(last.item) ? last.item : nil
                            for k in 0..<pool.count {
                                let it = pool[(next + k) % pool.count]
                                if slotLength(it) <= window, slotLength(it) > found.map(slotLength) ?? 0, ok(it) { found = it }
                            }
                            return found
                        }
                        best = longest(clear: opens, free: true) ?? longest(clear: opens, free: false)
                            ?? longest(clear: Array(opens.prefix(1)), free: false) ?? last.item
                    }
                    slots.append(Slot(item: best, start: last.start, end: end))
                } else {
                    slots.append(Slot(item: pool[next], start: cursor, end: end))   // longer than the whole day
                }
                break
            }
            let slotEnd = cursor.addingTimeInterval(slotLength(pool[pick]))
            // A short program (15 minutes or less: half its half hour, the pad not counted) doesn't leave the rest of it empty: the next ones in order that
            // fit play right after it, each in its own slot, the way cartoon blocks did. Nothing crosses the half hour.
            var parts = [pool[pick]], used = partLength(pool[pick])
            next = (pick + 1) % pool.count
            if pool[pick].runtime <= slotEnd.timeIntervalSince(cursor) / 2 {
                while pool.count > 1 {
                    let it = pool[next]
                    guard used + partLength(it) <= slotEnd.timeIntervalSince(cursor), !parts.contains(where: { $0.id == it.id }),
                          repeatKey(it) != repeatKey(parts[parts.count - 1]), slotEnd < end || !opens.contains(repeatKey(it)),
                          !busy.conflicts(repeatKey(it), Busy.airs(it, at: epoch(cursor) + Int(used))) else { break }
                    parts.append(it); used += partLength(it); next = (next + 1) % pool.count
                }
            }
            for (n, it) in parts.enumerated() {   // the last one keeps whatever is left of the half hour as its break
                let partEnd = n == parts.count - 1 ? slotEnd : cursor.addingTimeInterval(partLength(it))
                slots.append(Slot(item: it, start: cursor, end: partEnd))
                cursor = partEnd
            }
        }
        return slots
    }

    /// A packed program's slot: its runtime in whole seconds, so the next one starts as it ends (no break in between).
    static func partLength(_ item: MediaItem) -> TimeInterval { max(1, item.runtime.rounded(.down)) }

    /// Slots on `channel` intersecting [from, to]. Spans days as needed.
    public static func schedule(for channel: Channel, from: Date, to: Date, calendar: Calendar = .current) -> [Slot] {
        var slots: [Slot] = []
        var day = calendar.startOfDay(for: from)
        while day < to {
            slots += schedule(for: channel, day: day, calendar: calendar)
            day = calendar.date(byAdding: .day, value: 1, to: day)!
        }
        return slots.filter { $0.end > from && $0.start < to }
    }

    /// The slot containing `time` on `channel`.
    public static func slot(on channel: Channel, at time: Date, calendar: Calendar = .current) -> Slot? {
        schedule(for: channel, day: time, calendar: calendar).first { $0.start <= time && time < $0.end }
    }

    /// The slot by its exact start (what `ProgramKey` stores), if the generator still produces it.
    /// Sub-second tolerance so a start that went through JSON (persisted key) still matches.
    public static func slot(on channel: Channel, startingAt start: Date, calendar: Calendar = .current) -> Slot? {
        schedule(for: channel, day: start, calendar: calendar).first { abs($0.start.timeIntervalSince(start)) < 1 }
    }

    /// later: before start · live: item playing · break: item over, slot not · past: slot over.
    public static func status(of slot: Slot, at time: Date) -> ProgramStatus {
        if time < slot.start { return .later }
        if time >= slot.end { return .past }
        return time >= slot.itemEnd ? .break : .live
    }

    public static func slotLength(_ item: MediaItem) -> TimeInterval {
        // Channel 99's programs fill their slots exactly: no pad, so the scramble never drops into a station break.
        let padded = item.id.hasPrefix(Channel.scrambledID) ? item.runtime : item.runtime + pad
        return max(1, (padded / blockLength).rounded(.up)) * blockLength
    }
}

/// The holiday channel's calendar (US holidays). Each day airs the films of the nearest holiday that has at least
/// `minFilms` of them: the one whose season the day falls in (all October is Halloween, Christmas runs from the day after
/// Thanksgiving), else the one whose season is closest. Groundhog Day is the one-day exception: the film, back to back.
public enum Holiday: String, CaseIterable, Sendable {
    case newYear = "New Year’s", valentines = "Valentine’s Day", stPatricks = "St. Patrick’s Day", easter = "Easter",
         july4 = "Fourth of July", halloween = "Halloween", thanksgiving = "Thanksgiving", christmas = "Christmas"

    /// Fewer and the holiday sits the year out: four films are about as few as a day can repeat.
    public static let minFilms = 4
    public static let groundhogDay = "Groundhog Day"

    /// Days before the holiday that its season starts. Where two seasons overlap, the nearer holiday has the day.
    var lead: Int {
        switch self {
        case .newYear: 6            // from the day after Christmas
        case .valentines: 13
        case .stPatricks, .easter, .july4: 7
        case .halloween: 30         // all October
        case .thanksgiving: 27      // all November up to it, even on the 28th
        case .christmas: 33         // from the day after Thanksgiving, the 22nd at the earliest
        }
    }

    /// Its month and day in `year`.
    func date(in year: Int) -> (month: Int, day: Int) {
        switch self {
        case .newYear: (1, 1)
        case .valentines: (2, 14)
        case .stPatricks: (3, 17)
        case .easter: Self.easter(year)
        case .july4: (7, 4)
        case .halloween: (10, 31)
        case .thanksgiving: (11, 22 + (11 - Self.weekday(year, 11, 1)) % 7)   // the fourth Thursday
        case .christmas: (12, 25)
        }
    }

    /// Word starts in a film's title or overview that make it this holiday's (as `ChannelBuilder.mentions` reads them).
    var words: [String] {
        switch self {
        case .newYear: ["new year", "auld lang syne"]
        case .valentines: ["valentine"]
        case .stPatricks: ["st. patrick", "st patrick", "saint patrick", "leprechaun", "ireland"]
        case .easter: ["easter bunny", "easter egg", "easter parade", "easter sunday", "jesus", "ten commandments", "ben-hur"]
        case .july4: ["fourth of july", "4th of july", "july 4", "july fourth", "independence day"]
        case .halloween: ["halloween", "trick or treat", "trick-or-treat"]
        case .thanksgiving: ["thanksgiving"]
        case .christmas: ["christmas", "xmas", "santa claus", "north pole", "yuletide", "scrooge", "grinch", "nutcracker", "kris kringle", "reindeer"]
        }
    }

    /// Genres that make a film this holiday's: a date for Valentine's, a scare for Halloween (not a kids' one: `.genre`,
    /// nor a Christmas film: `has`).
    var genres: [String] {
        switch self {
        case .valentines: ["Romance"]
        case .halloween: ["Horror"]
        default: []
        }
    }

    /// Films that are this holiday's by name, title and year, though their title and overview may never say so.
    var named: [(title: String, year: Int)] {
        switch self {
        case .newYear: [("When Harry Met Sally...", 1989)]
        case .christmas: [("Die Hard", 1988), ("Gremlins", 1984)]
        default: []
        }
    }

    /// Films that aren't this holiday's, title and year, though their overview says one of its words ("a bizarre Christmas
    /// present", a man called Jesus) or they have its genre (a war film tagged Horror).
    var notNamed: [(title: String, year: Int)] {
        switch self {
        case .newYear: [("Fruitvale Station", 2013)]
        case .valentines: [("Leprechaun 3", 1995)]
        case .easter: [("The Coffee Table", 2022), ("The Jesus Rolls", 2019), ("Ready Player One", 2018)]
        case .july4: [("Vengeance: A Love Story", 2017)]
        case .halloween: [("Come and See", 1985), ("Salò, or the 120 Days of Sodom", 1976)]
        case .christmas: [("Hardware", 1990), ("Frozen", 2013)]
        default: []
        }
    }

    /// A film for this holiday. `notNamed`'s years are a year either way: servers disagree on a film's year.
    func has(_ item: MediaItem) -> Bool {
        item.kind == .movie && !notNamed.contains { abs((item.year ?? 0) - $0.year) <= 1 && Self.titled(item, $0.title) }
            && (ChannelBuilder.mentions(item, any: words)
            || genres.contains { ChannelBuilder.matches(.genre($0), item) } && !Holiday.christmas.has(item)
            || named.contains { item.year == $0.year && Self.titled(item, $0.title) })
    }

    /// The film by its title, any cut of it ("Groundhog Day (Remastered)": `MediaItem.title(_:edition:)`).
    static func titled(_ item: MediaItem, _ title: String) -> Bool {
        let t = item.title.lowercased(), w = title.lowercased()
        return t == w || t.hasPrefix(w + " (")
    }

    /// Whether some holiday has `least` of `films`: what it takes for a holiday channel.
    static func airs(_ films: [MediaItem], from least: Int = minFilms) -> Bool {
        allCases.contains { h in films.lazy.filter(h.has).count >= least }
    }

    /// Groundhog Day's own film, any cut of it.
    static func isGroundhogDay(_ item: MediaItem) -> Bool { item.kind == .movie && titled(item, "groundhog day") }

    /// What the holiday channel airs on `day`, and its holiday's name: on February 2 the film Groundhog Day if `films` has
    /// it, else the nearest holiday's films. All of `films` if no holiday has `minFilms` (then there is no channel, or not
    /// before today).
    static func pick(_ films: [MediaItem], on day: Date, calendar: Calendar) -> (name: String, films: [MediaItem]) {
        let c = calendar.dateComponents([.year, .month, .day], from: day)
        if c.month == 2, c.day == 2 {
            let g = films.filter(isGroundhogDay)
            if !g.isEmpty { return (groundhogDay, g) }
        }
        let y = c.year!, today = dayNumber(y, c.month!, c.day!)
        // In its season (0), else how far from it; then the nearer holiday (halfway between two seasons, the one just gone:
        // its season ends on its day). No two holidays tie, so nearest first and the first with enough films has the day:
        // only the holidays tried get their films sorted out.
        func key(_ h: Holiday) -> (Int, Int) {
            (y - 1...y + 1).map { year in
                let (m, d) = h.date(in: year), at = dayNumber(year, m, d), start = at - h.lead
                return (today < start ? start - today : max(0, today - at), abs(at - today))
            }.min { $0 < $1 }!
        }
        for h in allCases.sorted(by: { key($0) < key($1) }) {
            let mine = films.filter(h.has)
            if mine.count >= minFilms { return (h.rawValue, mine) }
        }
        return ("Holiday", films)
    }

    /// Days from 1970-01-01 to a calendar date (Howard Hinnant's days_from_civil): plain arithmetic, the same on every platform.
    static func dayNumber(_ y: Int, _ m: Int, _ d: Int) -> Int {
        let yy = m <= 2 ? y - 1 : y, era = (yy >= 0 ? yy : yy - 399) / 400, yoe = yy - era * 400
        let doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1
        return era * 146_097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719_468
    }

    /// 0 = Sunday (1970-01-01 was a Thursday).
    static func weekday(_ y: Int, _ m: Int, _ d: Int) -> Int { ((dayNumber(y, m, d) + 4) % 7 + 7) % 7 }

    /// Western Easter Sunday (the anonymous Gregorian algorithm).
    static func easter(_ y: Int) -> (month: Int, day: Int) {
        let a = y % 19, b = y / 100, c = y % 100, d = b / 4, e = b % 4, f = (b + 8) / 25, g = (b - f + 1) / 3
        let h = (19 * a + b - d - g + 15) % 30, i = c / 4, k = c % 4, l = (32 + 2 * e + 2 * i - h - k) % 7, m = (a + 11 * h + 22 * l) / 451
        let n = h + l - 7 * m + 114
        return (n / 31, n % 31 + 1)
    }
}
