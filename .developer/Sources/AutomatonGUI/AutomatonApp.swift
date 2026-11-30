import AppKit
import SwiftUI

@main
struct AutomatonApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("EZGame", id: "main") {
            RootView()
                .environmentObject(delegate.runner)
                .environmentObject(delegate.access)
                .frame(minWidth: 660, minHeight: 640)
        }
        .windowResizability(.contentMinSize)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor let runner = Runner()
    @MainActor lazy var access = AccessSession(runner: runner)

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.applicationIconImage = Brand.image
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    @MainActor func applicationWillTerminate(_ notification: Notification) {
        runner.terminate()
    }
}

/// Asks for the access code until this Mac has a valid one, then shows the settings.
struct RootView: View {
    @EnvironmentObject private var runner: Runner
    @State private var entered = ""
    @EnvironmentObject private var access: AccessSession
    @AppStorage("hasReadQuickStart") private var hasReadQuickStart = false
    @State private var showingGuide = false

    var body: some View {
        ZStack {
            if access.active {
                MainView(logout: access.logout, guide: { showingGuide = true })
            } else {
                VStack(alignment: .leading, spacing: 16) {
                    BrandMark(size: 70)
                    Text("Sign in to EZGame").font(.title.bold())
                    Text("Enter the access key provided by the project owner.")
                    SecureField("Access key", text: $entered)
                        .textFieldStyle(.roundedBorder)
                    Button("Sign in") { access.signIn(entered.trimmingCharacters(in: .whitespacesAndNewlines)) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(entered.isEmpty || access.checking)
                    Button("Getting started") { showingGuide = true }
                    Text(access.message).foregroundStyle(.secondary)
                }.frame(width: 360).padding()
            }
        }
        .onChange(of: access.active) { _, active in
            if active { entered = ""; showingGuide = !hasReadQuickStart }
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

struct MainView: View {
    @EnvironmentObject private var runner: Runner
    @State private var settings = Settings.load()
    let logout: () -> Void
    let guide: () -> Void
    @State private var accessibilityReady = AXIsProcessTrusted()
    @State private var captureReady = CGPreflightScreenCaptureAccess()


    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HSplitView {
                settingsForm.frame(minWidth: 360, idealWidth: 400)
                logView.frame(minWidth: 260)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            accessibilityReady = AXIsProcessTrusted()
            captureReady = CGPreflightScreenCaptureAccess()
        }
        .onChange(of: settings) { old, new in
            new.save()
            if new.selection != old.selection { runner.setSelection(new.selection) }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            BrandMark(size: 32)
            Circle()
                .fill(runner.running ? Color.green : Color.secondary.opacity(0.4))
                .frame(width: 10, height: 10)
                .accessibilityHidden(true)
            Text(runner.running ? "Running: draw a circle on the trackpad over a question" : "Stopped")
                .font(.headline)
            Spacer()
            Button(action: guide) { Label("Guide", systemImage: "book") }
            Button(runner.running ? "Stop" : "Start") {
                runner.running ? runner.stop() : runner.start(settings)
            }
            .disabled(runner.testing)
            .keyboardShortcut("r", modifiers: .command)
            .buttonStyle(.borderedProminent)
            .tint(runner.running ? .red : .accentColor)
        }
        .padding(12)
    }

    private var settingsForm: some View {
        Form {
            Section("Mac permissions") {
                permissionRow("Accessibility", ready: accessibilityReady, pane: "Accessibility")
                if settings.source != .ax {
                    permissionRow("Screen Recording", ready: captureReady, pane: "ScreenCapture")
                }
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
                Text("During a session, turn Caps Lock on to feel pulses or off to mute them.")
                    .font(.caption).foregroundStyle(.secondary)
            }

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
                    Button("Reset settings") { settings = Settings() }
                }
            }

            Section("Access") {
                Button("Sign out", action: logout)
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
                Text("Log").font(.headline)
                Spacer()
                Button("Clear") { runner.clearLog() }
            }
            .padding(8)
            ScrollViewReader { proxy in
                ScrollView {
                    Text(runner.log.isEmpty ? "Output from the tool appears here." : runner.log)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(runner.log.isEmpty ? .secondary : .primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                    Color.clear.frame(height: 1).id("end")
                }
                .onChange(of: runner.log) { proxy.scrollTo("end", anchor: .bottom) }
            }
            .background(Color(nsColor: .textBackgroundColor))
        }
    }

    private func answerBinding(_ i: Int) -> Binding<Bool> {
        Binding(get: { settings.answers.contains(i) },
                set: { on in if on { settings.answers.insert(i) } else { settings.answers.remove(i) } })
    }
}
