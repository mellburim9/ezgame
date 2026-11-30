import AppKit
import CoreGraphics
import Foundation

struct AppError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

private let clock: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "HH:mm:ss.SSS"
    return f
}()

func log(_ message: String) {
    print("[\(clock.string(from: Date()))] \(message)")
    fflush(stdout)
}

/// The full loop: circle on the trackpad → find the question and its answers → tick on hover.
final class App {
    let options: Options
    let touch: MultitouchInput
    let haptics: Haptics
    let detector: LayoutDetector
    let axScanner: AccessibilityScanner
    let tracker = HoverTracker()

    private let analysisQueue = DispatchQueue(label: "automaton.analysis", qos: .userInitiated)
    private var busy = false
    private var expiry: DispatchWorkItem?
    private var pendingRescan: DispatchWorkItem?
    private var scrollMonitor: Any?
    private var activity: NSObjectProtocol?

    // Accessibility session: the answer controls being tracked, re-read a few times a second.
    private let axQueue = DispatchQueue(label: "automaton.accessibility", qos: .userInitiated)
    private var axGroup: AXAnswerGroup?
    private var axRefreshTimer: DispatchSourceTimer?
    private var axGeneration = 0

    /// Which elements tick. Main thread.
    private(set) var selection: HapticSelection
    private var browserObserver: NSObjectProtocol?

    /// Caps lock is the on/off switch: while haptics are on, caps lock is on; turning caps lock off
    /// mutes every haptic (ticks and clicks) until it is turned on again.
    private let capsLock = CapsLock()
    private(set) var muted = false

    /// Plays a haptic unless caps lock has muted them.
    private func feel(_ pattern: Haptics.Pattern) {
        if !muted { haptics.play(pattern) }
    }

    private func startCapsLockSwitch() {
        guard capsLock.available else {
            return log("Caps lock switch unavailable (could not open the HID system); haptics stay on.")
        }
        capsLock.set(true)  // haptics start on, so caps lock does too
        capsLock.onChange = { [weak self] on in
            guard let self else { return }
            self.muted = !on
            log(on ? "Caps lock on: haptics on." : "Caps lock off: haptics muted.")
        }
        capsLock.start()
        log("Caps lock is the haptics switch: it's on now; press it to mute the haptics, again to turn them back on.")
    }

    init(options: Options) throws {
        self.options = options
        var circle = CircleDetector.Config()
        circle.fingers = options.fingers
        touch = try MultitouchInput(circleConfig: circle)
        haptics = Haptics(config: .init(clickID: options.clickID, tickID: options.tickID), deviceIDs: touch.deviceIDs)
        detector = LayoutDetector(config: .init(fastOCR: options.fastOCR, edgeThreshold: options.edgeThreshold))
        axScanner = AccessibilityScanner(textDetector: detector)
        selection = options.active
    }

