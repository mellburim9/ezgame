import AppKit
import WebKit

// Test host for the Accessibility version: shows an HTML file in a WKWebView window (the same
// engine and accessibility tree as Safari) and runs the scanner against its own window.
//   axhost FILE.html [FOCUS_X,FOCUS_Y]   focus is window-relative points; default: window centre
// Prints the rows it finds, then exits.

func log(_ message: String) { print(message); fflush(stdout) }
struct AppError: Error { let description: String; init(_ d: String) { description = d } }

final class Host: NSObject, WKNavigationDelegate {
    let window: NSWindow
    let web: WKWebView
    let focus: CGPoint?

    init(url: URL, focus: CGPoint?) {
        self.focus = focus
        // Off to the side of the screen so the test doesn't get in the way.
        let frame = NSRect(x: -4000, y: 200, width: 1000, height: 900)
        window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        web = WKWebView(frame: NSRect(origin: .zero, size: frame.size))
        super.init()
        window.contentView = web
        web.navigationDelegate = self
        web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        window.orderFrontRegardless()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // Scan from a background thread: the accessibility requests are answered on this main thread.
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { self.scan() }
    }

    func scan() {
        let deadline = ProcessInfo.processInfo.systemUptime + 3
        var candidate = AX.frontWindow(pid: getpid())
        while candidate == nil && ProcessInfo.processInfo.systemUptime < deadline {
            Thread.sleep(forTimeInterval: 0.1)
            candidate = AX.frontWindow(pid: getpid())
        }
        guard let window = candidate, let frame = AX.frame(of: window) else {
            log("ERROR could not read own window (Accessibility permission?)"); exit(2)
        }
        let focus = self.focus.map { CGPoint(x: frame.minX + $0.x, y: frame.minY + $0.y) } ?? CGPoint(x: frame.midX, y: frame.midY)
        let scanner = AccessibilityScanner(textDetector: LayoutDetector(config: .init()))
        if CommandLine.arguments.contains("--dump") {
            for _ in 0..<3 { print(scanner.dump(window: window)); Thread.sleep(forTimeInterval: 1) }
        }
        if CommandLine.arguments.contains("--field"), let snap = scanner.snapshotWithWebContent(window) {
            switch WrittenField.match(in: snap, at: focus) {
            case .field(let field): return exitAfterField(field)
            case .ambiguous: log("AMBIGUOUS"); exit(0)
            case .none: return exitAfterField(nil)
            }
        }
        guard let result = scanner.scan(window: window, focus: focus, allowText: true, fromCircle: CommandLine.arguments.contains("--circle")) else { log("NONE"); exit(0) }
        log(String(format: "via %@ (%d elements, %.0f ms)", result.group.kind.rawValue, result.nodeCount, result.seconds * 1000))
        for e in result.elements {
            let r = e.rect
            log(String(format: "%@ %.0f,%.0f %.0fx%.0f \"%@\"", e.id == .question ? "QUESTION" : "ROW",
                       r.minX - frame.minX, r.minY - frame.minY, r.width, r.height, e.text))
        }
        if CommandLine.arguments.contains("--live") { live(scanner, result, frame) }
        exit(0)
    }

    private func exitAfterField(_ field: WrittenField?) {
        log(field?.label ?? "NONE")
        exit(0)
    }

    /// Scrolls the page, then swaps in a different question, checking the rows follow along the way
    /// the app does it: re-read positions, and rescan when the controls are gone.
    func live(_ scanner: AccessibilityScanner, _ first: AXScanResult, _ frame: CGRect) {
        func js(_ code: String) {
            DispatchQueue.main.sync { self.web.evaluateJavaScript(code) }
            Thread.sleep(forTimeInterval: 0.6)
        }
        func show(_ tag: String, _ rows: [CGRect]) {
            log(tag + " " + rows.map { $0.isNull ? "hidden" : String(format: "%.0f", $0.minY - frame.minY) }.joined(separator: ","))
        }
        show("BEFORE", first.rows)
        js("document.body.style.height='3000px'; window.scrollBy(0, 60)")
        let scrolled = scanner.refresh(first.group) ?? []
        show("SCROLLED", scrolled.filter { $0.id != .question }.map(\.rect))
        show("SCROLLED-QUESTION", scrolled.filter { $0.id == .question }.map(\.rect))
        // The quiz moves on: the card now holds a different question (small native radio circles this time).
        js("window.scrollTo(0, 0); document.querySelector('div').innerHTML = '<p>Which number is prime?</p>' + ['4','6','7','9'].map(n => '<input type=radio name=p id=p' + n + '> <label for=p' + n + '>' + n + '</label><br>').join('')")
        let stale = scanner.refresh(first.group)
        log("REFRESH after swap: " + (stale == nil ? "gone" : "\(stale!.count) rows still"))
        if stale == nil, let next = scanner.scan(window: first.group.window, focus: first.group.focus, allowText: true) {
            log("NEW " + next.group.kind.rawValue + ": " + next.group.labels.joined(separator: ","))
            show("NEWROWS", next.rows)
            log("NEWQUESTION " + (next.group.questionText ?? "none"))
            log(next.rows.map { String(format: "%.0fx%.0f", $0.width, $0.height) }.joined(separator: " "))
        } else {
            log("NEW none")
        }
    }
}

let args = CommandLine.arguments
guard args.count >= 2 else { print("usage: axhost FILE.html [X,Y] [--dump]"); exit(1) }
let focus = args.dropFirst(2).first { $0.contains(",") }.flatMap { arg -> CGPoint? in
    let p = arg.split(separator: ",").compactMap { Double($0) }
    return p.count == 2 ? CGPoint(x: p[0], y: p[1]) : nil
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let host = Host(url: URL(fileURLWithPath: args[1]), focus: focus)
DispatchQueue.main.asyncAfter(deadline: .now() + 15) { log("ERROR timed out"); exit(3) }
app.run()
