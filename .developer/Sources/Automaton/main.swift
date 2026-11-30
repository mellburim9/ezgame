import AppKit
import Foundation

/// Where answer rows come from.
enum Source: String {
    case auto     // Accessibility API first, screenshot + OCR if it finds no answer controls
    case ax       // Accessibility API only (no Screen Recording needed)
    case screen   // screenshot + OCR only: the original version
}

struct Options {
    var command = "run"
    var source = Source.ax
    var at: CGPoint?
    var pid: Int32?
    var arguments: [String] = []
    var fingers = 1
    var fullScreen = false
    var fastOCR = false
    var clickID: Int32 = 6
    var tickID: Int32 = 3
    var ttl = 180.0
    var rescanOnScroll = false
    var debugDir: String?
    var verbose = false
    var edgeThreshold = 8
    var delay = 3.0
    var focus: CGPoint?
    var out: String?
    var preview: String?
    var singleID: Int32?
    var active = HapticSelection.default
    var noClaude = false
}

let usage = """
automaton: tick the trackpad as the cursor moves over a question's answer options.

USAGE
  automaton [run] [options]      Draw a circle on the trackpad to scan the window under the cursor.
  automaton capture [options]    Scan once after --delay seconds (no gesture), then track as usual.
  automaton analyze IMAGE        Run answer detection on an image file and write an annotated copy.
  automaton haptics [--id N]     Play the click and tick (or one waveform ID) on the trackpad.
  automaton touches              Print raw finger positions and detected circles.
  automaton ax-scan              Find answers through the Accessibility API and print the rows.
  automaton ax-dump              Print the visible accessibility tree of a window.

OPTIONS
  --source MODE        ax: Accessibility API only (default)
                       auto: Accessibility API, falling back to a screenshot    screen: screenshot + OCR only
  --fingers N          Fingers used to draw the circle (default 1)
  --full-screen        Scan the whole display, not just the window under the cursor
  --fast-ocr           Faster, less accurate text recognition
  --click-id N         Actuator waveform for the screenshot click (default 6)
  --tick-id N          Actuator waveform for entering an element (default 3)
  --active LIST        Which elements tick: question (q), a, b ... or answer_a, all, answers,
                       none. e.g. --active a,b or --active q,a (default: answers, every answer)
  --no-claude          Don't send each new question to Claude Code (typing `claude` still does)
  --ttl SECONDS        Forget the rows after this long; 0 = never (default 180)
  --rescan-on-scroll   Scan again after scrolling instead of just clearing the rows
  --debug DIR          Save each capture and an annotated copy showing what was detected
  --edge-threshold N   Colour step (0-255) that counts as a border edge (default 8)
  --delay SECONDS      For `capture`, `ax-scan`, `ax-dump`: time to place the cursor (default 3)
  --at X,Y             For `ax-scan`, `ax-dump`: use this screen point (points) instead of the cursor
  --pid N              For `ax-scan`, `ax-dump`: read this app's front window
  --focus X,Y          For `analyze`: pixel where the gesture was drawn
  --out PATH           For `analyze`: where to write the annotated image
  --verbose            Log candidate groups and row entries
"""

func parseOptions(_ args: [String]) throws -> Options {
    var o = Options()
    var i = 0
    func value() throws -> String {
        i += 1
        guard i < args.count else { throw AppError("\(args[i - 1]) needs a value") }
        return args[i]
    }
    func number<T: LosslessStringConvertible>(_ type: T.Type) throws -> T {
        let raw = try value()
        guard let v = T(raw) else { throw AppError("\(args[i - 1]): '\(raw)' is not a number") }
        return v
    }
    while i < args.count {
        let a = args[i]
        switch a {
        case "-h", "--help", "help": o.command = "help"
        case "--fingers": o.fingers = max(1, try number(Int.self))
        case "--source":
            let raw = try value()
            guard let source = Source(rawValue: raw) else { throw AppError("--source must be auto, ax or screen") }
            o.source = source
        case "--pid": o.pid = try number(Int32.self)
        case "--at":
            let parts = try value().split(separator: ",").compactMap { Double($0) }
            guard parts.count == 2 else { throw AppError("--at expects X,Y") }
            o.at = CGPoint(x: parts[0], y: parts[1])
        case "--full-screen": o.fullScreen = true
        case "--fast-ocr": o.fastOCR = true
        case "--preview":
            let event = try value()
            guard ["hover", "ready"].contains(event) else { throw AppError("--preview expects hover or ready") }
            o.preview = event
        case "--click-id": o.clickID = try number(Int32.self)
        case "--tick-id": o.tickID = try number(Int32.self)
        case "--id": o.singleID = try number(Int32.self)
        case "--ttl": o.ttl = try number(Double.self)
        case "--rescan-on-scroll": o.rescanOnScroll = true
        case "--debug": o.debugDir = try value()
        case "--edge-threshold": o.edgeThreshold = try number(Int.self)
        case "--delay": o.delay = try number(Double.self)
        case "--out": o.out = try value()
        case "--verbose", "-v": o.verbose = true
        case "--active": o.active = try HapticSelection.parse(try value())
        case "--no-claude": o.noClaude = true
        case "--focus":
            let parts = try value().split(separator: ",").compactMap { Double($0) }
            guard parts.count == 2 else { throw AppError("--focus expects X,Y") }
            o.focus = CGPoint(x: parts[0], y: parts[1])
        case _ where i == 0 && ["run", "capture", "analyze", "haptics", "touches", "ax-scan", "ax-dump"].contains(a): o.command = a
        default:
            if a.hasPrefix("-") { throw AppError("unknown option \(a)") }
            o.arguments.append(a)
        }
        i += 1
    }
    return o
}

