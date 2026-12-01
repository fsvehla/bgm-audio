// What the app knows about an open file, read with AVAsset.

import AVFoundation
import os

struct Chapter: Sendable {
    var title: String
    var start: Double

    /// Chapter titles often carry credits after a comma or "·"; keep the name.
    var shortTitle: String {
        let cut = title.range(of: " · ") ?? title.range(of: ", ")
        let name = cut.map { title[..<$0.lowerBound] } ?? title[...]
        return name.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct Track: Sendable {
    var path: String
    var title: String
    var artist: String?
    var duration: Double
    var chapters: [Chapter]
    var artwork: Data?

    /// Index of the chapter that contains `position`.
    func chapterIndex(at position: Double) -> Int? {
        chapters.lastIndex { $0.start <= position + 0.25 }
    }

    /// Title and album for the system's media controls at `position`. With chapters,
    /// the chapter is the "song" and the file is the "album".
    func nowPlayingTitles(at position: Double) -> (title: String, album: String?) {
        if let i = chapterIndex(at: position) {
            let short = chapters[i].shortTitle
            if !short.isEmpty {
                return (short, title)
            }
        }
        return (title, nil)
    }

    /// Reads title, artist, duration, chapters and artwork. Nil when the file is
    /// missing or AVFoundation can't play it.
    static func load(path: String) async -> Track? {
        guard Files.isFile(path) else { return nil }
        let url = URL(fileURLWithPath: path)
        let asset = AVURLAsset(url: url)
        guard
            let (duration, common, locales) = try? await asset.load(
                .duration, .commonMetadata, .availableChapterLocales)
        else { return nil }
        let seconds = duration.seconds
        guard seconds.isFinite, seconds > 0 else { return nil }

        var title = await string(.commonKeyTitle, in: common)
        if title == nil {
            title = url.deletingPathExtension().lastPathComponent
        }
        let artist = await string(.commonKeyArtist, in: common)
        var artwork: Data?
        if let item = common.first(where: { $0.commonKey == .commonKeyArtwork }) {
            artwork = try? await item.load(.dataValue)
        }

        // ffmpeg-written chapters are tagged with the "undetermined" locale, which the
        // preferred-languages lookup skips, so ask for the first locale directly.
        var chapters: [Chapter] = []
        if let locale = locales.first,
            let groups = try? await asset.loadChapterMetadataGroups(
                withTitleLocale: locale, containingItemsWithCommonKeys: [])
        {
            for group in groups {
                var chapterTitle = ""
                if let item = group.items.first(where: { $0.commonKey == .commonKeyTitle }) {
                    chapterTitle = (try? await item.load(.stringValue)) ?? ""
                }
                chapters.append(Chapter(title: chapterTitle, start: group.timeRange.start.seconds))
            }
        }

        return Track(
            path: path, title: title ?? "", artist: artist, duration: seconds, chapters: chapters,
            artwork: artwork)
    }

    private static func string(_ key: AVMetadataKey, in items: [AVMetadataItem]) async -> String? {
        guard let item = items.first(where: { $0.commonKey == key }),
            let value = try? await item.load(.stringValue),
            !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return value
    }
}

/// A file that is read while the app launches, so that the window can open with it.
final class TrackPreload: Sendable {
    let path: String
    private let task: Task<Track?, Never>
    private let finished = OSAllocatedUnfairLock<Track?>(initialState: nil)

    init(path: String) {
        self.path = path
        task = Task.detached(priority: .userInitiated) { [finished] in
            let track = await Track.load(path: path)
            if let artwork = track?.artwork {
                ArtworkView.prepare(artwork)
            }
            finished.withLock { $0 = track }
            return track
        }
    }

    /// The track, if it has been read by now. Nil also when the file can't be played.
    var trackIfRead: Track? {
        finished.withLock { $0 }
    }

    /// The track, once it has been read.
    var track: Track? {
        get async { await task.value }
    }
}

func formatTime(_ seconds: Double) -> String {
    let total = Int(max(0, seconds.isFinite ? seconds : 0))
    let (h, m, s) = (total / 3600, total / 60 % 60, total % 60)
    let pad = { (n: Int) in n < 10 ? "0\(n)" : "\(n)" }
    return h > 0 ? "\(h):\(pad(m)):\(pad(s))" : "\(m):\(pad(s))"
}

/// How long ago, in the system's words: "5 minutes ago", "yesterday", "last week".
func ago(_ seconds: UInt64, locale: Locale = .current) -> String {
    if seconds < 60 {
        return "just now"
    }
    let formatter = RelativeDateTimeFormatter()
    formatter.locale = locale
    formatter.dateTimeStyle = .named
    return formatter.localizedString(fromTimeInterval: -Double(seconds))
}

/// A time for VoiceOver: "42 minutes, 1 second".
func spokenTime(_ seconds: Double) -> String {
    let formatter = DateComponentsFormatter()
    formatter.unitsStyle = .full
    formatter.allowedUnits = [.hour, .minute, .second]
    return formatter.string(from: max(0, seconds.isFinite ? seconds.rounded(.down) : 0)) ?? formatTime(seconds)
}
