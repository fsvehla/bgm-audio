// The app's behaviour: the open file, playback, persistence, microphone auto-pause
// and Now Playing. Views read from it and are told when something changed.

import Foundation
import MediaPlayer

/// Runs `body` on the main actor after `seconds`, unless the task is cancelled first.
@MainActor
func after(_ seconds: Double, _ body: @escaping @MainActor () -> Void) -> Task<Void, Never> {
    Task { @MainActor in
        try? await Task.sleep(for: .seconds(seconds))
        if !Task.isCancelled {
            body()
        }
    }
}

/// Why a file did not open: a sentence for the alert, and the detail under it.
struct OpenError: Equatable, Sendable {
    var message: String
    var detail: String
}

@MainActor
final class PlayerController {
    static let skipSeconds = 10.0
    /// On resume, rewind a little so playback doesn't restart mid-phrase.
    private static let resumeRewind = 3.0
    /// Wait this long after a microphone change before reacting, to ignore blips.
    private static let micDebounce = 1.5
    private static let saveEveryTicks = 5

    private(set) var state: AppState
    private(set) var player: Player?
    /// Index of the chapter being played.
    private(set) var chapter: Int?
    /// Bundle ID of the app that is currently recording, if any.
    private(set) var micApp: String?
    /// We paused because of the microphone, so we may resume when it stops.
    private(set) var autoPaused = false
    /// A file that could not be opened. The window shows it once, then clears it.
    private(set) var error: OpenError?
    /// A file is being read; `player` is nil until it is ready.
    private(set) var isLoading = false

    /// Called after every change the window should show.
    var onChange: @MainActor () -> Void = {}
    /// A file that is already being read (at launch). The next `open` uses it if it
    /// is the file to open.
    var preload: TrackPreload?

    private var nowPlaying: NowPlaying!
    private var mic: MicWatcher!
    private var artwork: MPMediaItemArtwork?
    private var micCheck: Task<Void, Never>?
    private var volumeSave: Task<Void, Never>?
    private var ticker: Timer?
    private var ticks = 0
    /// The saved position is out of date: the user seeked, or playback went past it.
    /// Until then we keep it, so the resume rewind doesn't pile up (a file opened and
    /// left again within a few seconds would otherwise lose 3 s per visit).
    private var moved = false
    /// Playback was started since the file was opened.
    private var played = false
    /// The saved position the file was opened with (0 when it started over).
    private var keepUntil = 0.0
    /// Counts opens, so a slow one can't replace a newer one.
    private var generation = 0

    init(state: AppState) {
        self.state = state
        nowPlaying = NowPlaying { [weak self] remote in self?.handle(remote) }
        mic = MicWatcher { [weak self] in self?.micChanged() }
        let ticker = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(ticker, forMode: .common)
        self.ticker = ticker
        // The first look at the microphone: shows who is recording. It pauses nothing.
        mic.start { [weak self] recording in
            guard let self else { return }
            micApp = recording
            LaunchTrace.mark("mic-ready")
            onChange()
        }
    }

    var isPlaying: Bool { player?.isPlaying ?? false }

    // MARK: Opening files

    /// Restores the last session (paused).
    func restore() {
        guard let entry = state.files.first, let path = entry.resolve() else { return }
        if path != entry.path {
            state.relocate(index: 0, to: path)
        }
        open(path, autoplay: false)
    }

    func open(_ path: String, autoplay: Bool) {
        open([path], autoplay: autoplay)
    }

