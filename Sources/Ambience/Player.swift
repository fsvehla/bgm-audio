// Playback with AVPlayer.

import AVFoundation

@MainActor
final class Player: NSObject {
    let track: Track
    /// Called when playback reaches the end of the file.
    var onEnd: @MainActor () -> Void = {}
    private let av: AVPlayer

    init(track: Track) {
        self.track = track
        av = AVPlayer(url: URL(fileURLWithPath: track.path))
        super.init()
        NotificationCenter.default.addObserver(
            self, selector: #selector(playedToEnd), name: AVPlayerItem.didPlayToEndTimeNotification,
            object: av.currentItem)
    }

    /// Posted by AVFoundation on the thread that noticed the end.
    @objc nonisolated private func playedToEnd() {
        Task { @MainActor in self.onEnd() }
    }

    func play() { av.play() }
    func pause() { av.pause() }

    /// True while playing or waiting to play (buffering).
    var isPlaying: Bool { av.timeControlStatus != .paused }

    var position: Double {
        let seconds = av.currentTime().seconds
        return seconds.isFinite ? max(0, seconds) : 0
    }

    func seek(to seconds: Double) {
        let seconds = min(max(0, seconds), max(0, track.duration))
        // Exact seeks: chapter starts should land where they say.
        av.seek(
            to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero,
            toleranceAfter: .zero)
    }

    var volume: Float {
        get { av.volume }
        set { av.volume = min(max(0, newValue), 1) }
    }
}
