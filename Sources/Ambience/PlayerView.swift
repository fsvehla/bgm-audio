// The upper part of the window: artwork, titles, progress bar, transport buttons
// and the volume row.

import AppKit

@MainActor
final class PlayerView: NSView {
    private let controller: PlayerController
    /// The chevron button: switch between the full window and the mini player.
    var onToggleCompact: () -> Void = {}
    var onOpen: () -> Void = {}

    private let artwork = ArtworkView()
    private let titleLabel = label(style: .title2, weight: .semibold)
    private let subtitleLabel = label(style: .callout, color: .secondaryLabelColor, truncate: .byTruncatingMiddle)
    private let progress = TrackingSlider()
    private let markers = MarkerOverlay()
    private let elapsedLabel = label(style: .callout, digits: true, color: .secondaryLabelColor)
    private let remainingLabel = label(style: .callout, digits: true, color: .secondaryLabelColor)
    private var previousButton: NSButton!
    private var playButton: NSButton!
    private var nextButton: NSButton!
    private var loopButton: NSButton!
    private var compactButton: NSButton!
    private let micLabel = label(style: .callout, color: .secondaryLabelColor)
    private let volume = TrackingSlider()
    private var options: NSView!
    private var playing: NSStackView!
    private var placeholder: PlaceholderView!
    /// What the play button and the mini player toggle show now; nil before the first refresh.
    private var shownPlaying: Bool?
    private var shownCompact: Bool?