    /// Several files at once (a Finder selection): all of them go into the recent
    /// list, in order, and the last one is opened.
    func open(_ paths: [String], autoplay: Bool) {
        let paths = paths.map(Files.canonical)
        guard let path = paths.last else { return }
        let preload = preload?.path == path ? preload : nil
        self.preload = nil
        record()
        player?.pause()
        player = nil
        generation += 1
        // Read while the app was launching: the window opens with the file in it.
        // Not when it is to play at once: starting playback waits for the audio
        // server, and the window should not wait with it.
        if !autoplay, paths.count == 1, let track = preload?.trackIfRead {
            LaunchTrace.mark("preloaded")
            finishOpen(
                path: path, track: track, artwork: track.artwork.flatMap(NowPlaying.artwork(from:)),
                autoplay: autoplay)
            return
        }
        isLoading = true
        let generation = generation
        Task {
            for other in paths.dropLast() {
                guard let track = await Track.load(path: other) else { continue }
                guard generation == self.generation else { return }
                self.state.touch(
                    path: other, title: track.title,
                    position: self.state.entry(for: other)?.position ?? 0, duration: track.duration)
                self.state.save()
            }
            let track = if let preload { await preload.track } else { await Track.load(path: path) }
            LaunchTrace.mark("load-end")
            let artwork = track?.artwork.flatMap(NowPlaying.artwork(from:))
            guard generation == self.generation else { return }
            self.isLoading = false
            self.finishOpen(path: path, track: track, artwork: artwork, autoplay: autoplay)
        }
    }

    private func finishOpen(path: String, track: Track?, artwork: MPMediaItemArtwork?, autoplay: Bool) {
        guard let track else {
            let name = URL(fileURLWithPath: path).lastPathComponent
            error = OpenError(
                message: "“\(name)” can’t be played.",
                detail: Files.isFile(path)
                    ? "Ambience can’t read this file as audio." : "The file is missing: \(path)")
            onChange()
            return
        }
        error = nil
        let player = Player(track: track)
        player.volume = state.volume
        // The player stops by itself at the end, usually between two ticks.
        player.onEnd = { [weak self, weak player] in
            if let player {
                self?.finished(player)
            }
        }

        let saved = state.entry(for: path)?.position ?? 0
        let resume = saved < track.duration - 5 ? max(0, saved - Self.resumeRewind) : 0
        player.seek(to: resume)

        self.artwork = artwork
        chapter = track.chapterIndex(at: resume)
        nowPlaying.useChapterButtons(!track.chapters.isEmpty)
        state.touch(path: path, title: track.title, position: saved, duration: track.duration)
        state.save()
        moved = false
        played = autoplay
        keepUntil = saved < track.duration - 5 ? saved : 0

        if autoplay {
            player.play()
            autoPaused = false
        }
        self.player = player
        publish(position: resume, playing: autoplay)
        onChange()
        LaunchTrace.mark("opened")
    }

    func openRecent(path: String) {
        guard let index = state.files.firstIndex(where: { $0.path == path }) else { return }
        let entry = state.files[index]
        guard let path = entry.resolve() else {
            error = OpenError(
                message: "“\(entry.title)” can’t be found.",
                detail: "The file was moved or deleted: \(entry.path)")
            onChange()
            return
        }
        if path != entry.path {
            state.relocate(index: index, to: path)
        }
        open(path, autoplay: true)
    }

    /// Takes a file out of the recent list. The open file stays.
    func forgetRecent(path: String) {
        guard path != player?.track.path else { return }
        state.remove(path: path)
        state.save()
        onChange()
    }

    /// Open Recent → Clear Menu: forgets every file except the open one.
    func clearRecent() {
        state.removeAll(except: player?.track.path)
        state.save()
        onChange()
    }

    /// The window has shown the error.
    func clearError() {
        error = nil
    }

    // MARK: Playback

    func play() {
        guard let player else { return }
        player.play()
        played = true
        autoPaused = false
        publish(playing: true)
        onChange()
    }

    func pause() {
        guard let player else { return }
        player.pause()
        autoPaused = false
        record()
        publish(playing: false)
        onChange()
    }

    func toggle() {
        if isPlaying { pause() } else { play() }
    }

    func seek(to seconds: Double) {
        guard let player else { return }
        let seconds = min(max(0, seconds), player.track.duration)
        player.seek(to: seconds)
        chapter = player.track.chapterIndex(at: seconds)
        moved = true
        record(at: seconds)
        publish(position: seconds, playing: player.isPlaying)
        onChange()
    }

    func skip(_ delta: Double) {
        if let player {
            seek(to: player.position + delta)
        }
    }

    func nextChapter() {
        guard let player else { return }
        let position = player.position
        if let next = player.track.chapters.first(where: { $0.start > position + 0.5 }) {
            seek(to: next.start)
        }
    }

