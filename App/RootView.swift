import SwiftUI
import RerunGuideCore

/// The 1920×1080 stage. The remote-capture view sits underneath everything and owns the Siri Remote (or the keyboard)
/// unless a screen is editing text. Screens and overlays are pure renderings of `AppModel`; they never hold focus themselves.
struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase

    var body: some View {
        window
            .environment(\.theme, model.theme)
            .onChange(of: phase) { _, p in
                if p == .background { model.enteredBackground() } else if p == .active { model.returnedToForeground() }
            }
            .onChange(of: model.screen == .watch, initial: true) { _, on in AppAudio.program(on) }   // a program takes the sound
    }

    /// tvOS draws the stage 1:1 on its 1920×1080 screen. Elsewhere it is scaled into the window (see `fit`), with the
    /// touch buttons and text-entry alert in window space.
    @ViewBuilder private var window: some View {
        #if os(tvOS)
        stage(width: 1920).ignoresSafeArea()
        #else
        GeometryReader { g in   // inside the safe area, so `safeAreaInsets` reports the margins around it
            // Portrait: App/Portrait draws the screen; the stage stays underneath only for the player, in Now playing's
            // picture box, so turning the device keeps the same player (and its stream) going.
            let p = Self.portrait(g.size) && model.portraitReady
            let f = p ? (width: CGFloat(1920), scale: g.size.width / 1920, center: CGPoint(x: g.size.width / 2, y: PortraitWatch.videoTop + g.size.width * 9 / 32))
                      : Self.fit(g.size, g.safeAreaInsets)
            ZStack(alignment: .topLeading) {
                stage(width: f.width, portrait: p, window: p ? WindowRectKey.player : Self.windowRect(f.scale, f.center, g.size, g.safeAreaInsets),
                      phonePoint: !p && UIDevice.current.userInterfaceIdiom == .phone ? 1 / f.scale : 0).scaleEffect(f.scale, anchor: .topLeading)
                    .frame(width: f.width * f.scale, height: 1080 * f.scale, alignment: .topLeading)
                    .position(f.center)
                if p { PortraitRoot() }
                // On the stage, 200 points above the middle: clear of the banner and of a lifted subtitle (PlayerView
                // lifts those above the banner while paused or under it). Held upright they are in Now playing's
                // picture box (PortraitWatch).
                if !p { PictureControls().position(x: f.center.x, y: f.center.y - 200 * f.scale) }
            }
            .onChange(of: p, initial: true) { _, v in model.portrait = v }
        }
        .ignoresSafeArea(.keyboard)
        #if os(iOS)
        .onChange(of: model.portraitReady, initial: true) { _, ready in OrientationLock.update(portraitReady: ready) }
        #endif
        .overlay(alignment: .leading) { MenuHint().ignoresSafeArea() }
        // Centered in an iPhone's 62-pt landscape margin, below the rounded corner and above the Dynamic Island. The Mac
        // keeps its top safe area, the title bar: its traffic lights sit there and its clicks drag the window.
        .overlay(alignment: .topLeading) {
            TouchChrome().padding(.top, 16).padding(.leading, 9)
                #if !targetEnvironment(macCatalyst)
                .ignoresSafeArea()
                #endif
        }
        .background(background.ignoresSafeArea())   // the margins around the stage
        .modifier(TextEntry())
        .background(InputWatcher { model.noteInput() })
        .statusBarHidden(!model.portrait)
        .persistentSystemOverlays(model.portrait ? .automatic : .hidden)
        #endif
    }

    /// Taller than wide: the portrait layouts. Not on the Mac, whose windows keep the stage however they're shaped.
    static func portrait(_ size: CGSize) -> Bool {
        #if targetEnvironment(macCatalyst)
        false
        #else
        size.height > size.width
        #endif
    }

    /// Where the stage goes in a safe area of `size` with `inset` margins around it (center in safe-area coordinates).
    /// Wider than 16:9 (iPhone, a wide Mac window): the full height, margins included, and as wide as the safe area.
    /// Up to 56 of the guide's 80-point side margins may sit in the side margins (only background there), so its
    /// content runs close to them but never under the Dynamic Island. Narrower (iPad): 1920 wide, letterboxed inside the
    /// safe area.
    static func fit(_ size: CGSize, _ inset: EdgeInsets) -> (width: CGFloat, scale: CGFloat, center: CGPoint) {
        let fullH = size.height + inset.top + inset.bottom
        guard fullH > 0, size.width / fullH > 16.0 / 9 else {
            return (1920, max(0.01, min(size.width / 1920, size.height / 1080)), CGPoint(x: size.width / 2, y: size.height / 2))
        }
        let s = fullH / 1080, spill = min(56, min(inset.leading, inset.trailing) / s)
        return (size.width / s + 2 * spill, s, CGPoint(x: size.width / 2, y: fullH / 2 - inset.top))
    }

    /// The whole window, margins and all, around a stage of that scale and center: in stage points, with the player's
    /// 1920×1080 at (0, 0).
    static func windowRect(_ scale: CGFloat, _ center: CGPoint, _ size: CGSize, _ inset: EdgeInsets) -> CGRect {
        CGRect(x: 960 - (center.x + inset.leading) / scale, y: 540 - (center.y + inset.top) / scale,
               width: (size.width + inset.leading + inset.trailing) / scale, height: (size.height + inset.top + inset.bottom) / scale)
    }

    /// The player's surround is black, like the picture's own bars; everything else sits on the theme background.
    private var background: Color { model.screen == .watch ? .black : model.theme.bg }

    /// `width` is 1920 except off tvOS on a wide window. The guide, overlays and toast spread across it; every other
    /// screen keeps its 1920-wide layout, centered.
    /// `portrait`: only the player is drawn (the remote capture, with its window-wide drags, and the overlays are App/Portrait's).
    private func stage(width: CGFloat, portrait: Bool = false, window: CGRect = WindowRectKey.player, phonePoint: CGFloat = 0) -> some View {
        ZStack {
            if !portrait {
                RemoteCaptureView(isActive: model.editingField == nil, passBack: Platform.isTV && model.backExitsApp,
                                  focusDescription: model.accessibilityDescription,
                                  onCommand: { model.press($0) }, selectHold: { model.selectHold },
                                  onDigit: { model.pressDigit($0) }, onPage: { model.page($0, key: $1) },
                                  onScroll: { model.scroll($0) },
                                  // Not over a phone's open track list: it shows five rows, and follows the finger to the others.
                                  playerSwipes: model.screen == .watch && model.overlay == nil && (phonePoint == 0 || model.trackMenu == nil),
                                  onEdgeSwipe: { model.edgeSwipe() })
            }
            background
            screen(portrait).frame(width: model.screen == .guide ? width : 1920, height: 1080)
            if !portrait {
                // Under every overlay, to the window's edges: the player's picture is out there too. A tap on it is Back.
                if model.overlay != nil { model.theme.scrim.backgroundTap { model.press(.back) }.at(window.offsetBy(dx: (width - 1920) / 2, dy: 0)) }
                overlay
                ToastView()
                ChannelEntryView()
            }
        }
        .frame(width: width, height: 1080)
        .environment(\.stageWidth, width).environment(\.windowRect, window).environment(\.phonePoint, phonePoint)
        // A fixed artboard: every frame on it is sized for this type, so larger text ran into its neighbours. The text
        // size setting is App/Portrait's (Android pins the stage's font scale the same way).
        .dynamicTypeSize(.large)
    }

    /// The same structure in both layouts, so WatchScreen keeps its identity (and its player) when the device turns.
    @ViewBuilder private func screen(_ portrait: Bool) -> some View {
        switch model.screen {
        case .welcome: WelcomeScreen()
        case .address: AddressScreen()
        case .link: LinkScreen()
        case .login: LoginScreen()
        case .libraries: LibrariesScreen()
        case .building: BuildingScreen()
        case .profiles: ProfilesScreen()
        case .guide: if !portrait { GuideScreen() }
        case .watch: WatchScreen()
        case .channels: if !portrait { ChannelsScreen() }
        case .settings: if !portrait { SettingsScreen() }
        case .search: SearchScreen()
        }
    }

    @ViewBuilder private var overlay: some View {
        switch model.overlay {
        case .options: OptionsOverlay()
        case .info(let key): InfoOverlay(key: key)
        case .newChannel: NewChannelOverlay()
        case .makeChannel: MakeChannelOverlay()
        case nil: EmptyView()
        }
    }
}

