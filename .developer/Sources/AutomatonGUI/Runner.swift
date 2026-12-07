import Foundation

/// Runs the `automaton` command-line tool bundled next to this app and collects what it prints.
struct ActivityRecord: Codable, Identifiable {
    var id = UUID()
    var time = Date()
    var card: ScanActivity
}

@MainActor
final class Runner: ObservableObject {
    @Published private(set) var running = false
    @Published private(set) var testing = false
    @Published private(set) var log = ""

    @Published private(set) var activity = ScanActivity(phase: .idle)
    private static let historyKey = "scanActivityHistory.v1"
    @Published private(set) var history: [ActivityRecord] = {
        guard let data = UserDefaults.standard.data(forKey: Runner.historyKey) else { return [] }
        return (try? JSONDecoder().decode([ActivityRecord].self, from: data)) ?? []
    }()

    private func record(_ card: ScanActivity) {
        guard card.phase != .idle || !card.message.isEmpty else { return }
        if let id = card.requestID, history.contains(where: { $0.card.requestID == id && $0.card.phase == card.phase }) { return }
        history.insert(ActivityRecord(card: card), at: 0)
        history = Array(history.prefix(100))
        if let data = try? JSONEncoder().encode(history) { UserDefaults.standard.set(data, forKey: Self.historyKey) }
    }
    private var process: Process?
    private var previewProcess: Process?
    @Published var inspectReading = false {
        didSet { send(inspectReading ? "inspect on" : "inspect off") }
    }
    private var input: Pipe?

    /// Contents/MacOS/automaton inside the app, or `automaton` next to this executable.
    static var toolURL: URL? {
        if let url = Bundle.main.url(forAuxiliaryExecutable: "automaton") { return url }
        let beside = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("automaton")
        return FileManager.default.isExecutableFile(atPath: beside.path) ? beside : nil
    }

    func start(_ settings: Settings, prompt: String) {
        guard process == nil else { return }
        activity = ScanActivity(phase: .idle)
        log = ""
        append("▶ automaton " + settings.arguments.joined(separator: " ") + "\n")
        input = Pipe()
        process = launch(settings.arguments, input: input) { [weak self] status in
            self?.append("■ Stopped (exit code \(status)).\n")
            self?.process = nil
            self?.input = nil
            self?.running = false
            self?.activity = status == 0 ? ScanActivity(phase: .idle) : ScanActivity(phase: .notice, message: "Session stopped. See technical details below.")
        }
        running = process != nil
        if running {
            activity = ScanActivity(phase: .idle, message: settings.source == .screen
                ? "Waiting for a screenshot. Draw a circle above the question."
                : "Waiting for a scan. Draw a circle above the question.")
            record(activity)
        }
        updateWrittenPrompt(prompt)
        if inspectReading { send("inspect on") }
    }

    /// SIGINT, so the tool puts caps lock and browser accessibility back the way they were.
    func stop() {
        guard let process, process.isRunning else { return }
        stop(process)
    }

    private func stop(_ process: Process) {
        process.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }

    /// Changes which elements tick while running, the same as typing into the tool's terminal.
    func askAgain() { send("claude") }

    func updateWrittenPrompt(_ text: String) { send("written-prompt " + Data(text.utf8).base64EncodedString()) }

    func setSelection(_ selection: String) { send(selection) }

    private func send(_ command: String) {
        guard running, let input else { return }
        try? input.fileHandleForWriting.write(contentsOf: Data((command + "\n").utf8))
    }

    func previewHaptic(_ settings: Settings, event: String) {
        guard !running, !testing else { return }
        append("▶ Haptics test: rest a finger on the trackpad.\n")
        previewProcess = launch(["haptics", "--preview", event, "--tick-id", String(settings.tickID), "--click-id", String(settings.clickID)],
                         input: nil) { [weak self] _ in self?.testing = false; self?.previewProcess = nil }
        testing = previewProcess != nil
    }

    func clearLog() {
        log = ""
        history = []
        UserDefaults.standard.removeObject(forKey: Self.historyKey)
    }

    /// Called when the app quits.
    func terminate() {
        for child in [process, previewProcess].compactMap({ $0 }) where child.isRunning {
            stop(child)
            child.waitUntilExit()
        }
    }

    private func launch(_ arguments: [String], input: Pipe?, onExit: @escaping @MainActor (Int32) -> Void) -> Process? {
        guard let tool = Self.toolURL else {
            append("The automaton tool was not found. Build the app with ./build-gui.sh.\n")
            return nil
        }
        let p = Process()
        p.executableURL = tool
        p.arguments = arguments
        p.environment = ProcessInfo.processInfo.environment.merging(["EZGAME_ACTIVITY": "1"]) { _, new in new }
        let output = Pipe()
        p.standardOutput = output
        p.standardError = output
        p.standardInput = input ?? FileHandle.nullDevice
        do {
            try p.run()
            DispatchQueue.global(qos: .utility).async { [weak self] in
                var buffer = Data()
                let reader = output.fileHandleForReading
                while true {
                    let bytes = reader.availableData
                    if bytes.isEmpty { break }
                    buffer.append(bytes)
                    while let newline = buffer.firstIndex(of: 10) {
                        let line = String(decoding: buffer[..<newline], as: UTF8.self)
                        buffer.removeSubrange(...newline)
                        DispatchQueue.main.async { self?.receive(line) }
                    }
                }
                let tail = String(decoding: buffer, as: UTF8.self)
                p.waitUntilExit()
                DispatchQueue.main.async {
                    if !tail.isEmpty { self?.receive(tail) }
                    onExit(p.terminationStatus)
                }
            }
            return p
        } catch {
            append("Could not start automaton: \(error.localizedDescription)\n")
            return nil
        }
    }

    private func receive(_ line: String) {
        if line.hasPrefix(ScanActivity.prefix) {
            let payload = Data(line.dropFirst(ScanActivity.prefix.count).utf8)
            if let card = try? JSONDecoder().decode(ScanActivity.self, from: payload), card != activity {
                activity = card
                record(card)
            }
        } else {
            append(line + "\n")
        }
    }

    private func append(_ text: String) {
        log += text
        if log.count > 200_000 { log = String(log.suffix(150_000)) }
    }
}