// MARK: Commands

func runAnalyze(_ o: Options) throws {
    guard let path = o.arguments.first else { throw AppError("analyze needs an image path") }
    let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    let image = try DebugRenderer.readImage(at: url)
    let result = LayoutDetector(config: .init(fastOCR: o.fastOCR, edgeThreshold: o.edgeThreshold)).detect(image, focus: o.focus)
    log(String(format: "%@: %dx%d px, %d text lines, %d blocks (%d boxed), OCR %.0f ms, total %.0f ms",
               url.lastPathComponent, image.width, image.height, result.lines.count, result.blocks.count,
               result.blocks.filter { $0.box != nil }.count, result.ocrSeconds * 1000, result.totalSeconds * 1000))
    if o.verbose {
        for line in result.lines {
            log(String(format: "  text  %5.0f,%5.0f %4.0fx%3.0f %@ \"%@\"", line.rect.minX, line.rect.minY, line.rect.width,
                       line.rect.height, line.marker.map { "\($0)" } ?? "-", line.text))
        }
    }
    result.candidates.forEach { log("  candidate \($0)") }
    log("Elements via \(result.strategy):")
    let elements = QuizElement.list(question: result.question.map { ($0.text, $0.rect) },
                                    answers: result.rows.map { (text: $0.text, rect: $0.rect) })
    printElements(elements, unit: "px", selection: o.active)
    let out = o.out.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
        ?? url.deletingPathExtension().appendingPathExtension("annotated.png")
    if let annotated = DebugRenderer.annotate(image, result: result, focus: o.focus) {
        try DebugRenderer.writePNG(annotated, to: out)
        log("Annotated image: \(out.path)")
    }
}

func runHaptics(_ o: Options) throws {
    let touch = try? MultitouchInput(circleConfig: .init())
    let haptics = Haptics(config: .init(clickID: o.clickID, tickID: o.tickID), deviceIDs: touch?.deviceIDs ?? [])
    log(haptics.usingActuator ? "Trackpad actuator opened." : "Actuator unavailable; using NSHapticFeedbackManager.")
    log("Rest a finger on the trackpad to feel it.")
    Thread.sleep(forTimeInterval: 1)
    if let preview = o.preview {
        let hover = preview == "hover"
        let result = haptics.actuate(hover ? o.tickID : o.clickID, fallback: hover ? .alignment : .levelChange)
        guard result == 0 else { throw AppError("The trackpad could not play this pulse (\(result)).") }
    } else if let id = o.singleID {
        log("waveform \(id) → IOReturn \(haptics.actuate(id, fallback: .generic))")
    } else {
        log("click (id \(o.clickID)) → IOReturn \(haptics.actuate(o.clickID, fallback: .levelChange))")
        Thread.sleep(forTimeInterval: 0.8)
        for n in 1...4 {
            log("tick \(n) (id \(o.tickID)) → IOReturn \(haptics.actuate(o.tickID, fallback: .alignment))")
            Thread.sleep(forTimeInterval: 0.35)
        }
    }
    Thread.sleep(forTimeInterval: 0.3)
    haptics.close()
}

func runTouches(_ o: Options) throws {
    var config = CircleDetector.Config()
    config.fingers = o.fingers
    let touch = try MultitouchInput(circleConfig: config)
    for device in touch.devices.values {
        log(String(format: "%@ trackpad, %.1f x %.1f mm", device.builtIn ? "Built-in" : "External", device.width, device.height))
    }
    var lastPrint = 0.0, lastCount = -1
    touch.onFrame = { _, contacts, t in
        guard contacts.count != lastCount || t - lastPrint >= 0.1 else { return }
        lastPrint = t
        lastCount = contacts.count
        let fingers = contacts.map { String(format: "#%d (%.1f, %.1f)", $0.id, $0.x, $0.y) }.joined(separator: "  ")
        log("\(contacts.count) finger(s) \(fingers)")
    }
    touch.onCircle = { circle, _ in
        log(String(format: "CIRCLE  radius %.1f mm, %.2f s, %@", circle.radius, circle.duration,
                   circle.clockwise ? "clockwise" : "counter-clockwise"))
    }
    try touch.start()
    log("Listening; touch the trackpad. Ctrl-C to quit.")
    keepAlive { touch.stop() }
}

