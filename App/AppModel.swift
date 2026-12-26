import Foundation
import MediaAccessibility
import Network
import Observation
import RerunGuideCore
import UIKit

// MARK: - Persisted types

enum Screen: String { case welcome, address, link, login, libraries, building, profiles, guide, watch, channels, settings, search }

/// `makeChannel`: Search's page for a result that isn't on in the next 24 hours, or a film's people to make a channel of.
enum Overlay: Equatable { case options, info(ProgramKey), newChannel, makeChannel }

/// Identifies one guide cell: a channel and the slot's exact start.
struct ProgramKey: Hashable { let channelID: String; let start: Date }

struct Profile: Identifiable, Codable, Hashable {
    var id: String
    var name: String
    var colorHex: String
    var theme: ThemeID
    var hiddenChannelIDs: Set<String>
    /// Starred channels (Program info › Add to favorites, or Favorite in the channel's editor), for the Favorites guide.
    /// Optional so a profile saved before it decodes; nil reads as none.
    var favoriteChannelIDs: Set<String>? = nil
    var initial: String { String(name.prefix(1)) }
}

/// Which channels the guide shows.
enum GuideFilter: String, Codable, CaseIterable {
    case all, movies, tv, favorites
    /// The guide's title after "Rerun Guide · "; nil for every channel.
    var title: String? { switch self { case .all: nil; case .movies: "Movies"; case .tv: "TV Shows"; case .favorites: "Favorites" } }
}

/// Hand-written decoders here and on `Persisted`: synthesized Decodable throws on a missing key, so a build that adds a
/// property would reset every profile, edit and the server link. Missing keys keep the defaults declared above.
struct Settings: Codable {
    var crtLines = true
    var autoScroll = true
    var idleSeconds = 8          // 5 / 8 / 15 / 30
    var tuneMode = TuneMode.live
    var trailerBreaks = true
    /// Streaming quality cap in kbit/s; 0 = original. Applied by the clients (Plex maxVideoBitrate, Jellyfin MaxStreamingBitrate).
    var maxBitrateKbps = 0
    /// Preferred audio language (ISO 639-2, "spa"); nil = whatever the server marks default.
    var audioLanguage: String? = nil
    /// Station idents: the 1.5 s channel card + sting on channel change and before trailer breaks.
    var stationIdents = true
    /// Attract mode: after this many minutes idle on the drifting guide the screen becomes a slow storefront wall; 0 = off.
    var attractMinutes = 3
    /// Subtitles by default: "off" (none), "forced" (only the program's forced track, the way broadcasters do), "foreign"
    /// (full subtitles while the audio is in a language the viewer doesn't speak, else as "forced"), "on".
    var subtitleMode = "forced"
    /// Which language to show when subtitles are on; nil = the device language, else the first subtitle track.
    var subtitleLanguage: String? = nil
    /// What attract mode shows: "wall" (the storefront wall), "logo" (the bouncing Rerun Guide logo) or "soyboi" (the mascot).
    var screensaver = "wall"
    /// One trailer break in 15 opens with the bundled Soyboi spot.
    var houseSpots = true
    /// Apple TV: hand each program's frame rate and dynamic range to the TV (Settings › Playback › Match frame rate and
    /// HDR). Off: the TV's own mode.
    var matchContent = false
    /// Auto off: after 4 hours without input the program pauses (`AppModel.autoOffCheck`).
    var autoOff = true

    init() {}
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        crtLines = try c.decodeIfPresent(Bool.self, forKey: .crtLines) ?? crtLines
        autoScroll = try c.decodeIfPresent(Bool.self, forKey: .autoScroll) ?? autoScroll
        idleSeconds = try c.decodeIfPresent(Int.self, forKey: .idleSeconds) ?? idleSeconds
        tuneMode = try c.decodeIfPresent(TuneMode.self, forKey: .tuneMode) ?? tuneMode
        trailerBreaks = try c.decodeIfPresent(Bool.self, forKey: .trailerBreaks) ?? trailerBreaks
        maxBitrateKbps = try c.decodeIfPresent(Int.self, forKey: .maxBitrateKbps) ?? maxBitrateKbps
        audioLanguage = try c.decodeIfPresent(String.self, forKey: .audioLanguage)
        stationIdents = try c.decodeIfPresent(Bool.self, forKey: .stationIdents) ?? stationIdents
        attractMinutes = try c.decodeIfPresent(Int.self, forKey: .attractMinutes) ?? attractMinutes
        subtitleMode = try c.decodeIfPresent(String.self, forKey: .subtitleMode) ?? subtitleMode
        if subtitleMode == "auto" { subtitleMode = "forced" }   // earlier builds stored the mode as "auto"
        subtitleLanguage = try c.decodeIfPresent(String.self, forKey: .subtitleLanguage)
        screensaver = try c.decodeIfPresent(String.self, forKey: .screensaver) ?? screensaver
        houseSpots = try c.decodeIfPresent(Bool.self, forKey: .houseSpots) ?? houseSpots
        matchContent = try c.decodeIfPresent(Bool.self, forKey: .matchContent) ?? matchContent
        autoOff = try c.decodeIfPresent(Bool.self, forKey: .autoOff) ?? autoOff
    }
}

/// Per-channel overrides the viewer made to an automatic channel. Custom channels store everything in their definition.
struct ChannelEdit: Codable, Hashable {
    var name: String?
    var number: Int?
    var order: PlayOrder?
    var tuneMode: TuneMode?
    var trailerBreaks: Bool?

    /// Takes over what `d` changes of the channel as it `was`, and only that: what the viewer left alone follows the
    /// automatic channel, whose name, number and order move with the library.
    mutating func record(_ d: ChannelDefinition, was: ChannelDefinition) {
        if d.name != was.name { name = d.name }
        if d.number != was.number { number = d.number }
        if d.order != was.order { order = d.order }
        if d.tuneMode != was.tuneMode { tuneMode = d.tuneMode }
        if d.trailerBreaks != was.trailerBreaks { trailerBreaks = d.trailerBreaks }
    }
}

struct ServerConfig: Codable {
    var kind: ServerKind
    var baseURL: URL
    var name: String
    var userID: String?    // Emby/Jellyfin
    /// Plex: every address plex.tv listed (a typed one first) and the server's machineIdentifier, so iPhone / iPad / Mac
    /// can switch between the LAN and public addresses as they move (`AppModel.pickPlexAddress`; a plain-http one only
    /// on the server's own network). nil for older links.
    var addresses: [PlexAddress]?
    var machineID: String?

    /// Which server and account a cached library belongs to (`LibraryCache`): the Plex machine, or the address, plus the user.
    var link: String { "\(kind.rawValue)|\(machineID ?? baseURL.absoluteString)|\(userID ?? "")" }

    /// ponytail: a list saved by an earlier build has no relay flag, so a link already on Plex Relay gets no relay cap
    /// and reads " · Remote" until a sign-in or an address move saves the list again; fetch it from plex.tv once at
    /// launch if relay viewers report stalls.
    func makeServer(token: String, deviceID: String, maxBitrateKbps: Int = 0) -> any MediaServer {
        kind.makeServer(baseURL: baseURL, token: token, userID: userID, deviceID: deviceID, name: name, maxBitrateKbps: maxBitrateKbps,
                        relay: addresses?.first { $0.url == baseURL }?.relay == true)
    }
}

/// Any property added to the synthesized-Decodable types inside (Profile, ServerConfig, ChannelDefinition) must be
/// Optional, or get the same decodeIfPresent treatment.
struct Persisted: Codable {
    var profiles: [Profile] = [Profile(id: "p1", name: "You", colorHex: "#f0a33a", theme: .late, hiddenChannelIDs: [])]
    var currentProfileID = "p1"
    var settings = Settings()
    var channelEdits: [String: ChannelEdit] = [:]
    var customChannels: [ChannelDefinition] = []
    /// nil = every library.
    var selectedLibraryIDs: [String]? = nil
    var serverConfig: ServerConfig? = nil
    var lastChannelID: String? = nil
    var guideFilter: GuideFilter = .all
    /// Written only by `save()`: the custom channels that air a playlist or a collection, under a key of their own, so a
    /// build that does not know those chips still reads the rest of the state (a chip it cannot read fails it whole).
    /// Read back into `customChannels`, one definition at a time (`LenientDefinitions`).
    var listChannels: [ChannelDefinition] = []
    /// The rules the state was saved under (`OrderMigration`). An older build saved none: 1.
    var version = OrderMigration.version

    init() {}
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        profiles = try c.decodeIfPresent([Profile].self, forKey: .profiles) ?? profiles
        currentProfileID = try c.decodeIfPresent(String.self, forKey: .currentProfileID) ?? currentProfileID
        settings = try c.decodeIfPresent(Settings.self, forKey: .settings) ?? settings
        channelEdits = try c.decodeIfPresent([String: ChannelEdit].self, forKey: .channelEdits) ?? channelEdits
        customChannels = try c.decodeIfPresent([ChannelDefinition].self, forKey: .customChannels) ?? customChannels
        customChannels += (try? c.decodeIfPresent(LenientDefinitions.self, forKey: .listChannels))?.definitions ?? []
        selectedLibraryIDs = try c.decodeIfPresent([String].self, forKey: .selectedLibraryIDs)
        serverConfig = try c.decodeIfPresent(ServerConfig.self, forKey: .serverConfig)
        lastChannelID = try c.decodeIfPresent(String.self, forKey: .lastChannelID)
        guideFilter = try c.decodeIfPresent(GuideFilter.self, forKey: .guideFilter) ?? guideFilter
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
    }
}

/// What's on the screen while watching. Mirrors the prototype's `w`.
struct Playback: Equatable {
    enum Mode { case live, start }
    var channelID: String
    var mode: Mode
    /// For `.start`: the slot being replayed and the player position bookkeeping (`ProgramClock`).
    var programStart: Date
    var offset: TimeInterval = 0     // seconds into the program at `startedAt`
    var startedAt: Date = .now
    var paused = false
    /// Paused by the system, not the viewer: a call, an alarm, Siri or another app's music took the sound
    /// (`audioInterrupted`). WatchScreen keeps asking a held player to play (not while another app's sound plays on), and
    /// the program plays on when it does. The viewer's own Play, a skip, another tune, the sleep timer and the
    /// picture-in-picture window starting end it too.
    var held = false
    /// The slot that was on when we tuned, kept until it ends so a library refresh (which can move today's schedule: a
    /// title is gone, or came before today) can't swap the program under the viewer. nil = derive from the schedule.
    var slot: Slot? = nil
    /// Per-program track override from the banner picker (or the subtitle fallback), for `itemID` only; nil or another
    /// item = resolve from Settings. Kept by a re-tune to the same program (Start over, Back to live); any other tune drops it.
    /// `subtitleSet`: the subtitle was set here (a Subtitles row, or the fallback's Off), so an Audio pick leaves it alone.
    var tracks: TrackOverride? = nil
    struct TrackOverride: Equatable { let itemID: String; let selection: TrackSelection; var subtitleSet = false }
    /// `slot` was started from its beginning (`tune` in `.start`), so at 90% `watchTick` marks it watched on the server
    /// and clears this. Play/Pause and the 10 s skips keep it on the same slot, Home from live drops it (unless `markDue`),
    /// any tune makes a new playback.
    var fromStart = false
    /// `watchTick` saw 90% with no server: this slot's break may still report it once it's back.
    var markDue = false
}

