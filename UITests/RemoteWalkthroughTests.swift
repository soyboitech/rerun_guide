import XCTest

/// Drives the app with the Siri Remote (XCUIRemote) and saves a screenshot after each step.
/// Set SHOT_DIR in the test environment to a writable host directory; the simulator shares the host filesystem. From the
/// command line, on a booted simulator: `TEST_RUNNER_SHOT_DIR=/tmp/shots xcodebuild test -project RerunGuide.xcodeproj
/// -scheme RerunGuide -destination 'platform=tvOS Simulator,name=Apple TV 4K (3rd generation)' -only-testing:RerunGuideUITests`.
/// Pre-seed the app's "persisted" defaults (demo server) before running so it opens on the guide.
@MainActor
final class RemoteWalkthroughTests: XCTestCase {
    let app = XCUIApplication()
    let remote = XCUIRemote.shared
    var dir: String { ProcessInfo.processInfo.environment["SHOT_DIR"] ?? NSTemporaryDirectory() }

    func shot(_ name: String) {
        let png = XCUIScreen.main.screenshot().pngRepresentation
        try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
    }
    /// The app's single accessibility element (RemoteCaptureUIView) describes what's focused; this returns it when it mentions any needle.
    func focusDescription(_ needles: [String] = ["Subtitles", "Audio", "Program info"]) -> String {
        app.descendants(matching: .other).allElementsBoundByIndex.map(\.label).first { l in needles.contains { l.contains($0) } } ?? ""
    }
    func press(_ b: XCUIRemote.Button, _ n: Int = 1, wait: TimeInterval = 0.8) {
        for _ in 0..<n { remote.press(b); Thread.sleep(forTimeInterval: wait) }
    }
    /// Options over a held guide, where Menu closes it again (over the drifting guide Menu leaves the app): take the remote
    /// and press Left until Options is up (a later program may still be focused from a previous step, and a row of short
    /// programs takes more presses).
    func openOptions() {
        press(.down)
        var hops = 0
        while !focusDescription(["Options"]).hasPrefix("Options"), hops < 12 { press(.left); hops += 1 }
        Thread.sleep(forTimeInterval: 1)
    }

