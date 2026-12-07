import AppKit
import SwiftUI

@main
struct AutomatonApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup("EZGame Preview", id: "main") {
            RootView(delegate: delegate)
                .environmentObject(delegate.runner)
                .frame(minWidth: 800, minHeight: 600)
        }
        .commands { CommandGroup(replacing: .newItem) {} }
        .defaultSize(width: 940, height: 680)
        .windowResizability(.contentMinSize)

        Window("Written Answers", id: "written") {
            WrittenAnswers()
        }
        .defaultSize(width: 540, height: 260)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor let runner = Runner()

    private var quitMonitor: Any?

    @MainActor func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        NotificationCenter.default.addObserver(self, selector: #selector(windowBecameKey(_:)),
                                               name: NSWindow.didBecomeKeyNotification, object: nil)
    }

    @objc private func windowBecameKey(_ notification: Notification) {
        // A minimized window can create its own Dock tile even for an accessory app.
        guard let window = notification.object as? NSWindow, window.styleMask.contains(.miniaturizable) else { return }
        window.styleMask.remove(.miniaturizable)
    }

    @MainActor func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        quitMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            guard modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "q" || event.keyCode == 12 else { return event }
            NSApp.terminate(nil)
            return nil
        }
        NSApp.applicationIconImage = Brand.image
        NSApp.activate(ignoringOtherApps: true)
    }

    var openMainWindow: (() -> Void)?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    @MainActor func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let window = sender.windows.first(where: { $0.title == "EZGame Preview" && $0.canBecomeMain && ($0.isVisible || $0.isMiniaturized) }) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else {
            openMainWindow?()
        }
        sender.activate(ignoringOtherApps: true)
        return false
    }

    @MainActor func applicationWillTerminate(_ notification: Notification) {
        if let quitMonitor { NSEvent.removeMonitor(quitMonitor) }
        NotificationCenter.default.removeObserver(self)
        runner.terminate()
    }
}

struct RootView: View {
    let delegate: AppDelegate
    @Environment(\.openWindow) private var openWindow
    @AppStorage("hasReadQuickStart") private var hasReadQuickStart = false
    @State private var showingGuide = false

    var body: some View {
        MainView(guide: { showingGuide = true })
            .onAppear {
                let open = openWindow
                delegate.openMainWindow = { open(id: "main") }
                if !hasReadQuickStart { showingGuide = true }
            }
            .sheet(isPresented: $showingGuide) {
                QuickStart { hasReadQuickStart = true; showingGuide = false }
            }
    }
}

// MARK: Info button

/// An ⓘ next to a setting: hovering (or clicking) it shows what the setting does.
/// VoiceOver reads the same text as the button's help.
struct InfoButton: View {
    let text: String
    @State private var hovering = false
    @State private var pinned = false

    var body: some View {
        Button {
            pinned.toggle()
        } label: {
            Image(systemName: "info.circle")
                .foregroundStyle(hovering || pinned ? Color.accentColor : Color.secondary)
        }
        .buttonStyle(.plain)
        .onHover { inside in
            hovering = inside
        }
        .popover(isPresented: Binding(get: { hovering || pinned },
                                      set: { if !$0 { hovering = false; pinned = false } }),
                 arrowEdge: .trailing) {
            Text(text)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 280, alignment: .leading)
                .padding(12)
        }
        .accessibilityLabel("More info")
        .accessibilityHint(text)
    }
}

/// A setting with its ⓘ on the right.
struct InfoRow<Content: View>: View {
    let info: String
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            content
            InfoButton(text: info)
        }
    }
}

// MARK: Settings and control

private let sessionGradient = LinearGradient(
    colors: [Color(red: 0.06, green: 0.14, blue: 0.20), Color(red: 0.08, green: 0.30, blue: 0.33)],
    startPoint: .topLeading, endPoint: .bottomTrailing
)

private enum SettingsTab: String, CaseIterable {
    case scan = "Scan", feedback = "Feedback", more = "More"
}