struct Toast: Equatable { let message: String; let n: Int }

/// The stand-by card (WatchScreen): why the program on screen has no picture, in one plain sentence, the technical text
/// under it, and whether the app tries again by itself (not what the server refused).
struct StandBy: Equatable {
    let sentence: String; var detail: String? = nil; var tries = true
    /// The sentence for a device with no network at all, whatever asked for one.
    @MainActor static var offline: String { "This \(Platform.device) is offline." }
}

/// Scroll/focus bookkeeping for the guide's drifting grid. Not observed: it changes every frame while drifting.
struct GuideScroll {
    var pos: CGFloat = 0        // current translateY of the row track, in points (remote held)
    var row = 0                 // focused row index on the doubled track
    var focusTime: Date = .now  // "focus time": start of the focused cell clamped to the window
    var resumeOffset: CGFloat = 0   // drift offset to resume from, 0 ..< half-track height
    var driftStart: Date = .now     // when the current drift began (offset = resumeOffset + elapsed × speed, mod half)
    var speed: CGFloat = 22         // pt/s, the handoff's default drift speed
}

// MARK: - Model

/// One object holds the whole app state; screens are pure functions of it and press handlers mutate it.
/// This file holds the shared core (ported from the prototype's Component). Screen-specific handlers live in `AppModel+*.swift`.
@MainActor
@Observable
final class AppModel {
    // navigation
    var screen: Screen = .welcome
    /// Whatever closes Options (its attract countdown, the way back from the Home screen) closes Go to channel's field
    /// with it, which would otherwise keep the remote off.
    var overlay: Overlay? = nil { didSet { if overlay != .options, editingField == "goto" { editingField = nil } } }
    /// Options opened over the drifting guide (or an empty one): the app's top level, where Back leaves on tvOS.
    var optionsTopLevel = false
    /// Generic focus index for list-like screens (the prototype's `fi`).
    var focusIndex = 0
    /// RootView: the window is taller than wide on a screen with a portrait layout (`portraitReady`), drawn natively by
    /// App/Portrait instead of on the stage. Portrait never draws the TV banner, its track list or a held TV guide, so
    /// turning upright puts them away: hidden, they would take the next Back.
    var portrait = false { didSet { if portrait, !oldValue { hideBanner(); guideRelease() } } }
    /// Now playing's full-screen button (phones held upright): the TV player, which turns the phone sideways. Back, or
    /// leaving Now playing, ends it.
    var fullScreen = false

    // server + library
    var server: (any MediaServer)? = nil
    var persisted = Persisted()
    var library: [MediaItem] = [] { didSet { movies = library.filter { $0.kind == .movie }; kidsMovies = movies.filter(Self.isKidsFilm); moviesTo13 = movies.filter { TrailerTries.upTo13($0.contentRating) }; searchIndex = nil } }
    /// The library's films, for trailer breaks after the channel's own (`breakTrailerCandidate` runs per tick).
    @ObservationIgnored private var movies: [MediaItem] = []
    /// Those made for children (`isKidsFilm`): after a kids' program or film a break takes only these from the library.
    @ObservationIgnored private var kidsMovies: [MediaItem] = []
    /// Those rated PG-13 or below: what a channel without films takes after a program rated so too.
    @ObservationIgnored private var moviesTo13: [MediaItem] = []
    var librarySections: [LibrarySection] = []
    /// Every channel, sorted by number, hidden ones included.
    var channels: [Channel] = [] { didSet { dayCache = [:] } }
    /// Lineup days by the day's start: a channel's day depends on the channels scheduled before it (nothing airs on two
    /// at once), so a day is scheduled for the whole lineup at once and the guide never recomputes it per row per tick.
    /// Cleared whenever `channels` changes.
    @ObservationIgnored var dayCache: [Int: [String: [Slot]]] = [:]
    /// The automatic definitions from the last rebuild, so "Reset to automatic" needs no second library pass.
    @ObservationIgnored var autoDefinitions: [ChannelDefinition] = []
    /// Candidates for the New-channel picker, computed once when the kind is chosen (otherwise a 20k-item scan would run per press).
    var candidateCache: [ChannelBuilder.Candidate] = []
    /// The library ids each playlist or collection channel airs, by list (`ChannelBuilder.listItems`): read when such a
    /// channel is made and again with every full library load, and cached beside the library (`ListCache`).
    @ObservationIgnored var lists: [String: [String]] = [:]
    /// The server's playlists and collections that are channels by themselves (`ChannelBuilder.automaticLists`), from the last
    /// full load. nil: this link's were never read.
    @ObservationIgnored var autoLists: [RuleChip]? = nil
    /// The New channel picker's server requests (`askLists`, `askMembers`): a count that Back and the picker opening move
    /// on, so a late answer is dropped, and whether one is out (Select waits for it).
    @ObservationIgnored var listAsk = 0
    @ObservationIgnored var listAsking = false
    @ObservationIgnored private var libraryGen = 0
    /// Items the open-the-app check (`checkRecentlyAdded`) found since the last full load, which folds them into `library`.
    /// The channels have them at once: one that shows what's new airs a title the day it is added, the others from the next
    /// (`GuideGenerator.schedule`).
    @ObservationIgnored var freshItems: [MediaItem] = [] { didSet { searchIndex = nil } }
    @ObservationIgnored private var checkingRecent = false
    /// The newest items the last open-the-app check saw, by id and duplicate key: the same list again has nothing new (a
    /// 4K copy merged away would otherwise look new on every open), but an item the server matched since may be a copy.
    @ObservationIgnored private var lastRecent: [String] = []
    @ObservationIgnored private var rebuildGen = 0
    /// The day `channels` were made for (`dayTurned`).
    @ObservationIgnored private var lineupDay: Date?
    /// When the app last went looking for a Plex server that stopped answering (at most once a minute).
    @ObservationIgnored private var lastPlexRecovery: Date?
    /// The check a refused request started (`checkSignIn`), while it runs, and when one last found the sign-in good.
    @ObservationIgnored private var signInCheck: Task<Void, Never>?
    @ObservationIgnored private var signInGood: Date?
    #if !os(tvOS)
    /// Wi-Fi to cellular, another Wi-Fi, a Mac waking elsewhere: while the app is open, `pathChanged` picks the address again.
    @ObservationIgnored private let pathMonitor = NWPathMonitor()
    #endif
    /// The network last reported: "" offline, nil on a TV and before the first report, which is the one the app started on.
    @ObservationIgnored private(set) var network: String?
    /// Bumped by every address pick: one that finishes after a newer one started (Wi-Fi off then on) changes nothing.
    @ObservationIgnored private(set) var pickGen = 0
    /// A plain-http link's launch loads, held for the pick that revives its client (on whatever screen that happens).
    @ObservationIgnored private var launchLoad = false
    var libraryLoading = false
    var libraryError: String? = nil

    // onboarding
    var serviceKind: ServerKind = .plex
    var address = ""
    var username = ""
    var password = ""
    var linkCode: String? = nil { didSet { linkPageOpen = false } }   // the page was opened for the code before this one
    var linked = false
    /// The page the code goes on is open over the app (LinkScreen). Never on a TV.
    var linkPageOpen = false
    var authError: String? = nil
    var authBusy = false
    /// Servers found on the local network (LocalDiscovery, no token), or returned by a Plex PIN (with the server's token)
    /// or an Emby PIN (with the server's Emby Connect access key).
    var foundServers: [PlexServer] = []
    var discovering = false
    /// The account the link signed in, while its servers are listed: the plex.tv token, or the Emby Connect user id.
    var pendingToken: String? = nil
    /// Moved on by go(), by each sign-in step and by a press that drops one (`pressAddress`): a step still in flight when
    /// the viewer leaves (even for the same screen again) is dropped, result, error and busy flag alike.
    @ObservationIgnored var authSerial = 0
    var librarySelection: Set<String> = []
    var builtCount = 0

    // guide
    var focused: ProgramKey? = nil
    var remoteHeld = false
    var windowOffset = 0            // 0...maxWindowOffset, 30-min pages ahead
    @ObservationIgnored var guideScroll = GuideScroll()
    /// The launch's first guide with channels held still for `launchHold` (see `holdForLaunch`).
    @ObservationIgnored var launchHeld = false
    /// How long the first guide of a launch waits before it starts to drift, so the first channels can be read.
    static let launchHold: TimeInterval = 4

    // watch
    var playback: Playback? = nil
    /// The program on screen has no picture and the player shows its stand-by card: up until a picture is there, also
    /// while the app tries again by itself. Another tune, the program's end, the viewer's own try and leaving end it too.
    var standBy: StandBy? = nil
    /// WatchScreen: the picture runs (`pictureTurned`); a tune begins without one. A program started over waits while it
    /// doesn't. Not in `Playback`, so a pause or a skip, which make a new one, keep it.
    var pictureRuns = false
    /// The program that had its quiet second try (`StreamRetries.failed`): one for each tune, which clears it.
    @ObservationIgnored var retriedSlot: Slot? = nil
    /// The program whose video the server converts now, as this device wouldn't start it (`StreamRetries.failed`).
    @ObservationIgnored var convertedSlot: Slot? = nil
    var bannerVisible = false
    var bannerFocus = -1
    /// The banner's progress bar has the remote (Up from its buttons, while `bannerFocus` ≥ 0): Left / Right skip.
    var barFocused = false
    /// The banner's ⏪ (−1) or ⏩ (+1) above the playhead for a second after a skip; 0 when none.
    var skipCue = 0
    /// The skips, for the player: how many there have been and how far they moved the program in all, in seconds (a
    /// sum, so two skips between two looks at it are not one). WatchScreen's player moves the picture as far inside
    /// the stream it has, and asks for the stream again from the new spot only when that one does not reach, or is
    /// `stale`: paused so long that the server has likely dropped it (`stalePause`).
    var seek = Seek()
    struct Seek: Equatable { var n = 0; var moved: TimeInterval = 0; var stale = false }
    /// The banner's Audio or Subtitles list, open over its button.
    var trackMenu: TrackMenu? = nil
    /// While paused: when the program's art takes the screen (`pauseArtDelay` after the pause or the last press).
    var pauseArtAt: Date? = nil
    /// The banner's Sleep chip: the whole second the program pauses on and the choice (0 = End of program). Not saved:
    /// leaving the player ends it.
    var sleep: Sleep? = nil
    struct Sleep: Equatable { let at: Date; let minutes: Int }
    /// The sleep timer's one-minute toast has gone. Not observed: a change would rebuild the spoken line (RootView reads
    /// `sleep`), and VoiceOver would read it all over the toast.
    @ObservationIgnored var sleepWarned = false
    /// Auto off (`autoOffCheck`): the last press, tap, click, tune or return to the app (`noteInput`), and when the
    /// one-minute warning went up since. Not observed: every touch writes it.
    @ObservationIgnored var lastInput = Date.now
    @ObservationIgnored var autoOffWarnedAt: Date? = nil
    /// The last press of the app's own remote (`press`, `page`): a media command right behind it is that press (`remote`).
    @ObservationIgnored var lastPress = Date.distantPast
    /// Start over: the VHS rewind on screen, from where the program was (see `tune()`).
    var rewind: Rewind? = nil
    struct Rewind: Equatable { let from: TimeInterval; let started: Date }
    /// How long the rewind plays: its counter runs back for 1.1 s, holds, and fades out by then.
    static let rewindLength: TimeInterval = 1.4
    /// Attract mode is on screen (the guide has been drifting untouched for `settings.attractMinutes`).
    var attracting = false
    /// Bumped by `tune()` on every channel change, together with `flips`; the ident card keys off it. A start-over from the
    /// guide rewinds instead: no bump, and `flips` goes to 0 so the new watch screen has no static to show.
    var identSerial = 0
    /// Bumped on the way back from the Home screen: the guide's preview reloads on it (its stream was stopped).
    var foregroundSerial = 0
    @ObservationIgnored var backgrounded = false
    /// Set by `toGuide`, taken by the guide's preview: its first load skips the 1.5 s wait for a focus to settle (the
    /// focus is where it stays) and waits instead for what that wait covered (`watchStop`, the audio). The time of the
    /// Back, for a Debug log of the preview's first frame.
    @ObservationIgnored var previewNow: Date? = nil
    /// The stop of the player's stream, kept so the guide's preview and the player's next load can wait for it: Plex
    /// names the next stream by the same session, and a stop still on its way would end it. `stopWatch` starts it.
    @ObservationIgnored var watchStop: Task<Void, Never>? = nil
    /// The program a progress report follows (`reportTick`), and the chain every report goes through, each after the one
    /// before it, so a late one never lands after its stop.
    @ObservationIgnored var reporting: ProgressReport? = nil
    @ObservationIgnored var reportTail: Task<Void, Never>? = nil
    /// The program this viewing's report is or was for: one report per viewing, so one that ended (live again, say) has
    /// no second start on the same program behind the clock (a pause, a skip back). Starting it over clears it (`tune`),
    /// and so does a report the player's going ended (`endReport`).
    @ObservationIgnored var reportedSlot: Slot? = nil
    /// The player is in picture in picture (iPhone, iPad): away from the app but still playing, so not `backgrounded`.
    @ObservationIgnored var pip = false
    /// Back from Home or picture in picture, a plain-http link's address is still being picked (`returnedToForeground`): a
    /// program that comes on meanwhile waits for it, with no word yet that the server is silent.
    @ObservationIgnored var pickingFirst = false
    /// A started-over program that was playing when the app left: it was held at its position and plays on return.
    @ObservationIgnored var resumeAfterBackground = false
    /// Tracks of the program on screen, loaded by WatchScreen; drives the banner's Audio / Subtitles actions.
    var playbackTracks: [MediaTrack] = []
    /// The film whose trailer is on screen in a break, kept by WatchScreen (nil when none): VoiceOver names it.
    var trailerOnAir: MediaItem? = nil
    var flips = 0
    /// Bumped by every `tune()`: the player reloads on it, so Play/Pause (which only changes `playback.mode`) does not.
    var tunes = 0

