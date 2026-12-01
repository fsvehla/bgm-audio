import AppKit

#if DEBUG
// `Ambience --state-roundtrip <in> <out>`: reads a state file and writes it back,
// to check the format against the earlier versions without touching the real state.
if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--state-roundtrip" {
    do {
        let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2]))
        try AppState.decode(data).save(to: URL(fileURLWithPath: CommandLine.arguments[3]))
        exit(0)
    } catch {
        print(error)
        exit(1)
    }
}
#endif

LaunchTrace.mark("main")
// Before AppKit starts, what can run beside its launch: the connection to the audio
// server, and (in the delegate) reading the file the window will show.
MicWatcher.connect()
let delegate = AppDelegate()
let app = NSApplication.shared
app.delegate = delegate
// Without a bundle (`swift run`) the app would start as a background process.
app.setActivationPolicy(.regular)
app.run()
