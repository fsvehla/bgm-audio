// Detects when another app records from a microphone.
//
// Uses CoreAudio process objects (macOS 14.2+): every process that does audio I/O
// has one, with a flag for "is running input". We listen for changes to the process
// list and to each process's flag, and re-check on every change.

import CoreAudio
import Foundation

@MainActor
final class MicWatcher {
    /// Processes whose microphone use should not pause playback.
    nonisolated private static let ignored: Set<String> = [
        // Holds the mic open for the whole time Remote Control / screen sharing is connected.
        "com.apple.avconferenced"
    ]

    private var watched: Set<AudioObjectID> = []
    private var started = false
    private let onChange: @MainActor () -> Void

    init(onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
    }

    /// The first CoreAudio call in a process connects it to the audio server, which
    /// takes a few hundred milliseconds. This makes that call on another thread, so
    /// the launch doesn't wait for it. Called as early as possible.
    nonisolated static func connect() {
        DispatchQueue.global(qos: .userInitiated).async {
            _ = processes()
        }
    }

    /// Starts listening, then calls `ready` on the main thread with the app that is
    /// recording now. This runs on another thread: it waits for the connection to
    /// the audio server, and asking every process takes some 100 ms.
    func start(ready: @escaping @MainActor (String?) -> Void) {
        let onChange = self.onChange
        DispatchQueue.global(qos: .userInitiated).async {
            Self.listen(
                AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList, onChange)
            let processes = Self.processes()
            for process in processes {
                Self.listen(process, kAudioProcessPropertyIsRunningInput, onChange)
            }
            let recording = Self.recordingApp()
            DispatchQueue.main.async {
                self.watched = Set(processes)
                self.started = true
                // Processes that appeared in the meantime.
                self.sync()
                ready(recording)
            }
        }
    }

    /// Starts listening on processes that appeared since the last call.
    func sync() {
        // Until `start` has listed the processes there is nothing to compare with.
        guard started else { return }
        for process in Self.processes() where watched.insert(process).inserted {
            Self.listen(process, kAudioProcessPropertyIsRunningInput, onChange)
        }
    }

    /// Bundle ID (or "pid N") of another process recording right now, if any.
    nonisolated static func recordingApp() -> String? {
        let me = getpid()
        for process in processes() {
            // Every question is a round trip to the audio server (about 1 ms), and
            // there are dozens of processes: ask the rest only of those that record.
            guard let running = get(process, kAudioProcessPropertyIsRunningInput, UInt32(0)),
                running != 0,
                let pid = get(process, kAudioProcessPropertyPID, pid_t(0)), pid != me
            else { continue }
            let name = bundleID(process) ?? "pid \(pid)"
            if !ignored.contains(name) {
                return name
            }
        }
        return nil
    }

    /// Calls `onChange` on the main queue when the property changes. The listeners
    /// stay for the app's lifetime.
    nonisolated private static func listen(
        _ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
        _ onChange: @escaping @MainActor () -> Void
    ) {
        var address = address(selector)
        let block: AudioObjectPropertyListenerBlock = { _, _ in
            MainActor.assumeIsolated { onChange() }
        }
        AudioObjectAddPropertyListenerBlock(object, &address, DispatchQueue.main, block)
    }

    nonisolated private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
    }

    nonisolated private static func processes() -> [AudioObjectID] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else {
            return []
        }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard !ids.isEmpty,
            AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr
        else { return [] }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    nonisolated private static func get<T>(
        _ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ initial: T
    ) -> T? {
        var address = address(selector)
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0)
        }
        return status == noErr ? value : nil
    }

    nonisolated private static func bundleID(_ process: AudioObjectID) -> String? {
        // The property is a CFString that we own.
        let initial: Unmanaged<CFString>? = nil
        guard let value = get(process, kAudioProcessPropertyBundleID, initial),
            let string = value?.takeRetainedValue() as String?, !string.isEmpty
        else { return nil }
        return string
    }
}
