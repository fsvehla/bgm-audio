import AppKit
import Foundation
import MediaPlayer
import Testing

@testable import Ambience

/// The state file is shared with the earlier Rust versions (serde_json).
@Suite struct StateTests {
    @Test func emptyObjectTakesTheDefaults() throws {
        let state = try AppState.decode(Data("{}".utf8))
        #expect(state.version == 1)
        #expect(state.volume == 0.7)
        #expect(state.looping)
        #expect(state.micAutoPause)
        #expect(state.tab == .chapters)
        #expect(state.window == nil)
        #expect(state.appearance == .system)
        #expect(!state.compact)
        #expect(state.expandedHeight == nil)
        #expect(state.files.isEmpty)
    }

    @Test func olderFilesWithoutNewerFieldsLoad() throws {
        let old = """
            {"version":1,"volume":0.35,"looping":false,"mic_auto_pause":false,"tab":"recent",
             "window":{"x":10,"y":20.5,"width":440,"height":620},
             "files":[{"path":"/a/b.m4a","title":"B","position":1.5,"duration":90,"last_played":1700000000}]}
            """
        let state = try AppState.decode(Data(old.utf8))
        #expect(state.volume == 0.35)
        #expect(!state.looping)
        #expect(!state.micAutoPause)
        #expect(state.tab == .recent)
        #expect(state.window == SavedWindow(display: nil, x: 10, y: 20.5, width: 440, height: 620, mode: .windowed))
        #expect(state.appearance == .system)
        #expect(state.files.count == 1)
        #expect(state.files[0].bookmark == nil)
        #expect(state.files[0].lastPlayed == 1_700_000_000)
    }

    @Test func nullsAndUnknownKeysAreAccepted() throws {
        let text = #"{"window":null,"expanded_height":null,"later_addition":[1,2],"files":[]}"#
        let state = try AppState.decode(Data(text.utf8))
        #expect(state.window == nil)
        #expect(state.expandedHeight == nil)
    }

    @Test func unknownEnumValueIsAnError() {
        #expect(throws: (any Error).self) {
            try AppState.decode(Data(#"{"appearance":"sepia"}"#.utf8))
        }
    }

    @Test func writesWhatSerdeWrites() {
        var state = AppState()
        state.volume = 0.2
        state.window = SavedWindow(
            display: "37d8832a-2d66-02ca-b9f7-8f30a301b230", x: 77, y: 109, width: 482, height: 236,
            mode: .windowed)
        state.appearance = .light
        state.compact = true
        state.expandedHeight = 566
        state.files = [
            FileEntry(
                path: "/music/A ｜ \"B\"/c\\d.m4a", bookmark: nil, title: "Tab\there", position: 2524.0903735,
                duration: 10811, lastPlayed: 1_794_665_726)
        ]
        let expected = """
            {
              "version": 1,
              "volume": 0.2,
              "looping": true,
              "mic_auto_pause": true,
              "tab": "chapters",
              "window": {
                "display": "37d8832a-2d66-02ca-b9f7-8f30a301b230",
                "x": 77.0,
                "y": 109.0,
                "width": 482.0,
                "height": 236.0,
                "mode": "windowed"
              },
              "appearance": "light",
              "compact": true,
              "expanded_height": 566.0,
              "files": [
                {
                  "path": "/music/A ｜ \\"B\\"/c\\\\d.m4a",
                  "bookmark": null,
                  "title": "Tab\\there",
                  "position": 2524.0903735,
                  "duration": 10811.0,
                  "last_played": 1794665726
                }
              ]
            }
            """
        #expect(state.json == expected)
    }

    @Test func defaultsWriteNullsAndAnEmptyList() {
        let json = AppState().json
        #expect(json.contains(#""window": null"#))
        #expect(json.contains(#""expanded_height": null"#))
        #expect(json.contains(#""files": []"#))
        #expect(json.contains(#""volume": 0.7"#))
    }

    @Test func saveAndLoadRoundTrip() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ambience-test-\(UUID().uuidString)")
            .appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        var state = AppState()
        state.touch(path: "/nowhere/x.m4a", title: "X", position: 12.25, duration: 100)
        state.save(to: url)
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text == state.json)
        #expect(AppState.load(from: url).json == state.json)
        #expect(!FileManager.default.fileExists(atPath: url.path + ".tmp"))
    }

    @Test func recentListIsCappedAndMostRecentFirst() {
        var state = AppState()
        for i in 0..<40 {
            state.touch(path: "/f/\(i)", title: "\(i)", position: 0, duration: 1)
        }
        #expect(state.files.count == AppState.maxRecent)
        #expect(state.files[0].path == "/f/39")
        state.touch(path: "/f/20", title: "again", position: 0.5, duration: 1)
        #expect(state.files.count == AppState.maxRecent)
        #expect(state.files[0].title == "again")
    }
}

@Suite struct TrackTests {
    @Test func shortTitleDropsCredits() {
        #expect(Chapter(title: "Rivendell · Howard Shore", start: 0).shortTitle == "Rivendell")
        #expect(Chapter(title: "Song, by Someone", start: 0).shortTitle == "Song")
        #expect(Chapter(title: " Plain ", start: 0).shortTitle == "Plain")
    }

    @Test func chapterAtPosition() {
        let track = Track(
            path: "", title: "File", artist: nil, duration: 100,
            chapters: [Chapter(title: "A", start: 0), Chapter(title: "B", start: 50)], artwork: nil)
        #expect(track.chapterIndex(at: 0) == 0)
        #expect(track.chapterIndex(at: 49.8) == 1)
        #expect(track.nowPlayingTitles(at: 60) == ("B", "File"))
    }

    @Test func times() {
        #expect(formatTime(0) == "0:00")
        #expect(formatTime(65) == "1:05")
        #expect(formatTime(10811) == "3:00:11")
        #expect(ago(59) == "just now")
        #expect(ago(300) == "5 min ago")
        #expect(ago(7200) == "2 h ago")
        #expect(ago(90000) == "yesterday")
        #expect(ago(345600) == "4 days ago")
    }

    @Test func fileArgumentSkipsDefaultsOverrides() async {
        let argument = await AppDelegate.fileArgument(["-AppleInterfaceStyle", "Dark", "/a.m4a"])
        #expect(argument == "/a.m4a")
        #expect(await AppDelegate.fileArgument(["--", "/b.m4a"]) == "/b.m4a")
        #expect(await AppDelegate.fileArgument(["-AppleAccentColor", "3"]) == nil)
    }
}

@Suite struct NowPlayingTests {
    /// The system asks for the cover art on a queue of its own.
    @Test func artworkHandlerRunsOffTheMainThread() async throws {
        let bitmap = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        let artwork = try #require(NowPlaying.artwork(from: png))
        let size = await Task.detached {
            artwork.image(at: CGSize(width: 4, height: 2))?.size
        }.value
        #expect(size == CGSize(width: 4, height: 2))
    }
}