    func testWalkthrough() {
        app.launch()
        Thread.sleep(forTimeInterval: 6)
        shot("01-guide-drifting")
        press(.down); shot("02-guide-focused")            // take the remote
        press(.right, 2); shot("03-guide-right")           // later program on the same channel
        press(.select); Thread.sleep(forTimeInterval: 1); shot("04-info-or-watch")
        press(.menu); Thread.sleep(forTimeInterval: 1)     // close info, or leave the player if the program was live (no banner from the guide)
        openOptions(); shot("05-options")                  // rows: profile, Guide, Movies, TV Shows, Favorites, Search, Go to channel, Channels, Settings, Theme
        press(.menu); Thread.sleep(forTimeInterval: 1)     // close Options; the guide is still under remote control
        press(.down); press(.select); Thread.sleep(forTimeInterval: 4); shot("08-watch")   // tune to what's on: no banner from the guide
        press(.select); Thread.sleep(forTimeInterval: 0.8); shot("09-watch-banner-actions")
        press(.up); Thread.sleep(forTimeInterval: 3); shot("10-watch-channel-up")
        press(.playPause); Thread.sleep(forTimeInterval: 1); shot("11-watch-paused")
        press(.menu, 2); Thread.sleep(forTimeInterval: 1.5); shot("12-back-to-guide")   // Back hides the banner, a second leaves the player
        openOptions(); press(.down, 7); press(.select); Thread.sleep(forTimeInterval: 1); shot("13-settings")
        press(.menu); Thread.sleep(forTimeInterval: 1)
        openOptions(); press(.down, 6); press(.select); Thread.sleep(forTimeInterval: 1); shot("14-channels")
        press(.right); shot("15-channels-detail")
        press(.left); press(.up); press(.select); Thread.sleep(forTimeInterval: 1); shot("16-new-channel")
        press(.select); Thread.sleep(forTimeInterval: 1); shot("17-new-channel-pick")
        press(.menu, 2); Thread.sleep(forTimeInterval: 1)   // the demo has directors to pick: editor fields → list → guide
        openOptions(); press(.up); press(.select); Thread.sleep(forTimeInterval: 1); shot("18-profiles")
        press(.menu); Thread.sleep(forTimeInterval: 1); shot("19-guide-end")
        XCTAssertEqual(app.state, .runningForeground, "a Menu press left the app")
        let shots = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasSuffix(".png") }
        XCTAssertFalse(shots.isEmpty, "no screenshots written to \(dir)")
    }

    /// HIG: Back/Menu at the app's top level returns to the Home screen. On the guide that level is Options: the first
    /// Menu on the drifting guide opens it, the second leaves.
    func testMenuExitsFromGuide() {
        app.launch()
        Thread.sleep(forTimeInterval: 5)
        press(.menu)
        shot("20-after-menu-on-drifting-guide")
        XCTAssertTrue(focusDescription(["Options"]).hasPrefix("Options"), "Menu on the drifting guide should open Options")
        press(.menu)
        XCTAssertTrue(leftForeground(), "Menu on Options over the drifting guide should leave the app")
    }

    /// Options › Movies / TV Shows switch the channel lineup; the channel editor's "When you tune in" field cycles per channel.
    func testGuidesAndEditorField() {
        app.launch()
        Thread.sleep(forTimeInterval: 6)
        openOptions(); press(.down); press(.select); Thread.sleep(forTimeInterval: 2); shot("30-movies-guide")      // Guide(1) → Movies(2)
        openOptions(); press(.down, 2); press(.select); Thread.sleep(forTimeInterval: 2); shot("31-tv-guide")       // → TV Shows(3)
        openOptions(); press(.down, 6); press(.select); Thread.sleep(forTimeInterval: 1)                           // → Channels(7)
        press(.down); press(.right); press(.down, 4); shot("32-editor-tune-default")                                // first channel, field 5 = When you tune in
        press(.select); shot("33-editor-tune-live"); press(.select); shot("34-editor-tune-start")
        press(.select)                                                                                             // back to Default
        press(.menu, 2); Thread.sleep(forTimeInterval: 1)
        openOptions(); press(.select); Thread.sleep(forTimeInterval: 1); shot("35-all-guide")                      // Guide(1) → all channels
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// Program info's third pill stars the channel; Options › Favorites shows only the starred ones; un-starring the last
    /// one leaves the empty guide, where one Back opens Options, and Options › Guide brings every channel back (the seeded
    /// defaults are shared).
    func testFavoritesGuide() {
        app.launch(); Thread.sleep(forTimeInterval: 6)
        func info() { press(.down); press(.right, 2); press(.select); Thread.sleep(forTimeInterval: 1); press(.right, 2) }   // a later program's info, third pill
        info()
        XCTAssertTrue(focusDescription(["favorites"]).hasSuffix("Add to favorites"))   // the sheet reads the program, then the pill
        press(.select); XCTAssertTrue(focusDescription(["favorites"]).hasSuffix("Remove from favorites"))
        press(.menu); Thread.sleep(forTimeInterval: 1)
        openOptions(); press(.down, 3); press(.select); Thread.sleep(forTimeInterval: 2); shot("36-favorites-guide")   // Guide(1) → Favorites(4)
        press(.down); XCTAssertTrue(focusDescription(["Channel"]).contains(", favorite"))
        press(.menu); Thread.sleep(forTimeInterval: 1)
        info(); press(.select); press(.menu); Thread.sleep(forTimeInterval: 1); shot("37-favorites-empty")
        XCTAssertTrue(focusDescription(["No favorites yet"]).hasPrefix("No favorites yet"))
        press(.menu); Thread.sleep(forTimeInterval: 1)                                                                  // the way out: Back opens Options
        XCTAssertTrue(focusDescription(["Options"]).hasPrefix("Options"), "Back on the empty Favorites guide should open Options")
        press(.select); Thread.sleep(forTimeInterval: 1)                                                                // Guide(1) → all channels
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// Banner actions include Audio / Subtitles pickers; Settings has the audio-language, subtitles and subtitle-language rows.
    func testTrackPickerAndSettings() {
        app.launch()
        Thread.sleep(forTimeInterval: 6)
        press(.down); press(.select); Thread.sleep(forTimeInterval: 5)            // tune to what's on
        press(.select); Thread.sleep(forTimeInterval: 1); shot("40-banner-actions")
        // Walk the action row until the focused action is the subtitle picker (the app's single accessibility element
        // describes what's focused), then cycle it once: the stream reloads with the first subtitle track.
        var hops = 0
        while !focusDescription().contains("Subtitles"), hops < 5 { press(.right); hops += 1 }
        shot("41-banner-subtitles-focused")
        press(.select); Thread.sleep(forTimeInterval: 5); shot("42-subtitles-cycled")
        Thread.sleep(forTimeInterval: 3)                                          // banner auto-hides 6 s after the last press
        press(.menu); Thread.sleep(forTimeInterval: 1.5)                           // one Menu: watch → guide
        openOptions(); press(.down, 7); press(.select); Thread.sleep(forTimeInterval: 1)
        press(.down, 12)                                                           // theme, crt, auto, idle, attract, saver, tune, breaks, spots, idents, autoOff, quality, match
        XCTAssertTrue(focusDescription(["Match frame rate"]).hasPrefix("Match frame rate and HDR, Off"))
        press(.select); XCTAssertTrue(focusDescription(["Match frame rate"]).hasPrefix("Match frame rate and HDR, On"))
        press(.select)                                                             // back to Off
        press(.down); shot("43-settings-audio-language")
        press(.select); shot("44-settings-audio-english")
        press(.down); press(.select, 2); shot("45-settings-subtitles-on")                // Forced only, Foreign language, On
        press(.down); shot("46-settings-subtitle-language")
        press(.up); press(.select); press(.select)                                 // back to Forced only
        press(.up); press(.select, 9)                                              // audio back to Default (10-state cycle)
        press(.down, 30, wait: 0.25); Thread.sleep(forTimeInterval: 1); shot("47-settings-about")   // the last row; its text fits ten lines
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// Station ident on tune, the "Tonight on" strip in the banner, and attract mode after idle (the launch argument
    /// shortens the delay to 1 minute for this run).
    func testSignatureMoments() {
        app.launchArguments += ["-attractMinutesOverride", "1"]
        app.launch()
        Thread.sleep(forTimeInterval: 6)
        press(.down); press(.select, wait: 0.05); Thread.sleep(forTimeInterval: 0.45); shot("60-ident-on-tune")   // ident card is up for 1.5 s
        Thread.sleep(forTimeInterval: 1.5); press(.up); press(.down)                                    // no banner from the guide: away and back brings it
        Thread.sleep(forTimeInterval: 2.5); shot("61-banner-tonight-strip")                              // banner with the Tonight strip (none in a break)
        Thread.sleep(forTimeInterval: 4); press(.menu); Thread.sleep(forTimeInterval: 1.5)              // banner timed out: one Back → guide, drifting
        Thread.sleep(forTimeInterval: 65); shot("62-attract-mode")                                       // 1 minute idle → attract
        press(.down); Thread.sleep(forTimeInterval: 1.2); shot("63-attract-woken")                       // first press only wakes
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// Midnight Movie: guide, watch banner and Options in the second theme; Select on the Theme row flips back to Late Show.
    func testMidnightMovie() {
        app.launchArguments += ["-themeOverride", "midnight"]
        app.launch()
        Thread.sleep(forTimeInterval: 6)
        shot("60-mm-guide-drifting")
        press(.down); shot("61-mm-guide-focused")
        press(.select); Thread.sleep(forTimeInterval: 5); shot("62-mm-watch")
        press(.select); Thread.sleep(forTimeInterval: 1); shot("63-mm-banner-actions")
        Thread.sleep(forTimeInterval: 5)                                           // banner auto-hides 6 s after the last press
        press(.menu); Thread.sleep(forTimeInterval: 1.5)                           // one Menu: watch → guide (a second would open Options)
        openOptions(); shot("64-mm-options")
        press(.down, 8); shot("65-mm-options-theme")                               // Guide(1) → Theme(9)
        press(.left); Thread.sleep(forTimeInterval: 1); shot("66-late-show-again")   // Left picks Late Show, the menu stays open
        press(.select); Thread.sleep(forTimeInterval: 1); shot("67-theme-confirmed")  // Select confirms: menu closes, theme unchanged
        XCTAssertEqual(app.state, .runningForeground)
        // Options opened over a held guide still closes on Back after a theme change resets the guide under it.
        openOptions(); press(.down, 8); press(.right); Thread.sleep(forTimeInterval: 1)   // Theme → Midnight Movie
        press(.menu); Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(app.state, .runningForeground, "Back should close Options opened over a held guide, even after a theme change")
        XCTAssertFalse(focusDescription(["Options"]).hasPrefix("Options"), "Back should have closed Options")
        openOptions(); press(.down, 8); press(.left); press(.select); Thread.sleep(forTimeInterval: 1)   // Late Show again, for the tests after
        XCTAssertEqual(app.state, .runningForeground)
    }


    /// Left / Right while watching skip 10 s per press: three quick Lefts are a 30 s rewind (the banner says
    /// "30 s behind live"), three Rights catch back up to live.
    func testSkip() {
        app.launch()
        Thread.sleep(forTimeInterval: 6)
        press(.down); press(.select); Thread.sleep(forTimeInterval: 6)            // tune to what's on, let it settle
        press(.left, 3, wait: 0.05); Thread.sleep(forTimeInterval: 4); shot("70-skip-back")
        press(.right, 3, wait: 0.05); Thread.sleep(forTimeInterval: 4); shot("71-skip-forward")
        Thread.sleep(forTimeInterval: 3); press(.menu); Thread.sleep(forTimeInterval: 1.5)   // banner gone → one Menu: watch → guide
        XCTAssertEqual(app.state, .runningForeground)
    }


    /// Settings › About: the credit and privacy note render in the left pane when the row is focused.
    func testAbout() {
        app.launch()
        Thread.sleep(forTimeInterval: 6)
        openOptions(); press(.down, 7); press(.select); Thread.sleep(forTimeInterval: 1)   // Guide(1) → Settings(8)
        press(.down, 20); shot("80-settings-about")                                        // theme … signout, then About
        XCTAssertTrue(focusDescription(["About Rerun Guide"]).contains("Soyboi"))
        XCTAssertEqual(app.state, .runningForeground)
    }


    /// The bouncing-logo screensaver: pick it in Settings, let the guide idle past the (overridden) one-minute attract
    /// delay, and the logo is on screen and moving; the first press only wakes the screen. Puts the setting back after.
    func testBounceSaver() {
        app.launchArguments += ["-attractMinutesOverride", "1"]
        app.launch(); Thread.sleep(forTimeInterval: 6)
        func toggleSaver() { openOptions(); press(.down, 7); press(.select); Thread.sleep(forTimeInterval: 1); press(.down, 5); press(.select); press(.menu); Thread.sleep(forTimeInterval: 1) }
        toggleSaver()                                                                       // theme, crt, auto, idle, attract → Screensaver: wall → logo
        Thread.sleep(forTimeInterval: 75); shot("90-bounce-saver")
        Thread.sleep(forTimeInterval: 8); shot("91-bounce-saver-later")
        press(.down); Thread.sleep(forTimeInterval: 1); shot("92-bounce-woken")
        toggleSaver()                                                                       // logo → soyboi
        Thread.sleep(forTimeInterval: 75); shot("93-soyboi-saver")
        Thread.sleep(forTimeInterval: 8); shot("94-soyboi-saver-later")
        press(.down); Thread.sleep(forTimeInterval: 1)
        toggleSaver()                                                                       // soyboi → wall, as it was
        XCTAssertEqual(app.state, .runningForeground)
    }


    /// Channel 99 is scrambled: the picture is the scramble effect, the banner still works, and the guide's preview
    /// window scrambles too when the row is focused.
    func testChannel99() {
        app.launchArguments += ["-tuneOverride", "99"]
        app.launch(); Thread.sleep(forTimeInterval: 10); shot("95-channel-99")
        Thread.sleep(forTimeInterval: 3); shot("96-channel-99-later")
        press(.select); Thread.sleep(forTimeInterval: 1); shot("97-channel-99-actions")
        Thread.sleep(forTimeInterval: 7); press(.menu); Thread.sleep(forTimeInterval: 2)   // banner gone → one Menu: watch → guide
        press(.down); Thread.sleep(forTimeInterval: 2); shot("98-guide-99")                 // the guide parks on 99; Down takes the remote
        XCTAssertEqual(app.state, .runningForeground)
    }


    /// The bundled Soyboi spot: forced onto the first load, it plays labeled as an ad with its Skip chip, then hands back
    /// to the program by itself when it ends.
    func testHouseSpot() {
        app.launchArguments += ["-tuneOverride", "2", "-spotOverride", "YES"]
        app.launch(); Thread.sleep(forTimeInterval: 12); shot("85-house-spot")
        XCTAssertTrue(focusDescription(["Ad, Message"]).hasPrefix("Ad, Message from Soyboi"), "the spot should be described as an ad")
        // Left brings the banner up for 6 s. The spot is a plain file, where AVPlayer crashes if its text style rules go to nil.
        press(.left); Thread.sleep(forTimeInterval: 8)
        XCTAssertTrue(focusDescription(["Ad, Message"]).hasPrefix("Ad, Message from Soyboi"), "the app should outlive the banner over the spot")
        Thread.sleep(forTimeInterval: 22); shot("86-after-spot")
        XCTAssertTrue(focusDescription(["Ad, Message"]).isEmpty, "the spot should have ended by itself")
        // Menu back out to the Home screen (banner hidden, watch → the drifting guide, guide → Options, Options → Home), so
        // both the program's and the guide preview's streams are stopped on the server before the runner kills the app.
        for _ in 0..<6 where app.state == .runningForeground { press(.menu); Thread.sleep(forTimeInterval: 2) }
        XCTAssertNotEqual(app.state, .runningForeground)
    }


    /// The banner's last chip cycles the sleep timer: Off, End of program, 30, 60 and 90 minutes, and back to Off. Channel
    /// 99: no break, no spot.
    func testSleepChipCycles() {
        app.launchArguments += ["-tuneOverride", "99"]
        app.launch(); Thread.sleep(forTimeInterval: 8)
        press(.select); Thread.sleep(forTimeInterval: 1)                         // the banner's buttons
        var hops = 0
        while !focusDescription(["Sleep ·"]).contains("Sleep · Off"), hops < 8 { press(.right); hops += 1 }
        shot("140-sleep-chip")
        XCTAssertTrue(focusDescription(["Sleep ·"]).contains("Sleep · Off"), "the banner should end with the Sleep chip")
        for want in ["End of program", "30 min", "60 min", "90 min", "Off"] {
            press(.select)
            XCTAssertTrue(focusDescription(["Sleep ·"]).contains("Sleep · \(want)"), "expected Sleep · \(want)")
        }
        for _ in 0..<6 where app.state == .runningForeground { press(.menu); Thread.sleep(forTimeInterval: 2) }
    }

    /// `-sleepOverride 1`: a minute after tuning in, the program pauses with the good-night toast; Play/Pause resumes.
    func testSleepTimerPauses() {
        app.launchArguments += ["-tuneOverride", "99", "-sleepOverride", "1"]
        app.launch()
        let until = Date.now.addingTimeInterval(90)
        while !focusDescription(["Channel"]).contains("Paused"), Date.now < until { Thread.sleep(forTimeInterval: 0.5) }
        shot("141-sleep-fired")
        XCTAssertTrue(focusDescription(["Channel"]).contains("Paused"), "the sleep timer should have paused the program")
        press(.playPause); Thread.sleep(forTimeInterval: 2)
        XCTAssertFalse(focusDescription(["Channel"]).contains("Paused"), "Play/Pause should resume")
        for _ in 0..<6 where app.state == .runningForeground { press(.menu); Thread.sleep(forTimeInterval: 2) }
        XCTAssertNotEqual(app.state, .runningForeground)
    }

    /// `-interruptOverride 12`: a stand-in for a call. 12 s after the player appears it is stopped as the system stops it
    /// for one, and for 12 s more it cannot play. The program is held for as long, as by Play/Pause, and plays on by
    /// itself: no press in between. The hold ends when the picture really plays again, so the demo's sample has to load
    /// (the network): without it the last check fails though the app did nothing wrong.
    func testCallHoldsTheProgram() {
        app.launchArguments += ["-tuneOverride", "2", "-interruptOverride", "12"]
        app.launch()
        let start = Date.now
        // A break holds nothing (its spot neither): Play/Pause is its program again, before the call comes.
        while Date.now < start.addingTimeInterval(10) {
            if !focusDescription(["Play Pause watches", "Ad, Message"]).isEmpty { press(.playPause); break }
            Thread.sleep(forTimeInterval: 0.5)
        }
        while !focusDescription(["Channel"]).contains("Paused"), Date.now < start.addingTimeInterval(40) { Thread.sleep(forTimeInterval: 0.5) }
        shot("151-call-held")
        XCTAssertTrue(focusDescription(["Channel"]).contains("Paused"), "the call should have held the program")
        Thread.sleep(forTimeInterval: 5)
        XCTAssertTrue(focusDescription(["Channel"]).contains("Paused"), "the program should stay held while the call has the sound")
        while focusDescription(["Channel"]).contains("Paused"), Date.now < start.addingTimeInterval(70) { Thread.sleep(forTimeInterval: 0.5) }
        shot("152-call-over")
        XCTAssertFalse(focusDescription(["Channel"]).contains("Paused"), "the program should play on once the call is over (it needs the demo sample to load)")
        for _ in 0..<6 where app.state == .runningForeground { press(.menu); Thread.sleep(forTimeInterval: 2) }
        XCTAssertNotEqual(app.state, .runningForeground)
    }

    /// Music the viewer starts over a program (a stand-in: the call above, whose sound plays on 10 s longer): the program is
    /// held past the point where the call alone would have let it go, and plays on by itself once the music stops.
    func testMusicHoldsTheProgram() {
        app.launchArguments += ["-tuneOverride", "2", "-interruptOverride", "12", "-otherAudioOverride", "22"]
        app.launch()
        let start = Date.now
        while Date.now < start.addingTimeInterval(10) {   // a break holds nothing: its program first, as above
            if !focusDescription(["Play Pause watches", "Ad, Message"]).isEmpty { press(.playPause); break }
            Thread.sleep(forTimeInterval: 0.5)
        }
        while !focusDescription(["Channel"]).contains("Paused"), Date.now < start.addingTimeInterval(40) { Thread.sleep(forTimeInterval: 0.5) }
        XCTAssertTrue(focusDescription(["Channel"]).contains("Paused"), "the music should have held the program")
        let held = Date.now   // the stand-ins count from the stop: the call ends 12 s on, its music 22 s on
        while Date.now < held.addingTimeInterval(17) { Thread.sleep(forTimeInterval: 0.5) }
        shot("153-music-held")
        XCTAssertTrue(focusDescription(["Channel"]).contains("Paused"), "the program should wait while the other app's music plays")
        while focusDescription(["Channel"]).contains("Paused"), Date.now < start.addingTimeInterval(75) { Thread.sleep(forTimeInterval: 0.5) }
        shot("154-music-over")
        XCTAssertFalse(focusDescription(["Channel"]).contains("Paused"), "the program should play on once the music stops (it needs the demo sample to load)")
        for _ in 0..<6 where app.state == .runningForeground { press(.menu); Thread.sleep(forTimeInterval: 2) }
    }

    /// The spot's Skip chip: Select does nothing during the 5 s countdown, then ends the spot the way its own end does
    /// (the program, or a break's trailers / station card, takes over).
    func testSkipHouseSpot() {
        app.launchArguments += ["-tuneOverride", "2", "-spotOverride", "YES"]
        app.launch()
        let ad = ["Ad, Message"], until = Date.now.addingTimeInterval(20)
        while focusDescription(ad).isEmpty, Date.now < until { Thread.sleep(forTimeInterval: 0.25) }
        XCTAssertTrue(focusDescription(ad).contains("skip it in"), "the spot should start with its skip countdown")
        press(.select)                                                           // too early: nothing happens
        XCTAssertFalse(focusDescription(ad).isEmpty, "Select during the countdown should not skip the spot")
        Thread.sleep(forTimeInterval: 1); shot("87-spot-countdown")              // the tune-in ident card is gone by now
        Thread.sleep(forTimeInterval: 5); shot("88-spot-skippable")
        XCTAssertTrue(focusDescription(ad).contains("Select to skip"))
        press(.select); Thread.sleep(forTimeInterval: 4); shot("89-spot-skipped")
        XCTAssertTrue(focusDescription(ad).isEmpty, "Select after the countdown should end the spot")
        XCTAssertFalse(focusDescription(["Channel 2 "]).isEmpty, "the channel should follow the spot")
        for _ in 0..<6 where app.state == .runningForeground { press(.menu); Thread.sleep(forTimeInterval: 2) }   // as testHouseSpot
        XCTAssertNotEqual(app.state, .runningForeground)
    }


    /// With the banner up, Back first hides it and stays on the player, a second Back leaves the player, a third (on the
    /// drifting guide) opens Options and a fourth returns to the Home screen. Channel 99 never has a break, so its banner
    /// always shows. Runs on a real Apple TV too, where the remote events are the hardware's.
    func testBackHidesBannerThenLeavesPlayer() {
        app.launchArguments += ["-tuneOverride", "99"]
        app.launch(); Thread.sleep(forTimeInterval: 12)          // lineup built, tuned (no banner: not a change of channel in the player)
        press(.up); press(.down); Thread.sleep(forTimeInterval: 2.5)   // away and back to 99: the banner is up (after the ident card)
        press(.menu); Thread.sleep(forTimeInterval: 1)           // hides the banner only
        press(.menu); Thread.sleep(forTimeInterval: 2)           // player → guide
        XCTAssertEqual(app.state, .runningForeground, "the first Back with the banner up should only hide it")
        press(.menu)                                             // drifting guide → Options
        XCTAssertTrue(focusDescription(["Options"]).hasPrefix("Options"), "Back on the drifting guide should open Options")
        press(.menu)                                             // Options → Home
        XCTAssertTrue(leftForeground(), "four Back presses from the player with its banner up should reach the Home screen")
    }

    /// Paused: the banner, then the pause bar alone, then the program's art 15 s in; Back with the art up puts the art
    /// away and stays paused on the player.
    func testPauseArt() {
        app.launchArguments += ["-tuneOverride", "2"]
        app.launch(); Thread.sleep(forTimeInterval: 12)
        press(.playPause)
        if focusDescription(["Paused"]).isEmpty { press(.playPause) }   // a break: Play/Pause restarted the program, this pauses it
        shot("110-paused-banner")
        Thread.sleep(forTimeInterval: 7); shot("111-pause-bar")
        Thread.sleep(forTimeInterval: 10); shot("112-pause-art")   // the art is due 15 s after the next whole second
        press(.menu, wait: 1.5); shot("113-art-away")
        XCTAssertFalse(focusDescription(["Paused"]).isEmpty, "Back with the art up should stay paused on the player")
        press(.playPause); press(.menu, 2); Thread.sleep(forTimeInterval: 2)   // play (the banner shows), hide it, leave the player
    }

    /// Channel 99 draws itself and never shows the art, so Back there after the art's delay leaves the player at once.
    func testPausedBackOn99() {
        app.launchArguments += ["-tuneOverride", "99"]
        app.launch(); Thread.sleep(forTimeInterval: 12)
        press(.playPause); Thread.sleep(forTimeInterval: 17)
        press(.menu, wait: 1.5)
        XCTAssertTrue(focusDescription(["Paused"]).isEmpty, "Back on a paused channel 99 should leave the player")
    }

    /// The Home screen is in front within `timeout`. Asked of the Home screen app, not ours: leaving while video plays,
    /// XCUITest keeps reporting this app as foreground for a while even though the Home screen is already showing.
    func leftForeground(timeout: TimeInterval = 10) -> Bool {
        let home = XCUIApplication(bundleIdentifier: "com.apple.HeadBoard")
        let end = Date.now.addingTimeInterval(timeout)
        while Date.now < end {
            if app.state != .runningForeground || home.state == .runningForeground { return true }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return false
    }


    /// Out to the Home screen mid-program and back: the app stops its stream on the way out (watch the server's session
    /// count meanwhile to confirm) and plays again on return, banner up, without a second tune-in card.
    func testBackgroundAndReturn() {
        app.launchArguments += ["-tuneOverride", "2"]
        app.launch(); Thread.sleep(forTimeInterval: 12); shot("100-watching")
        remote.press(.home); Thread.sleep(forTimeInterval: 12)
        app.activate(); Thread.sleep(forTimeInterval: 8); shot("101-back-from-home")
        XCTAssertEqual(app.state, .runningForeground)
        Thread.sleep(forTimeInterval: 7)                      // the return's banner is gone, so one Back leaves the player
        press(.menu); Thread.sleep(forTimeInterval: 2)        // leave the player so its stream is stopped before the runner ends
        press(.menu); press(.menu); XCTAssertTrue(leftForeground())   // guide → Options → Home
    }


    /// Select on the profile already in use opens its Rename / Delete row (switching to it would do nothing); Back
    /// closes the row and stays on the Profiles screen.
    func testSelectOwnProfileOffersRename() {
        app.launch(); Thread.sleep(forTimeInterval: 6)
        openOptions(); press(.up); press(.select); Thread.sleep(forTimeInterval: 1)    // Options › profile row → Profiles
        press(.select); Thread.sleep(forTimeInterval: 0.5); shot("110-profile-rename-row")
        XCTAssertTrue(focusDescription(["Rename, for"]).hasPrefix("Rename, for"), "Select on the current profile should open Rename")
        press(.menu); Thread.sleep(forTimeInterval: 0.5)                                 // closes the row only
        XCTAssertTrue(focusDescription(["watching now"]).contains("watching now"), "Back should close the row, not leave Profiles")
        press(.menu); Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(app.state, .runningForeground)
    }


    /// Menu during attract mode wakes the guide instead of leaving the app; on the drifting guide a second Menu opens
    /// Options, which closes by itself when left alone as long as attract mode waits, and Menu on Options goes Home.
    func testMenuWakesScreensaver() {
        app.launchArguments += ["-attractMinutesOverride", "1"]
        app.launch(); Thread.sleep(forTimeInterval: 70); shot("120-attract-before-menu")
        press(.menu); Thread.sleep(forTimeInterval: 2); shot("121-woken-by-menu")
        XCTAssertEqual(app.state, .runningForeground, "Menu should wake the screensaver, not leave the app")
        XCTAssertFalse(focusDescription(["Options"]).hasPrefix("Options"), "the waking Menu should only wake the guide")
        press(.menu)
        XCTAssertTrue(focusDescription(["Options"]).hasPrefix("Options"), "a second Menu on the drifting guide should open Options")
        Thread.sleep(forTimeInterval: 65)
        XCTAssertFalse(focusDescription(["Options"]).hasPrefix("Options"), "Options left alone at the top level should close by itself")
        XCTAssertEqual(app.state, .runningForeground)
        press(.menu)
        XCTAssertTrue(focusDescription(["Options"]).hasPrefix("Options"))
        press(.menu)
        XCTAssertTrue(leftForeground(), "a third Menu, on Options, should reach the Home screen")
    }

    /// Settings › Server › Continue with the same libraries: the Building screen must finish and Select must reach the
    /// guide (it used to hang when the cache was under six hours old).
    func testRepickLibrariesFinishes() {
        app.launch(); Thread.sleep(forTimeInterval: 6)
        openOptions(); press(.down, 7); press(.select); Thread.sleep(forTimeInterval: 1)   // Options › Settings
        press(.down, 17); press(.select); Thread.sleep(forTimeInterval: 3)                    // … › Server → libraries
        press(.down, 8); press(.select); Thread.sleep(forTimeInterval: 25); shot("122-repick-building")   // Continue → Building
        XCTAssertTrue(focusDescription(["Start flipping"]).contains("Start flipping"), "the Building screen never finished")
        press(.select); Thread.sleep(forTimeInterval: 2); shot("123-repick-guide")
        XCTAssertTrue(focusDescription(["Start flipping"]).isEmpty, "Select should leave the Building screen")
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// Emby on Welcome opens the emby.media/pin link screen with a 5-digit code from Emby Connect; Back returns to Welcome on
    /// the Emby card, and Select on the link screen offers the typed address instead. `-persisted <data/>` starts signed out
    /// for this run only (argument domain), so the demo setup the other tests rely on is untouched.
    func testEmbyPinScreen() {
        app.launchArguments += ["-persisted", "<data></data>"]
        app.launch(); Thread.sleep(forTimeInterval: 4)
        if app.state != .runningForeground { app.activate(); Thread.sleep(forTimeInterval: 2) }   // after a test that went Home
        press(.right, 2); XCTAssertTrue(focusDescription(["Emby."]).contains("Emby account"), "Emby card should offer the account link")
        press(.select); Thread.sleep(forTimeInterval: 5); shot("130-emby-pin")
        let link = focusDescription(["Sign in to Emby"])
        XCTAssertNotNil(link.range(of: #"Code \d \d \d \d \d"#, options: .regularExpression), "expected a 5-digit Emby PIN, got: \(link)")
        XCTAssertTrue(link.contains("server address instead"))
        press(.menu); Thread.sleep(forTimeInterval: 1)
        XCTAssertTrue(focusDescription(["Emby."]).hasPrefix("Emby."), "Back should land on the Emby card")
        press(.select); Thread.sleep(forTimeInterval: 1); press(.select); Thread.sleep(forTimeInterval: 1); shot("131-emby-address")
        XCTAssertFalse(focusDescription(["Server address", "Continue"]).isEmpty, "Select on the link screen should open the address screen")
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// A Top Shelf or widget link (`-openURL`, as the system would hand it over) opens the app on that channel, live.
    func testDeepLinkTunes() {
        app.launchArguments += ["-openURL", "rerunguide://tune?channel=series:cds"]
        app.launch(); Thread.sleep(forTimeInterval: 6); shot("102-deep-link-watch")
        let d = focusDescription(["Cul-de-Sac Confidential"])
        XCTAssertNotNil(d.range(of: #"^Channel \d+ Cul-de-Sac Confidential[.,]"#, options: .regularExpression), "expected the Cul-de-Sac marathon, got: \(d)")
        press(.playPause); Thread.sleep(forTimeInterval: 1)
        // Only the Watch screen says either: a break offers the program again, a program pauses.
        XCTAssertTrue(d.contains("Play Pause watches") || focusDescription(["Cul-de-Sac Confidential"]).contains(". Paused"), "the link should land on the Watch screen")
        for _ in 0..<6 where app.state == .runningForeground { press(.menu); Thread.sleep(forTimeInterval: 2) }
    }

    /// Plex on Welcome opens the plex.tv/link screen with a 4-character code and the square a phone can scan instead.
    func testPlexPinScreen() {
        app.launchArguments += ["-persisted", "<data></data>"]
        app.launch(); Thread.sleep(forTimeInterval: 4)
        if app.state != .runningForeground { app.activate(); Thread.sleep(forTimeInterval: 2) }
        press(.select); Thread.sleep(forTimeInterval: 5); shot("132-plex-pin")
        let link = focusDescription(["Sign in to Plex"])
        XCTAssertNotNil(link.range(of: #"Code \w \w \w \w, or scan the square"#, options: .regularExpression), "expected a Plex PIN and the square, got: \(link)")
        press(.menu); Thread.sleep(forTimeInterval: 1)
        XCTAssertTrue(focusDescription(["Plex."]).hasPrefix("Plex."), "Back should land on the Plex card")
    }

    /// "Channel 4" of the focused guide cell, or "".
    func focusedChannel() -> String {
        let d = focusDescription(["Channel "])
        return d.range(of: #"^Channel \d+"#, options: .regularExpression).map { String(d[$0]) } ?? ""
    }

    /// The player has the remote on channel `n`: only there does Play/Pause pause, and only there does a break offer its
    /// program again (that Play/Pause starts it over, a second pauses it). The house spot plays only there too.
    func watching(_ n: Int) -> Bool {
        if !focusDescription(["Ad, Message"]).isEmpty { return true }
        let d = focusDescription(["Channel \(n) "])
        guard d.hasPrefix("Channel \(n) ") else { return false }
        press(.playPause)
        if d.contains(". Play Pause watches"), !d.hasSuffix(" watches it") { press(.playPause) }   // a break
        return focusDescription(["Channel \(n) "]).contains(". Paused")
    }

    /// The focused text field's keyboard comes up on Select (tvOS); type into it.
    func typeInField(_ text: String) {
        press(.select, wait: 1.5); shot("165-keyboard")
        app.typeText(text)
    }

    /// A held Down moves a row at once and pages (3 rows) half a second in, then every 0.4 s: held 0.7 s, it is one row
    /// and one page, so four Ups come back; held 1.5 s, one row and three pages. Page Down is one page with no hold.
    func testHoldDownPages() {
        app.launch(); Thread.sleep(forTimeInterval: 6)
        press(.down)                                                               // take the remote
        let start = focusedChannel()
        XCTAssertFalse(start.isEmpty)
        remote.press(.down, forDuration: 0.7); Thread.sleep(forTimeInterval: 0.3); shot("160-guide-paged")
        XCTAssertNotEqual(focusedChannel(), start, "a held Down should move the focus")
        press(.up, 4)
        XCTAssertEqual(focusedChannel(), start, "held 0.7 s, Down should be one row and one page of three")
        remote.press(.down, forDuration: 1.5); Thread.sleep(forTimeInterval: 0.3)  // pages 0.5, 0.9 and 1.3 s in
        press(.up, 10)
        XCTAssertEqual(focusedChannel(), start, "held 1.5 s, Down should be one row and three pages")
        press(.pageDown); press(.up, 3)
        XCTAssertEqual(focusedChannel(), start, "Page Down should be one page of three")
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// The center button held on what's on now opens its Program info, and letting go does nothing more; a short press there
    /// still tunes in.
    func testHoldSelectOpensInfo() {
        app.launch(); Thread.sleep(forTimeInterval: 6)
        press(.down)                                                               // take the remote
        let channel = focusedChannel()
        remote.press(.select, forDuration: 1); Thread.sleep(forTimeInterval: 1); shot("166-held-select-info")
        XCTAssertTrue(focusDescription(["Watch live"]).hasSuffix(". Watch live"), "a held Select should open Program info on what's on now")
        press(.menu); Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(focusedChannel(), channel, "Menu should close it over the same program")
        press(.select); Thread.sleep(forTimeInterval: 3)
        XCTAssertTrue(watching(Int(channel.dropFirst(8)) ?? -1), "a short press should still tune in")
        for _ in 0..<6 where app.state == .runningForeground { press(.menu); Thread.sleep(forTimeInterval: 2) }
    }

    /// The channel editor's Favorite row stars the channel. Reset to automatic on a channel with an edit asks for a second
    /// press, which a move calls off; the second press resets it.
    func testEditorFavoriteAndReset() {
        app.launch(); Thread.sleep(forTimeInterval: 6)
        openOptions(); press(.down, 6); press(.select); Thread.sleep(forTimeInterval: 1)   // Guide(1) → Channels(7)
        press(.down); press(.right); press(.down, 3); press(.select)               // the first channel, field 4 = Trailer breaks: an edit
        XCTAssertFalse(focusDescription(["Trailer breaks, Off"]).isEmpty)
        press(.down, 3); press(.select); shot("167-editor-favorite")
        XCTAssertFalse(focusDescription(["Favorite, On"]).isEmpty, "Select on Favorite should star the channel")
        press(.select); XCTAssertFalse(focusDescription(["Favorite, Off"]).isEmpty)
        press(.down); press(.select); shot("168-editor-reset-asks")
        XCTAssertFalse(focusDescription(["Press again to reset"]).isEmpty, "Reset with an edit to lose should ask first")
        press(.up); press(.down)
        XCTAssertTrue(focusDescription(["Press again"]).isEmpty, "a move should call it off")
        press(.select, 2); press(.up, 4)
        XCTAssertFalse(focusDescription(["Trailer breaks, On"]).isEmpty, "the second press should reset the channel")
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// Options › Go to channel (after Search): the typed number tunes as the number keys do, to the player on that channel.
    func testGoToChannel() {
        app.launch(); Thread.sleep(forTimeInterval: 6)
        openOptions(); press(.down, 5)                                             // Guide(1) → Go to channel(6)
        XCTAssertTrue(focusDescription(["Options"]).hasSuffix("Go to channel, type a channel number"))
        press(.select); Thread.sleep(forTimeInterval: 1); shot("161-go-to-channel-field")
        typeInField("2")
        press(.menu); Thread.sleep(forTimeInterval: 3); shot("162-go-to-channel-watch")   // Menu closes the keyboard, which commits
        XCTAssertTrue(watching(2), "Go to channel 2 should land on the player on channel 2")
        for _ in 0..<6 where app.state == .runningForeground { press(.menu); Thread.sleep(forTimeInterval: 2) }
    }

    /// A number with no channel says so in the number box for 2 s, over the guide (at most three digits count); Menu with
    /// none typed leaves Options open.
    func testGoToMissingChannel() {
        app.launch(); Thread.sleep(forTimeInterval: 6)
        openOptions(); press(.down, 5); press(.select); Thread.sleep(forTimeInterval: 1)
        press(.menu); Thread.sleep(forTimeInterval: 1)
        XCTAssertTrue(focusDescription(["Options"]).hasSuffix("Go to channel, type a channel number"), "no digits should leave Options open")
        press(.select); Thread.sleep(forTimeInterval: 1)
        typeInField("5555")
        press(.menu, wait: 1); shot("163-no-channel")                            // the keyboard gone, the box up for 2 s
        XCTAssertTrue(focusDescription(["No channel"]).hasPrefix("No channel 555."), "a missing number should say so")
        Thread.sleep(forTimeInterval: 2.5)
        XCTAssertTrue(focusDescription(["No channel"]).isEmpty, "the box should go after 2 s")
        XCTAssertFalse(focusDescription(["Options"]).hasPrefix("Options"), "Options should have closed")
        // The keyboard gone, the remote still works. The first Down takes the guide back if its idle timer let it go.
        press(.down); let held = focusedChannel(); press(.down)
        XCTAssertFalse(held.isEmpty)
        XCTAssertNotEqual(focusedChannel(), held, "Down should still move the guide")
        press(.up)
        XCTAssertEqual(focusedChannel(), held, "Up should come back")
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// On Channels a held Down pages the list (seven rows), and Play/Pause watches the selected channel, from the editor or
    /// the list. Channels opens on its list again after Play left from the editor.
    func testChannelsPlayWatches() {
        app.launch(); Thread.sleep(forTimeInterval: 6)
        openOptions(); press(.down, 6); press(.select); Thread.sleep(forTimeInterval: 1)   // Guide(1) → Channels(7)
        press(.down); let first = focusDescription(["Channel "])                   // the first channel
        press(.up); remote.press(.down, forDuration: 0.7); Thread.sleep(forTimeInterval: 0.3)
        press(.up, 7)
        XCTAssertEqual(focusDescription(["Channel "]), first, "held 0.7 s on the list, Down should be one row and one page of seven")
        press(.right)                                                              // the first channel's fields
        let line = focusDescription(["Channel "])
        XCTAssertTrue(line.hasSuffix(". Play Pause watches it"), "the editor should say Play Pause watches it, got: \(line)")
        let n = Int(focusedChannel().dropFirst(8)) ?? -1
        press(.playPause); Thread.sleep(forTimeInterval: 3); shot("164-channels-play")
        XCTAssertFalse(focusDescription(["Channel "]).hasSuffix(" watches it"), "Play/Pause should leave Channels")
        XCTAssertTrue(watching(n), "Play/Pause on Channels should land on the player on channel \(n)")
        // Menu puts away the pause art, the banner, then the player; on the drifting guide it opens Options.
        for _ in 0..<5 where !focusDescription(["Options"]).hasPrefix("Options") { press(.menu, wait: 1.5) }
        press(.down, 6); press(.select); Thread.sleep(forTimeInterval: 1)                  // Guide(1) → Channels(7)
        let again = focusDescription(["Channel "])
        XCTAssertTrue(again.hasPrefix("Channel \(n) "), "Channels should keep channel \(n) selected, got: \(again)")
        XCTAssertNotNil(again.range(of: #", (Auto|Custom|Hidden)\. Play Pause watches it$"#, options: .regularExpression),
                        "Channels should open on its list, not the editor, got: \(again)")
        press(.down); let m = Int(focusedChannel().dropFirst(8)) ?? -1              // the next channel, from the list
        press(.playPause); Thread.sleep(forTimeInterval: 3)
        XCTAssertTrue(watching(m), "Play/Pause on the list should land on the player on channel \(m)")
        for _ in 0..<6 where app.state == .runningForeground { press(.menu); Thread.sleep(forTimeInterval: 2) }
    }
}
