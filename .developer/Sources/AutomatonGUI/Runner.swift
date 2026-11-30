import Foundation

/// Runs the `automaton` command-line tool bundled next to this app and collects what it prints.
@MainActor
final class Runner: ObservableObject {
    @Published private(set) var running = false
    @Published private(set) var testing = false
    @Published private(set) var log = ""

    private var process: Process?
    var token = ""
    private var input: Pipe?

    /// Contents/MacOS/automaton inside the app, or `automaton` next to this executable.
    static var toolURL: URL? {
        if let url = Bundle.main.url(forAuxiliaryExecutable: "automaton") { return url }
        let beside = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("automaton")
        return FileManager.default.isExecutableFile(atPath: beside.path) ? beside : nil
    }

    func start(_ settings: Settings) {
        guard process == nil else { return }
        append("▶ automaton " + settings.arguments.joined(separator: " ") + "\n")
        input = Pipe()
        process = launch(settings.arguments, input: input) { [weak self] status in
            self?.append("■ Stopped (exit code \(status)).\n")
            self?.process = nil
            self?.input = nil
            self?.running = false
        }
        running = process != nil
    }

    /// SIGINT, so the tool puts caps lock and browser accessibility back the way they were.
    func stop() {
        guard let process, process.isRunning else { return }
        process.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }

    /// Changes which elements tick while running, the same as typing into the tool's terminal.
    func askAgain() { send("claude") }

    func setSelection(_ selection: String) { send(selection) }

    private func send(_ command: String) {
        guard running, let input else { return }
        try? input.fileHandleForWriting.write(contentsOf: Data((command + "\n").utf8))
    }

    func previewHaptic(_ settings: Settings, event: String) {
        guard !running, !testing else { return }
        append("▶ Haptics test: rest a finger on the trackpad.\n")
        testing = launch(["haptics", "--preview", event, "--tick-id", String(settings.tickID), "--click-id", String(settings.clickID)],
                         input: nil) { [weak self] _ in self?.testing = false } != nil
    }

    func clearLog() { log = "" }

    /// Called when the app quits.
    func terminate() {
        guard let process, process.isRunning else { return }
        stop()
        process.waitUntilExit()
    }

    private func launch(_ arguments: [String], input: Pipe?, onExit: @escaping @MainActor (Int32) -> Void) -> Process? {
        guard let tool = Self.toolURL else {
            append("The automaton tool was not found. Build the app with ./build-gui.sh.\n")
            return nil
        }
        let p = Process()
        p.executableURL = tool
        p.arguments = arguments
        p.environment = ProcessInfo.processInfo.environment.merging(["AUTOMATON_SESSION": token]) { _, new in new }
        let output = Pipe()
        p.standardOutput = output
        p.standardError = output
        p.standardInput = input ?? FileHandle.nullDevice
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            let text = String(decoding: data, as: UTF8.self)
            Task { @MainActor in self?.append(text) }
        }
        p.terminationHandler = { proc in
            let status = proc.terminationStatus
            Task { @MainActor in onExit(status) }
        }
        do {
            try p.run()
            return p
        } catch {
            append("Could not start automaton: \(error.localizedDescription)\n")
            return nil
        }
    }

    private func append(_ text: String) {
        log += text
        if log.count > 200_000 { log = String(log.suffix(150_000)) }
    }
}
