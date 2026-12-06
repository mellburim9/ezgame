import AppKit
import CoreGraphics
import Foundation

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
    private let circleCursorAnchor = CircleCursorAnchor()
    private var questionOwnerPID: pid_t?
    private var anchoredWindowIsFrontmost = true
    private var anchoredQuestion = AnchoredQuestionState()
    // Accessed only on axQueue: coalesce refreshes while rebuilding stale native nodes.
    private var axRecoveryGeneration: Int?

    private var activityCard = ScanActivity(phase: .idle)

    private func publishCard() {
        guard ProcessInfo.processInfo.environment["EZGAME_ACTIVITY"] == "1" else { return }
        var card = activityCard
        if card.question == nil && (card.phase == .waiting || card.phase == .answered || inspectReading) {
            card.question = tracker.elements.first { $0.id == .question }?.text
            card.choices = tracker.elements.filter { $0.id != .question }.map { $0.id.short + ". " + $0.text }
        }
        guard let data = try? JSONEncoder().encode(card) else { return }
        print(ScanActivity.prefix + String(decoding: data, as: UTF8.self))
        fflush(stdout)
    }

    private func notice(_ message: String) {
        claudeSession.invalidateAutomaticRequests()
        cardKey = nil
        activityCard = ScanActivity(phase: .notice, message: message)
        publishCard()
    }

    private var writtenPrompt = WrittenPrompt.initial
    private var writtenRequest: ClaudeCode.RequestHandle?
    private var writer: WrittenTyping?
    private var inspectReading = false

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
    private let capsLock: CapsLock
    private(set) var muted = false

    /// Plays a haptic unless caps lock has muted them.
    private func feel(_ pattern: Haptics.Pattern) {
        if anchoredQuestion.isVerifying { return }
        if let owner = questionOwnerPID,
           !anchoredWindowIsFrontmost || NSWorkspace.shared.frontmostApplication?.processIdentifier != owner { return }
        if !muted && capsLock.ticket() != nil { haptics.play(pattern) }
    }

    func startCapsLockSwitch() {
        capsLock.onChange = { [weak self] enabled in
            guard let self else { return }
            self.muted = !enabled
            if !enabled {
                self.pendingRescan?.cancel()
                self.expiry?.cancel()
                self.endAccessibilitySession()
                self.tracker.disarm()
                self.anchoredQuestion.invalidate()
                self.writtenRequest?.cancel()
                self.writtenRequest = nil
                self.writer?.stop()
                self.writer = nil
                self.request?.cancel()
                self.request = nil
                self.claudeSession = self.makeClaudeSession()
                self.cardKey = nil
                self.lastRequestCard = nil
                self.busy = false
            }
            self.activityCard = ScanActivity(phase: .notice, message: enabled
                ? "Scanning enabled. Draw a circle above a question."
                : "Scanning paused. Turn Caps Lock on to scan.")
            self.publishCard()
            log(self.activityCard.message)
        }
        capsLock.start()
    }

    init(options: Options, capsLock: CapsLock = CapsLock()) throws {
        self.capsLock = capsLock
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
        if !AX.isTrusted(prompt: true) {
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
        let anchors = circleCursorAnchor
        let fingers = options.fingers
        let gate = capsLock
        touch.onFrame = { device, contacts, timestamp in
            anchors.record(device: UInt(bitPattern: device.ref), point: gate.ticket() == nil ? nil : CGEvent(source: nil)?.location,
                               at: timestamp, active: contacts.count == fingers)
        }
        touch.onCircle = { [weak self] circle, device in
            guard let ticket = gate.ticket() else { return }
            let anchor = anchors.point(device: UInt(bitPattern: device.ref), circleDuration: circle.duration)
            DispatchQueue.main.async {
                guard gate.accepts(ticket) else { return }
                log(String(format: "Circle: radius %.1f mm in %.2f s (%@)", circle.radius, circle.duration,
                           circle.clockwise ? "clockwise" : "counter-clockwise"))
                self?.trigger(at: anchor, fromCircleGesture: true)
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
        prepareBrowsers()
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
        if text == "written-prompt" || text.hasPrefix("written-prompt ") {
            let payload = String(text.dropFirst("written-prompt ".count))
            if let data = Data(base64Encoded: payload), let prompt = String(data: data, encoding: .utf8) { writtenPrompt = prompt }
            return
        }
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
        case "inspect on": inspectReading = true; if activityCard.phase != .idle { publishCard() }
        case "inspect off": inspectReading = false; if activityCard.phase != .idle { publishCard() }
        case "claude":
            sendToClaude()
        case _ where text.lowercased().hasPrefix("claude "):
            sendToClaude(instruction: String(text.dropFirst("claude ".count)))
        default:
            do { setSelection(try HapticSelection.parse(text, current: selection)) } catch { log("\(error)") }
        }
    }

    // MARK: Claude Code

    private var request: ClaudeCode.RequestHandle?
    private var lastRequestCard: ScanActivity?
    private var cardKey: String?
    private lazy var claudeSession = makeClaudeSession()

    private func makeClaudeSession() -> ClaudeQuestionSession {
        let session = ClaudeQuestionSession { [weak self] prompt, completion in
            guard let self, let ticket = self.capsLock.ticket(), !self.muted else { return }
            self.request = ClaudeCode.send(prompt) { result in
                guard self.capsLock.accepts(ticket) else { return }
                self.request = nil
                completion(result)
            }
        }
        session.onAutomaticRequest = { [weak self] in
            guard let self else { return }
            var waiting = HapticSelection(active: [])
            waiting.set(.question, self.selection.contains(.question))
            self.setSelection(waiting)
        }
        session.onComplete = { [weak self, weak session] request, result in
            guard let self else { return }
            guard self.tracker.isArmed, self.cardKey == request.key,
                  ClaudeCode.prompt(elements: self.tracker.elements) == request.key else {
                session?.allowAutomaticRetry(forKey: request.key)
                return
            }
            switch result {
            case .failure(let error):
                self.notice("Unable to get an answer. Try asking again.")
                log("Claude Code: " + String(describing: error))
            case .success(let answer):
                var next = HapticSelection(active: Set(answer.picked.map(ElementID.answer)))
                next.set(.question, self.selection.contains(.question))
                self.setSelection(next)
                let choices = self.tracker.elements.filter { $0.id != .question }
                self.activityCard = ScanActivity(requestID: self.lastRequestCard?.requestID, phase: .answered,
                    answers: answer.picked.compactMap { i in
                        guard choices.indices.contains(i) else { return nil }
                        return choices[i].id.short + ". " + choices[i].text
                    })
                self.lastRequestCard = self.activityCard
                self.publishCard()
                if self.anchoredQuestion.key == nil || self.anchoredQuestion.answerReady(for: request.key) {
                    self.feel(.click)
                }
            }
        }
        return session
    }

    private func submit(_ elements: [QuizElement], instruction: String? = nil, manual: Bool) {
        guard !muted, capsLock.ticket() != nil, let key = ClaudeCode.prompt(elements: elements),
              let prompt = ClaudeCode.prompt(elements: elements, instruction: instruction) else { return }
        if !manual, key == cardKey, let lastRequestCard {
            activityCard = lastRequestCard
        } else {
            cardKey = key
            activityCard = ScanActivity(requestID: UUID(), phase: .waiting)
            lastRequestCard = activityCard
        }
        publishCard()
        let input = ClaudeQuestionSession.Request(prompt: prompt, key: key,
            answerCount: elements.filter { $0.id != .question }.count)
        if manual { claudeSession.requestManually(input) }
        else { claudeSession.requestAutomatically(input) }
    }

    private func questionFound(_ elements: [QuizElement]) {
        if !options.noClaude { submit(elements, manual: false) }
    }

    func sendToClaude(instruction: String? = nil) {
        submit(tracker.elements, instruction: instruction, manual: true)
    }

    func stop() {
        writtenRequest?.cancel()
        writer?.stop()
        writer = nil
        request?.cancel()
        capsLock.stop()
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
    func trigger(at anchor: CGPoint? = nil, fromCircleGesture: Bool = false) {
        guard !busy, !muted, let ticket = capsLock.ticket() else { return }
        busy = true
        claudeSession.cancelQueuedAutomaticRequest()
        pendingRescan?.cancel()
        pendingRescan = nil
        endAccessibilitySession()
        tracker.disarm()

        anchoredQuestion.invalidate()
        questionOwnerPID = nil
        anchoredWindowIsFrontmost = true
        let cursor = anchor ?? CGEvent(source: nil)?.location ?? .zero
        writer?.stop()
        writer = nil
        let trusted = AX.isTrusted(prompt: false)
        guard trusted else {
            if options.source != .ax { return captureScreen(cursor: cursor) }
            busy = false
            return notice("Allow EZGame in System Settings → Accessibility, then try again.")
        }
        let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
        activityCard = ScanActivity(phase: .reading, message: "Reading the question from the page…")
        publishCard()
        let started = Date()
        let allowText = options.source == .ax
        axQueue.async {
            guard self.capsLock.accepts(ticket) else { return }
            let hitWindow = AX.element(at: cursor).flatMap(AX.window(of:))
            let window = hitWindow ?? pid.flatMap { AX.frontWindow(pid: $0) }
            let snap = window.flatMap { self.axScanner.snapshotWithWebContent($0) }
            let match = WrittenField.at(cursor).map(WrittenField.Match.field)
                ?? snap.map { WrittenField.match(in: $0, at: cursor) } ?? .none
            let result: AXScanResult?
            if case .none = match, let snap, self.options.source != .screen {
                result = fromCircleGesture ? self.axScanner.scanGesture(snapshot: snap, focus: cursor, allowText: allowText)
                    : self.axScanner.scan(snapshot: snap, focus: cursor, allowText: allowText)
            } else { result = nil }
            DispatchQueue.main.async {
                guard self.capsLock.accepts(ticket) else { return }
                switch match {
                case .field(let field):
                    guard let window, let pid else {
                        self.busy = false
                        return self.notice("Could not identify the answer window. Scan the field again.")
                    }
                    guard ScreenGrabber.hasPermission() else {
                        ScreenGrabber.requestPermission()
                        self.busy = false
                        return self.notice("Answer field found. Allow Screen Recording for EZGame, then scan it again.")
                    }
                    return self.scanWritten(at: cursor, ticket: ticket, field: field, window: window, pid: pid)
                case .ambiguous:
                    self.busy = false
                    return self.notice("Two answer fields are close together. Draw the circle above the center of one field.")
                case .none: break
                }
                if self.options.source == .screen { return self.captureScreen(cursor: cursor) }
                self.finishAccessibilityScan(result, cursor: cursor, started: started)
            }
        }
    }

    private func scanWritten(at cursor: CGPoint, ticket: Int, field: WrittenField, window: AXUIElement, pid: pid_t) {
        guard let target = WrittenWindow(at: cursor, pid: pid, resolvedWindow: window), target.isActive else {
            busy = false
            return notice("Place the pointer over the active question window.")
        }
        activityCard = ScanActivity(phase: .reading, message: "Reading the question window…")
        publishCard()
        let prompt = writtenPrompt
        analysisQueue.async {
            target.capture(allowed: { self.capsLock.accepts(ticket) }) { result in
                self.analysisQueue.async {
                    guard self.capsLock.accepts(ticket) else { return }
                    let scan = result.flatMap { image -> Result<String, Error> in
                        let lines = self.detector.recognizeText(image)
                        guard !lines.isEmpty else { return .failure(AppError("No readable text in this window.")) }
                        return .success(field.context(lines: lines, window: target.frame, image: image))

                    }
                    DispatchQueue.main.async {
                        guard self.capsLock.accepts(ticket) else { return }
                        switch scan {
                        case .failure(let error):
                            self.busy = false
                            self.notice(String(describing: error))
                        case .success(let text):
                            guard target.isActive else {
                                self.busy = false
                                return self.notice("Question window changed. Scan again.")
                            }
                            self.feel(.click)
                            let id = UUID()
                            self.activityCard = ScanActivity(requestID: id, phase: .waiting, question: text)
                            self.publishCard()
                            let instruction = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
                            let input = "Instructions:\n" + instruction + "\n\nScreen scan:\n" + text
                            self.writtenRequest = ClaudeCode.send(input, timeout: 180, writtenInstructions: field.instructions) { result in
                                guard self.capsLock.accepts(ticket) else { return }
                                self.writtenRequest = nil
                                self.busy = false
                                do {
                                    let answer = try field.answer(from: result.get())
                                    let writer = try WrittenTyping(answer: answer, target: target, field: field.element, enabled: { [gate = self.capsLock] in gate.accepts(ticket) })
                                    self.writer = writer
                                    self.activityCard = ScanActivity(requestID: id, phase: .answered, answers: [answer])
                                    self.publishCard()
                                    self.feel(.click)
                                } catch { self.notice(String(describing: error)) }
                            }
                        }
                    }
                }
            }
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
            let message = "No answer field or complete set of choices found here. For a written answer, click inside the blank and draw the circle there."
            notice(message)
            log(message)
            feel(.click)
            feel(.nothing)
            busy = false
            return
        }
        feel(.click)
        busy = false
        if result.group.fromCircle {
            questionOwnerPID = AX.pid(of: result.group.window)
            if let key = ClaudeCode.prompt(elements: result.elements) { anchoredQuestion.activate(key) }
        }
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
        guard let ticket = capsLock.ticket(), group.kind != .text else { return }  // plain text has no live elements; rescanned on scroll
        let timer = DispatchSource.makeTimerSource(queue: axQueue)
        timer.schedule(deadline: .now() + 0.25, repeating: 0.25)
        timer.setEventHandler { [weak self] in self?.refreshAccessibility(group, generation: generation, ticket: ticket) }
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
    private func refreshAccessibility(_ group: AXAnswerGroup, generation: Int, ticket: Int) {
        guard capsLock.accepts(ticket), axRecoveryGeneration != generation else { return }
        if group.fromCircle {
            let owner = AX.pid(of: group.window)
            let app = AXUIElementCreateApplication(owner)
            let front = AX.attribute(app, kAXFocusedWindowAttribute)
            let active = AX.attribute(app, kAXFrontmostAttribute) as? Bool ?? false
            if !active || front.map({ !CFEqual($0, group.window) }) == true {
                DispatchQueue.main.async {
                    guard self.capsLock.accepts(ticket), generation == self.axGeneration else { return }
                    self.anchoredWindowIsFrontmost = false
                }
                return
            }
            DispatchQueue.main.async {
                guard self.capsLock.accepts(ticket), generation == self.axGeneration else { return }
                self.anchoredWindowIsFrontmost = true
            }
        }
        if let elements = axScanner.refresh(group) {
            DispatchQueue.main.async {
                guard self.capsLock.accepts(ticket), generation == self.axGeneration else { return }
                self.tracker.update(elements: elements)
            }
            return
        }
        if group.fromCircle {
            axRecoveryGeneration = generation
            DispatchQueue.main.async {
                guard self.capsLock.accepts(ticket), generation == self.axGeneration, self.tracker.isArmed else { return }
                self.anchoredQuestion.beginVerification()
                self.tracker.pause()
            }
            guard capsLock.accepts(ticket) else { return }
            let reread = axScanner.scan(window: group.window, focus: group.focus,
                                        allowText: options.source == .ax, fromCircle: true)
            DispatchQueue.main.async {
                guard self.capsLock.accepts(ticket), generation == self.axGeneration, self.tracker.isArmed else { return }
                if let reread, let rebound = group.rebind(to: reread),
                   let key = ClaudeCode.prompt(elements: rebound.elements), self.anchoredQuestion.accepts(key) {
                    let notifyReady = self.anchoredQuestion.finishVerification(for: key)
                    self.tracker.update(elements: rebound.elements)
                    self.tracker.resume()
                    self.beginAccessibilitySession(rebound.group)
                    if notifyReady { self.feel(.click) }
                    return
                }
                self.endAccessibilitySession()
                self.tracker.disarm()
                self.anchoredQuestion.invalidate()
                self.notice("The page changed. Draw a circle above the question again.")
                log(reread == nil
                    ? "Could not verify the full question/options; draw a new circle. Hover feedback stopped. Nothing sent automatically."
                    : "Question or options changed; draw a new circle above the next question. Nothing sent automatically.")
            }
            return
        }
        let result = axScanner.scan(window: group.window, focus: group.focus, allowText: options.source == .ax)
        DispatchQueue.main.async {
            guard self.capsLock.accepts(ticket), generation == self.axGeneration, self.tracker.isArmed else { return }
            guard let result else {
                self.notice("The choices are no longer visible. Scan the question again.")
                log("Answers are gone; draw a circle to scan again.")
                self.endAccessibilitySession()
                self.tracker.disarm()
                self.anchoredQuestion.invalidate()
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
        guard let ticket = capsLock.ticket() else { return }
        activityCard = ScanActivity(phase: .reading, message: "Waiting for screenshot and text recognition…")
        publishCard()
        let window = options.fullScreen ? nil : ScreenGrabber.windowFrame(containing: cursor)
        let started = Date()
        ScreenGrabber.capture(displayContaining: cursor, allowed: { self.capsLock.accepts(ticket) }) { [weak self] result in
            guard let self, self.capsLock.accepts(ticket) else { return }
            switch result {
            case .failure(let error):
                DispatchQueue.main.async {
                    guard self.capsLock.accepts(ticket) else { return }
                    self.notice("Could not read the screen. Check Screen Recording access.")
                    log("Screenshot failed: \(error)")
                    self.busy = false
                }
            case .success(let capture):
                self.feel(.click)
                log(String(format: "Screenshot %dx%d px (%.1fx) in %.0f ms", capture.image.width, capture.image.height,
                           capture.scaleX, Date().timeIntervalSince(started) * 1000))
                self.analysisQueue.async { self.analyze(capture, cursor: cursor, window: window, ticket: ticket) }
            }
        }
    }

    private func analyze(_ capture: ScreenCapture, cursor: CGPoint, window: CGRect?, ticket: Int) {
        guard capsLock.accepts(ticket) else { return }
        // Look only inside the window under the cursor (clipped to this display) unless --full-screen.
        let full = CGRect(x: 0, y: 0, width: capture.image.width, height: capture.image.height)
        var region = full
        if let window {
            let r = capture.pixelRect(fromGlobal: window).integral.intersection(full)
            if !r.isNull, r.width >= 100, r.height >= 100 { region = r }
        }
        guard let image = capture.image.cropping(to: region) else {
            DispatchQueue.main.async { if self.capsLock.accepts(ticket) { self.busy = false } }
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

        if capsLock.accepts(ticket), let dir = options.debugDir { saveDebug(image, result: result, focus: focus, dir: dir) }

        DispatchQueue.main.async {
            guard self.capsLock.accepts(ticket) else { return }
            self.busy = false
            log(String(format: "Layout: %d text lines, %d answer rows via %@ (OCR %.0f ms, total %.0f ms)",
                       result.lines.count, rows.count, result.strategy, result.ocrSeconds * 1000, result.totalSeconds * 1000))
            if self.options.verbose { result.candidates.forEach { log("  candidate \($0)") } }
            guard !rows.isEmpty else {
                self.notice("No answer choices found. Show the full question and scan again.")
                if self.inspectReading {
                    log("Scan inspector: no answer group. OCR text:\n" + result.lines.map { $0.text }.joined(separator: "\n"))
                }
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
            self.notice("Scan expired. Draw a circle to read the question again.")
            log("Rows expired; draw a circle to scan again.")
        }
        expiry = item
        DispatchQueue.main.asyncAfter(deadline: .now() + options.ttl, execute: item)
    }

    private func handleScroll(_ event: NSEvent) {
        guard let ticket = capsLock.ticket() else { return }
        guard event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 else { return }
        // Accessibility rows follow the page: re-read them once the scroll pauses.
        if let group = axGroup, tracker.isArmed {
            pendingRescan?.cancel()
            let generation = axGeneration
            let item = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.pendingRescan = nil
                self.axQueue.async { self.refreshAccessibility(group, generation: generation, ticket: ticket) }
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