    // channel editor
    var channelSelection: String? = nil   // nil = "New channel" row
    var channelColumn = 0
    var channelFieldIndex = 0
    var numberDraft: String? = nil
    var newChannelStep = 0
    var newChannelType: ChannelBuilder.CandidateKind? = nil
    /// Non-nil while a text field owns the remote (server address, username, channel name…).
    var editingField: String? = nil

    /// Number keys on the guide or the player: the digits typed so far (AppModel+Watch). `missing`: the number had no
    /// channel, and the box says so for a moment.
    var channelEntry: ChannelEntry? = nil
    struct ChannelEntry: Equatable { var digits: String; var missing = false }
    /// What the box last said, which it fades out showing: a third digit tunes (and so closes it) in the same press.
    var lastEntry: ChannelEntry? = nil

    // search (Options › Search, AppModel+Search)
    var searchQuery = "" { didSet { searchResults = TitleSearch.search(searchQuery, in: titleIndex) } }
    var searchResults: [TitleSearch.Entry] = []
    /// The page's row: 0 the text field, i the result `searchResults[i - 1]`. Its own index, kept while an overlay over the
    /// page uses `focusIndex`.
    var searchFocus = 0
    /// When each entry airs next, worked out as the page opens and again on its clock (`refreshAirings`).
    var searchAirings: [String: TitleSearch.Airing] = [:]
    /// Make a channel from a film: its director(s) and lead actors with enough films, once asked for.
    var makePeople: [(kind: ChannelBuilder.CandidateKind, candidate: ChannelBuilder.Candidate)]? = nil
    /// The library's titles keyed for matching (`titleIndex`); dropped whenever the library changes.
    @ObservationIgnored var searchIndex: TitleSearch.Index? = nil

    var toast: Toast? = nil

    // Shared state for individual screens' flows (owned by the screen handlers that use it).
    /// Settings › Sign out needs a second press within a few seconds.
    var signOutArmed = false
    /// Deleting a channel or a profile, and resetting an edited channel, need one too (`armDelete`): the id that waits for it.
    var deleteArmed: String? = nil
    /// Where the Libraries screen returns to: nil = first-run onboarding (welcome), .settings = re-pick from Settings.
    var librariesOrigin: Screen? = nil
    /// Profiles screen: index of the tile whose Rename / Delete row is open, with `profileMenuIndex` as the focused action.
    var profileMenu: Int? = nil
    var profileMenuIndex = 0
    /// The in-flight library load started by the Building screen, so Back can cancel it.
    @ObservationIgnored var loadTask: Task<Void, Never>? = nil

    @ObservationIgnored private var timers: [String: Task<Void, Never>] = [:]

    /// In the Keychain, which stays out of backups (ThisDeviceOnly): a restored device must not share this one's Plex
    /// client ID and transcode sessions. Earlier builds kept it in UserDefaults; it moves over once.
    static let deviceID: String = {
        if let id = Keychain.get("deviceID") { return id }
        let id = UserDefaults.standard.string(forKey: "deviceID") ?? UUID().uuidString
        Keychain.set(id, for: "deviceID")
        if Keychain.get("deviceID") == id { UserDefaults.standard.removeObject(forKey: "deviceID") }   // only once it's saved
        return id
    }()

    init() {
        persisted = Persisted.load()
        #if DEBUG
        // Test hooks, debug builds only (simulator UI tests, and on-device repro via `devicectl … launch -tuneOverride N`):
        // `-tuneOverride N` tunes to channel N as soon as the lineup is built; `-spotOverride YES` opens with the spot;
        // `-sleepOverride N` arms the sleep timer for N minutes (0: End of program) on that tune; `-openURL <url>` (below)
        // tunes after `-tuneOverride`; `-interruptOverride N` (WatchScreen's player) stands in for a call.
        tuneOverride = UserDefaults.standard.object(forKey: "tuneOverride") == nil ? nil : UserDefaults.standard.integer(forKey: "tuneOverride")
        spotOverride = UserDefaults.standard.bool(forKey: "spotOverride")
        sleepOverride = UserDefaults.standard.object(forKey: "sleepOverride") == nil ? nil : UserDefaults.standard.integer(forKey: "sleepOverride")
        #endif
        #if targetEnvironment(simulator)
        // UI-test hook: `-themeOverride midnight` starts every profile in that theme (persisted on the next save).
        if let id = UserDefaults.standard.string(forKey: "themeOverride").flatMap(ThemeID.init(rawValue:)) {
            for i in persisted.profiles.indices { persisted.profiles[i].theme = id }
        }
        // UI-test hook: `-serversOverride N` opens the Plex server list with N stand-in servers, the second of them silent
        // (never persisted).
        let standIns = UserDefaults.standard.integer(forKey: "serversOverride")
        if standIns > 0 {
            serviceKind = .plex; pendingToken = "ui-test"
            foundServers = (1...standIns).map { PlexServer(id: "sim-\($0)", name: "Server \($0)", baseURL: URL(string: "http://192.168.1.\($0):32400")!, accessToken: "ui-test", answers: $0 != 2) }
            address = foundServers[0].baseURL.absoluteString
            screen = .address; focusIndex = 1
            return
        }
        // `-librariesOverride N`: the Libraries screen with N stand-ins and no server behind them (its error line shows).
        let standInLibraries = UserDefaults.standard.integer(forKey: "librariesOverride")
        if standInLibraries > 0 {
            librarySections = (1...standInLibraries).map { LibrarySection(id: "sim-\($0)", title: "Library \($0)", kind: .movies, itemCount: $0 * 100) }
            screen = .libraries
            return
        }
        #else
        // Keychain items outlive deleting the app: with no saved link, a reinstall drops the old tokens.
        if persisted.serverConfig == nil { Keychain.delete("token"); Keychain.delete("plexAccount") }
        #endif
        rebuildServer()
        #if DEBUG
        // `-openURL rerunguide://tune?channel=<id>` (UI tests): as if the Top Shelf or the widget opened the app.
        if let s = UserDefaults.standard.string(forKey: "openURL"), let u = URL(string: s) { open(u) }
        #endif
        if let cfg = persisted.serverConfig, server != nil {
            screen = .guide
            libraryLoading = true   // the cache decodes off the main actor; no "Nothing to schedule" flash before it lands
            // A plain-http link gets no client until the pick checks its address on this network (the pick's revived branch
            // builds it and loads the guide), so nothing sends the token unchecked: not a stop on the way out, not a pick a
            // newer one replaced.
            let http = plainHTTPLink
            if http { server = nil; launchLoad = true }
            Task {
                #if !os(tvOS)
                if cfg.addresses != nil {
                    // A plain-http link picks first: the cached guide's artwork would carry the token there in the clear.
                    // With nothing verified to move to, the server stays dropped until a later pick verifies an address.
                    if cfg.baseURL.scheme != "http" { await loadLibrary(refresh: false) }   // the cache shows meanwhile
                    await pickPlexAddress()
                }
                #endif
                // A fresh cache skipped the full load; the new channels still catch up. Plain http: the reviving pick runs them.
                if !http { await loadLibrary(); await checkRecentlyAdded() }
            }
        }
        #if !os(tvOS)
        pathMonitor.pathUpdateHandler = { [weak self] path in
            // Which network, not just whether one: the monitor also reports DNS, IPv6 or a VPN changing on the same one.
            let id = path.status == .satisfied ? "\(path.availableInterfaces.first?.name ?? "")|\(path.gateways)" : nil
            Task { @MainActor in self?.pathChanged(network: id) }
        }
        pathMonitor.start(queue: .main)
        #endif
    }

    // MARK: Derived

    var profile: Profile { persisted.profiles.first { $0.id == persisted.currentProfileID } ?? persisted.profiles[0] }
    var theme: Theme { profile.theme.theme }

    /// Options and Settings both offer the theme; it lives on the profile, so each viewer keeps their own.
    func setTheme(_ id: ThemeID) {
        guard id != profile.theme else { return }
        updateProfile { $0.theme = id }
        if screen == .guide { guideReset() }   // the row pitch changes with the theme, so the drift offset is re-based
    }
    func toggleTheme() { setTheme(profile.theme == .late ? .midnight : .late) }
    var settings: Settings { get { persisted.settings } set { persisted.settings = newValue; save() } }
    var serverLabel: String { "\(server?.serverName ?? "") · \(server?.kind.displayName ?? "")" + plexRoute }
    /// " · Local", " · Remote" or " · Relay": the saved Plex address in use, as plex.tv listed it. Empty for another
    /// server, or an address not in the list.
    private var plexRoute: String {
        guard let cfg = persisted.serverConfig, cfg.kind == .plex, server?.kind == .plex,
              let a = cfg.addresses?.first(where: { $0.url == cfg.baseURL }) else { return "" }
        return a.relay == true ? " · Relay" : a.local ? " · Local" : " · Remote"
    }

