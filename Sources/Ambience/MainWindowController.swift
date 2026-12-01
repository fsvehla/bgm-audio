// The window: layout of its parts, the mini player, the blurred backdrop, file
// drops and remembering the frame.

import AppKit
import UniformTypeIdentifiers

@MainActor
final class MainWindowController: NSObject, NSWindowDelegate {
    static let defaultSize = NSSize(width: 440, height: 620)
    /// Fits the controls row: loop, transport buttons, the mini player toggle and padding.
    static let minimumSize = NSSize(width: 392, height: 200)
    /// Room for the traffic lights: the content runs under the title bar.
    private static let topInset: CGFloat = 46
    private static let padding: CGFloat = 16
    /// Wait this long after the window stops moving before saving its frame.
    private static let saveDelay = 0.5

    let window: NSWindow
    private let controller: PlayerController
    private let root: RootView
    private let playerView: PlayerView
    private let listsView: ListsView
    private var content: NSStackView!
    private var fullBottom: NSLayoutConstraint!
    private var compactBottom: NSLayoutConstraint!
    private var frameSave: Task<Void, Never>?
    private var restoredMode = WindowMode.windowed
    /// Frame changes count from when the window is on screen, not while it is set up.
    private var tracksFrame = false
    private var shownBefore = false

    init(controller: PlayerController) {
        self.controller = controller
        let (frame, mode) = Self.restoredFrame(controller.state.window)
        restoredMode = mode
        window = NSWindow(
            contentRect: frame,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        root = RootView()
        playerView = PlayerView(controller: controller)
        listsView = ListsView(controller: controller)
        super.init()

        window.title = "Ambience"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        // A small player has no use for a screen of its own: the green button zooms
        // to fit the content instead.
        window.collectionBehavior = [.fullScreenNone]
        // Dragged by any empty spot, like the system's mini players.
        window.isMovableByWindowBackground = true
        // The Window menu has an item of its own for the one window.
        window.isExcludedFromWindowsMenu = true
        // Tab reaches every control when Full Keyboard Access is on.
        window.autorecalculatesKeyViewLoop = true
        window.contentMinSize = Self.minimumSize
        window.delegate = self
        window.contentView = root
        // The content view is the full frame, so this is the saved frame exactly.
        window.setFrame(frame, display: false)

        content = stack(.vertical, spacing: 16, alignment: .leading, [playerView, listsView])
        content.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(content)
        fullBottom = content.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -Self.padding)
        compactBottom = content.bottomAnchor.constraint(
            lessThanOrEqualTo: root.bottomAnchor, constant: -Self.padding)
        // Weaker than the window holding its size (500): the content never resizes
        // the window, and a window too short for it clips at the bottom.
        fullBottom.priority = .init(490)
        compactBottom.priority = .init(490)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: root.topAnchor, constant: Self.topInset),
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Self.padding),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Self.padding),
            playerView.widthAnchor.constraint(equalTo: content.widthAnchor),
            listsView.widthAnchor.constraint(equalTo: content.widthAnchor),
        ])
        playerView.setContentHuggingPriority(.required, for: .vertical)

        playerView.onToggleCompact = { [weak self] in self?.toggleCompact() }
        playerView.onOpen = { [weak self] in self?.promptOpen() }
        root.onDrop = { [weak self] path in self?.controller.open(path, autoplay: true) }
        root.onArrow = { [weak self] event in self?.listsView.takeKey(event) }
        controller.onChange = { [weak self] in self?.refresh() }
        NotificationCenter.default.addObserver(
            self, selector: #selector(systemColorsChanged),
            name: NSColor.systemColorsDidChangeNotification, object: nil)
        refresh()
    }

    /// Brings the window up: at launch, and again after it was closed.
    func show() {
        window.makeKeyAndOrderFront(nil)
        guard !shownBefore else { return }
        shownBefore = true
        // The keys are for playback until the list is clicked or an arrow asks for it.
        window.makeFirstResponder(root)
        if restoredMode == .maximized {
            window.zoom(nil)
        }
        DispatchQueue.main.async { self.tracksFrame = true }
    }

    /// Shows the controller's current state.
    private func refresh() {
        let compact = controller.state.compact
        if compact {
            listsView.resignKeyboard(to: root)
        }
        listsView.isHidden = compact
        // Full window: the lists fill the rest. Mini player: nothing below the controls.
        if compact {
            fullBottom.isActive = false
            compactBottom.isActive = true
        } else {
            compactBottom.isActive = false
            fullBottom.isActive = true
        }
        if root.isTranslucent != compact || window.isOpaque == compact {
            root.isTranslucent = compact
            window.isOpaque = !compact
            window.backgroundColor = compact ? .clear : .windowBackgroundColor
        }
        let level: NSWindow.Level = controller.state.floatOnTop ? .floating : .normal
        if window.level != level {
            window.level = level
        }
        playerView.refresh()
        if !compact {
            listsView.refresh()
        }
        fitHeight()
        if let error = controller.error {
            controller.clearError()
            present(error)
        }
    }

    @objc private func systemColorsChanged() {
        root.needsDisplay = true
        refresh()
    }

    /// A file that would not open: an alert on the window.
    private func present(_ error: OpenError) {
        if !window.isVisible || window.isMiniaturized {
            window.makeKeyAndOrderFront(nil)
        }
        guard window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = error.message
        alert.informativeText = error.detail
        alert.beginSheetModal(for: window)
    }

    // MARK: Actions

    func promptOpen() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        // Audio and video: AVFoundation plays the sound of an .mp4 or .mov too.
        panel.allowedContentTypes = [.audiovisualContent]
        panel.prompt = "Open"
        if controller.state.floatOnTop {
            // Otherwise the panel could open underneath the floating player.
            panel.level = .modalPanel
        }
        panel.begin { [weak self] response in
            if response == .OK, let url = panel.url {
                self?.controller.open(url.path, autoplay: true)
            }
        }
    }

    func setAppearance(_ appearance: Appearance) {
        controller.setAppearance(appearance)
        Self.apply(appearance)
    }

    /// The View menu choice, for the whole app (title bar and Sparkle too).
    static func apply(_ appearance: Appearance) {
        NSApp.appearance =
            switch appearance {
            case .system: nil
            case .light: NSAppearance(named: .aqua)
            case .dark: NSAppearance(named: .darkAqua)
            }
    }

    /// Height of the mini player: title bar inset, header, progress, controls.
    private var compactHeight: CGFloat {
        root.layoutSubtreeIfNeeded()
        return max(
            Self.minimumSize.height,
            Self.topInset + playerView.fittingSize.height + Self.padding)
    }

    /// The mini player has one height: it can be made wider, not taller. The full
    /// window is free again.
    private func fitHeight() {
        guard controller.state.compact else {
            if window.contentMaxSize.height != .greatestFiniteMagnitude {
                window.contentMinSize = Self.minimumSize
                window.contentMaxSize = NSSize(
                    width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
            }
            return
        }
        // While a file is being read the player shows nothing to measure.
        guard !controller.isLoading else { return }
        let height = compactHeight
        if window.contentMinSize.height != height || window.contentMaxSize.height != height {
            window.contentMinSize = NSSize(width: Self.minimumSize.width, height: height)
            window.contentMaxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: height)
        }
        if abs(window.frame.height - height) > 0.5 {
            resize(height: height)
        }
    }

    /// Switches between the full window and the mini player, resizing the window.
    func toggleCompact() {
        if controller.state.compact {
            controller.setCompact(false, expandedHeight: nil)
            resize(height: CGFloat(controller.state.expandedHeight ?? Float(Self.defaultSize.height)))
        } else {
            // The refresh that follows gives the window the mini player's height.
            controller.setCompact(true, expandedHeight: Float(window.frame.height))
        }
    }

    /// The top-left corner stays where it is.
    private func resize(height: CGFloat) {
        var frame = window.frame
        frame.origin.y += frame.height - height
        frame.size.height = height
        window.setFrame(frame, display: true, animate: false)
    }

    /// Zoom (the green button, Window → Zoom): as tall as the content needs, so
    /// every chapter or recent file shows, within the screen. The width stays.
    func windowWillUseStandardFrame(_ window: NSWindow, defaultFrame newFrame: NSRect) -> NSRect {
        var frame = window.frame
        guard !controller.state.compact else { return frame }
        root.layoutSubtreeIfNeeded()
        let ideal =
            Self.topInset + playerView.fittingSize.height + content.spacing + listsView.idealHeight
            + Self.padding
        let height = min(max(ideal.rounded(.up), Self.minimumSize.height), newFrame.height)
        frame.origin.y = max(newFrame.minY, frame.maxY - height)
        frame.size.height = height
        return frame
    }

    /// Closing does not quit: playback goes on. The position is saved as on quit.
    func windowWillClose(_ notification: Notification) {
        controller.saveNow()
    }

    // MARK: Window frame

    func windowDidMove(_ notification: Notification) { frameChanged() }
    func windowDidResize(_ notification: Notification) { frameChanged() }
    func windowDidChangeScreen(_ notification: Notification) { frameChanged() }

    /// Remembers the window frame; saved once the window stops moving.
    private func frameChanged() {
        guard tracksFrame else { return }
        frameSave?.cancel()
        frameSave = after(Self.saveDelay) { [weak self] in self?.saveFrame() }
    }

    private func saveFrame() {
        if let saved = savedFrame(mode: .windowed) {
            controller.setWindow(saved)
        }
    }

    /// The frame relative to its display, y counting down from the display's top.
    private func savedFrame(mode: WindowMode) -> SavedWindow? {
        guard let screen = window.screen else { return nil }
        let frame = window.frame
        let display = screen.frame
        return SavedWindow(
            display: Self.uuid(of: screen),
            x: Float(frame.minX - display.minX),
            y: Float(display.height - frame.minY - frame.height + display.minY),
            width: Float(frame.width), height: Float(frame.height), mode: mode)
    }

    /// The saved frame if its title bar is still on a connected display, otherwise
    /// a centred window (of the saved size, or the default size without a saved frame).
    private static func restoredFrame(_ saved: SavedWindow?) -> (NSRect, WindowMode) {
        let primary = NSScreen.screens.first?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        func centred(_ size: NSSize, in display: NSRect) -> NSRect {
            NSRect(
                x: display.midX - size.width / 2, y: display.midY - size.height / 2,
                width: size.width, height: size.height)
        }
        guard let saved else {
            return (centred(defaultSize, in: primary), .windowed)
        }
        // The saved display, or the main one when it is gone (or wasn't recorded).
        let display =
            saved.display.flatMap { id in NSScreen.screens.first { uuid(of: $0) == id } }?.frame
            ?? primary
        // Saved by an older version with a smaller minimum width.
        let size = NSSize(
            width: max(CGFloat(saved.width), minimumSize.width), height: CGFloat(saved.height))
        let (x, y) = (CGFloat(saved.x), CGFloat(saved.y))
        // A point inside the title bar must be on the display, so the window can be dragged.
        let grab = NSPoint(x: x + 60, y: y + 12)
        let onDisplay = NSRect(origin: .zero, size: display.size).contains(grab)
        let frame =
            onDisplay
            ? NSRect(
                x: display.minX + x, y: display.minY + display.height - y - size.height,
                width: size.width, height: size.height)
            : centred(size, in: display)
        return (frame, saved.mode)
    }

    /// The display's UUID, in lowercase as the earlier versions wrote it.
    private static func uuid(of screen: NSScreen) -> String? {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        guard let number = screen.deviceDescription[key] as? NSNumber,
            let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue(),
            let string = CFUUIDCreateString(nil, uuid) as String?
        else { return nil }
        return string.lowercased()
    }
}

