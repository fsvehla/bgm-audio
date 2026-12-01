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
    private static let ignored: Set<String> = [
        // Holds the mic open for the whole time Remote Control / screen sharing is connected.
        "com.apple.avconferenced"
    ]

    private var watched: Set<AudioObjectID> = []
    private let onChange: @MainActor () -> Void

    init(onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
        listen(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList)
        sync()
    }

    /// Starts listening on processes that appeared since the last call.
    func sync() {
        for process in Self.processes() where watched.insert(process).inserted {
            listen(process, kAudioProcessPropertyIsRunningInput)
        }
    }

    /// Bundle ID (or "pid N") of another process recording right now, if any.
    func recordingApp() -> String? {
        let me = getpid()
        for process in Self.processes() {
            guard let running = Self.get(process, kAudioProcessPropertyIsRunningInput, UInt32(0)),
                let pid = Self.get(process, kAudioProcessPropertyPID, pid_t(0)),
                running != 0, pid != me
            else { continue }
            let name = Self.bundleID(process) ?? "pid \(pid)"
            if !Self.ignored.contains(name) {
                return name
            }
        }
        return nil
    }

    private func listen(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) {
        var address = Self.address(selector)
        let onChange = self.onChange
        // Delivered on the main queue; the listeners stay for the app's lifetime.
        let block: AudioObjectPropertyListenerBlock = { _, _ in
            MainActor.assumeIsolated { onChange() }
        }
        AudioObjectAddPropertyListenerBlock(object, &address, DispatchQueue.main, block)
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
    }

    private static func processes() -> [AudioObjectID] {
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

    private static func get<T>(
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

    private static func bundleID(_ process: AudioObjectID) -> String? {
        // The property is a CFString that we own.
        let initial: Unmanaged<CFString>? = nil
        guard let value = get(process, kAudioProcessPropertyBundleID, initial),
            let string = value?.takeRetainedValue() as String?, !string.isEmpty
        else { return nil }
        return string
    }
}
