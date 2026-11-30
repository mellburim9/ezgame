import AppKit
import ApplicationServices

/// One element of another app's accessibility tree, read in a single round trip.
/// Frames are in global points, origin at the top-left of the main display: the same space
/// as cursor positions, so no conversion is needed.
struct AXNode {
    let element: AXUIElement
    let role: String
    let subrole: String?
    let title: String?
    let label: String?        // AXDescription (aria-label)
    let value: Any?
    let frame: CGRect?        // as the app reports it
    let visible: CGRect?      // frame clipped to the window and any enclosing scroll / web area
    let clip: CGRect          // the visible region this element sits in
    let depth: Int
    let parent: Int?          // index in the snapshot
    let inWebContent: Bool

    /// The best human-readable text the element offers.
    var text: String {
        for s in [title, label, value as? String] {
            if let s, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return s.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return ""
    }

    /// Checked state of a radio button or checkbox.
    var isOn: Bool { (value as? NSNumber)?.intValue == 1 }
}

/// The visible part of one window's accessibility tree, in document order.
struct AXSnapshot {
    var window: AXUIElement
    var windowFrame: CGRect
    var nodes: [AXNode] = []
    var truncated = false
    var seconds = 0.0
}

enum AX {
    static let systemWide = AXUIElementCreateSystemWide()