    func previousChapter() {
        guard let player else { return }
        let position = player.position
        let chapters = player.track.chapters
        guard let i = player.track.chapterIndex(at: position) else {
            seek(to: 0)
            return
        }
        // Like a CD player: first go to the start of this chapter, then to the previous one.
        if position - chapters[i].start > 3 || i == 0 {
            seek(to: chapters[i].start)
        } else {
            seek(to: chapters[i - 1].start)
        }
    }

    /// Applies a volume change; saved once it stops changing (the slider fires per mouse move).
    func setVolume(_ volume: Float) {
        state.volume = min(max(0, volume), 1)
        player?.volume = state.volume
        volumeSave?.cancel()
        volumeSave = after(0.3) { [weak self] in self?.state.save() }
        onChange()
    }

    // MARK: Settings

    func setAppearance(_ appearance: Appearance) {
        state.appearance = appearance
        state.save()
        onChange()
    }

    func setTab(_ tab: Tab) {
        state.tab = tab
        state.save()
        onChange()
    }

    func toggleLoop() {
        state.looping.toggle()
        state.save()
        onChange()
    }

    func toggleMicAutoPause() {
        state.micAutoPause.toggle()
        state.save()
        if !state.micAutoPause && autoPaused {
            play()
        }
        evaluateMic()
    }

    /// Mini player on or off; `expandedHeight` is the full window's height to return to.
    func setCompact(_ compact: Bool, expandedHeight: Float?) {
        state.compact = compact
        if let expandedHeight {
            state.expandedHeight = expandedHeight
        }
        state.save()
        onChange()
    }

    func toggleFloatOnTop() {
        state.floatOnTop.toggle()
        state.save()
        onChange()
    }

    /// The window was closed: playback goes on, the position is on disk.
    func saveNow() {
        record()
        state.save()
    }

    /// Remembers the window frame.
    func setWindow(_ window: SavedWindow) {
        if state.window != window {
            state.window = window
            state.save()
        }
    }

    /// Before quitting.
    func shutDown() {
        record()
        state.save()
        nowPlaying.clear()
    }

    // MARK: Outside events

    private func handle(_ remote: Remote) {
        switch remote {
        case .play: play()
        case .pause: pause()
        case .toggle: toggle()
        case .next: nextChapter()
        case .previous: previousChapter()
        case .skipForward: skip(Self.skipSeconds)
        case .skipBackward: skip(-Self.skipSeconds)
        case .seek(let seconds): seek(to: seconds)
        }
    }

    private func micChanged() {
        mic.sync()
        micCheck?.cancel()
        micCheck = after(Self.micDebounce) { [weak self] in self?.evaluateMic() }
    }

    private func evaluateMic() {
        micApp = MicWatcher.recordingApp()
        if state.micAutoPause {
            if micApp != nil && isPlaying {
                pause()
                autoPaused = true
            } else if micApp == nil && autoPaused {
                play()
            }
        }
        onChange()
    }

    private func tick() {
        guard let player, player.isPlaying else { return }
        let position = player.position
        let duration = player.track.duration

        if position >= duration - 0.3 {
            finished(player)
            return
        }

        let current = player.track.chapterIndex(at: position)
        if current != chapter {
            chapter = current
            publish(position: position, playing: true)
        }

        ticks += 1
        if ticks % Self.saveEveryTicks == 0 {
            record()
        }
        onChange()
    }

    /// The end of the file: start over, playing on when looping.
    private func finished(_ player: Player) {
        guard player === self.player else { return }
        if state.looping {
            seek(to: 0)
            player.play()
            publish(position: 0, playing: true)
            onChange()
        } else {
            pause()
            seek(to: 0)
        }
    }

    /// Saves the current file's position.
    private func record() {
        guard let player else { return }
        let position = player.position
        if !moved {
            guard played, position >= keepUntil else { return }
            moved = true
        }
        record(at: position)
    }

    private func record(at position: Double) {
        guard let track = player?.track else { return }
        state.touch(path: track.path, title: track.title, position: position, duration: track.duration)
        state.save()
    }

    private func publish(position: Double? = nil, playing: Bool) {
        guard let player else { return }
        nowPlaying.update(
            track: player.track, artwork: artwork, position: position ?? player.position,
            playing: playing)
    }
}