    func isHidden(_ channelID: String) -> Bool { profile.hiddenChannelIDs.contains(channelID) }
    func isFavorite(_ channelID: String) -> Bool { profile.favoriteChannelIDs?.contains(channelID) == true }
    func channel(_ id: String) -> Channel? { channels.first { $0.id == id } }
    /// Channels in the lineup: not hidden for this profile, and in the current guide (All / Movies / TV Shows / Favorites).
    var visibleChannels: [Channel] {
        channels.filter { ch in
            if isHidden(ch.id) { return false }
            return switch guideFilter { case .all: true; case .movies: ch.isMovies; case .tv: !ch.isMovies; case .favorites: isFavorite(ch.id) }
        }
    }
    var guideFilter: GuideFilter { persisted.guideFilter }
    /// The Favorites guide with nothing starred (or every star hidden): the guide's empty state says how to add one.
    var noFavorites: Bool { guideFilter == .favorites && !channels.isEmpty && visibleChannels.isEmpty }
    /// Switch guides (Options › Guide / Movies / TV Shows / Favorites, or the portrait guide's title menu): restarts the
    /// drift from the top of the new lineup.
    func setGuideFilter(_ f: GuideFilter) {
        persisted.guideFilter = f; save()
        guideReset()
        overlay = nil; focusIndex = 0
        if screen != .guide { go(.guide) }
    }

    /// Guide row pitch and viewport: the handoff's PITCH / VIEW per theme (Late Show 100 / 424, Midnight Movie 108 / 432).
    var rowPitch: CGFloat { theme.id == .midnight ? 108 : 100 }
    var gridHeight: CGFloat { theme.id == .midnight ? 432 : 424 }

    /// Guide window start: now floored to the half hour, plus `offset` pages.
    func windowStart(at now: Date, offset: Int? = nil) -> Date {
        let block = GuideGenerator.blockLength
        let floored = Date(timeIntervalSinceReferenceDate: (now.timeIntervalSinceReferenceDate / block).rounded(.down) * block)
        return floored.addingTimeInterval(Double(offset ?? windowOffset) * block)
    }
    static let windowSpan: TimeInterval = 90 * 60
    /// How many 30-min pages Right can move the window ahead: the last one ends 3 days past the current half hour.
    static let maxWindowOffset = 3 * 48 - 3

    /// One channel's lineup for the day containing `day`, memoized.
    // ponytail: no warm; the first guide frame after a rebuild computes the lineup-day on the main thread. Add an
    // off-thread warm of today and tomorrow in rebuildChannelsAsync if it stalls on a TV.
    func daySlots(_ channel: Channel, _ day: Date) -> [Slot] {
        let d = Calendar.current.startOfDay(for: day)
        let k = Int(d.timeIntervalSinceReferenceDate)
        if dayCache[k] == nil { dayCache[k] = GuideGenerator.schedule(lineup: channels, day: d) }
        if let s = dayCache[k]?[channel.id] { return s }
        let s = GuideGenerator.schedule(for: channel, day: d)   // a channel outside the lineup: on its own
        dayCache[k]?[channel.id] = s
        return s
    }
    /// Slots intersecting [from, to], spanning days; memoized per day.
    func slots(_ channel: Channel, from: Date, to: Date) -> [Slot] {
        var out: [Slot] = []
        var day = Calendar.current.startOfDay(for: from)
        while day < to {
            out += daySlots(channel, day)
            day = Calendar.current.date(byAdding: .day, value: 1, to: day)!
        }
        return out.filter { $0.end > from && $0.start < to }
    }
    func slotOnAir(_ channel: Channel, at time: Date) -> Slot? { daySlots(channel, time).first { $0.start <= time && time < $0.end } }
    func slot(_ channel: Channel, startingAt start: Date) -> Slot? { daySlots(channel, start).first { abs($0.start.timeIntervalSince(start)) < 1 } }
    func status(_ slot: Slot, at time: Date) -> ProgramStatus { GuideGenerator.status(of: slot, at: time) }
    func program(_ key: ProgramKey) -> (channel: Channel, slot: Slot)? {
        guard let ch = channel(key.channelID), let slot = slot(ch, startingAt: key.start) else { return nil }
        return (ch, slot)
    }
    func key(_ channel: Channel, _ slot: Slot) -> ProgramKey { ProgramKey(channelID: channel.id, start: slot.start) }

    // MARK: Timers / toast