struct MainView: View {
    @Environment(\.openWindow) private var openWindow
    @AppStorage("writtenScanPrompt") private var writtenPrompt = WrittenPrompt.initial
    @EnvironmentObject private var runner: Runner
    @State private var settings = Settings.load()
    @State private var tab = SettingsTab.scan
    let guide: () -> Void
    @State private var accessibilityReady = AXIsProcessTrusted()
    @State private var captureReady = CGPreflightScreenCaptureAccess()


    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HSplitView {
                VStack(alignment: .leading, spacing: 0) {
                    Picker("Settings", selection: $tab) {
                        ForEach(SettingsTab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().padding(16)
                    settingsForm
                }
                .frame(minWidth: 380, idealWidth: 420)
                logView.frame(minWidth: 350)

            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            accessibilityReady = AXIsProcessTrusted()
            captureReady = CGPreflightScreenCaptureAccess()
        }
        .onChange(of: writtenPrompt) { _, value in runner.updateWrittenPrompt(value) }
        .onChange(of: settings) { old, new in
            new.save()
            if new.selection != old.selection { runner.setSelection(new.selection) }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            BrandMark(size: 46)
            VStack(alignment: .leading, spacing: 4) {
                Text("EZGame").font(.system(size: 25, weight: .semibold, design: .rounded))
                HStack(spacing: 6) {
                    Circle().fill(runner.running ? Color.mint : Color.white.opacity(0.55)).frame(width: 7, height: 7)
                    Text(runner.running ? "Session running" : "Session stopped").font(.subheadline)
                }.foregroundStyle(.white.opacity(0.85))
            }.foregroundStyle(.white)
            Spacer()
            Button { openWindow(id: "written") } label: {
                Label("Written Answers", systemImage: "square.and.pencil")
            }
            .buttonStyle(.plain).foregroundStyle(.white)
            Button(action: guide) { Label("Guide", systemImage: "book") }
                .buttonStyle(.plain).foregroundStyle(.white).padding(.trailing, 8)
            Button(runner.running ? "Stop" : "Start") {
                runner.running ? runner.stop() : runner.start(settings, prompt: writtenPrompt)
            }
            .disabled(runner.testing)
            .keyboardShortcut("r", modifiers: .command)
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .tint(runner.running ? .red : .teal)
        }
        .padding(.horizontal, 22).padding(.vertical, 16)
        .background(sessionGradient)
    }

    private var settingsForm: some View {
        Form {
            if tab == .scan {
            Section("Mac permissions") {
                permissionRow("Accessibility", ready: accessibilityReady, pane: "Accessibility")
                permissionRow("Screen Recording (written answers and screenshots)", ready: captureReady, pane: "ScreenCapture")
            }
            Section("Written answers") {
                    Text("Point just above the center of the answer field and draw a circle. After the second pulse, click that field and press a typing key for each character. For multiple choice, draw the circle above the question.")
                    Button("Edit prompt") { openWindow(id: "written") }
                }
            Section("Question source") {
                InfoRow(info: "Where the question and its answers are read from.\n\nAccessibility reads the page's structure directly: fast and exact, needs only the Accessibility permission.\n\nAccessibility, then screenshot tries that first and falls back to a screenshot when the page exposes no answer controls.\n\nScreenshot + text recognition reads the pixels on screen. Works on anything visible but is slower, and needs the Screen Recording permission.") {
                    Picker("Read from", selection: $settings.source) {
                        ForEach(Settings.Source.allCases) { Text($0.title).tag($0) }
                    }
                }
                InfoRow(info: "Screenshot modes only. Normally just the window under the cursor is scanned. Turn this on to scan the whole display, e.g. when the question spans several windows.") {
                    Toggle("Scan the whole screen", isOn: $settings.fullScreen)
                }
                .disabled(settings.source == .ax)
                InfoRow(info: "Screenshot modes only. Uses quicker text recognition. Answers are found sooner, but short or small text may be misread.") {
                    Toggle("Fast text recognition", isOn: $settings.fastOCR)
                }
                .disabled(settings.source == .ax)
            }

            Section("Claude Code") {
                Text("Scanning sends the question and answer choices to Claude Code. When the answer is ready, the trackpad pulses. Hover over a selected answer to feel a short tick.")
                Button("Ask about the last question again") { runner.askAgain() }
                    .disabled(!runner.running)
            }
            Section("Gesture") {
                InfoRow(info: "How many fingers you use to draw the circle on the trackpad that starts a scan. More fingers make accidental scans less likely.") {
                    Stepper("Fingers for the circle: \(settings.fingers)", value: $settings.fingers, in: 1...4)
                }
            }

            }
            if tab == .feedback {
            Section("What gives a tick") {
                InfoRow(info: "Tick when the cursor moves onto the question text, so you can tell where the question is.") {
                    Toggle("Question", isOn: $settings.tickQuestion)
                }
                InfoRow(info: "Tick each time the cursor moves onto any answer option. Turn it off to pick individual letters below. Changes apply immediately, even while running.") {
                    Toggle("Every answer option", isOn: $settings.tickEveryAnswer)
                }
                if !settings.tickEveryAnswer {
                    InfoRow(info: "Only these options tick. Letters go by position: A is the first option, B the second, and so on.") {
                        HStack {
                            ForEach(Settings.answerLetters.indices, id: \.self) { i in
                                Toggle(Settings.answerLetters[i], isOn: answerBinding(i))
                                    .toggleStyle(.button)
                                    .accessibilityLabel("Option \(Settings.answerLetters[i])")
                            }
                        }
                    }
                }
            }

            Section("Trackpad feedback") {
                feedbackPicker("Hover over an answer", selection: $settings.tickID, event: "hover")
                feedbackPicker("Scan complete or answer ready", selection: $settings.clickID, event: "ready")
                Text(runner.running
                     ? "Stop the session to try a pulse. Changes apply the next time you start."
                     : "Rest a finger on the trackpad and click Try. You’ll feel one pulse.")
                    .font(.caption).foregroundStyle(.secondary)
                DisclosureGroup("More waveforms") {
                    Stepper("Hover waveform: \(settings.tickID)", value: $settings.tickID, in: 1...16)
                    Stepper("Ready waveform: \(settings.clickID)", value: $settings.clickID, in: 1...16)
                }
                Text("Caps Lock on enables scanning. Turn it off to pause reading, requests and haptics.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            }
            if tab == .more {
            Section("Advanced") {
                InfoRow(info: "After this long the found answers are forgotten and you need to draw the circle again. 0 means never.") {
                    Stepper("Forget answers after: \(settings.ttl == 0 ? "never" : "\(settings.ttl) s")",
                            value: $settings.ttl, in: 0...1800, step: 30)
                }
                InfoRow(info: "Screenshot modes: scrolling moves the answers, so they're cleared. With this on, the screen is scanned again automatically once scrolling stops. (Accessibility mode always follows the page.)") {
                    Toggle("Rescan after scrolling", isOn: $settings.rescanOnScroll)
                }
                InfoRow(info: "Screenshot modes only. How strong a colour change must be to count as the border of an answer box. Lower finds fainter borders but may pick up noise; higher ignores faint ones.") {
                    Stepper("Border threshold: \(settings.edgeThreshold)", value: $settings.edgeThreshold, in: 1...64)
                }
                .disabled(settings.source == .ax)
                InfoRow(info: "Writes more detail to the log: how answers were detected. Useful when something isn't found.") {
                    Toggle("Detailed log", isOn: $settings.verbose)
                }
                InfoRow(info: "Puts every setting back to its default.") {
                    Button("Reset settings") {
                        settings = Settings()
                        writtenPrompt = WrittenPrompt.initial
                    }
                }
            }


            }
            if runner.running {
                Text("Apart from what gives a tick, changes apply after restarting.")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        .formStyle(.grouped)
    }

    private func feedbackPicker(_ title: String, selection: Binding<Int>, event: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            HStack {
                Picker(title, selection: selection) {
                    Text("Light · short tap").tag(3)
                    Text("Firm · strong click").tag(6)
                    if ![3, 6].contains(selection.wrappedValue) {
                        Text("Custom · waveform \(selection.wrappedValue)").tag(selection.wrappedValue)
                    }
                }
                .labelsHidden()
                Button("Try") { runner.previewHaptic(settings, event: event) }
                    .accessibilityLabel("Try pulse: \(title)")
                    .disabled(runner.running || runner.testing)
            }
        }
        .padding(.vertical, 2)
    }

    private func permissionRow(_ name: String, ready: Bool, pane: String) -> some View {
        LabeledContent(name) {
            if ready {
                Label("Allowed", systemImage: "checkmark.circle")
            } else {
                Button("Open Settings…") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + pane) {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }
    }

    private var logView: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label("Session log", systemImage: "waveform.path.ecg").font(.system(size: 19, weight: .semibold, design: .rounded))
                Spacer()
                Button("Clear") { runner.clearLog() }
            }
            .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 12)
            Toggle("Scan inspector", isOn: $runner.inspectReading)
                .help("Show the recognized question and choices.")
                .toggleStyle(.switch).controlSize(.small).padding(.horizontal, 20).padding(.bottom, 12)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if runner.inspectReading || runner.activity.phase == .waiting, let question = runner.activity.question {
                        VStack(alignment: .leading, spacing: 5) {
                            Label("Question", systemImage: "text.quote").foregroundStyle(.secondary)
                            Text(question).font(.headline)
                            ForEach(runner.activity.choices.indices, id: \.self) { i in
                                Text(runner.activity.choices[i]).font(.callout)
                            }
                        }
                        Divider()
                    }
                    VStack(alignment: .leading, spacing: 8) {
                    switch runner.activity.phase {
                    case .idle:
                        Text(runner.running ? runner.activity.message : "Click Start to begin scanning.")
                            .foregroundStyle(.secondary)
                    case .reading:
                        Label(runner.activity.message, systemImage: "viewfinder").foregroundStyle(.teal)
                    case .waiting:
                        HStack { ProgressView().controlSize(.small); Text("Waiting for Claude’s answer…").font(.headline) }
                            .padding(10).background(.orange.opacity(0.13), in: RoundedRectangle(cornerRadius: 8))
                    case .answered:
                        VStack(alignment: .leading, spacing: 6) {
                            Label("Selected answer", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                            Text(runner.activity.answers.joined(separator: "\n")).font(.headline)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12).background(.green.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
                    case .notice:
                        Label(runner.activity.message, systemImage: "info.circle")
                    }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(16)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.18)))
                    DisclosureGroup("Saved log (\(runner.history.count))") {
                        ForEach(runner.history) { record in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(record.time.formatted(date: .abbreviated, time: .standard)).font(.caption).foregroundStyle(.secondary)
                                switch record.card.phase {
                                case .answered:
                                    Label("Claude’s answer", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                                    Text(record.card.answers.joined(separator: "\n")).font(.headline)
                                case .waiting: Text("Waiting for Claude").foregroundStyle(.orange)
                                default: Text(record.card.message)
                                }
                                if let question = record.card.question {
                                    Text(question).font(.headline)
                                    if record.card.phase == .waiting {
                                        Text(record.card.choices.joined(separator: "\n")).font(.callout)
                                    }
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
                            Divider()
                        }
                    }
                    DisclosureGroup("Technical details") {
                        Text(runner.log.isEmpty ? "No diagnostics yet." : runner.log)
                            .font(.system(.caption, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .textSelection(.enabled)
                .padding(18).frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color(nsColor: .textBackgroundColor))
        }
    }

    private func answerBinding(_ i: Int) -> Binding<Bool> {
        Binding(get: { settings.answers.contains(i) },
                set: { on in if on { settings.answers.insert(i) } else { settings.answers.remove(i) } })
    }
}
