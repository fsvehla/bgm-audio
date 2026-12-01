// Launch timing, for measuring only. Compiled in with
// `swift build -c release -Xswiftc -DAMBIENCE_TRACE`; without the flag every call
// here is empty and `AMBIENCE_STATE_FILE` is not read.
//
// Each mark prints "trace <name> <ms since the process started>" to stderr:
//   main, didFinishLaunching, open-started, window-built, window-shown   launch steps
//   preloaded            the file was read before the window was built
//   load-end, opened     the file was read; the player has it
//   mic-ready            CoreAudio is connected and the microphone was checked
//   first-frame          the window's first frame went to the window server
//   ready-frame          the first frame that shows the file went to the window server
//   space-posted, toggle-play, position-moving   with AMBIENCE_TRACE_SPACE set: a Space
//                        key press as soon as the file is open, playback started, and
//                        the position moved (sound comes out; run it with volume 0)

import AppKit

enum LaunchTrace {
    #if AMBIENCE_TRACE
    /// Wall-clock time the kernel recorded when the process was created, in seconds.
    private static let processStart: Double = {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return now() }
        let start = info.kp_proc.p_starttime
        return Double(start.tv_sec) + Double(start.tv_usec) / 1e6
    }()

    private static func now() -> Double {
        var time = timeval()
        gettimeofday(&time, nil)
        return Double(time.tv_sec) + Double(time.tv_usec) / 1e6
    }

    static func mark(_ name: String) {
        let ms = (now() - processStart) * 1000
        FileHandle.standardError.write(Data("trace \(name) \(String(format: "%.1f", ms))\n".utf8))
    }

    /// The state file to use instead of the real one (`AMBIENCE_STATE_FILE`).
    static var stateFile: URL? {
        ProcessInfo.processInfo.environment["AMBIENCE_STATE_FILE"].flatMap {
            $0.isEmpty ? nil : URL(fileURLWithPath: $0)
        }
    }

    /// Called when the window has been shown: marks the frames and, if asked to,
    /// presses Space.
    @MainActor
    static func watch(_ controller: PlayerController, _ window: NSWindow) {
        DispatchQueue.main.async {
            CATransaction.flush()
            mark("first-frame")
        }
        let watcher = Watcher(controller, window)
        let timer = Timer(timeInterval: 0.001, repeats: true) { _ in
            MainActor.assumeIsolated { watcher.tick() }
        }
        watcher.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    /// Looks at the player every millisecond.
    @MainActor
    private final class Watcher {
        private let controller: PlayerController
        private let window: NSWindow
        private let pressSpace = ProcessInfo.processInfo.environment["AMBIENCE_TRACE_SPACE"] != nil
        private var ready = false
        private var pressed = false
        private var playing = false
        private var start = 0.0
        var timer: Timer?

        init(_ controller: PlayerController, _ window: NSWindow) {
            self.controller = controller
            self.window = window
        }

        func tick() {
            if isDone() {
                timer?.invalidate()
                timer = nil
            }
        }

        private func isDone() -> Bool {
            guard let player = controller.player else { return false }
            if !ready {
                ready = true
                window.displayIfNeeded()
                CATransaction.flush()
                mark("ready-frame")
            }
            guard pressSpace else { return true }
            if !pressed {
                pressed = true
                start = player.position
                press()
            }
            if !playing, player.isPlaying {
                playing = true
                mark("toggle-play")
            }
            // Playback has really started once the position moves.
            guard player.position > start + 0.02 else { return false }
            mark("position-moving")
            return true
        }

        private func press() {
            guard
                let event = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false,
                    keyCode: 49)
            else { return }
            if NSApp.isActive, window.isKeyWindow {
                // The whole path of a key press: event queue, window, responders, menu.
                mark("space-posted event")
                NSApp.postEvent(event, atStart: false)
            } else {
                // Started in the background, the window can't take keys: the menu's part only.
                mark("space-posted menu")
                _ = NSApp.mainMenu?.performKeyEquivalent(with: event)
            }
        }
    }
    #else
    @inline(__always) static func mark(_ name: @autoclosure () -> String) {}
    @MainActor @inline(__always) static func watch(_ controller: PlayerController, _ window: NSWindow) {}
    #endif
}
