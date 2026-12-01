// Persistent state: volume, settings and per-file positions (= the recent list).
//
// Stored as JSON in ~/Library/Application Support/bgm-audio/state.json and written
// atomically (temp file + rename). The folder keeps the original bgm-audio name.
// The schema is shared with the earlier Rust versions (serde), which must still be
// able to read it: same keys, key order, lowercase enum values and explicit nulls.

import Foundation

enum Tab: String, Decodable, Sendable {
    case chapters, recent
}

enum Appearance: String, Decodable, Sendable {
    case system, light, dark
}

/// The app no longer goes full screen. Older versions wrote "fullscreen"; it still
/// reads, as a plain window.
enum WindowMode: String, Decodable, Sendable {
    case windowed, maximized

    init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        if text == "fullscreen" {
            self = .windowed
        } else if let mode = WindowMode(rawValue: text) {
            self = mode
        } else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "unknown window mode \(text)"))
        }
    }
}

struct SavedWindow: Decodable, Equatable, Sendable {
    /// UUID of the display the window was on; x and y are relative to that display
    /// (y counts down from its top edge).
    var display: String?
    var x: Float
    var y: Float
    var width: Float
    var height: Float
    var mode: WindowMode = .windowed

    enum CodingKeys: String, CodingKey {
        case display, x, y, width, height, mode
    }

    init(display: String?, x: Float, y: Float, width: Float, height: Float, mode: WindowMode) {
        self.display = display
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.mode = mode
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        display = try c.decodeIfPresent(String.self, forKey: .display)
        x = try c.decode(Float.self, forKey: .x)
        y = try c.decode(Float.self, forKey: .y)
        width = try c.decode(Float.self, forKey: .width)
        height = try c.decode(Float.self, forKey: .height)
        mode = try c.decodeIfPresent(WindowMode.self, forKey: .mode) ?? .windowed
    }
}

struct FileEntry: Decodable, Sendable {
    var path: String
    /// Base64 NSURL bookmark: finds the file after it is moved or renamed.
    var bookmark: String?
    var title: String
    var position: Double
    var duration: Double
    /// Unix seconds.
    var lastPlayed: UInt64

    enum CodingKeys: String, CodingKey {
        case path, bookmark, title, position, duration
        case lastPlayed = "last_played"
    }

    /// Current location of the file, following the bookmark if it moved.
    func resolve() -> String? {
        if Files.isFile(path) {
            return path
        }
        guard let bookmark, let resolved = Files.resolveBookmark(bookmark), Files.isFile(resolved)
        else { return nil }
        return resolved
    }
}

struct AppState: Decodable, Sendable {
    static let currentVersion: UInt32 = 1
    static let maxRecent = 30

    var version: UInt32 = AppState.currentVersion
    var volume: Float = 0.7
    var looping = true
    var micAutoPause = true
    /// Which list the window shows under the player.
    var tab: Tab = .chapters
    /// Last window frame, restored on launch if it is still on a display.
    var window: SavedWindow?
    /// View menu: follow the system appearance or force light/dark.
    var appearance: Appearance = .system
    /// Mini player: only artwork, title, progress bar and controls.
    var compact = false
    /// Window height to return to when leaving the mini player.
    var expandedHeight: Float?
    /// View menu: the window stays above other apps' windows.
    var floatOnTop = false
    /// Most recently played first. The first entry is the session to restore.
    var files: [FileEntry] = []

    enum CodingKeys: String, CodingKey {
        case version, volume, looping, tab, window, appearance, compact, files
        case micAutoPause = "mic_auto_pause"
        case expandedHeight = "expanded_height"
        case floatOnTop = "float_on_top"
    }

    init() {}