    func later(_ key: String, seconds: Double, _ action: @escaping @MainActor () -> Void) {
        timers[key]?.cancel()
        timers[key] = Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            action()
        }
    }
    func cancelTimer(_ key: String) { timers[key]?.cancel(); timers[key] = nil }

    func toast(_ message: String) {
        toast = Toast(message: message, n: (toast?.n ?? 0) + 1)
        later("toast", seconds: 3.2) { [weak self] in self?.toast = nil }
    }

    // MARK: Navigation

    func go(_ to: Screen) {
        if screen == .guide && to != .guide { guidePark() }
        if screen == .link && to != .link { stopLink() }   // a PIN / Quick Connect poll never outlives its screen
        if screen == .login && to != .login { password = "" }   // typed passwords don't wait around in memory
        authSerial += 1; authBusy = false                         // a sign-in step in flight belongs to the screen being left
        if to != .libraries && to != .building { librariesOrigin = nil }   // Settings' re-pick ends off them
        cancelTimer("banner"); closeEntry(); sleep = nil   // silently: a sign-out's own toast stays
        screen = to; overlay = nil; focusIndex = 0; editingField = nil; fullScreen = false; deleteArmed = nil
        if to == .link { startLink() }
        if to == .building { startBuild() }
        if to == .address && foundServers.isEmpty { startDiscovery() }
    }

    func closeOverlay() {
        overlay = nil; focusIndex = 0
        // Portrait has no held guide: one held in landscape before the overlay opened is let go (it would take Back).
        if screen == .guide && remoteHeld { if portrait { guideRelease() } else { guideBump() } }
    }

    func openOptions() {
        cancelTimer("idle"); closeEntry()
        optionsTopLevel = screen == .guide && (!remoteHeld || visibleChannels.isEmpty)
        overlay = .options; focusIndex = 1
    }
    func openInfo(_ key: ProgramKey) { cancelTimer("idle"); cancelTimer("banner"); closeEntry(); overlay = .info(key); focusIndex = 0 }

    /// Someone is there: Auto off starts its 4 hours again (`autoOffCheck`).
    func noteInput() { lastInput = .now }

    /// Dispatch a remote press to whichever overlay/screen owns the remote right now.
    func press(_ cmd: RemoteCommand) {
        noteInput(); lastPress = .now
        if overlay == nil, pressEntry(cmd) { return }
        switch overlay {
        case .options: return pressOptions(cmd)
        case .info: return pressInfo(cmd)
        case .newChannel: return pressNewChannel(cmd)
        case .makeChannel: return pressMakeChannel(cmd)
        case nil: break
        }
        switch screen {
        case .welcome: pressWelcome(cmd)
        case .address: pressAddress(cmd)
        case .link: pressLink(cmd)
        case .login: pressLogin(cmd)
        case .libraries: pressLibraries(cmd)
        case .building: pressBuilding(cmd)
        case .profiles: pressProfiles(cmd)
        case .guide: pressGuide(cmd)
        case .watch: pressWatch(cmd)
        case .channels: pressChannels(cmd)
        case .settings: pressSettings(cmd)
        case .search: pressSearch(cmd)
        }
    }

    /// A page up or down (RemoteCaptureView's `onPage`: Up / Down held, or with `key` a Page key, the remote's CH+ / CH-),
    /// after the press's own row. Only the guide and the Channels list page: on the player a Page key is a channel up or
    /// down, one per press, from the banner's buttons too, where Up / Down move to its progress bar and back (a held Up /
    /// Down there has had its one); an open Audio / Subtitles menu takes it as Up / Down. The rest, the editor's fields
    /// too, are short.
    func page(_ cmd: RemoteCommand, key: Bool) {
        noteInput(); lastPress = .now
        guard overlay == nil, editingField == nil, !portrait, cmd == .up || cmd == .down else { return }
        if screen == .watch {
            if key, !answersAutoOff() { if trackMenu == nil { flip(cmd == .up ? 1 : -1) } else { press(cmd) } }
            return
        }
        let d = cmd == .down ? 1 : -1
        if screen == .guide { guidePage(d) }
        else if screen == .channels, channelColumn == 0 { channelMove(7 * d) }   // 8 rows in view, less one
    }

    /// Move `focusIndex` within 0..<count for up/down (or left/right when horizontal). Returns true if consumed.
    func step(_ cmd: RemoteCommand, count: Int, horizontal: Bool = false) -> Bool {
        let dec: RemoteCommand = horizontal ? .left : .up, inc: RemoteCommand = horizontal ? .right : .down
        guard cmd == dec || cmd == inc else { return false }
        focusIndex = max(0, min(count - 1, focusIndex + (cmd == inc ? 1 : -1)))
        return true
    }

    func updateProfile(_ change: (inout Profile) -> Void) {
        guard let i = persisted.profiles.firstIndex(where: { $0.id == persisted.currentProfileID }) else { return }
        change(&persisted.profiles[i]); save()
    }

    func switchProfile(_ id: String) {
        if screen == .guide { guideReset() }
        persisted.currentProfileID = id; save()
    }

    // MARK: Guide core (shared with watch/overlays; the drift itself lives in AppModel+Guide)

    /// Leaving the guide (or letting go of the remote, `guideRelease`): remember where the drift was so it resumes from
    /// there. A held focus snaps to what's on now on its channel unless it's in the first window, the one the guide comes
    /// back to (a focus paged ahead would describe a program hours away, with no cell lit).
    func guidePark() {
        cancelTimer("idle")
        guideScroll.resumeOffset = remoteHeld ? wrap(guideScroll.pos) : guideDriftOffset()
        let now = Date.now, ws0 = windowStart(at: now, offset: 0)
        if remoteHeld, let k = guideKey(at: now), let pr = program(k) {
            focused = pr.slot.start < ws0 + Self.windowSpan && pr.slot.end > ws0 ? k : cellAt(pr.channel, time: now, windowStart: ws0)
        }
        remoteHeld = false; windowOffset = 0
    }

    /// Profile change: start the guide over from the top.
    func guideReset() {
        cancelTimer("idle")
        guideScroll = GuideScroll()
        remoteHeld = false; windowOffset = 0; focused = nil
    }

    /// The cell on `channel` nearest `time` inside the window starting at `ws`.
    func cellAt(_ channel: Channel, time: Date, windowStart ws: Date) -> ProgramKey? {
        let we = ws.addingTimeInterval(Self.windowSpan)
        let vis = slots(channel, from: ws, to: we)
        let pick = vis.first { $0.start <= time && time < $0.end }
            ?? vis.min { abs($0.start.timeIntervalSince(time)) < abs($1.start.timeIntervalSince(time)) }
            ?? slotOnAir(channel, at: time)
        return pick.map { key(channel, $0) }
    }

    /// The focused cell, falling back to what's airing now on the first visible channel.
    func guideKey(at now: Date = .now) -> ProgramKey? {
        if let k = focused, let p = program(k), visibleChannels.contains(where: { $0.id == p.channel.id }) {
            if remoteHeld || p.slot.end > now { return k }
            // Drifting and the focused program is over: follow the channel to what's on now (no mutation: this runs in view bodies).
            if let k2 = cellAt(p.channel, time: now, windowStart: windowStart(at: now, offset: 0)) { return k2 }
        }
        guard let ch = visibleChannels.first else { return nil }
        return cellAt(ch, time: now, windowStart: windowStart(at: now, offset: 0))
    }

    // MARK: Tune / watch core

    /// Start watching `channelID`. `.live` joins in progress (unless the setting says start over and `force` is false);
    /// `.start` plays the slot beginning at `programStart` from its beginning.
    func tune(_ channelID: String, mode: Playback.Mode, programStart: Date? = nil, force: Bool = false) {
        guard let ch = channel(channelID) else { return }
        noteInput()
        let now = Date.now
        let onAir = slotOnAir(ch, at: now)
        var pb: Playback
        if mode == .start, let ps = programStart { pb = Playback(channelID: channelID, mode: .start, programStart: ps); pb.slot = slot(ch, startingAt: ps) }
        else if (ch.definition.tuneMode ?? settings.tuneMode) == .start && !force, let s = onAir { pb = Playback(channelID: channelID, mode: .start, programStart: s.start); pb.slot = s }
        else { pb = Playback(channelID: channelID, mode: .live, programStart: onAir?.start ?? now); pb.slot = onAir }
        pb.tracks = playback?.tracks.flatMap { $0.itemID == pb.slot?.item.id ? $0 : nil }   // Start over / Back to live keep it; another program drops it
        pb.fromStart = pb.mode == .start   // both .start cases above play from the slot's beginning
        if pb.fromStart { reportedSlot = nil }   // a viewing of its own: its own progress report
        standBy = nil; retriedSlot = nil
        if convertedSlot != pb.slot { convertedSlot = nil }   // Start over and Back to live: still converted
        if screen == .guide { guidePark() }
        cancelTimer("seek")   // a skip's pending reload must not load the channel we just left
        closeEntry()          // nor a typed number tune over a tap's channel
        let same = screen == .watch && playback?.channelID == channelID
        let fromPlayer = screen == .watch
        // Start over (the banner's, a break's "Watch again", Program info's, the guide's Play): the tape rewinds instead of
        // the static and the ident card, from where the program on screen was, or from the guide, from where its broadcast
        // is (none before it airs).
        if same, mode == .start, let was = watchInfo(), was.slot.start == programStart, was.position >= 1 {
            rewind = Rewind(from: min(was.position, was.slot.item.runtime), started: now)
        } else if !same, mode == .start, let ps = programStart, let s = pb.slot, now.timeIntervalSince(ps) >= 1 {
            rewind = Rewind(from: min(now.timeIntervalSince(ps), s.item.runtime), started: now)
        } else { rewind = nil }
        if rewind != nil { later("rewind", seconds: Self.rewindLength) { [weak self] in self?.rewind = nil } }
        if let prev = playback?.channelID, prev != channelID { persisted.lastChannelID = prev; save() }
        screen = .watch; overlay = nil; focusIndex = 0; deleteArmed = nil
        playback = pb
        trailerOnAir = nil   // the last channel's: the spoken line can be built before WatchScreen sees the new key
        pictureRuns = false   // at once: the player can take seconds to come up (a launch into a channel)
        followEndOfProgram()
        tunes += 1
        // The banner shows on a change of channel in the player (a typed number: `commitEntry`). Picked in the guide, Search
        // or Program info, the viewer has just read what it is, so none (OK brings it up). In a break the card says it all.
        bannerVisible = fromPlayer && watchInfo()?.isBreak != true; bannerFocus = -1; trackMenu = nil
        if !same { if rewind == nil { flips += 1; identSerial += 1 } else { flips = 0 } }
        bannerLater()
    }

    /// The selection to request for item `itemID`: the per-program override if the banner set one for that item, else
    /// the Settings preferences matched against the item's tracks (see `TrackSelection.preferred`). A later program on
    /// the same channel never inherits the override (its stream indices belong to another file).
    func trackSelection(for tracks: [MediaTrack], itemID: String) -> TrackSelection {
        if let t = playback?.tracks, t.itemID == itemID { return t.selection }
        return settingsTracks(for: tracks)
    }

    /// What the Settings choose for `tracks`; `pickedAudio`: with the audio the viewer picked in the banner.
    func settingsTracks(for tracks: [MediaTrack], pickedAudio: String? = nil) -> TrackSelection {
        var sel = TrackSelection.preferred(for: tracks, server: server?.kind, audioLanguage: settings.audioLanguage, subtitleMode: settings.subtitleMode,
                                           subtitleLanguage: settings.subtitleLanguage ?? Self.deviceLanguage, deviceLanguages: Self.deviceLanguages,
                                           captions: Self.captionsAlwaysOn, audioDescription: Self.audioDescriptions, pickedAudio: pickedAudio)
        sel.bySettings = true
        return sel
    }

    /// The device's closed captions are on (Accessibility › Subtitles and Captioning): read as each program loads. Not
    /// the subtitle display type: a system player sets that to Always On when someone turns subtitles on there.
    static var captionsAlwaysOn: Bool { UIAccessibility.isClosedCaptioningEnabled }
    /// The device asks for audio descriptions (Accessibility › Audio Descriptions): read as each program loads.
    static var audioDescriptions: Bool {
        (MAAudibleMediaCopyPreferredCharacteristics().takeRetainedValue() as? [String] ?? [])
            .contains(MAMediaCharacteristicDescribesVideoForAccessibility as String)
    }

    /// The device's languages in its order (Settings › General › Language & Region), as the ISO 639-2 codes servers use
    /// ("eng", "spa"). Not `Locale.current`, which follows the app's own localizations: English only, on every device.
    static var deviceLanguages: [String] {
        let codes = Locale.preferredLanguages.compactMap { Locale.Language(identifier: $0).languageCode?.identifier(.alpha3) }
        return codes.isEmpty ? ["eng"] : codes
    }
    /// The first of them: the subtitle language unless the Settings name one.
    static var deviceLanguage: String { deviceLanguages[0] }

    var lastChannel: Channel? {
        guard let id = persisted.lastChannelID, let ch = channel(id), !isHidden(id) else { return nil }
        return ch
    }

    /// Back to the guide, drifting from the channel that was on.
    func toGuide(from channelID: String) {
        let list = visibleChannels
        if let i = list.firstIndex(where: { $0.id == channelID }) {
            guideScroll.resumeOffset = wrap(CGFloat(i - 1) * rowPitch)
            focused = cellAt(list[i], time: .now, windowStart: windowStart(at: .now, offset: 0))
        } else { focused = nil }
        cancelTimer("banner"); closeEntry()
        if sleep != nil { sleep = nil; toast("Sleep timer off.") }   // the guide's preview keeps the TV awake
        screen = .guide; overlay = nil; focusIndex = 0; editingField = nil; fullScreen = false
        windowOffset = 0; remoteHeld = false; bannerVisible = false; bannerFocus = -1; trackMenu = nil; rewind = nil
        stopWatch(); previewNow = .now
    }

    /// Stops the player's stream: the way back to the guide, and the player going away (which then finds this one).
    /// The player's next load lets go of it once it has landed. The progress report ends beside it, on its own chain:
    /// the guide's preview waits for the stream's stop alone.
    func stopWatch() {
        endReport(force: true); standBy = nil
        guard watchStop == nil, let server else { return }
        watchStop = Task { await server.stopPlayback(session: "watch") }
    }

    // MARK: Channels

    /// Debug-build launch argument `-tuneOverride N`; cleared once used.
    var tuneOverride: Int? = nil
    /// Debug-build launch argument `-spotOverride`: the next load opens with the spot, break or not.
    var spotOverride = false
    /// Debug-build launch argument `-sleepOverride N`: the sleep timer armed on the `-tuneOverride` tune.
    var sleepOverride: Int? = nil
    /// The channel a Top Shelf or widget link named, waiting for the lineup (a cold launch); dropped after 30 s.
    @ObservationIgnored var pendingTuneID: String? = nil
    func applyTuneOverride() {
        guard let n = tuneOverride, screen == .guide, let ch = channels.first(where: { $0.number == n }) else { return }
        tuneOverride = nil; tune(ch.id, mode: .live)
        if let m = sleepOverride { sleepOverride = nil; setSleep(m) }
    }

    /// Automatic channels from the library + user edits + custom channels, resolved off the main actor (a library
    /// refresh evaluates every rule chip against thousands of items) and sorted by number.
    func rebuildChannelsAsync() async {
        rebuildGen += 1; let gen = rebuildGen   // a newer rebuild (a full load landing mid-way) must not be overwritten
        let day = Calendar.current.startOfDay(for: .now)
        var r = await Self.resolveChannels(library, fresh: freshItems, edits: persisted.channelEdits, custom: persisted.customChannels, lists: lists, autoLists: autoLists ?? [])
        guard gen == rebuildGen else { return }
        if migrateGenreIDs(r) { r = await Self.resolveChannels(library, fresh: freshItems, edits: persisted.channelEdits, custom: persisted.customChannels, lists: lists, autoLists: autoLists ?? []) }
        guard gen == rebuildGen else { return }
        // A channel that leaves the lineup takes its program along (`watchInfo`): while it is watched the old lineup stays,
        // and the guide makes the new one (`dayTurned`).
        if screen == .watch, let on = playback?.channelID, channel(on) != nil, !r.channels.contains(where: { $0.id == on }) { lineupDay = .distantPast; return }
        autoDefinitions = r.auto; channels = r.channels; lineupDay = day
        if screen == .guide { holdForLaunch() }   // the lineup came in under the guide's loader
    }

    /// The guide's clock: the lineup is made for a day (`ChannelBuilder.automaticChannels`), so it is made again once that is
    /// over. While a program is on it waits for the guide, as `rebuildChannelsAsync` does.
    func dayTurned(_ now: Date) {
        guard let day = lineupDay, day != Calendar.current.startOfDay(for: now) else { return }
        lineupDay = nil
        Task { await rebuildChannelsAsync() }
    }

    /// Carry hidden flags and edits across a genre shelf's split into films + TV or merge back (GenreIDMigration).
    /// Returns true when an edit moved, so the lineup must re-resolve.
    func migrateGenreIDs(_ r: (auto: [ChannelDefinition], channels: [Channel])) -> Bool {
        // Hidden sets, then favorite sets: the migration treats every set alike.
        let n = persisted.profiles.count
        var sets = persisted.profiles.map(\.hiddenChannelIDs) + persisted.profiles.map { $0.favoriteChannelIDs ?? [] }, edits = persisted.channelEdits
        let sizes = Dictionary(r.channels.map { ($0.id, $0.items.count) }, uniquingKeysWith: max)
        let m = GenreIDMigration.migrate(currentIDs: r.auto.map(\.id), sizes: sizes, hidden: &sets, edits: &edits)
        guard m.changed else { return false }
        for i in 0..<n {
            persisted.profiles[i].hiddenChannelIDs = sets[i]
            persisted.profiles[i].favoriteChannelIDs = sets[n + i]
        }
        persisted.channelEdits = edits; save()
        return m.editMoved
    }

    /// The library with each film and episode once (`Duplicates`); off the main actor, as `resolveChannels`.
    nonisolated static func merged(_ items: [MediaItem], lastResort: Set<String> = []) async -> [MediaItem] {
        Duplicates.merge(items, lastResort: lastResort)
    }

    /// nonisolated async ⇒ generic executor in Swift 6.0 mode (SE-0338); mark @concurrent if NonisolatedNonsendingByDefault is ever enabled.
    nonisolated static func resolveChannels(_ library: [MediaItem], fresh: [MediaItem] = [], edits: [String: ChannelEdit], custom: [ChannelDefinition],
                                            lists: [String: [String]] = [:], autoLists: [RuleChip] = []) async -> (auto: [ChannelDefinition], channels: [Channel]) {
        resolve(library, fresh: fresh, edits: edits, custom: custom, lists: lists, autoLists: autoLists)
    }

    /// `ChannelBuilder.listRows` off the main actor, as `merged`.
    nonisolated static func listed(_ lists: [String: [ListMember]], in library: [MediaItem]) async -> [String: [String]] {
        ChannelBuilder.listRows(lists, in: library)
    }

    /// The lineup (which automatic channels exist, and their numbers) comes from `library`, the server's lists and what of
    /// `fresh` was there when the day began, so an item found on the day it is added never renumbers it.
    nonisolated static func resolve(_ library: [MediaItem], fresh: [MediaItem] = [], edits: [String: ChannelEdit], custom: [ChannelDefinition],
                                    lists: [String: [String]] = [:], autoLists: [RuleChip] = []) -> (auto: [ChannelDefinition], channels: [Channel]) {
        let today = Calendar.current.startOfDay(for: .now), early = fresh.filter { $0.addedAt.map { $0 < today } ?? true }
        var auto = ChannelBuilder.automaticChannels(from: library + early, lists: autoLists)
        var defs = auto
        for i in defs.indices {
            guard let e = edits[defs[i].id] else { continue }
            if let v = e.name { defs[i].name = v }
            if let v = e.number { defs[i].number = v }
            if let v = e.order { defs[i].order = v }
            if let v = e.trailerBreaks { defs[i].trailerBreaks = v }
            if let v = e.tuneMode { defs[i].tuneMode = v }
        }
        // A new automatic channel can come with a number the viewer gave to another.
        defs = ChannelBuilder.numberedOnce(defs, taken: Set(custom.map(\.number) + [scrambled(edits[Channel.scrambledID]).number]),
                                           kept: Set(edits.filter { $0.value.number != nil }.keys))
        for i in auto.indices where edits[auto[i].id]?.number == nil { auto[i].number = defs[i].number }   // what a reset goes back to
        defs += custom
        var resolved = ChannelBuilder.channels(defs, in: library + fresh, lists: lists)
        if !library.isEmpty { resolved.append(scrambled(edits[Channel.scrambledID])) }   // channel 99 rides along with any real lineup
        return (auto, resolved.sorted { ($0.number, $0.id) < ($1.number, $1.id) })
    }

    /// Channel 99 with the editor's rename, renumber and tune mode. Never resolved from its definition: its stand-in
    /// listings are its own, and its empty rule matches the whole library.
    nonisolated static func scrambled(_ e: ChannelEdit?) -> Channel {
        var scr = Channel.scrambled
        if let e { if let v = e.name { scr.definition.name = v }; if let v = e.number { scr.definition.number = v }; if let v = e.tuneMode { scr.definition.tuneMode = v } }
        return scr
    }

    /// Replace (or insert) one channel from its definition: one library filter instead of one per definition.
    private func splice(_ d: ChannelDefinition) {
        var next = channels.filter { $0.id != d.id }
        next += d.id == Channel.scrambledID ? [Self.scrambled(persisted.channelEdits[d.id])] : ChannelBuilder.channels([d], in: library + freshItems, lists: lists)
        next.sort { ($0.number, $0.id) < ($1.number, $1.id) }
        channels = next
    }

    /// Edit one field of a channel (automatic → recorded as an edit; custom → written into its definition).
    func updateChannel(_ id: String, _ change: (inout ChannelDefinition) -> Void) {
        if let i = persisted.customChannels.firstIndex(where: { $0.id == id }) {
            change(&persisted.customChannels[i])
        } else if let ch = channel(id) {
            var d = ch.definition; change(&d)
            persisted.channelEdits[id, default: ChannelEdit()].record(d, was: ch.definition)
            save(); splice(d); return
        }
        save()
        if let d = persisted.customChannels.first(where: { $0.id == id }) { splice(d) }
    }

    func resetChannel(_ id: String) {
        persisted.channelEdits[id] = nil; save()
        // Channel 99 is no automatic definition: it goes back to its own.
        if let d = id == Channel.scrambledID ? Channel.scrambled.definition : autoDefinitions.first(where: { $0.id == id }) { splice(d) }
    }
    func deleteCustomChannel(_ id: String) { persisted.customChannels.removeAll { $0.id == id }; save(); channels.removeAll { $0.id == id } }
    func addCustomChannel(_ d: ChannelDefinition) { persisted.customChannels.append(d); save(); splice(d) }
    func setHidden(_ id: String, _ hidden: Bool) {
        updateProfile { if hidden { $0.hiddenChannelIDs.insert(id) } else { $0.hiddenChannelIDs.remove(id) } }
    }
    func setFavorite(_ id: String, _ on: Bool) {
        updateProfile { var s = $0.favoriteChannelIDs ?? []; if on { s.insert(id) } else { s.remove(id) }; $0.favoriteChannelIDs = s }
    }
    /// The movie whose trailer opens a break on `channel` after `slot`. Deterministic (channel + slot start) so the guide's
    /// preview window and the player agree. Whether the server actually has a trailer for it is only known at playback.
    func breakTrailerCandidate(_ channel: Channel, slot: Slot) -> MediaItem? { breakTrailerCandidates(channel, slot: slot, limit: 1).first }

    /// Whether a break after `slot` on `channel` tries trailers: trailer breaks on, and a film to try. If not it is the
    /// station card, and the guide says Station break (or Break, short of room) where it would say Trailers.
    func breakTrails(_ channel: Channel, slot: Slot) -> Bool {
        settings.trailerBreaks && channel.trailerBreaks && breakTrailerCandidate(channel, slot: slot) != nil
    }

    /// The films whose trailers fill a break, in turn: that one, then the others (`TrailerTries.candidates`). First the
    /// channel's own films, then the library's: with a rating those have, or any for a channel without films (every TV
    /// channel), though after a program rated PG-13 or below (TV-PG, TV-G) only films rated so too. After a kids' program or
    /// a film for kids only the library's films for kids. The holiday channel stays with its holiday's films while it has
    /// any. None on the demo, which has no trailers: its guide must not name one its player never shows.
    func breakTrailerCandidates(_ channel: Channel, slot: Slot, limit: Int = 16) -> [MediaItem] {
        if server?.kind == .demo { return [] }
        let own = breakFilms(channel, slot: slot), item = slot.item
        let kids = Self.isKidsProgram(item) || (item.kind == .movie && Self.isKidsFilm(item))
        return TrailerTries.candidates(own: own, library: {
            if !own.isEmpty, channel.definition.rule.contains(.holiday) { return [] }
            return (kids ? kidsMovies : own.isEmpty && TrailerTries.upTo13(item.contentRating) ? moviesTo13 : movies).filter { $0.id != item.id }
        }, safe: kids, seed: StableHash.fnv1a("\(channel.id)|\(Int(slot.start.timeIntervalSince1970))"), limit: limit)
    }

    /// Made for children, as a break after it counts a program: tagged Children or Kids, rated TV-Y or TV-Y7, or rated
    /// TV-G and a cartoon or tagged Family. (`ChannelBuilder.isForKids` takes that rating or tag alone, so grown-up sitcoms.)
    private static func isKidsProgram(_ item: MediaItem) -> Bool {
        let r = item.contentRating?.uppercased() ?? "", g = Set(item.genres.map { $0.lowercased() })
        return !g.isDisjoint(with: ["children", "kids"]) || ["TV-Y", "TV-Y7", "TV-Y7-FV"].contains(r) || (r == "TV-G" && !g.isDisjoint(with: ["family", "animation"]))
    }

    /// A film whose trailer may follow a kids' program: tagged Children, Kids or Family, rated G, TV-G, TV-Y or TV-Y7, or a
    /// cartoon rated PG or TV-PG. Never one for ages 12 and up (`TrailerTries.from12`: PG-13, R, TV-MA, gb/15, au/M); and a
    /// cartoon with no rating, or another country's, needs one of those tags.
    private static func isKidsFilm(_ m: MediaItem) -> Bool {
        let r = m.contentRating?.uppercased() ?? "", g = Set(m.genres.map { $0.lowercased() })
        if TrailerTries.from12(r) { return false }
        return !g.isDisjoint(with: ["children", "kids", "family"]) || ["G", "TV-G", "TV-Y", "TV-Y7", "TV-Y7-FV"].contains(r)
            || (g.contains("animation") && ["PG", "TV-PG"].contains(r))
    }

    /// The films a break on `channel` after `slot` can trail: the channel's own, but not the one that just played. On the
    /// holiday channel only that day's holiday's, as it airs them (`daySlots` is cached; `Holiday.pick` isn't).
    func breakFilms(_ channel: Channel, slot: Slot) -> [MediaItem] {
        (channel.definition.rule.contains(.holiday) ? daySlots(channel, slot.start).map(\.item) : channel.items)
            .filter { $0.kind == .movie && $0.id != slot.item.id }
    }

    /// Lowest unused channel number from 50 up (the prototype's rule for custom channels).
    var nextFreeNumber: Int { let used = Set(channels.map(\.number) + persisted.customChannels.map(\.number)); var n = 50; while used.contains(n) { n += 1 }; return n }

    // MARK: Server / library

    func connect(_ server: any MediaServer, config: ServerConfig, token: String) {
        username = ""; password = ""   // a shared TV mustn't offer the next person this sign-in
        launchLoad = false; signInGood = nil   // the new link builds its own library, and has its own sign-in
        Self.clearShelf()   // before the new token: the old server's listings must never send it there
        Keychain.set(token, for: "token")
        persisted.serverConfig = config; save()
        libraryGen += 1; freshItems = []; lists = [:]; autoLists = nil   // the new link reads its own (`loadLibrary`)
        self.server = server
    }

    /// Re-create the server client from the saved config (after a settings change the clients read, e.g. quality).
    func rebuildServer() {
        guard let cfg = persisted.serverConfig, let token = Keychain.get("token") ?? (cfg.kind == .demo ? "" : nil) else { return }
        server = cfg.makeServer(token: token, deviceID: Self.deviceID, maxBitrateKbps: settings.maxBitrateKbps)
    }

    /// The saved Plex address stopped answering: a new DHCP lease, a moved Apple TV, a new public IP. Try the other
    /// addresses plex.tv listed at sign-in (`probeable`), then ask plex.tv afresh with the account token, and switch to
    /// whichever answers as this server (its /identity must match the machineIdentifier). Returns true when the address
    /// changed, so the caller can retry once. At most one search a minute, so a server that is simply off isn't hammered.
    func recoverPlexAddress() async -> Bool {
        guard let cfg = persisted.serverConfig, cfg.kind == .plex, let id = cfg.machineID,
              (lastPlexRecovery.map { Date.now.timeIntervalSince($0) > 60 } ?? true) else { return false }
        lastPlexRecovery = .now
        var url: URL?, addresses = cfg.addresses, token: String?
        if let a = cfg.addresses, a.count > 1 { url = await PlexAuth.bestAddress(await probeable(a, machineID: id), machineID: id, clientID: Self.deviceID) }
        if url == nil || url == cfg.baseURL, let account = Keychain.get("plexAccount"),
           let s = try? await PlexAuth.servers(token: account, clientID: Self.deviceID, only: id).first {
            url = s.baseURL; addresses = s.addresses.isEmpty ? addresses : s.addresses; token = s.accessToken
        }
        guard let url, url != cfg.baseURL, persisted.serverConfig?.machineID == id else { return false }   // still the same link
        if backgrounded || pip, !Platform.isTV {
            // Away: no client until the way back, whose pick probes plex.tv's fresh list; the next failure may search again.
            persisted.serverConfig?.addresses = addresses; save()
            if let token { Keychain.set(token, for: "token") }
            lastPlexRecovery = nil
            return false
        }
        persisted.serverConfig?.baseURL = url; persisted.serverConfig?.addresses = addresses; save()
        if let token { Keychain.set(token, for: "token") }
        rebuildServer()
        return true
    }

    /// A request that never reached the server (as opposed to one the server refused), or found something else at its
    /// address (a certificate or an answer that isn't its own).
    nonisolated static func isUnreachable(_ error: Error) -> Bool {
        guard let e = error as? URLError else { return false }
        return e.code != .cancelled && e.code != .notConnectedToInternet
    }

    /// The server is not there for now: unreachable, this device offline, or a 5xx (it is starting up, or a proxy before it
    /// finds nobody).
    nonisolated static func isOffline(_ error: Error) -> Bool {
        if case MediaServerError.http(500..., _) = error { true } else { error is URLError }
    }

    /// iPhone, iPad and Mac move between networks: use whichever of the Plex server's addresses answers best right now
    /// (the LAN one at home, the public one away). Launch, return to the app, the Libraries screen and a network change
    /// while open (`networkChanged`) call this; tvOS keeps the linked address. A plain-http link with nothing verified to
    /// move to drops the server (no token goes to it) until a later pick verifies an address again.
    /// Returns true when the address moved or the server was dropped or came back.
    @discardableResult
    func pickPlexAddress() async -> Bool {
        guard let cfg = persisted.serverConfig, let addresses = cfg.addresses, let id = cfg.machineID else { return false }
        let http = cfg.baseURL.scheme == "http"
        guard addresses.count > 1 || http else { return false }   // a lone https address has nothing to pick or check
        pickGen += 1
        let gen = pickGen
        let url = await PlexAuth.bestAddress(await probeable(addresses, machineID: id), machineID: id, clientID: Self.deviceID)
        // A newer pick started meanwhile (it knows the newer network), the app is away (the way back picks again before
        // anything reloads: rebuilt now, a dropped plain-http link would carry the token on whatever network that is), or
        // the link changed.
        guard gen == pickGen, !backgrounded, !pip, persisted.serverConfig?.machineID == id else { return false }
        guard let url else {
            // The guide's empty state and the player's card say why; every load bails on a nil server.
            guard http else { return false }
            let had = server != nil
            server = nil; libraryLoading = false; libraryError = "Could not connect to the server."
            return had
        }
        if url == persisted.serverConfig?.baseURL, server != nil { return false }
        let revived = server == nil
        persisted.serverConfig?.baseURL = url; save()
        rebuildServer()
        // The launch's own loads, held for this pick whatever the screen (not awaited: a Libraries fetch waits on the pick).
        if revived, launchLoad {
            launchLoad = false
            // Building's own load gave up on the dropped client: run it again (forced, with its reveal).
            if screen == .building { startBuild() } else { Task { await loadLibrary(); await checkRecentlyAdded() } }
        }
        else if revived, library.isEmpty, screen == .guide { await loadLibrary() }   // the guide never loaded: nothing else loads it
        // The Libraries screen's fetch found no client: load its list now, busy at once and not awaited (the caller's reload
        // goes on). Its own fetch's pick runs busy, so no loop; a viewer gone before it starts finds go() cleared busy.
        if revived, screen == .libraries, !authBusy, authError != nil {
            authBusy = true; let serial = authSerial
            Task { if authSerial == serial { await fetchLibraries() } }
        }
        return true
    }

    #if !os(tvOS)
    /// The device is on another network (`network`: which one, nil offline) while the app is open. Offline there's
    /// nothing to pick; in the background the return picks. A second's wait folds a burst of reports into one.
    private func pathChanged(network id: String?) {
        let last = network
        network = id ?? ""
        guard let last else { return }   // the first report is the network the app started on
        guard let id else { cancelTimer("network"); return }
        guard id != last, !backgrounded else { return }
        later("network", seconds: 1) { [self] in Task { await networkChanged() } }
    }
    #endif

    /// Pick the Plex address again, and if it moved (or the server was dropped or came back), reload what's on screen
    /// there: a movie tapped while the old address was still set retries at the new one. Network changes and the return
    /// to the app call this off TV.
    func networkChanged() async {
        guard await pickPlexAddress(), !backgrounded else { return }   // hidden meanwhile: the return reloads
        foregroundSerial += 1
        if screen == .watch { tunes += 1 }
    }

    /// The addresses worth probing. Off TV a plain-http one counts only while plex.tv says this device is on the server's
    /// network: on a café's or hotel's LAN whoever answers at that private IP could pose as the server and read the token
    /// in the clear. A TV doesn't move networks, so it keeps them all.
    private func probeable(_ addresses: [PlexAddress], machineID: String) async -> [PlexAddress] {
        guard !Platform.isTV, addresses.contains(where: { $0.url.scheme == "http" }) else { return addresses }
        let home = await PlexAuth.onServerNetwork(machineID: machineID, token: Keychain.get("plexAccount"), clientID: Self.deviceID)
        return home ? addresses : addresses.filter { $0.url.scheme != "http" }
    }

    func signOut() {
        libraryGen += 1; launchLoad = false
        Keychain.delete("token"); Keychain.delete("plexAccount")
        persisted.serverConfig = nil; persisted.selectedLibraryIDs = nil; save()
        server = nil; library = []; channels = []; librarySections = []; freshItems = []; libraryLoading = false
        username = ""; password = ""; pendingToken = nil; foundServers = []   // the plex.tv token and server tokens too
        LibraryCache.clear(); ListCache.clear(); lists = [:]; autoLists = nil; Self.clearShelf()
        Self.forgetResponses()   // fetched with the old token
        go(.welcome)
    }

    /// Forgets what the system kept of responses, whose addresses carry the server token: the artwork, and on a Mac the
    /// films sent as plain files, saved in the temporary folder with a list of addresses. A film that is playing plays on.
    nonisolated static func forgetResponses(in cache: URLCache = .shared) {
        cache.removeAllCachedResponses()
        try? FileManager.default.removeItem(at: .temporaryDirectory.appending(path: "MediaCache"))
    }

    /// Load the library: cached index first (instant launch), then refresh from the server unless the cache is under
    /// six hours old (`force` skips that gate: Settings › Rebuild, a changed library selection). A newer load, sign-out
    /// or connect supersedes this one at every await (generation counter), so a slow refresh can't write stale data.
    func loadLibrary(refresh: Bool = true, force: Bool = false, retried: Bool = false) async {
        guard let server else { libraryLoading = false; return }   // dropped (pickPlexAddress): Building must not spin
        libraryGen += 1; let gen = libraryGen
        let link = persisted.serverConfig?.link ?? ""
        if autoLists == nil, let saved = ListCache.load(link: link) { lists = saved.lists; autoLists = saved.auto }
        if library.isEmpty, let cached = await LibraryCache.load(link: link) {
            guard gen == libraryGen else { return }
            library = cached; await rebuildChannelsAsync(); applyTuneOverride(); applyPendingTune()
            guard gen == libraryGen else { return }
        }
        guard refresh else { return }
        // Lists never read (the first launch of a build that airs them, or their file purged with the Caches), or a list
        // channel with nothing in the table: load at once.
        let listMissing = autoLists == nil || persisted.customChannels.contains { $0.listID.map { lists[$0] == nil } ?? false }
        if !force, !listMissing, !library.isEmpty, let age = LibraryCache.age, age < 6 * 3600 { libraryLoading = false; return }   // init set it
        libraryLoading = true; libraryError = nil
        do {
            let sections = try await server.libraries()
            guard gen == libraryGen else { return }
            librarySections = sections.filter { $0.itemCount != 0 }   // as fetchLibraries lists them: the Libraries screen may be up
            let last = Duplicates.lastResort(sections)   // a 4K copy plays only if there's no other
            // nil is every library, which Emby and Jellyfin load in one query that names none: with a 4K library to put
            // last, ask library by library (the ones listed), so each copy says where it's from.
            let chosen = persisted.selectedLibraryIDs.map { ids in sections.filter { ids.contains($0.id) } } ?? (last.isEmpty ? nil : librarySections)
            let items = await Self.merged(try await server.libraryItems(in: chosen), lastResort: last)
            guard gen == libraryGen else { return }
            library = items; freshItems = []   // a full load has everything the open-the-app check found
            await LibraryCache.save(library, link: link)   // awaited, not detached: keeps ordering with signOut() → clear()
            guard gen == libraryGen else {
                // Signed out or switched servers while it saved: that file belongs to no current link, so it goes.
                if persisted.serverConfig?.link != link { LibraryCache.clear() }
                return
            }
            await refreshLists(server, link: link, sections: chosen, gen: gen)
            guard gen == libraryGen else { return }
            await rebuildChannelsAsync(); applyTuneOverride(); applyPendingTune()
        } catch {
            guard gen == libraryGen else { return }
            if !retried, Self.isUnreachable(error), await recoverPlexAddress() {   // the server moved: try once at its new address
                await loadLibrary(force: true, retried: true); return
            }
            let line = serverFailed(error)
            if case MediaServerError.unauthorized = error {   // the line waits for the check: the sign-in may be renewed, or over
                await signInCheck?.value
                guard gen == libraryGen else { return }
                if !Task.isCancelled, !inUse(server) { await loadLibrary(force: true, retried: true); return }
            }
            libraryError = line
            if !channels.isEmpty { toast(line) }   // the cache is on screen, so the guide's empty-state line never shows
        }
        libraryLoading = false
    }

    /// With a full load: which of the server's playlists and collections are channels by themselves (`autoLists`), and what
    /// each one on the air holds now. Only a list this server lists is read: a channel made on another server (signed out,
    /// then into this one) keeps that server's id, which here could name any list, season or folder. A list that fails keeps
    /// what it had, and so does a channel the viewer made when nothing left of its list can air; one with nothing yet gets an
    /// empty row, so it is read again at the next full load and not at every launch (`listMissing`). One that no channel airs
    /// any more is forgotten. A list the viewer made a channel of gets no second one.
    private func refreshLists(_ server: any MediaServer, link: String, sections: [LibrarySection]?, gen: Int) async {
        var read: [String: [String]] = [:], auto: [RuleChip] = []
        for kind in [ChannelBuilder.CandidateKind.playlist, .collection] {
            func ofKind(_ chip: RuleChip) -> Bool { if case .playlist = chip { kind == .playlist } else { kind == .collection } }
            let found = try? await server.lists(kind, in: sections)
            guard gen == libraryGen else { return }
            guard let found else { auto += (autoLists ?? []).filter(ofKind); continue }
            // ponytail: a list of the same kind with the same id on the new server passes for the old one; a link kept with
            // each list channel would tell them apart.
            let made = Set(persisted.customChannels.flatMap(\.rule).filter(ofKind).compactMap(\.listID))
            let picks = ChannelBuilder.biggest(found)
            let held = await withTaskGroup(of: (String, [ListMember]?).self) { group in
                for id in Set(picks.compactMap(\.id)).union(made.intersection(found.compactMap(\.id))) {
                    group.addTask { (id, try? await server.members(of: id, kind)) }   // URLSession's 6-per-host cap paces them
                }
                var held: [String: [ListMember]] = [:]
                for await (id, members) in group { held[id] = members }
                return held
            }
            let rows = await Self.listed(held, in: library)
            guard gen == libraryGen else { return }
            read.merge(rows.filter { !$0.value.isEmpty }) { $1 }
            auto += ChannelBuilder.automaticLists(kind, picks, rows: lists.merging(rows) { $1 })
        }
        // Merged, not replaced: a channel made while this read keeps its row.
        let made = Set(persisted.customChannels.compactMap(\.listID))
        autoLists = auto.filter { !made.contains($0.listID!) }
        let used = made.union(auto.compactMap(\.listID))
        lists = lists.merging(read) { $1 }.filter { used.contains($0.key) }
        for id in used where lists[id] == nil { lists[id] = [] }
        ListCache.save(lists, auto: autoLists, link: link)
    }

    /// Opening the app (launch, or back from the Home screen): ask the server for what's been added since the last full
    /// load, so Just Added, New Releases and New This Season are current, and the other channels have it from tomorrow. Best
    /// effort and silent: on any error the guide keeps what it has.
    func checkRecentlyAdded() async {
        guard let server, !library.isEmpty, !libraryLoading, !checkingRecent else { return }
        checkingRecent = true; defer { checkingRecent = false }
        let gen = libraryGen
        do {
            if librarySections.isEmpty {   // a launch from the cache never listed them: once, not on every open
                let sections = try await server.libraries()
                guard gen == libraryGen else { return }
                librarySections = sections.filter { $0.itemCount != 0 }   // as the full load keeps them
            }
            // ponytail: no selection is one Emby/Jellyfin query naming no library, so a new 4K copy and its new twin wait
            // for the next full load to be told apart (library by library would cost requests on every open).
            let chosen = persisted.selectedLibraryIDs.map { ids in librarySections.filter { ids.contains($0.id) } }
            // ponytail: the newest 50 movies and 50 episodes per library; a bigger import waits for the next full load.
            let recent = try await server.recentlyAdded(in: chosen, limit: 50)
            let seen = recent.map { "\($0.id)|\(Duplicates.key($0) ?? "")" }
            guard gen == libraryGen, !libraryLoading, seen != lastRecent else { return }
            let known = Set(library.map(\.id)), found = recent + freshItems   // the finds so far too: a big import pushes them out of the newest 50
            var fresh: [MediaItem] = []
            if found.contains(where: { !known.contains($0.id) }) {   // else nothing is new: no merge (it's the whole library)
                // The library first: a copy of a film here isn't new. Among the new, a 4K copy only if there's no other.
                fresh = await Self.merged(library + Duplicates.merge(found, lastResort: Duplicates.lastResort(librarySections)))
                    .filter { !known.contains($0.id) }
            }
            guard gen == libraryGen, !libraryLoading else { return }
            lastRecent = seen
            guard fresh.map(\.id) != freshItems.map(\.id) else { return }
            freshItems = fresh
            await rebuildChannelsAsync()
        } catch {}
    }

    /// Every server catch routes here, for one user-safe line (never HTML/JSON, and capped in length). A server that didn't
    /// answer is looked for, and a refusal has the sign-in checked (`checkSignIn`), both behind the line.
    func serverFailed(_ error: Error) -> String {
        if Self.isUnreachable(error) {   // a stream or preview that can't reach the server: look for it, then reload what's on screen
            Task { if await recoverPlexAddress() { tunes += 1; foregroundSerial += 1 } }
        }
        if case MediaServerError.unauthorized = error {
            checkSignIn()
            return "\(server?.kind.displayName ?? "The server") refused this request."
        }
        let line = error.localizedDescription.prefix { !"\n<{".contains($0) }
        return String(line.prefix(120)).trimmingCharacters(in: CharacterSet(charactersIn: " :"))
    }

    /// The server refused a request: is it the sign-in, or only that request (`SignInCheck`)? The server is asked for its
    /// libraries, and plex.tv for the sign-in to a Plex server that refuses those too. One check at a time, and none within
    /// a minute of one that found the sign-in good.
    private func checkSignIn() {
        guard signInCheck == nil, signInGood.map({ Date.now.timeIntervalSince($0) > 60 }) ?? true,
              let server, let cfg = persisted.serverConfig else { return }
        signInCheck = Task { [self] in
            defer { signInCheck = nil }
            let answer = await SignInCheck.ask(server)
            var verdict = SignInCheck.verdict(cfg.kind, answer)
            if verdict == .askPlexTV { verdict = SignInCheck.verdict(cfg.kind, answer, plexTV: await askPlexTV(cfg, refused: server)) }
            // Another link by now, or away: a refusal there, or after the way back, asks for itself.
            guard inUse(server), !backgrounded, !pip else { return }
            switch verdict {
            case .fine: signInGood = .now
            case .renew(let token):
                signInGood = .now
                Keychain.set(token, for: "token"); rebuildServer()
                tunes += 1; foregroundSerial += 1   // what's on screen loads again
                if libraryError != nil, !libraryLoading { Task { await loadLibrary(force: true) } }   // still loading: it waits for this, then runs again itself
            case .signOut:
                let msg = "\(cfg.kind.displayName) signed this device out. Sign in again."
                toast(msg); signOut()
                libraryError = msg   // Settings › Rebuild says how its load ended
            case .unclear, .askPlexTV:
                // Refused, yet plex.tv says nothing against the sign-in: another Plex server may have this one's old address.
                if answer == .refused, await recoverPlexAddress() { tunes += 1; foregroundSerial += 1 }
            }
        }
    }

    /// plex.tv's word on the sign-in that `client`, a Plex server, refused. A new token is tried at once, at the address in use.
    private func askPlexTV(_ cfg: ServerConfig, refused client: any MediaServer) async -> SignInCheck.PlexTV {
        guard let id = cfg.machineID, let account = Keychain.get("plexAccount") else { return .unclear }
        do {
            guard let token = try await PlexAuth.currentToken(machineID: id, token: account, clientID: Self.deviceID) else { return .gone }
            if token == (client as? PlexClient)?.token { return .same }
            // Another server may have this one's old address by now, or the address was dropped meanwhile: no token goes there.
            let there = await PlexAuth.bestAddress([PlexAddress(url: cfg.baseURL, local: false)], machineID: id, clientID: Self.deviceID)
            guard there != nil, inUse(client) else { return .unclear }
            return .new(token, await SignInCheck.ask(cfg.makeServer(token: token, deviceID: Self.deviceID)))
        } catch MediaServerError.unauthorized { return .refused } catch { return .unclear }
    }

    /// `client` is still the one the app uses: nobody signed out, and it was not dropped or rebuilt (another server,
    /// address or token).
    private func inUse(_ client: any MediaServer) -> Bool { (server as AnyObject?) === (client as AnyObject) }

    func save() { persisted.save() }
}