    /// Whether this process (in practice the terminal app that launched it) may read other apps.
    /// With `prompt`, macOS shows its "allow Accessibility" dialog the first time.
    static func isTrusted(prompt: Bool) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: prompt] as CFDictionary)
    }

    static func element(at point: CGPoint) -> AXUIElement? {
        var element: AXUIElement?
        guard AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &element) == .success else { return nil }
        return element
    }

    static func pid(of element: AXUIElement) -> pid_t {
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        return pid
    }

    static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    /// Several attributes in one round trip; nil for any the element doesn't have.
    static func attributes(_ element: AXUIElement, _ names: [String]) -> [CFTypeRef?]? {
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, names as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &values) == .success,
              let array = values as? [AnyObject], array.count == names.count else { return nil }
        return array.map { value in
            if CFGetTypeID(value) == AXValueGetTypeID(),
               AXValueGetType(unsafeBitCast(value, to: AXValue.self)) == .axError { return nil }
            return value
        }
    }

    static func point(_ value: CFTypeRef?) -> CGPoint? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero
        return AXValueGetValue(unsafeBitCast(value, to: AXValue.self), .cgPoint, &p) ? p : nil
    }

    static func size(_ value: CFTypeRef?) -> CGSize? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var s = CGSize.zero
        return AXValueGetValue(unsafeBitCast(value, to: AXValue.self), .cgSize, &s) ? s : nil
    }

    static func frame(position: CFTypeRef?, size sizeValue: CFTypeRef?) -> CGRect? {
        guard let p = point(position), let s = size(sizeValue) else { return nil }
        return CGRect(origin: p, size: s)
    }

    static func frame(of element: AXUIElement) -> CGRect? {
        guard let values = attributes(element, [kAXPositionAttribute, kAXSizeAttribute]) else { return nil }
        return frame(position: values[0], size: values[1])
    }

    /// The window an element belongs to.
    static func window(of element: AXUIElement) -> AXUIElement? {
        if let window = attribute(element, kAXWindowAttribute), CFGetTypeID(window) == AXUIElementGetTypeID() {
            return unsafeBitCast(window, to: AXUIElement.self)
        }
        var current: AXUIElement? = element
        for _ in 0..<200 {
            guard let el = current else { return nil }
            if (attribute(el, kAXRoleAttribute) as? String) == kAXWindowRole { return el }
            guard let parent = attribute(el, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() else { return nil }
            current = unsafeBitCast(parent, to: AXUIElement.self)
        }
        return nil
    }

    /// Front window of an app.
    static func frontWindow(pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        // A browser that has only just switched on its accessibility support can take a moment to answer.
        for attempt in 0..<10 {
            if attempt > 0 { Thread.sleep(forTimeInterval: 0.3) }
            for name in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
                if let w = attribute(app, name), CFGetTypeID(w) == AXUIElementGetTypeID() {
                    return unsafeBitCast(w, to: AXUIElement.self)
                }
            }
            if let first = (attribute(app, kAXWindowsAttribute) as? [AXUIElement])?.first { return first }
        }
        return nil
    }

    /// How a browser was asked to build the accessibility tree of its web pages.
    enum WebAccessibility: String {
        case manual = "AXManualAccessibility"        // Electron apps
        case enhanced = "AXEnhancedUserInterface"    // Chromium browsers (what VoiceOver sets)
        case none = "not needed or refused"
    }

    /// Chromium-based browsers. They build page trees only for assistive tools, and (unlike Electron
    /// apps) ignore AXManualAccessibility: they listen for AXEnhancedUserInterface instead.
    static let chromiumBrowsers: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.dev", "com.google.Chrome.canary",
        "org.chromium.Chromium", "com.brave.Browser", "com.brave.Browser.beta", "com.brave.Browser.nightly",
        "com.microsoft.edgemac", "com.microsoft.edgemac.Beta", "com.microsoft.edgemac.Dev", "com.microsoft.edgemac.Canary",
        "com.vivaldi.Vivaldi", "com.operasoftware.Opera", "company.thebrowser.Browser", "ru.yandex.desktop.yandex-browser",
    ]

    static func isChromium(pid: pid_t) -> Bool {
        NSRunningApplication(processIdentifier: pid)?.bundleIdentifier.map(chromiumBrowsers.contains) ?? false
    }

    /// Apps whose AXEnhancedUserInterface this process switched on, to switch off again when it quits.
    private static var enhancedPIDs = Set<pid_t>()
    private static let lock = NSLock()

    /// Chrome, Edge, Brave and Electron apps only build the accessibility tree of web pages when they
    /// believe an assistive tool is running. This asks for it: AXManualAccessibility for Electron,
    /// AXEnhancedUserInterface for Chromium browsers. Other apps are left alone. The tree may then take
    /// a moment to appear.
    /// What happened on the last call, for `ax-dump`.
    private(set) static var webAccessibilityNote = ""

    @discardableResult
    static func enableWebAccessibility(pid: pid_t) -> WebAccessibility {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.0)
        let manual = AXUIElementSetAttributeValue(app, WebAccessibility.manual.rawValue as CFString, kCFBooleanTrue)
        webAccessibilityNote = "manual \(manual.rawValue)"
        if manual == .success { return .manual }
        let bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
        webAccessibilityNote += ", app \(bundle ?? "unknown")"
        guard let bundle, chromiumBrowsers.contains(bundle) else { return .none }
        let key = WebAccessibility.enhanced.rawValue as CFString
        if (attribute(app, key as String) as? Bool) == true { return .enhanced }   // already on (VoiceOver, or us)
        // Chrome switches it on but still answers "not implemented" (-25208), so the result says nothing.
        let enhanced = AXUIElementSetAttributeValue(app, key, kCFBooleanTrue)
        webAccessibilityNote += ", enhanced \(enhanced.rawValue)"
        lock.lock(); enhancedPIDs.insert(pid); lock.unlock()
        return .enhanced
    }

    /// Switches AXEnhancedUserInterface off again in the browsers where this process switched it on.
    static func restoreWebAccessibility() {
        lock.lock(); let pids = enhancedPIDs; enhancedPIDs = []; lock.unlock()
        for pid in pids {
            AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), WebAccessibility.enhanced.rawValue as CFString, kCFBooleanFalse)
        }
    }

    private static let snapshotAttributes = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
        kAXValueAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute,
    ]

    /// Walks the window's tree depth-first (document order), skipping branches that are scrolled
    /// out of view. Stops after `maxNodes` elements or `timeBudget` seconds.
    static func snapshot(window: AXUIElement, maxNodes: Int = 6000, timeBudget: Double = 2.5) -> AXSnapshot? {
        let start = Date()
        AXUIElementSetMessagingTimeout(window, 0.5)
        guard let windowFrame = frame(of: window) else { return nil }
        var snap = AXSnapshot(window: window, windowFrame: windowFrame)

        // (element, depth, parent index, clip rect, inside web content)
        var stack: [(AXUIElement, Int, Int?, CGRect, Bool)] = [(window, 0, nil, windowFrame, false)]
        while let item = stack.popLast() {
            let (element, depth, parent, inheritedClip, inWeb) = item
            if snap.nodes.count >= maxNodes || Date().timeIntervalSince(start) > timeBudget {
                snap.truncated = true
                break
            }
            guard let v = attributes(element, snapshotAttributes) else { continue }
            let role = v[0] as? String ?? ""
            let elementFrame = frame(position: v[5], size: v[6])
            var clip = inheritedClip
            let isViewport = role == kAXScrollAreaRole || role == "AXWebArea"
            if isViewport, let f = elementFrame, f.width > 1, f.height > 1 { clip = clip.intersection(f) }
            var visible: CGRect?
            if let f = elementFrame {
                let v = f.intersection(clip)
                // A real, non-empty frame entirely outside the visible region: skip it and its subtree.
                if v.isNull || v.isEmpty {
                    if f.width >= 1, f.height >= 1 { continue }
                } else {
                    visible = v
                }
            }
            let index = snap.nodes.count
            let web = inWeb || role == "AXWebArea"
            snap.nodes.append(AXNode(element: element, role: role, subrole: v[1] as? String,
                                     title: v[2] as? String, label: v[3] as? String, value: v[4],
                                     frame: elementFrame, visible: visible, clip: clip,
                                     depth: depth, parent: parent, inWebContent: web))
            if let children = v[7] as? [AXUIElement] {
                for child in children.reversed() { stack.append((child, depth + 1, index, clip, web)) }
            }
        }
        snap.seconds = Date().timeIntervalSince(start)
        return snap
    }
}
