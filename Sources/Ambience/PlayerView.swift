// The upper part of the window: artwork, titles, progress bar, transport buttons
// and the options row.

import AppKit

@MainActor
final class PlayerView: NSView {
    private let controller: PlayerController
    /// The chevron button: switch between the full window and the mini player.
    var onToggleCompact: () -> Void = {}
    var onOpen: () -> Void = {}

    private let artwork = ArtworkView()
    private let titleLabel = label(size: 16, weight: .semibold)
    private let subtitleLabel = label(size: 12, color: .secondaryLabelColor, truncate: .byTruncatingMiddle)
    private let progress = TrackingSlider()
    private let markers = MarkerOverlay()
    private let elapsedLabel = label(size: 12, color: .secondaryLabelColor)
    private let remainingLabel = label(size: 12, color: .secondaryLabelColor)
    private var previousButton: NSButton!
    private var playButton: NSButton!
    private var nextButton: NSButton!
    private var compactButton: NSButton!
    private let loopSwitch = NSSwitch()
    private let micSwitch = NSSwitch()
    private let micLabel = label(size: 12)
    private let volume = TrackingSlider()
    private var options: NSView!
    private var playing: NSStackView!
    private var placeholder: PlaceholderView!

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

        // Transport buttons in the middle, the mini player toggle at the right.
        previousButton = button(
            symbol: "backward.end.fill", tooltip: "Previous chapter", target: self,
            action: #selector(previousChapter))
        let back = button(title: "−10s", target: self, action: #selector(skipBack))
        playButton = button(title: "Play", target: self, action: #selector(togglePlay))
        playButton.bezelColor = .controlAccentColor
        playButton.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        let forward = button(title: "+10s", target: self, action: #selector(skipForward))
        nextButton = button(
            symbol: "forward.end.fill", tooltip: "Next chapter", target: self,
            action: #selector(nextChapter))
        let transport = stack(.horizontal, spacing: 8, alignment: .centerY, [
            previousButton, back, playButton, forward, nextButton,
        ])
        compactButton = button(
            symbol: "chevron.up", tooltip: "Mini player", target: self, action: #selector(toggleCompact))
        compactButton.isBordered = false
        compactButton.contentTintColor = .secondaryLabelColor
        let controls = NSView()
        for view in [transport, compactButton!] {
            view.translatesAutoresizingMaskIntoConstraints = false
            controls.addSubview(view)
        }
        // Centred while there is room; in a narrow window the toggle keeps its place.
        let centred = transport.centerXAnchor.constraint(equalTo: controls.centerXAnchor)
        centred.priority = .defaultHigh

        // Options: loop, microphone auto-pause, volume.
        for (control, action) in [(loopSwitch, #selector(toggleLoop)), (micSwitch, #selector(toggleMic))] {
            control.controlSize = .small
            control.target = self
            control.action = action
            control.refusesFirstResponder = true
        }
        loopSwitch.setAccessibilityLabel("Loop")
        micSwitch.setAccessibilityLabel("Pause when mic is in use")
        let loopLabel = label("Loop", size: 12)
        loopLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        volume.minValue = 0
        volume.maxValue = 1
        volume.isContinuous = true
        volume.controlSize = .small
        volume.target = self
        volume.action = #selector(volumeChanged)
        volume.setAccessibilityLabel("Volume")
        let volumeLabel = label("Vol", size: 12, color: .secondaryLabelColor)
        volumeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        let switches = stack(.horizontal, spacing: 6, alignment: .centerY, [
            loopSwitch, loopLabel, micSwitch, micLabel,
        ])
        switches.setCustomSpacing(16, after: loopLabel)
        let volumeRow = stack(.horizontal, spacing: 8, alignment: .centerY, [volumeLabel, volume])
        let optionsRow = NSView()
        for view in [switches, volumeRow] {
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
            transport.leadingAnchor.constraint(greaterThanOrEqualTo: controls.leadingAnchor),
            transport.trailingAnchor.constraint(lessThanOrEqualTo: compactButton.leadingAnchor, constant: -8),
            compactButton.trailingAnchor.constraint(equalTo: controls.trailingAnchor),
            compactButton.centerYAnchor.constraint(equalTo: controls.centerYAnchor),
            compactButton.widthAnchor.constraint(equalToConstant: 32),
            playButton.widthAnchor.constraint(equalToConstant: 88),

            switches.leadingAnchor.constraint(equalTo: optionsRow.leadingAnchor),
            switches.topAnchor.constraint(equalTo: optionsRow.topAnchor),
            switches.bottomAnchor.constraint(equalTo: optionsRow.bottomAnchor),
            switches.trailingAnchor.constraint(lessThanOrEqualTo: volumeRow.leadingAnchor, constant: -12),
            volumeRow.trailingAnchor.constraint(equalTo: optionsRow.trailingAnchor),
            volumeRow.centerYAnchor.constraint(equalTo: optionsRow.centerYAnchor),
            volume.widthAnchor.constraint(equalToConstant: 90),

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
        remainingLabel.stringValue = "-" + formatTime(track.duration - position)

        let hasChapters = !track.chapters.isEmpty
        previousButton.isHidden = !hasChapters
        nextButton.isHidden = !hasChapters
        playButton.title = player.isPlaying ? "Pause" : "Play"
        compactButton.image = NSImage(
            systemSymbolName: compact ? "chevron.down" : "chevron.up",
            accessibilityDescription: nil)
        compactButton.toolTip = compact ? "Show everything" : "Mini player"
        compactButton.setAccessibilityLabel(compactButton.toolTip)

        options.isHidden = compact
        loopSwitch.state = controller.state.looping ? .on : .off
        micSwitch.state = controller.state.micAutoPause ? .on : .off
        micLabel.stringValue =
            switch (controller.micApp, controller.autoPaused) {
            case (let app?, true): "Paused: mic in use by \(app)"
            case (let app?, false): "Mic in use by \(app)"
            default: "Pause when mic is in use"
            }
        if !volume.isDragging {
            volume.floatValue = controller.state.volume
        }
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
    @objc private func toggleMic() { controller.toggleMicAutoPause() }
    @objc private func toggleCompact() { onToggleCompact() }
    @objc private func open() { onOpen() }
}