    /// Missing keys take the defaults above, as with serde's `#[serde(default)]`.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(UInt32.self, forKey: .version) ?? version
        volume = try c.decodeIfPresent(Float.self, forKey: .volume) ?? volume
        looping = try c.decodeIfPresent(Bool.self, forKey: .looping) ?? looping
        micAutoPause = try c.decodeIfPresent(Bool.self, forKey: .micAutoPause) ?? micAutoPause
        tab = try c.decodeIfPresent(Tab.self, forKey: .tab) ?? tab
        window = try c.decodeIfPresent(SavedWindow.self, forKey: .window)
        appearance = try c.decodeIfPresent(Appearance.self, forKey: .appearance) ?? appearance
        compact = try c.decodeIfPresent(Bool.self, forKey: .compact) ?? compact
        expandedHeight = try c.decodeIfPresent(Float.self, forKey: .expandedHeight)
        floatOnTop = try c.decodeIfPresent(Bool.self, forKey: .floatOnTop) ?? floatOnTop
        files = try c.decodeIfPresent([FileEntry].self, forKey: .files) ?? files
    }

    // MARK: Loading and saving

    static var fileURL: URL {
        #if DEBUG
        // Tests and trial runs: keep away from the real state.
        if let path = ProcessInfo.processInfo.environment["AMBIENCE_STATE_FILE"], !path.isEmpty {
            return URL(fileURLWithPath: path)
        }
        #endif
        #if AMBIENCE_TRACE
        if let url = LaunchTrace.stateFile {
            return url
        }
        #endif
        let base =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: ".")
        return base.appendingPathComponent("bgm-audio").appendingPathComponent("state.json")
    }

    static func decode(_ data: Data) throws -> AppState {
        try JSONDecoder().decode(AppState.self, from: data)
    }

    /// The saved state, or the defaults when there is none or it can't be read.
    static func load(from url: URL = fileURL) -> AppState {
        guard let data = try? Data(contentsOf: url), let state = try? decode(data) else {
            return AppState()
        }
        return state
    }

    func save(to url: URL = fileURL) {
        let tmp = url.appendingPathExtension("tmp")
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(json.utf8).write(to: tmp)
            if rename(tmp.path, url.path) != 0 {
                throw CocoaError(.fileWriteUnknown)
            }
        } catch {
            FileHandle.standardError.write(Data("Ambience: could not save state: \(error)\n".utf8))
        }
    }

    /// The file's text, in the layout serde_json's pretty printer produces.
    var json: String {
        let window: JSON =
            self.window.map { w in
                .object([
                    ("display", w.display.map(JSON.string) ?? .null),
                    ("x", .float(w.x)),
                    ("y", .float(w.y)),
                    ("width", .float(w.width)),
                    ("height", .float(w.height)),
                    ("mode", .string(w.mode.rawValue)),
                ])
            } ?? .null
        let files = self.files.map { f in
            JSON.object([
                ("path", .string(f.path)),
                ("bookmark", f.bookmark.map(JSON.string) ?? .null),
                ("title", .string(f.title)),
                ("position", .double(f.position)),
                ("duration", .double(f.duration)),
                ("last_played", .integer(f.lastPlayed)),
            ])
        }
        let root = JSON.object([
            ("version", .integer(UInt64(version))),
            ("volume", .float(volume)),
            ("looping", .bool(looping)),
            ("mic_auto_pause", .bool(micAutoPause)),
            ("tab", .string(tab.rawValue)),
            ("window", window),
            ("appearance", .string(appearance.rawValue)),
            ("compact", .bool(compact)),
            ("expanded_height", expandedHeight.map(JSON.float) ?? .null),
            ("float_on_top", .bool(floatOnTop)),
            ("files", .array(files)),
        ])
        var out = ""
        root.write(to: &out, indent: 0)
        return out
    }

    // MARK: Recent files

    /// The file entry for `path`, if we have played it before.
    func entry(for path: String) -> FileEntry? {
        files.first { $0.path == path }
    }

    /// Records progress for `path` and moves it to the front of the recent list.
    mutating func touch(path: String, title: String, position: Double, duration: Double) {
        var entry: FileEntry
        if let i = files.firstIndex(where: { $0.path == path }) {
            entry = files.remove(at: i)
        } else {
            entry = FileEntry(
                path: path, bookmark: Files.makeBookmark(path), title: "", position: 0,
                duration: 0, lastPlayed: 0)
        }
        entry.title = title
        entry.position = position
        entry.duration = duration
        entry.lastPlayed = UInt64(max(0, Date().timeIntervalSince1970))
        files.insert(entry, at: 0)
        if files.count > AppState.maxRecent {
            files.removeLast(files.count - AppState.maxRecent)
        }
    }

    /// Updates a moved file's stored path so later lookups by path work.
    mutating func relocate(index: Int, to path: String) {
        if files.indices.contains(index) {
            files[index].path = path
        }
    }

    mutating func remove(path: String) {
        files.removeAll { $0.path == path }
    }

    /// Empties the recent list, except for `path` (the open file).
    mutating func removeAll(except path: String?) {
        files.removeAll { $0.path != path }
    }
}