    func start() throws {
        if options.source != .ax, !ScreenGrabber.hasPermission() {
            ScreenGrabber.requestPermission()
            log("Screen Recording permission is needed. Allow this terminal app in System Settings → Privacy & Security → Screen & System Audio Recording, then restart it.")
        }
        if options.source != .screen, !AX.isTrusted(prompt: true) {
            log("Accessibility permission is needed for --source \(options.source.rawValue). Allow this terminal app in System Settings → Privacy & Security → Accessibility, then restart it."
                + (options.source == .auto ? " Until then, screenshots are used." : ""))
        }
        log("Answer source: " + [
            Source.auto: "Accessibility API first, screenshot if it finds no answer controls",
            .ax: "Accessibility API only",
            .screen: "screenshot only",
        ][options.source]!)
        log(haptics.usingActuator ? "Haptics: trackpad actuator opened (click id \(options.clickID), tick id \(options.tickID))"
                                  : "Haptics: actuator unavailable, using NSHapticFeedbackManager")
        for device in touch.devices.values {
            log(String(format: "Trackpad: %@ %.0f x %.0f mm", device.builtIn ? "built-in" : "external", device.width, device.height))
        }

        tracker.onEnter = { [weak self] element in
            guard let self else { return }
            let on = self.selection.contains(element.id)
            if on { self.feel(.tick) }
        }
        touch.onCircle = { [weak self] circle, _ in
            DispatchQueue.main.async {
                log(String(format: "Circle: radius %.1f mm in %.2f s (%@)", circle.radius, circle.duration,
                           circle.clockwise ? "clockwise" : "counter-clockwise"))
                self?.trigger()
            }
        }
        try touch.start()

        // The page moving under the cursor makes the rows stale.
        scrollMonitor = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            self?.handleScroll(event)
        }
        // Keep the 125 Hz cursor poll from being throttled while in the background.
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical],
                                                         reason: "Tracking trackpad gestures and cursor")
        startTerminalCommands()
        startCapsLockSwitch()
        if options.source != .screen { prepareBrowsers() }
        log("Haptics on: \(selection.describe()). Change it by typing here, e.g. `a b` or `q a` + Return (`help` for more).")
        log("Ready. Draw a \(options.fingers)-finger circle on the trackpad over a question. Ctrl-C to quit.")
    }

    // MARK: Browsers

    /// Chrome and other Chromium browsers build a page's accessibility tree only once asked, and the
    /// first time takes 2-3 seconds. Ask every running one now, and any that comes to the front later,
    /// so the tree is ready by the time a circle is drawn. Switched off again in stop().
    private func prepareBrowsers() {
        guard AX.isTrusted(prompt: false) else { return }
        func prepare(_ app: NSRunningApplication) {
            guard let id = app.bundleIdentifier, AX.chromiumBrowsers.contains(id) else { return }
            let pid = app.processIdentifier
            axQueue.async { AX.enableWebAccessibility(pid: pid) }
        }
        let browsers = NSWorkspace.shared.runningApplications.filter { $0.bundleIdentifier.map(AX.chromiumBrowsers.contains) ?? false }
        browsers.forEach(prepare)
        if !browsers.isEmpty {
            log("Asked \(Set(browsers.compactMap(\.localizedName)).sorted().joined(separator: ", ")) to expose web pages to accessibility (switched off again when this quits).")
        }
        browserObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { note in
            if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication { prepare(app) }
        }
    }

    // MARK: Choosing which elements tick

    func setSelection(_ new: HapticSelection) {
        selection = new
    }

    /// Lines typed into the terminal while it runs: `a b`, `q,a`, `+c`, `-a`, `all`, `none`, `help`.
    private func startTerminalCommands() {
        Thread.detachNewThread { [weak self] in
            while let line = readLine() {
                DispatchQueue.main.async { self?.terminalCommand(line) }
            }
        }
    }

    private func terminalCommand(_ line: String) {
        let text = line.trimmingCharacters(in: .whitespaces)
        switch text.lowercased() {
        case "":
            return
        case "help", "?", "h":
            log("""
                Type which elements should tick, then Return:
                  a b          only answer_a and answer_b        q a     the question and answer_a
                  +c   -a      switch one on or off, keep the rest
                  answers      every answer (the default)        all     every answer and the question
                  none         no ticks on hover (the click when answers are found stays)
                Each new question goes to Claude Code by itself; its answer decides which answers tick.
                  claude       ask again                 claude TEXT   ask again with TEXT as the instruction
                """)
        case "claude":
            sendToClaude()
        case _ where text.lowercased().hasPrefix("claude "):
            sendToClaude(instruction: String(text.dropFirst("claude ".count)))
        default:
            do { setSelection(try HapticSelection.parse(text, current: selection)) } catch { log("\(error)") }
        }
    }

    // MARK: Claude Code

    /// The question Claude is answering now (its default prompt) and the one waiting to go next.

    private var request: Process?
    private var requestID = UUID()
    /// The question last sent automatically, so rescanning the same question doesn't send it again.
    private var lastAutoKey: String?

    /// A scan found a question: unless --no-claude, send it to Claude Code in the background. Until
    /// the reply arrives no answer ticks; then only Claude's pick does. Main thread.
    private func questionFound(_ elements: [QuizElement]) {
        guard !options.noClaude, let key = ClaudeCode.prompt(elements: elements) else { return }
        guard key != lastAutoKey else { return }
        lastAutoKey = key
        var waiting = HapticSelection(active: [])
        waiting.set(.question, selection.contains(.question))
        setSelection(waiting)
        askClaude(prompt: key, key: key, answerCount: elements.filter { $0.id != .question }.count)
    }

    /// Typed `claude [TEXT]`: sends the last question again, with TEXT as the instruction. Main thread.
    func sendToClaude(instruction: String? = nil) {
        let elements = tracker.lastElements
        guard let key = ClaudeCode.prompt(elements: elements),
              let prompt = ClaudeCode.prompt(elements: elements, instruction: instruction) else {
            return log("Claude Code: nothing to send yet; draw a circle over a question first.")
        }
        askClaude(prompt: prompt, key: key, answerCount: elements.filter { $0.id != .question }.count)
    }

    /// Runs `claude -p` in the background, one at a time; a newer question waits for the running one.
    /// The reply sets which answers tick, if it is still about the current question.
    private func askClaude(prompt: String, key: String, answerCount: Int) {
        if let request, request.isRunning { request.terminate() }
        let id = UUID()
        requestID = id
        log("Claude Code: Sending question…")
        request = ClaudeCode.send(prompt) { [weak self] result in
            guard let self, self.requestID == id else { return }
            self.request = nil
            switch result {
            case .failure:
                self.lastAutoKey = nil
                log("Claude Code: The request failed. Try asking again.")
            case .success(let reply):
                guard ClaudeCode.prompt(elements: self.tracker.lastElements) == key else {
                    return log("Claude Code: that reply is for an earlier question; haptics unchanged.")
                }
                guard let picked = ClaudeCode.pickedAnswers(in: reply, answerCount: answerCount) else {
                    self.lastAutoKey = nil
                    return log("Claude Code: no ANSWER: line in the reply; haptics unchanged.")
                }
                // Claude's pick decides which answers tick; the question keeps its current setting.
                var next = HapticSelection(active: Set(picked.map(ElementID.answer)))
                next.set(.question, self.selection.contains(.question))
                self.setSelection(next)
                self.feel(.click)  // the answer is in
            }
        }
    }

    func stop() {
        if let request, request.isRunning { request.terminate() }
        capsLock.stop()  // back to how caps lock was before starting
        if let browserObserver { NSWorkspace.shared.notificationCenter.removeObserver(browserObserver) }
        AX.restoreWebAccessibility()
        endAccessibilitySession()
        tracker.disarm()
        touch.stop()
        haptics.close()
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
    }

    /// Finds the answer rows under the cursor, through Accessibility and/or a screenshot. Main thread.
    func trigger() {
        guard !busy else { return }
        busy = true
        pendingRescan?.cancel()
        pendingRescan = nil
        endAccessibilitySession()
        tracker.disarm()

        let cursor = CGEvent(source: nil)?.location ?? .zero
        let useAccessibility = options.source != .screen && AX.isTrusted(prompt: false)
        if options.source == .ax, !useAccessibility {
            log("Accessibility permission missing: System Settings → Privacy & Security → Accessibility.")
            feel(.nothing)
            busy = false
            return
        }
        guard useAccessibility else { return captureScreen(cursor: cursor) }

        let started = Date()
        let allowText = options.source == .ax
        axQueue.async {
            let result = self.axScanner.scan(at: cursor, allowText: allowText)
            DispatchQueue.main.async { self.finishAccessibilityScan(result, cursor: cursor, started: started) }
        }
    }

    // MARK: Accessibility version

    private func finishAccessibilityScan(_ result: AXScanResult?, cursor: CGPoint, started: Date) {
        guard let result else {
            if options.source == .auto {
                log(String(format: "Accessibility: no answer controls near the cursor (%.0f ms); taking a screenshot.",
                           Date().timeIntervalSince(started) * 1000))
                return captureScreen(cursor: cursor)
            }
            log("Accessibility: no answers found.")
            feel(.click)
            feel(.nothing)
            busy = false
            return
        }
        feel(.click)
        busy = false
        logAccessibility(result, verb: "found")
        tracker.arm(elements: result.elements)
        questionFound(result.elements)
        beginAccessibilitySession(result.group)
        scheduleExpiry()
    }

    private func logAccessibility(_ result: AXScanResult, verb: String) {
        log(String(format: "Accessibility: %@ %d answers via %@ (%d elements read in %.0f ms)", verb, result.rows.count,
                   result.group.kind.rawValue, result.nodeCount, result.seconds * 1000))
        if options.verbose { result.candidates.forEach { log("  candidate \($0)") } }
    }

    /// Keeps the rows glued to the page: re-reads the controls' positions 4x a second, and right
    /// after a scroll. If the controls disappear (next question), scans the same spot again.
    private func beginAccessibilitySession(_ group: AXAnswerGroup) {
        endAccessibilitySession()
        axGroup = group
        let generation = axGeneration
        guard group.kind != .text else { return }  // plain text has no live elements; rescanned on scroll
        let timer = DispatchSource.makeTimerSource(queue: axQueue)
        timer.schedule(deadline: .now() + 0.25, repeating: 0.25)
        timer.setEventHandler { [weak self] in self?.refreshAccessibility(group, generation: generation) }
        timer.resume()
        axRefreshTimer = timer
    }

    private func endAccessibilitySession() {
        axRefreshTimer?.cancel()
        axRefreshTimer = nil
        axGroup = nil
        axGeneration += 1
    }

    /// Runs on axQueue.
    private func refreshAccessibility(_ group: AXAnswerGroup, generation: Int) {
        if let elements = axScanner.refresh(group) {
            DispatchQueue.main.async {
                guard generation == self.axGeneration else { return }
                self.tracker.update(elements: elements)
            }
            return
        }
        let result = axScanner.scan(window: group.window, focus: group.focus, allowText: options.source == .ax)
        DispatchQueue.main.async {
            guard generation == self.axGeneration, self.tracker.isArmed else { return }
            guard let result else {
                log("Answers are gone; draw a circle to scan again.")
                self.endAccessibilitySession()
                self.tracker.disarm()
                return
            }
            if group.kind != .text { self.feel(.click) }  // a new question appeared
            self.logAccessibility(result, verb: group.kind == .text ? "re-read" : "page changed; found")
            self.tracker.update(elements: result.elements)
            self.questionFound(result.elements)
            self.beginAccessibilitySession(result.group)
        }
    }

    // MARK: Screenshot version

    /// Takes the screenshot and finds the answer rows in it. Main thread.
    private func captureScreen(cursor: CGPoint) {
        let window = options.fullScreen ? nil : ScreenGrabber.windowFrame(containing: cursor)
        let started = Date()
        ScreenGrabber.capture(displayContaining: cursor) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                DispatchQueue.main.async {
                    log("Screenshot failed: \(error)")
                    self.busy = false
                }
            case .success(let capture):
                self.feel(.click)
                log(String(format: "Screenshot %dx%d px (%.1fx) in %.0f ms", capture.image.width, capture.image.height,
                           capture.scaleX, Date().timeIntervalSince(started) * 1000))
                self.analysisQueue.async { self.analyze(capture, cursor: cursor, window: window) }
            }
        }
    }

    private func analyze(_ capture: ScreenCapture, cursor: CGPoint, window: CGRect?) {
        // Look only inside the window under the cursor (clipped to this display) unless --full-screen.
        let full = CGRect(x: 0, y: 0, width: capture.image.width, height: capture.image.height)
        var region = full
        if let window {
            let r = capture.pixelRect(fromGlobal: window).integral.intersection(full)
            if !r.isNull, r.width >= 100, r.height >= 100 { region = r }
        }
        guard let image = capture.image.cropping(to: region) else {
            DispatchQueue.main.async { self.busy = false }
            return
        }
        let cursorPixel = capture.pixelPoint(fromGlobal: cursor)
        let focus = CGPoint(x: cursorPixel.x - region.minX, y: cursorPixel.y - region.minY)

        let result = detector.detect(image, focus: focus)
        // Analysed-image pixels → screenshot pixels → global points (what the cursor reports).
        func global(_ rect: CGRect) -> CGRect { capture.globalRect(fromPixel: rect.offsetBy(dx: region.minX, dy: region.minY)) }
        let rows = result.rows.map { global($0.rect) }
        let elements = QuizElement.list(question: result.question.map { ($0.text, global($0.rect)) },
                                        answers: zip(result.rows, rows).map { (text: $0.0.text, rect: $0.1) })

        if let dir = options.debugDir { saveDebug(image, result: result, focus: focus, dir: dir) }

        DispatchQueue.main.async {
            self.busy = false
            log(String(format: "Layout: %d text lines, %d answer rows via %@ (OCR %.0f ms, total %.0f ms)",
                       result.lines.count, rows.count, result.strategy, result.ocrSeconds * 1000, result.totalSeconds * 1000))
            if self.options.verbose { result.candidates.forEach { log("  candidate \($0)") } }
            guard !rows.isEmpty else {
                self.feel(.nothing)
                return
            }
            self.tracker.arm(elements: elements)
            self.questionFound(elements)
            self.scheduleExpiry()
        }
    }

    private func scheduleExpiry() {
        expiry?.cancel()
        guard options.ttl > 0 else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.tracker.isArmed else { return }
            self.endAccessibilitySession()
            self.tracker.disarm()
            log("Rows expired; draw a circle to scan again.")
        }
        expiry = item
        DispatchQueue.main.asyncAfter(deadline: .now() + options.ttl, execute: item)
    }

    private func handleScroll(_ event: NSEvent) {
        guard event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 else { return }
        // Accessibility rows follow the page: re-read them once the scroll pauses.
        if let group = axGroup, tracker.isArmed {
            pendingRescan?.cancel()
            let generation = axGeneration
            let item = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.pendingRescan = nil
                self.axQueue.async { self.refreshAccessibility(group, generation: generation) }
            }
            pendingRescan = item
            DispatchQueue.main.asyncAfter(deadline: .now() + (group.kind == .text ? 0.25 : 0.1), execute: item)
            return
        }
        guard tracker.isArmed || pendingRescan != nil else { return }
        if tracker.isArmed {
            tracker.disarm()
            log(options.rescanOnScroll ? "Scrolled; rescanning when it settles." : "Scrolled; rows cleared. Draw a circle to scan again.")
        }
        guard options.rescanOnScroll else { return }
        pendingRescan?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.pendingRescan = nil
            self?.trigger()
        }
        pendingRescan = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: item)
    }

    private func saveDebug(_ image: CGImage, result: LayoutResult, focus: CGPoint, dir: String) {
        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        let folder = URL(fileURLWithPath: (dir as NSString).expandingTildeInPath, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try DebugRenderer.writePNG(image, to: folder.appendingPathComponent("capture-\(stamp).png"))
            if let annotated = DebugRenderer.annotate(image, result: result, focus: focus) {
                let url = folder.appendingPathComponent("annotated-\(stamp).png")
                try DebugRenderer.writePNG(annotated, to: url)
                log("Debug image: \(url.path)")
            }
        } catch {
            log("Could not save debug images: \(error)")
        }
    }
}