    init(controller: PlayerController) {
        self.controller = controller
        super.init(frame: .zero)
        build()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func build() {
        // Header: artwork, title over subtitle.
        titleLabel.cell?.truncatesLastVisibleLine = true
        let titles = stack(.vertical, spacing: 4, alignment: .leading, [titleLabel, subtitleLabel])
        let header = stack(.horizontal, spacing: 12, alignment: .centerY, [artwork, titles])

        // Progress bar: click to seek, drag to scrub; chapter marks on top.
        progress.minValue = 0
        progress.maxValue = 1
        progress.isContinuous = true
        progress.target = self
        progress.action = #selector(scrubbed)
        progress.setAccessibilityLabel("Position")
        markers.slider = progress
        // Above the slider, not inside it: the slider draws its knob in views of its own.
        let scrubber = NSView()
        for view in [progress, markers] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            scrubber.addSubview(view)
        }
        remainingLabel.alignment = .right
        let times = NSView()
        for view in [elapsedLabel, remainingLabel] {
            view.translatesAutoresizingMaskIntoConstraints = false
            times.addSubview(view)
        }
        let bar = stack(.vertical, spacing: 4, alignment: .leading, [scrubber, times])

        // Loop at the left, transport buttons in the middle, the mini player toggle
        // at the right. Plain symbols, as in the system's players.
        let small = NSSize(width: 36, height: 32)
        previousButton = symbolButton(
            "backward.end.fill", size: 15, box: small, tooltip: "Previous Chapter", target: self,
            action: #selector(previousChapter))
        let back = symbolButton(
            "gobackward.10", size: 19, box: small, tooltip: "Back 10 Seconds", target: self,
            action: #selector(skipBack))
        playButton = symbolButton(
            "play.fill", size: 28, box: NSSize(width: 48, height: 36), tooltip: "Play", target: self,
            action: #selector(togglePlay))
        let forward = symbolButton(
            "goforward.10", size: 19, box: small, tooltip: "Forward 10 Seconds", target: self,
            action: #selector(skipForward))
        nextButton = symbolButton(
            "forward.end.fill", size: 15, box: small, tooltip: "Next Chapter", target: self,
            action: #selector(nextChapter))
        let transport = stack(.horizontal, spacing: 6, alignment: .centerY, [
            previousButton, back, playButton, forward, nextButton,
        ])
        loopButton = symbolButton(
            "repeat", size: 15, box: small, tooltip: "Loop", target: self, action: #selector(toggleLoop))
        compactButton = symbolButton(
            "arrow.down.right.and.arrow.up.left", size: 14, box: small, tooltip: "Mini Player",
            target: self, action: #selector(toggleCompact))
        compactButton.contentTintColor = .secondaryLabelColor
        let controls = NSView()
        for view in [loopButton!, transport, compactButton!] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            controls.addSubview(view)
        }
        // Centred while there is room; in a narrow window the side buttons keep their place.
        let centred = transport.centerXAnchor.constraint(equalTo: controls.centerXAnchor)
        centred.priority = .defaultHigh

        // Options: who is using the microphone (only while someone is), and the volume.
        volume.minValue = 0
        volume.maxValue = 1
        volume.isContinuous = true
        volume.controlSize = .small
        volume.target = self
        volume.action = #selector(volumeChanged)
        volume.setAccessibilityLabel("Volume")
        let volumeRow = stack(.horizontal, spacing: 6, alignment: .centerY, [
            symbolView("speaker.fill", size: 11), volume, symbolView("speaker.wave.3.fill", size: 11),
        ])
        let optionsRow = NSView()
        for view in [micLabel, volumeRow] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            optionsRow.addSubview(view)
        }
        options = optionsRow

        playing = stack(.vertical, spacing: 12, alignment: .leading, [header, bar, controls, optionsRow])
        placeholder = PlaceholderView(target: self, action: #selector(open))
        for view in [playing!, placeholder!] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }

        var constraints = [
            progress.leadingAnchor.constraint(equalTo: scrubber.leadingAnchor),
            progress.trailingAnchor.constraint(equalTo: scrubber.trailingAnchor),
            progress.topAnchor.constraint(equalTo: scrubber.topAnchor),
            progress.bottomAnchor.constraint(equalTo: scrubber.bottomAnchor),
            markers.leadingAnchor.constraint(equalTo: progress.leadingAnchor),
            markers.trailingAnchor.constraint(equalTo: progress.trailingAnchor),
            markers.topAnchor.constraint(equalTo: progress.topAnchor),
            markers.bottomAnchor.constraint(equalTo: progress.bottomAnchor),

            elapsedLabel.leadingAnchor.constraint(equalTo: times.leadingAnchor),
            elapsedLabel.topAnchor.constraint(equalTo: times.topAnchor),
            elapsedLabel.bottomAnchor.constraint(equalTo: times.bottomAnchor),
            remainingLabel.trailingAnchor.constraint(equalTo: times.trailingAnchor),
            remainingLabel.firstBaselineAnchor.constraint(equalTo: elapsedLabel.firstBaselineAnchor),

            // As tall as the artwork box whatever the cover's shape, so the mini
            // player has one height for every file.
            header.heightAnchor.constraint(greaterThanOrEqualToConstant: ArtworkView.box.height),
            centred,
            transport.topAnchor.constraint(equalTo: controls.topAnchor),
            transport.bottomAnchor.constraint(equalTo: controls.bottomAnchor),
            transport.leadingAnchor.constraint(greaterThanOrEqualTo: loopButton.trailingAnchor, constant: 8),
            transport.trailingAnchor.constraint(lessThanOrEqualTo: compactButton.leadingAnchor, constant: -8),
            // The symbols line up with the edges of the rows above and below.
            loopButton.leadingAnchor.constraint(equalTo: controls.leadingAnchor, constant: -8),
            loopButton.centerYAnchor.constraint(equalTo: controls.centerYAnchor),
            compactButton.trailingAnchor.constraint(equalTo: controls.trailingAnchor, constant: 8),
            compactButton.centerYAnchor.constraint(equalTo: controls.centerYAnchor),

            volumeRow.trailingAnchor.constraint(equalTo: optionsRow.trailingAnchor),
            volumeRow.topAnchor.constraint(equalTo: optionsRow.topAnchor),
            volumeRow.bottomAnchor.constraint(equalTo: optionsRow.bottomAnchor),
            volume.widthAnchor.constraint(equalToConstant: 100),
            micLabel.leadingAnchor.constraint(equalTo: optionsRow.leadingAnchor),
            micLabel.centerYAnchor.constraint(equalTo: optionsRow.centerYAnchor),
            micLabel.trailingAnchor.constraint(lessThanOrEqualTo: volumeRow.leadingAnchor, constant: -12),

            playing.topAnchor.constraint(equalTo: topAnchor),
            playing.leadingAnchor.constraint(equalTo: leadingAnchor),
            playing.trailingAnchor.constraint(equalTo: trailingAnchor),
            placeholder.topAnchor.constraint(equalTo: topAnchor),
            placeholder.leadingAnchor.constraint(equalTo: leadingAnchor),
            placeholder.trailingAnchor.constraint(equalTo: trailingAnchor),
        ]
        // Rows span the full width.
        for row in [header, bar, scrubber, times, controls, optionsRow] as [NSView] {
            constraints.append(row.widthAnchor.constraint(equalTo: playing.widthAnchor))
        }
        // The view is as tall as whichever of the two is showing.
        playingBottom = playing.bottomAnchor.constraint(equalTo: bottomAnchor)
        placeholderBottom = placeholder.bottomAnchor.constraint(equalTo: bottomAnchor)
        // Until the first file is read neither shows, and the view has no height.
        let empty = heightAnchor.constraint(equalToConstant: 0)
        empty.priority = .init(1)
        constraints.append(empty)
        NSLayoutConstraint.activate(constraints)
        playing.isHidden = true
        placeholder.isHidden = true
    }

    private var playingBottom: NSLayoutConstraint!
    private var placeholderBottom: NSLayoutConstraint!

    /// Shows the controller's current state.
    func refresh() {
        // While a file is being read, keep what is on screen.
        guard !controller.isLoading else { return }
        let player = controller.player
        playing.isHidden = player == nil
        placeholder.isHidden = player != nil
        placeholderBottom.isActive = player == nil
        playingBottom.isActive = player != nil
        guard let player else { return }

        let track = player.track
        let compact = controller.state.compact
        let position = player.position
        let chapterTitle = controller.chapter.map { track.chapters[$0].shortTitle }.flatMap {
            $0.isEmpty ? nil : $0
        }

        artwork.setArtwork(track.artwork)
        // The mini player has room for one line only.
        titleLabel.maximumNumberOfLines = compact ? 1 : 2
        titleLabel.lineBreakMode = compact ? .byTruncatingTail : .byWordWrapping
        titleLabel.stringValue = chapterTitle ?? track.title
        // Under a chapter title: the file. Otherwise the artist, if any.
        let subtitle = controller.chapter != nil ? track.title : track.artist
        subtitleLabel.stringValue = subtitle ?? ""
        subtitleLabel.isHidden = subtitle == nil

        if progress.isSettled {
            progress.doubleValue = min(max(0, position / track.duration), 1)
        }
        markers.markers = track.chapters.dropFirst().map { $0.start / track.duration }
        markers.knobPosition = progress.doubleValue
        elapsedLabel.stringValue = formatTime(position)
        remainingLabel.stringValue = "−" + formatTime(track.duration - position)
        progress.setAccessibilityValueDescription(
            "\(spokenTime(position)) of \(spokenTime(track.duration))")

        let hasChapters = !track.chapters.isEmpty
        previousButton.isHidden = !hasChapters
        nextButton.isHidden = !hasChapters
        let isPlaying = player.isPlaying
        if isPlaying != shownPlaying {
            shownPlaying = isPlaying
            playButton.image = symbol(isPlaying ? "pause.fill" : "play.fill", size: 28)
            playButton.toolTip = isPlaying ? "Pause" : "Play"
            playButton.setAccessibilityLabel(playButton.toolTip)
        }
        if compact != shownCompact {
            shownCompact = compact
            compactButton.image = symbol(
                compact ? "arrow.up.left.and.arrow.down.right" : "arrow.down.right.and.arrow.up.left",
                size: 14)
            compactButton.toolTip = compact ? "Full Window" : "Mini Player"
            compactButton.setAccessibilityLabel(compactButton.toolTip)
        }
        let looping = controller.state.looping
        loopButton.contentTintColor = looping ? .controlAccentColor : .secondaryLabelColor
        loopButton.toolTip = looping ? "Loop: On" : "Loop: Off"
        loopButton.setAccessibilityValue(looping ? "on" : "off")

        options.isHidden = compact
        // Shown only while another app uses the microphone.
        if let app = controller.micApp {
            let name = appName(bundleID: app)
            micLabel.stringValue =
                controller.autoPaused
                ? "Paused: \(name) is using the microphone" : "\(name) is using the microphone"
            micLabel.toolTip = micLabel.stringValue
        }
        micLabel.isHidden = controller.micApp == nil
        if !volume.isDragging {
            volume.floatValue = controller.state.volume
        }
        volume.setAccessibilityValueDescription("\(Int((controller.state.volume * 100).rounded())) percent")
    }

    @objc private func scrubbed() {
        markers.knobPosition = progress.doubleValue
        if let duration = controller.player?.track.duration {
            controller.seek(to: progress.doubleValue * duration)
        }
    }

    @objc private func volumeChanged() { controller.setVolume(volume.floatValue) }
    @objc private func togglePlay() { controller.toggle() }
    @objc private func skipBack() { controller.skip(-PlayerController.skipSeconds) }
    @objc private func skipForward() { controller.skip(PlayerController.skipSeconds) }
    @objc private func previousChapter() { controller.previousChapter() }
    @objc private func nextChapter() { controller.nextChapter() }
    @objc private func toggleLoop() { controller.toggleLoop() }
    @objc private func toggleCompact() { onToggleCompact() }
    @objc private func open() { onOpen() }
}