/// The window to read and the point that stands for where the circle was drawn.
func accessibilityTarget(_ o: Options) throws -> (window: AXUIElement, focus: CGPoint) {
    guard AX.isTrusted(prompt: true) else {
        throw AppError("Accessibility permission is needed: allow this terminal app in System Settings → Privacy & Security → Accessibility, then restart it.")
    }
    if let pid = o.pid {
        guard let window = AX.frontWindow(pid: pid) else { throw AppError("no accessible window for pid \(pid)") }
        let frame = AX.frame(of: window) ?? .zero
        return (window, o.at ?? CGPoint(x: frame.midX, y: frame.midY))
    }
    if o.at == nil {
        log(String(format: "Reading the window under the cursor in %.0f s; put the cursor over the question.", o.delay))
        Thread.sleep(forTimeInterval: o.delay)
    }
    let point = o.at ?? CGEvent(source: nil)?.location ?? .zero
    guard let hit = AX.element(at: point), let window = AX.window(of: hit) else {
        throw AppError(String(format: "no accessible window at %.0f,%.0f", point.x, point.y))
    }
    return (window, point)
}

func runAXScan(_ o: Options) throws {
    let (window, focus) = try accessibilityTarget(o)
    let scanner = AccessibilityScanner(textDetector: LayoutDetector(config: .init()))
    let started = Date()
    defer { AX.restoreWebAccessibility() }
    guard let result = scanner.scan(window: window, focus: focus, allowText: true) else {
        log(String(format: "No answers found (%.0f ms).", Date().timeIntervalSince(started) * 1000))
        return
    }
    log(String(format: "%d elements read in %.0f ms, total %.0f ms", result.nodeCount, result.seconds * 1000,
               Date().timeIntervalSince(started) * 1000))
    result.candidates.forEach { log("  candidate \($0)") }
    log("Elements via \(result.group.kind.rawValue):")
    printElements(result.elements, unit: "pt", selection: o.active)
}

/// `question`, `answer_a` ... with whether each ticks under `selection`, position and text.
func printElements(_ elements: [QuizElement], unit: String, selection: HapticSelection) {
    for e in elements {
        let r = e.rect
        let place = r.isNull ? "out of view" : String(format: "x %.0f y %.0f  %.0fx%.0f %@", r.minX, r.minY, r.width, r.height, unit)
        log("  " + e.name.padding(toLength: 9, withPad: " ", startingAt: 0) + (selection.contains(e.id) ? " on   " : " off  ")
            + place + "  \"" + String(e.text.prefix(60)) + "\"")
    }
    if !elements.contains(where: { $0.id == .question }) { log("  (no question text found above the answers)") }
}

func runAXDump(_ o: Options) throws {
    let (window, _) = try accessibilityTarget(o)
    print(AccessibilityScanner(textDetector: LayoutDetector(config: .init())).dump(window: window), terminator: "")
    AX.restoreWebAccessibility()
}

private var signalSources: [DispatchSourceSignal] = []

/// Runs the AppKit loop (needed for the global scroll monitor) until Ctrl-C / SIGTERM.
func keepAlive(onExit: @escaping () -> Void) -> Never {
    for sig in [SIGINT, SIGTERM] {
        signal(sig, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
        source.setEventHandler {
            onExit()
            print("")
            exit(0)
        }
        source.resume()
        signalSources.append(source)
    }
    // A background process: no Dock icon, no menu bar, no windows.
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.run()
    exit(0)
}

// MARK: Entry point

do {
    #if LICENSED
    let token = ProcessInfo.processInfo.environment["AUTOMATON_SESSION"] ?? ""
    // Enter AppKit from synchronous main so its run loop can service the main dispatch queue.
    let verified = DispatchSemaphore(value: 0)
    var authorized = false
    Task.detached {
        authorized = (try? await Registry.verify(token)) == true
        verified.signal()
    }
    verified.wait()
    guard authorized else { throw AppError("Access denied") }
    Task.detached {
        while true {
            try await Task.sleep(nanoseconds: 30_000_000_000)
            guard (try? await Registry.verify(token)) == true else {
                kill(getpid(), SIGTERM)
                return
            }
        }
    }
    #endif
    let options = try parseOptions(Array(CommandLine.arguments.dropFirst()))
    switch options.command {
    case "help":
        print(usage)
    case "analyze":
        try runAnalyze(options)
    case "haptics":
        try runHaptics(options)
    case "touches":
        try runTouches(options)
    case "ax-scan":
        try runAXScan(options)
    case "ax-dump":
        try runAXDump(options)
    case "capture":
        let app = try App(options: options)
        try app.start()
        log(String(format: "Scanning in %.0f s; put the cursor over the question.", options.delay))
        DispatchQueue.main.asyncAfter(deadline: .now() + options.delay) { app.trigger() }
        keepAlive { app.stop() }
    default:
        let app = try App(options: options)
        try app.start()
        keepAlive { app.stop() }
    }
} catch {
    FileHandle.standardError.write("automaton: \(error)\n".data(using: .utf8)!)
    exit(1)
}
