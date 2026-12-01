// App setup: the menu bar, files handed over by the system, launch and quit.

import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private static let appName = "Ambience"

    private var controller: PlayerController!
    private var windowController: MainWindowController!
    private var updater: Updater?
    /// Files the system asked to open before the window existed.
    private var pendingOpens: [String] = []
    private var launched = false
    /// The file named on the command line. AppKit may also report it as an opened
    /// file while launching; that report is skipped.
    private var argumentPath: String?

    func applicationWillFinishLaunching(_ notification: Notification) {
        // One window, no tab bar and no tab items in the View and Window menus.
        NSWindow.allowsAutomaticWindowTabbing = false
        argumentPath = Self.fileArgument().map(Files.canonical)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let state = AppState.load()
        MainWindowController.apply(state.appearance)
        updater = Updater()
        NSApp.mainMenu = makeMenus()

        controller = PlayerController(state: state)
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
        launched = true

        windowController = MainWindowController(controller: controller)
        windowController.show()
        NSApp.activate()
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
            NSApp.activate()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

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
        var app: [NSMenuItem] = []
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

        _ = add("File", [own("Open…", #selector(open), "o", .command)])

        _ = add("View", [
            own("Follow System", #selector(followSystem)),
            own("Light Mode", #selector(lightMode)),
            own("Dark Mode", #selector(darkMode)),
        ])

        _ = add("Playback", [
            own("Play/Pause", #selector(togglePlay), " "),
            .separator(),
            own("Back 10s", #selector(skipBack), arrow(NSLeftArrowFunctionKey)),
            own("Forward 10s", #selector(skipForward), arrow(NSRightArrowFunctionKey)),
            own("Previous Chapter", #selector(previousChapter), arrow(NSLeftArrowFunctionKey), .shift),
            own("Next Chapter", #selector(nextChapter), arrow(NSRightArrowFunctionKey), .shift),
            .separator(),
            own("Volume Up", #selector(volumeUp), arrow(NSUpArrowFunctionKey)),
            own("Volume Down", #selector(volumeDown), arrow(NSDownArrowFunctionKey)),
        ])

        // As the app's Windows menu, macOS adds the window list and "Bring All to Front".
        NSApp.windowsMenu = add("Window", [
            standard("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            standard("Zoom", #selector(NSWindow.performZoom(_:))),
            .separator(),
            own("Mini Player", #selector(toggleMiniPlayer), "m", [.command, .shift]),
        ])
        return main
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let controller, let windowController else { return false }
        let state = controller.state
        switch item.action {
        case #selector(followSystem): item.state = state.appearance == .system ? .on : .off
        case #selector(lightMode): item.state = state.appearance == .light ? .on : .off
        case #selector(darkMode): item.state = state.appearance == .dark ? .on : .off
        case #selector(toggleMiniPlayer): item.state = state.compact ? .on : .off
        case #selector(checkForUpdates): return true
        default: break
        }
        // Keys like Space and the arrows are for the player window only, not for
        // the Open panel or Sparkle's windows.
        return NSApp.keyWindow === windowController.window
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
}
