import SwiftUI

enum Brand {
    static let image: NSImage = {
        // The project artwork places its blue robot on the right side of the canvas.
        guard let url = Bundle.main.url(forResource: "logo", withExtension: "jpeg"),
              let src = NSImage(contentsOf: url) else { return NSImage(size: .zero) }
        let w = src.size.width, h = src.size.height
        let region = CGRect(x: w * 0.565, y: h * 0.185, width: w * 0.34, height: h * 0.61)
        return NSImage(size: NSSize(width: 192, height: 192), flipped: false) { rect in
            src.draw(in: rect, from: region, operation: .copy, fraction: 1)
            return true
        }
    }()
}

struct BrandMark: View {
    var size: CGFloat
    var body: some View {
        Image(nsImage: Brand.image).resizable().frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.24))
            .accessibilityHidden(true)
    }
}

struct QuickStart: View {
    let done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                BrandMark(size: 54)
                Text("Getting started").font(.largeTitle.bold())
            }
            Divider()
            step("terminal", "Set up Claude Code", "Install Claude Code and sign in to it on this Mac to receive answers.")
            step("hand.raised", "Allow access", "In Mac permissions, open System Settings and allow Accessibility for EZGame. Screenshot modes also need Screen Recording. Reopen the app if macOS asks.")
            step("circle.dashed", "Scan a question", "Click Start. Move the pointer onto the question or just above its first line and draw a circle with one finger on the trackpad. EZGame sends the question and its answer choices to Claude Code.")
            step("waveform", "Feel the answer", "A pulse signals that the answer is ready. Move across the choices to feel a tick on each selected answer. Try the light and firm pulses in Trackpad feedback before you start. Turn Caps Lock on to scan or off to pause.")
            step("square.and.pencil", "Written answers", "In Scan, choose Written answers and edit your prompt. Draw a circle above the question. After two pulses, click its answer field and press a typing key for each character. Escape ends writing.")
            step("macwindow", "Return or stop", "Closing the window keeps the current session running. Open EZGame Preview in Finder to return. Click Stop to end scanning, or press Command-Q with the window active to quit EZGame.")
            HStack { Spacer(); Button("Done", action: done).keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent) }
        }
        .padding(26).frame(width: 460)
    }

    private func step(_ icon: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).foregroundStyle(.teal).frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