/// The window's background and drop target. The full window is opaque. In the mini
/// player the desktop shows through: on macOS 26 and later through the system glass,
/// before that blurred under a tint of the window colour.
@MainActor
final class RootView: NSView {
    var onDrop: (String) -> Void = { _ in }
    /// ↑ or ↓ pressed while no control had the keyboard.
    var onArrow: (NSEvent) -> Void = { _ in }
    var isTranslucent = false {
        didSet {
            if isTranslucent != oldValue {
                backdrop.isHidden = !isTranslucent
                tint.alpha = isTranslucent ? (hasGlass ? 0 : 0.8) : 1
            }
        }
    }

    private let backdrop: NSView
    private let hasGlass: Bool
    private let tint = TintView()
    private let dropRing = DropRing()

    init() {
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.style = .regular
            backdrop = glass
            hasGlass = true
        } else {
            let blur = NSVisualEffectView()
            blur.material = .underWindowBackground
            blur.blendingMode = .behindWindow
            // Also while the window is inactive.
            blur.state = .active
            backdrop = blur
            hasGlass = false
        }
        super.init(frame: .zero)
        updateGlassTint()
        backdrop.isHidden = true
        dropRing.isHidden = true
        for view in [backdrop, tint, dropRing] as [NSView] {
            view.autoresizingMask = [.width, .height]
            view.frame = bounds
            addSubview(view)
        }
        registerForDraggedTypes([.fileURL])
    }

    /// The ring stays above whatever the window puts in.
    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        if subview !== dropRing, subviews.last !== dropRing {
            addSubview(dropRing, positioned: .above, relativeTo: nil)
        }
    }

    // The window's resting first responder: keys nobody else wants pass through
    // here on their way to the menus.
    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { false }

    override func keyDown(with event: NSEvent) {
        let plain = event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
        if plain, event.keyCode == 125 || event.keyCode == 126 {
            onArrow(event)
        } else {
            super.keyDown(with: event)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateGlassTint()
    }

    /// Plain glass is too clear over busy desktops; tinted toward the window colour
    /// it looks frosted, like the system's own mini players.
    private func updateGlassTint() {
        guard #available(macOS 26.0, *), let glass = backdrop as? NSGlassEffectView else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            glass.tintColor = NSColor.windowBackgroundColor.withAlphaComponent(0.6)
        }
    }

    /// The first audio or video file of a drag; other files are not for this app.
    private func droppedPath(_ sender: NSDraggingInfo) -> String? {
        let urls = sender.draggingPasteboard.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        return urls?.first(where: Self.isMedia)?.path
    }

    static func isMedia(_ url: URL) -> Bool {
        let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType
        return type?.conforms(to: .audiovisualContent) ?? false
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let accepted = droppedPath(sender) != nil
        dropRing.isHidden = !accepted
        return accepted ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        dropRing.isHidden = true
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        dropRing.isHidden = true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        dropRing.isHidden = true
        guard let path = droppedPath(sender) else { return false }
        onDrop(path)
        return true
    }
}

/// Shown while an audio file is dragged over the window: a ring in the accent colour.
private final class DropRing: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 5, dy: 5), xRadius: 12, yRadius: 12)
        path.lineWidth = 3
        NSColor.controlAccentColor.setStroke()
        path.stroke()
    }
}

/// The window colour, at `alpha`.
private final class TintView: NSView {
    var alpha: CGFloat = 1 {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.withAlphaComponent(alpha).setFill()
        bounds.fill()
    }
}
