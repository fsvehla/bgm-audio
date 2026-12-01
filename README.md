# Ambience

macOS player for long background music and ambience files: one file at a
time, picks up where you left off.

Built with Swift and AppKit. Playback is AVFoundation, so it plays what
QuickTime plays (m4a, mp3, …).

## Install

```
brew install --cask fsvehla/tap/ambience
```

Or download the zip from [Releases](https://github.com/fsvehla/bgm-audio/releases).
Requires macOS 14.2. Updates through Sparkle
(Ambience → Check for Updates…).

## Features

- Chapters from the file's metadata: list, markers on the progress bar,
  previous/next chapter
- Cover art in the window and in Now Playing
- Now Playing, media keys and Control Center. Skip buttons go to the
  previous/next chapter, or ±10 s without chapters
- Remembers the last file, the position in every file, volume, loop,
  appearance and window frame. Recent files list. Moved files are found again
- Pauses while another app uses the microphone (calls), resumes afterwards.
  Can be turned off
- Mini player mode, with the desktop blurred behind it
- Light/dark follows the system, or is set in the View menu. Accent colour
  and window colours are the system's

## Usage

Open a file with ⌘O, by dropping it on the window or the Dock icon, from
Finder (Open With → Ambience), or by passing the path:
`Ambience.app/Contents/MacOS/Ambience <file>`. Ambience does not become the
default audio player; to make it one, use Get Info → Open with → Change All.

| Key | |
|---|---|
| Space | Play/pause |
| ← / → | −10 s / +10 s |
| ⇧← / ⇧→ | Previous/next chapter |
| ↑ / ↓ | Volume |
| ⌘O | Open |
| ⌘⇧M | Mini player on/off (also Window → Mini Player) |
| ⌘M | Minimize |

State is kept in `~/Library/Application Support/bgm-audio/state.json`.

## Build

Needs Xcode's Swift toolchain (Swift 6). No Xcode project: it is a Swift package.

```
packaging/sparkle/fetch.sh             # once: the pinned Sparkle, which the app links
swift run Ambience <file>              # no bundle, no updater
swift test
packaging/bundle.sh release            # target/release/Ambience.app
open target/release/Ambience.app       # run the bundle
rm -rf /Applications/Ambience.app && ditto target/release/Ambience.app /Applications/Ambience.app  # install
```

- `swift run` and the bundles use the real state file. Quit an installed
  Ambience first: two copies would both write it.
- `bundle.sh release` builds a universal app (arm64 and x86_64). `bundle.sh debug`
  builds for this Mac only, into `target/debug/Ambience.app`.
- `bundle.sh` signs with a Developer ID certificate from the keychain if there is
  one. `NOTARIZE=1` also notarizes (notarytool keychain profile `notary`).
- Without the bundle the app has no Info.plist: no updater, no "Open With", and
  the Dock shows a generic icon.
- Debug builds read `AMBIENCE_STATE_FILE` as the state file, to try things
  without touching the real state.

Sources are in `Sources/Ambience`:

| File | |
|---|---|
| `main.swift`, `AppDelegate.swift` | Launch, menus, files opened from Finder or the command line |
| `PlayerController.swift` | The open file, playback, saving, mic auto-pause |
| `State.swift` | `state.json` and bookmarks |
| `Track.swift`, `Player.swift` | Metadata and chapters (AVAsset), playback (AVPlayer) |
| `NowPlaying.swift`, `MicWatcher.swift`, `Updater.swift` | Now Playing, CoreAudio, Sparkle |
| `MainWindowController.swift` | Window, mini player, window frame |
| `PlayerView.swift`, `ListsView.swift`, `Controls.swift` | The window's contents |

## Release

1. Bump the version in `packaging/Info.plist` (`CFBundleShortVersionString`,
   `CFBundleVersion`).
2. Write `packaging/notes/<version>.md`.
3. Commit and push, then run `packaging/release.sh` (`DRY_RUN=1` to build and
   notarize without publishing).

The script builds and notarizes the app, signs the zip for Sparkle, creates the
GitHub release with the zip and `appcast.xml`, and bumps the cask in
[fsvehla/homebrew-tap](https://github.com/fsvehla/homebrew-tap).
