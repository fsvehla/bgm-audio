// Now Playing (Control Center, media keys, headphone controls).

import AppKit
import MediaPlayer

/// A command from the system's media controls.
enum Remote: Sendable {
    case play, pause, toggle, next, previous, skipForward, skipBackward
    case seek(Double)
}

@MainActor
final class NowPlaying {
    /// Registers handlers for the system's remote commands.
    init(handler: @escaping @MainActor (Remote) -> Void) {
        let center = MPRemoteCommandCenter.shared()
        // The system may call these off the main thread: nothing here touches the
        // app until the hop to the main actor.
        func add(_ command: MPRemoteCommand, _ remote: @escaping @Sendable (MPRemoteCommandEvent) -> Remote) {
            command.isEnabled = true
            let target: @Sendable (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus = { event in
                let remote = remote(event)
                Task { @MainActor in handler(remote) }
                return .success
            }
            command.addTarget(handler: target)
        }
        add(center.playCommand) { _ in .play }
        add(center.pauseCommand) { _ in .pause }
        add(center.togglePlayPauseCommand) { _ in .toggle }
        add(center.nextTrackCommand) { _ in .next }
        add(center.previousTrackCommand) { _ in .previous }
        add(center.skipForwardCommand) { _ in .skipForward }
        add(center.skipBackwardCommand) { _ in .skipBackward }
        add(center.changePlaybackPositionCommand) { event in
            .seek((event as? MPChangePlaybackPositionCommandEvent)?.positionTime ?? 0)
        }
    }

    /// The widget shows only one pair of skip buttons, and macOS prefers the seconds
    /// skip when both are enabled. So: chapter buttons when the file has chapters,
    /// otherwise seconds skip.
    func useChapterButtons(_ chapters: Bool) {
        let center = MPRemoteCommandCenter.shared()
        center.nextTrackCommand.isEnabled = chapters
        center.previousTrackCommand.isEnabled = chapters
        center.skipForwardCommand.isEnabled = !chapters
        center.skipBackwardCommand.isEnabled = !chapters
    }

    /// Publishes the current state. `artwork` is built once per track.
    func update(track: Track, artwork: MPMediaItemArtwork?, position: Double, playing: Bool) {
        let (title, album) = track.nowPlayingTitles(at: position)
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyPlaybackDuration: track.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0,
        ]
        if let album {
            info[MPMediaItemPropertyAlbumTitle] = album
        }
        if let artist = track.artist {
            info[MPMediaItemPropertyArtist] = artist
        }
        if let chapter = track.chapterIndex(at: position) {
            info[MPNowPlayingInfoPropertyChapterNumber] = chapter
            info[MPNowPlayingInfoPropertyChapterCount] = track.chapters.count
        }
        if let artwork {
            info[MPMediaItemPropertyArtwork] = artwork
        }
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = info
        center.playbackState = playing ? .playing : .paused
    }

    func clear() {
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = nil
        center.playbackState = .stopped
    }

    /// Cover art in the form Now Playing wants.
    nonisolated static func artwork(from data: Data) -> MPMediaItemArtwork? {
        guard let image = NSImage(data: data) else { return nil }
        // The system asks for the image on its own queue, so this closure must not
        // be tied to the main actor.
        return MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }
}