extension Persisted {
    static func load() -> Persisted {
        // Release builds read only the app's own domain, never a launch argument (`open … --args -persisted …` on the Mac
        // would repoint the link at any server); debug builds keep it for the UI tests' `-persisted` seeding.
        #if DEBUG
        let data = UserDefaults.standard.data(forKey: "persisted")
        #else
        let data = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?["persisted"] as? Data
        #endif
        guard let data else { return Persisted() }
        do {
            var p = try JSONDecoder().decode(Persisted.self, from: data)
            // An older build's state: its edits lose the Shuffles it saved by default, and it is saved at this version at once.
            if OrderMigration.migrate(version: p.version, edits: &p.channelEdits, order: \.order) { p.version = OrderMigration.version; p.save() }
            return p
        }
        catch { print("Persisted.load:", error); return Persisted() }   // genuine corruption, not a missing key
    }
    func save() {
        var out = self   // the list channels under their own key
        out.listChannels = customChannels.filter { $0.listID != nil }; out.customChannels.removeAll { $0.listID != nil }
        UserDefaults.standard.set(try? JSONEncoder().encode(out), forKey: "persisted")
    }
}

/// JSON cache of the library index so the guide is up before the server answers. Lives in Caches: tvOS keeps only
/// 500 KB of UserDefaults persistent and everything else must be purgeable (tvOS App Programming Guide). The async
/// (nonisolated) functions encode/decode several MB off the main actor.
enum LibraryCache {
    private static var url: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("library.json")
    }
    /// The items and the link they came from (`ServerConfig.link`): a save that lands after a sign-out or a switch to
    /// another server is never read back under the new one.
    private struct File: Codable { let link: String; let items: [MediaItem] }
    static func load(link: String) async -> [MediaItem]? {
        guard let f = try? JSONDecoder().decode(File.self, from: Data(contentsOf: url)), f.link == link else { return nil }
        return f.items   // nil above: no cache yet, an older schema, or another link's; the refresh replaces it
    }
    static func save(_ items: [MediaItem], link: String) async {
        do {
            try JSONEncoder().encode(File(link: link, items: items)).write(to: url, options: .atomic)
            UserDefaults.standard.set(Date.now, forKey: "libraryCachedAt")
        } catch { print("LibraryCache.save:", error) }
    }
    static func clear() { try? FileManager.default.removeItem(at: url); UserDefaults.standard.removeObject(forKey: "libraryCachedAt") }
    /// Seconds since the cache was written (tracked in UserDefaults, not a file timestamp, which would be a required-reason API).
    static var age: TimeInterval? { (UserDefaults.standard.object(forKey: "libraryCachedAt") as? Date).map { Date.now.timeIntervalSince($0) } }
}

/// What each playlist or collection channel airs (`AppModel.lists`) and which are automatic (`autoLists`; a file from an
/// earlier build has none), in a small file of its own beside the library cache: in the library's, every save would re-encode the whole library and restart its six-hour clock.
enum ListCache {
    private static var url: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("lists.json")
    }
    private struct File: Codable { let link: String; let lists: [String: [String]]; let auto: [RuleChip]? }
    static func load(link: String) -> (lists: [String: [String]], auto: [RuleChip]?)? {
        guard let f = try? JSONDecoder().decode(File.self, from: Data(contentsOf: url)), f.link == link else { return nil }
        return (f.lists, f.auto)
    }
    static func save(_ lists: [String: [String]], auto: [RuleChip]?, link: String) {
        do { try JSONEncoder().encode(File(link: link, lists: lists, auto: auto)).write(to: url, options: .atomic) } catch { print("ListCache.save:", error) }
    }
    static func clear() { try? FileManager.default.removeItem(at: url) }
}
