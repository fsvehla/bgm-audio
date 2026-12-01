// App setup: the menu bar, files handed over by the system, launch and quit.

import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSMenuDelegate {
    private static let appName = "Ambience"

    /// The state as it was saved. The controller takes it over.
    private let savedState = AppState.load()
    /// The file this launch will most likely show, read while AppKit starts up.
    private var preload: TrackPreload?
    private var controller: PlayerController!
    private var windowController: MainWindowController!
    private var updater: Updater?
    /// Files the system asked to open before the window existed.
    private var pendingOpens: [String] = []
    private var launched = false
    /// The file named on the command line. AppKit may also report it as an opened
    /// file while launching; that report is skipped.
    private let argumentPath = AppDelegate.fileArgument().map(Files.canonical)
    /// File → Open Recent, filled from the recent list each time it opens. Lazy: this
    /// object is created before NSApplication, and makes nothing of AppKit's until then.
    private lazy var recentMenu = NSMenu(title: "Open Recent")

    /// Created before AppKit starts: what doesn't need AppKit begins here, on other
    /// threads, and is ready (or nearly) by the time the window is built.
    override init() {
        super.init()
        // The file from the command line, otherwise the last session's (if it is
        // where it was; a moved file is looked up later). A file from Finder is
        // not known yet: it is read when it arrives, and this read is dropped.
        let path = argumentPath ?? savedState.files.first.map(\.path).map(Files.canonical)
        if let path, Files.isFile(path) {
            preload = TrackPreload(path: path)
        }
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        // One window, no tab bar and no tab items in the View and Window menus.
        NSWindow.allowsAutomaticWindowTabbing = false
        // The window doesn't go full screen, so the View menu gets no item for it.
        UserDefaults.standard.register(defaults: ["NSFullScreenMenuItemEverywhere": false])
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        LaunchTrace.mark("didFinishLaunching")
        let state = savedState
        MainWindowController.apply(state.appearance)
        updater = Updater()
        NSApp.mainMenu = makeMenus()

        controller = PlayerController(state: state)
        controller.preload = preload
        preload = nil
        // Started before the window exists, so the window never shows its "nothing
        // open" state while the file is being read.
        // A file from Finder or the command line, otherwise the last session (paused).
        if !pendingOpens.isEmpty {
            controller.open(pendingOpens, autoplay: true)
        } else if let path = argumentPath {
            controller.open(path, autoplay: false)
        } else {
            controller.restore()
        }
        pendingOpens = []
        controller.preload = nil
        launched = true
        LaunchTrace.mark("open-started")

        windowController = MainWindowController(controller: controller)
        LaunchTrace.mark("window-built")
        windowController.show()
        LaunchTrace.mark("window-shown")
        NSApp.activate()
        LaunchTrace.watch(controller, windowController.window)
    }

    /// Finder "Open With", double-click, a drop on the Dock icon.
    func application(_ application: NSApplication, open urls: [URL]) {
        let paths = urls.filter(\.isFileURL).map(\.path)
        guard launched else {
            pendingOpens += paths.filter { Files.canonical($0) != argumentPath }
            return
        }
        if !paths.isEmpty {
            controller.open(paths, autoplay: true)
            windowController.show()
            NSApp.activate()
        }
    }

    /// Closing the window leaves the music playing; ⌘Q quits.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// A click on the Dock icon brings the closed window back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows {
            windowController?.show()
        }
        return true
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        guard let controller else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let hasChapters = !(controller.player?.track.chapters.isEmpty ?? true)
        for (title, action, enabled) in [
            (controller.isPlaying ? "Pause" : "Play", #selector(togglePlay), controller.player != nil),
            ("Previous Chapter", #selector(previousChapter), hasChapters),
            ("Next Chapter", #selector(nextChapter), hasChapters),
        ] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.isEnabled = enabled
            menu.addItem(item)
        }
        return menu
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        controller?.shutDown()
    }

    /// The file to open from the command line. Skips Cocoa's `-Key value` user-default
    /// overrides (e.g. `-AppleInterfaceStyle Dark`), which AppKit reads on its own.
    static func fileArgument(_ arguments: [String] = Array(CommandLine.arguments.dropFirst())) -> String? {
        var rest = arguments[...]
        while let argument = rest.popFirst() {
            if argument == "--" {
                return rest.first
            } else if argument.hasPrefix("-") {
                rest = rest.dropFirst()
            } else {
                return argument
            }
        }
        return nil
    }

    // MARK: Menus

    private func makeMenus() -> NSMenu {
        let main = NSMenu()
        func add(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let menu = NSMenu(title: title)
            menu.items = items
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.submenu = menu
            main.addItem(item)
            return menu
        }
        /// An item for one of this class's actions.
        func own(_ title: String, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = [])
            -> NSMenuItem
        {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.target = self
            return item
        }
        /// An item for a standard AppKit action, sent along the responder chain.
        func standard(_ title: String, _ action: Selector, _ key: String = "",
            _ modifiers: NSEvent.ModifierFlags = .command
        ) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            return item
        }
        func arrow(_ key: Int) -> String { String(UnicodeScalar(UInt16(key)).map(Character.init) ?? " ") }

        // Outside the .app bundle there is no updater and no menu item for it.
        var app: [NSMenuItem] = [
            standard("About \(Self.appName)", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            .separator(),
        ]
        if updater != nil {
            app += [own("Check for Updates…", #selector(checkForUpdates)), .separator()]
        }
        let services = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        let servicesMenu = NSMenu(title: "Services")
        services.submenu = servicesMenu
        NSApp.servicesMenu = servicesMenu
        app += [
            services,
            .separator(),
            standard("Hide \(Self.appName)", #selector(NSApplication.hide(_:)), "h"),
            standard("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            standard("Show All", #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            standard("Quit \(Self.appName)", #selector(NSApplication.terminate(_:)), "q"),
        ]
        _ = add(Self.appName, app)

        let recent = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
        recentMenu.delegate = self
        recent.submenu = recentMenu
        _ = add("File", [
            own("Open…", #selector(open), "o", .command),
            recent,
            .separator(),
            standard("Close", #selector(NSWindow.performClose(_:)), "w"),
        ])

        let appearance = NSMenuItem(title: "Appearance", action: nil, keyEquivalent: "")
        appearance.submenu = NSMenu(title: "Appearance")
        appearance.submenu?.items = [
            own("Follow System", #selector(followSystem)),
            own("Light", #selector(lightMode)),
            own("Dark", #selector(darkMode)),
        ]
        _ = add("View", [
            appearance,
            .separator(),
            own("Float on Top", #selector(toggleFloatOnTop)),
        ])

        _ = add("Playback", [
            own("Play", #selector(togglePlay), " "),
            .separator(),
            own("Back 10 Seconds", #selector(skipBack), arrow(NSLeftArrowFunctionKey)),
            own("Forward 10 Seconds", #selector(skipForward), arrow(NSRightArrowFunctionKey)),
            own("Previous Chapter", #selector(previousChapter), arrow(NSLeftArrowFunctionKey), .shift),
            own("Next Chapter", #selector(nextChapter), arrow(NSRightArrowFunctionKey), .shift),
            .separator(),
            own("Increase Volume", #selector(volumeUp), arrow(NSUpArrowFunctionKey), .command),
            own("Decrease Volume", #selector(volumeDown), arrow(NSDownArrowFunctionKey), .command),
            .separator(),
            own("Loop", #selector(toggleLoop)),
            own("Pause While the Microphone Is in Use", #selector(toggleMicAutoPause)),
        ])

        // The window is not in the automatic window list: it has an item of its
        // own, which also brings it back after it was closed.
        NSApp.windowsMenu = add("Window", [
            standard("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            standard("Zoom", #selector(NSWindow.performZoom(_:))),
            .separator(),
            own("Mini Player", #selector(toggleMiniPlayer), "m", [.command, .shift]),
            .separator(),
            own(Self.appName, #selector(showWindow), "0", .command),
        ])
        return main
    }

    /// File → Open Recent: the recent list by title, most recent first, then Clear Menu.
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === recentMenu, let controller else { return }
        menu.removeAllItems()
        for entry in controller.state.files {
            let title = entry.title.isEmpty ? URL(fileURLWithPath: entry.path).lastPathComponent : entry.title
            let item = NSMenuItem(title: title, action: #selector(openRecent(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = entry.path
            menu.addItem(item)
        }
        if !controller.state.files.isEmpty {
            menu.addItem(.separator())
        }
        let clear = NSMenuItem(title: "Clear Menu", action: #selector(clearRecent), keyEquivalent: "")
        clear.target = self
        menu.addItem(clear)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let controller, let windowController else { return false }
        let state = controller.state
        let player = controller.player
        switch item.action {
        case #selector(followSystem): item.state = state.appearance == .system ? .on : .off
        case #selector(lightMode): item.state = state.appearance == .light ? .on : .off
        case #selector(darkMode): item.state = state.appearance == .dark ? .on : .off
        case #selector(toggleMiniPlayer): item.state = state.compact ? .on : .off
        case #selector(toggleFloatOnTop): item.state = state.floatOnTop ? .on : .off
        case #selector(toggleLoop): item.state = state.looping ? .on : .off
        case #selector(toggleMicAutoPause): item.state = state.micAutoPause ? .on : .off
        case #selector(showWindow):
            item.state = windowController.window.isVisible && windowController.window.isMainWindow ? .on : .off
        case #selector(clearRecent):
            // The open file stays in the list.
            return state.files.contains { $0.path != player?.track.path }
        case #selector(openRecent(_:)):
            return !controller.isLoading
        case #selector(togglePlay):
            item.title = controller.isPlaying ? "Pause" : "Play"
            return player != nil && !isBareKeyElsewhere(item)
        case #selector(skipBack), #selector(skipForward):
            return player != nil && !isBareKeyElsewhere(item)
        case #selector(previousChapter), #selector(nextChapter):
            return !(player?.track.chapters.isEmpty ?? true) && !isBareKeyElsewhere(item)
        default: break
        }
        return true
    }

    /// Space and the arrows are playback keys in the player window only. In the Open
    /// panel, an alert or Sparkle's windows they keep their usual meaning. Chosen
    /// with the mouse, the same items work wherever the keyboard is.
    private func isBareKeyElsewhere(_ item: NSMenuItem) -> Bool {
        guard let event = NSApp.currentEvent, event.type == .keyDown,
            !event.modifierFlags.contains(.command),
            event.charactersIgnoringModifiers?.lowercased() == item.keyEquivalent
        else { return false }
        return NSApp.keyWindow !== windowController.window
    }

    @objc private func checkForUpdates() { updater?.checkForUpdates() }
    @objc private func open() { windowController.promptOpen() }
    @objc private func followSystem() { windowController.setAppearance(.system) }
    @objc private func lightMode() { windowController.setAppearance(.light) }
    @objc private func darkMode() { windowController.setAppearance(.dark) }
    @objc private func togglePlay() { controller.toggle() }
    @objc private func skipBack() { controller.skip(-PlayerController.skipSeconds) }
    @objc private func skipForward() { controller.skip(PlayerController.skipSeconds) }
    @objc private func previousChapter() { controller.previousChapter() }
    @objc private func nextChapter() { controller.nextChapter() }
    @objc private func volumeUp() { controller.setVolume(controller.state.volume + 0.05) }
    @objc private func volumeDown() { controller.setVolume(controller.state.volume - 0.05) }
    @objc private func toggleMiniPlayer() { windowController.toggleCompact() }
    @objc private func toggleFloatOnTop() { controller.toggleFloatOnTop() }
    @objc private func toggleLoop() { controller.toggleLoop() }
    @objc private func toggleMicAutoPause() { controller.toggleMicAutoPause() }
    @objc private func showWindow() { windowController.show() }
    @objc private func clearRecent() { controller.clearRecent() }

    @objc private func openRecent(_ sender: NSMenuItem) {
        if let path = sender.representedObject as? String {
            controller.openRecent(path: path)
            windowController.show()
        }
    }
}
