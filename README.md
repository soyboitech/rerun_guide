# Rerun Guide

Rerun Guide turns your Plex, Jellyfin or Emby library into an old-school TV guide. It builds channels from your own movies and shows and runs them on a schedule around the clock. Flip around, land on something halfway through, or start it from the beginning.

- **Apple TV, iPhone, iPad and Mac**: [App Store](https://apps.apple.com/us/app/rerunguide/id6827294513)
- **Google TV, Android phones and tablets**: [Google Play](https://play.google.com/store/apps/details?id=com.rerunguide.app)
- **Fire TV**: [Amazon Appstore](https://www.amazon.com/dp/B0HPZ3F7TT/)
- **LG and Samsung TVs**: not in their stores yet, but you can [build it yourself](web/README.md)

You need your own Plex, Jellyfin or Emby server. There is nothing to install on it, no Rerun Guide account and no tracking. No server? Pick **Sample station** on the first screen to look around. More at [rerunguide.tv](https://rerunguide.tv).

![The guide in the Late Show theme](screenshots/guide.jpg)

<p>
  <img src="screenshots/midnight-movie.jpg" width="49%" alt="The guide in the Midnight Movie theme">
  <img src="screenshots/channels.jpg" width="49%" alt="Sign-on complete: the channels built from a library">
</p>

Apple TV, running the Sample station. Every title, person and listing in it is made up.

> [!IMPORTANT]
> Rerun Guide is free and always will be. It is not for sale: no price, no in-app purchases, no subscriptions, and its [license](#license) doesn't let anyone else sell it either. The only ads are the occasional "Message from Soyboi" spots for the beacon, Soyboi's other project, and you can turn them off in Settings.

## What it does

- **Builds the channels for you**: genres, show marathons, directors, actors, years, classics, new arrivals, films you haven't seen, your favorites, holiday films, and your server's playlists and collections.
- **Lets you change them**: rename, renumber or hide any channel, or make one from a director, an actor, a show, a playlist or a collection.
- **Plays live or from the start**: join a program in progress, or start it from the beginning. If you leave one you started from the beginning, your server keeps your place in Continue Watching. Live viewing leaves your watch history alone.
- **Fills the gaps**: trailers from your own library play between programs, or a quiet station card.
- **Helps you find things**: search shows when a film or show airs next, favorites cut the guide down to the channels you star, number keys jump to a channel, and holding the center button (or a finger) on a program opens its info.
- **Speaks your language**: pick audio and subtitle languages, with subtitles on, off, for foreign dialogue only, or whenever the audio isn't in your language.
- **Looks the part**: two themes (Late Show and Midnight Movie), up to five profiles, a channel card and a two-note sting when you flip, a guide that drifts when you leave it alone, and a sleep timer.
- **Fits the device**: what's on now in the Apple TV Top Shelf and an iPhone and iPad widget, matching frame rate and HDR on Apple TV, a picture as big as the window allows on phones, tablets and the Mac, and picture in picture on phones and tablets.

## How the schedule works

- Most programs start on the hour or the half hour. The time left after one is a break.
- Shows air in order and pick up tomorrow where they stopped tonight. Films are shuffled afresh every day. A new title joins the next day, so it moves nothing that is on today.
- Nothing airs twice in a row, and channels avoid airing the same thing at the same time, as far as your library allows.
- Pause a program or start it over and you run behind the schedule. When it ends, you're live again. A program you started over also waits when its picture does.
- Each device works the schedule out by itself from your library, the date and the time, so two devices with the same library and the same version of the app run the same schedule with no server of ours in between. Channels you add or edit stay on the device where you did it.

## Where things are

| Folder | What it is |
|---|---|
| `Core/` | Everything without a screen, in Swift: the Plex, Jellyfin and Emby clients, the channel builder, the scheduler and search |
| `App/` | The SwiftUI app for Apple TV, iPhone, iPad and Mac. `AppModel.swift` holds the state, `Remote.swift` turns the remote, keys and drags into commands, and each group of screens has its own folder |
| `TopShelf/`, `Widget/` | The Apple TV Top Shelf, and the iPhone and iPad widget |
| `android/` | The same app in Kotlin and Jetpack Compose, for Google TV, Fire TV, phones and tablets |
| `web/` | The same app in TypeScript, for LG and Samsung TVs |
| `roku/` | The same app in BrightScript, for Roku. It isn't in the Roku store and is no longer developed |

The Swift app is the original. The others follow it file by file and keep its names, so a change in one shows where to make it in the rest. The details are in the code's comments. Some of those mention `Design/handoff`: the design files, which aren't in the repo.

## Build it

### Apple TV, iPhone, iPad and Mac

You need Xcode 27 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`), which makes the Xcode project from `project.yml`. Run it after cloning, and again whenever you add a file:

```bash
xcodegen generate
open RerunGuide.xcodeproj
```

- The `RerunGuide` scheme is the Apple TV app. In the simulator, the arrow keys move, Return is Select, Space is Play/Pause and Esc is Back. Holding Return is holding the center button.
- The `RerunGuide-iOS` scheme is the iPhone and iPad app, and the Mac app when you pick My Mac (Mac Catalyst).

If the build says the Metal toolchain is missing, run `xcodebuild -downloadComponent MetalToolchain`.

Simulators need no signing. A real device or the Mac app needs your own Apple developer team: set `DEVELOPMENT_TEAM` in `project.yml`, replace `com.rerunguide` with your own prefix there, in `RerunGuide-iOS/Mac.entitlements` and in `Core/Sources/RerunGuideCore/Shelf.swift`, then run `xcodegen generate` again.

The tests for `Core/` run on the Mac, without a simulator:

```bash
cd Core && swift test
```

### Android, Google TV and Fire TV

One app covers them all, on Android 8 or later. You need JDK 17 and the Android SDK (API 36). Open `android/` in Android Studio, or set `ANDROID_HOME` and run:

```bash
cd android
./gradlew :app:assembleDebug
adb install -r app/build/outputs/apk/debug/app-debug.apk
```

`./gradlew :core:test` runs the tests. To see the TV layout on a phone emulator, start a debug build with `forceTV` (or `forceFireTV`):

```bash
adb shell am start -n com.rerunguide.app/.MainActivity --ez forceTV true
```

To install on a Fire TV, turn on ADB debugging in Settings › My Fire TV › Developer options, then run `adb connect <fire-tv-ip>:5555` first. If Developer options isn't there, click the device's name in About seven times.

### LG, Samsung and Roku

See [web/README.md](web/README.md) and [roku/README.md](roku/README.md).

### Keeping the schedules the same

The Swift code writes a file of finished schedules, and the Android tests check theirs against it (the LG and Samsung app is frozen at 1.2 and keeps that version's file). After changing how `Core/` builds channels or schedules, write it again from the top folder:

```bash
swift run --package-path tools/fixturegen fixturegen android/core/src/test/resources/parity-fixture.json
```

## Questions and bugs

[Open an issue](https://github.com/soyboitech/rerun_guide/issues) or see [rerunguide.tv/support](https://rerunguide.tv/support).

## License

Licensed under [PolyForm Noncommercial 1.0.0](LICENSE): free to use, change and share for noncommercial purposes; selling it or using it commercially needs a separate license from Soyboi LLC. The name, icons and artwork aren't included, so give your own version its own. The bundled fonts (Bricolage Grotesque, Hanken Grotesk and Barlow Condensed) keep their SIL Open Font License.

Plex, Jellyfin and Emby are trademarks of their respective owners. Rerun Guide is not affiliated with or endorsed by them.