/// Just enough JSON to write the state the way serde_json does: keys in a fixed
/// order, two-space indent, floats always with a fraction ("77.0"), integers without.
private enum JSON {
    case null
    case bool(Bool)
    case integer(UInt64)
    case float(Float)
    case double(Double)
    case string(String)
    case array([JSON])
    case object([(String, JSON)])

    func write(to out: inout String, indent: Int) {
        let pad = String(repeating: "  ", count: indent + 1)
        let end = String(repeating: "  ", count: indent)
        switch self {
        case .null: out += "null"
        case .bool(let value): out += value ? "true" : "false"
        case .integer(let value): out += String(value)
        case .float(let value): out += JSON.number(value.description, finite: value.isFinite)
        case .double(let value): out += JSON.number(value.description, finite: value.isFinite)
        case .string(let value): JSON.write(string: value, to: &out)
        case .array(let items):
            if items.isEmpty {
                out += "[]"
                return
            }
            out += "[\n"
            for (i, item) in items.enumerated() {
                out += pad
                item.write(to: &out, indent: indent + 1)
                out += i + 1 < items.count ? ",\n" : "\n"
            }
            out += end + "]"
        case .object(let members):
            if members.isEmpty {
                out += "{}"
                return
            }
            out += "{\n"
            for (i, (key, value)) in members.enumerated() {
                out += pad
                JSON.write(string: key, to: &out)
                out += ": "
                value.write(to: &out, indent: indent + 1)
                out += i + 1 < members.count ? ",\n" : "\n"
            }
            out += end + "}"
        }
    }

    /// Float and Double print the shortest text that reads back the same, as serde
    /// does. Both switch to an exponent for very large and very small values and
    /// write a positive one alike ("1e+20"); Swift pads a negative one with a zero
    /// ("1e-07") where serde writes "1e-7", so that zero is dropped here.
    private static func number(_ description: String, finite: Bool) -> String {
        guard finite else { return "0.0" }
        guard let e = description.range(of: "e-") else { return description }
        let digits = description[e.upperBound...].drop { $0 == "0" }
        return String(description[..<e.upperBound]) + (digits.isEmpty ? "0" : String(digits))
    }

    private static func write(string: String, to out: inout String) {
        out += "\""
        for scalar in string.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            case _ where scalar.value < 0x20:
                out += "\\u" + String(format: "%04x", scalar.value)
            default: out.unicodeScalars.append(scalar)
            }
        }
        out += "\""
    }
}

/// Paths, and bookmarks that find files again after a move or rename.
enum Files {
    static func isFile(_ path: String) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &directory)
            && !directory.boolValue
    }

    /// The real path (symlinks resolved), or `path` itself when that fails.
    static func canonical(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    static func makeBookmark(_ path: String) -> String? {
        try? URL(fileURLWithPath: path).bookmarkData().base64EncodedString()
    }

    /// Where the bookmarked file is now.
    static func resolveBookmark(_ base64: String) -> String? {
        guard let data = Data(base64Encoded: base64) else { return nil }
        var stale = false
        let url = try? URL(
            resolvingBookmarkData: data, options: .withoutUI, bookmarkDataIsStale: &stale)
        return url?.path
    }
}