private struct ThemeKey: EnvironmentKey { static let defaultValue = Theme.late }
private struct StageWidthKey: EnvironmentKey { static let defaultValue: CGFloat = 1920 }
private struct WindowRectKey: EnvironmentKey {
    static let player = CGRect(x: 0, y: 0, width: 1920, height: 1080), defaultValue = player
}
private struct PhonePointKey: EnvironmentKey { static let defaultValue: CGFloat = 0 }
extension EnvironmentValues {
    /// The current profile's theme, so views can write `@Environment(\.theme) var t`.
    var theme: Theme { get { self[ThemeKey.self] } set { self[ThemeKey.self] = newValue } }
    /// The stage's width: 1920, or wider off tvOS when the window is (RootView). The guide and overlays fill it.
    var stageWidth: CGFloat { get { self[StageWidthKey.self] } set { self[StageWidthKey.self] = newValue } }
    /// The window in the player's points, whose 1920×1080 are at (0, 0): just those on tvOS and held upright, more
    /// elsewhere (`RootView.windowRect`). The picture and what covers it fill it; text and buttons stay on the stage.
    var windowRect: CGRect { get { self[WindowRectKey.self] } set { self[WindowRectKey.self] = newValue } }
    /// A point of the screen in stage points on a phone held sideways, whose stage is drawn at about a third of its size:
    /// the player's buttons are sized for a finger with it (`max(design, 44 * phonePoint)`). 0 everywhere else.
    var phonePoint: CGFloat { get { self[PhonePointKey.self] } set { self[PhonePointKey.self] = newValue } }
}
