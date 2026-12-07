import AppKit
import ScreenCaptureKit

/// The scan and subsequent typing belong to the same foreground window.
struct WrittenWindow {
    let pid: pid_t
    let id: CGWindowID
    let frame: CGRect
    let window: AXUIElement

    init?(at point: CGPoint, pid: pid_t, resolvedWindow: AXUIElement? = nil) {
        guard let window = resolvedWindow ?? AX.element(at: point).flatMap(AX.window(of:)), let axFrame = AX.frame(of: window),
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        for item in windows {
            guard item[kCGWindowLayer as String] as? Int == 0,
                  item[kCGWindowOwnerPID as String] as? pid_t == pid,
                  let id = item[kCGWindowNumber as String] as? CGWindowID,
                  let bounds = item[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds), frame.contains(point),
                  abs(frame.minX - axFrame.minX) < 3, abs(frame.minY - axFrame.minY) < 3,
                  abs(frame.width - axFrame.width) < 3, abs(frame.height - axFrame.height) < 3 else { continue }
            self.pid = pid
            self.window = window
            self.frame = frame
            self.id = id
            return
        }
        return nil
    }

    var isActive: Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let focused = AX.attribute(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute) else { return false }
        return CFEqual(focused, window)
    }

    func capture(allowed: @escaping () -> Bool, completion: @escaping (Result<CGImage, Error>) -> Void) {
        guard allowed() else { return }
        SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: true) { content, error in
            guard let match = content?.windows.first(where: { $0.windowID == id && $0.owningApplication?.processID == pid }) else {
                return completion(.failure(error ?? AppError("Cannot scan this window. Check Screen Recording permission.")))
            }
            let filter = SCContentFilter(desktopIndependentWindow: match)
            let config = SCStreamConfiguration()
            let scale = CGFloat(filter.pointPixelScale)
            config.width = max(1, Int((frame.width * scale).rounded()))
            config.height = max(1, Int((frame.height * scale).rounded()))
            config.ignoreShadowsSingleWindow = true
            config.showsCursor = false
            guard allowed() else { return }
            SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) { image, error in
                if let image { completion(.success(image)) }
                else { completion(.failure(error ?? AppError("Could not scan the question window."))) }
            }
        }
    }

    func editableField() -> AXUIElement? {
        guard isActive, let raw = AX.attribute(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute),
              CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        let field = unsafeBitCast(raw, to: AXUIElement.self)
        guard let role = AX.attribute(field, kAXRoleAttribute) as? String,
              [kAXTextAreaRole, kAXTextFieldRole, kAXComboBoxRole].contains(role),
              AX.attribute(field, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole,
              let owningWindow = AX.window(of: field), CFEqual(owningWindow, window) else { return nil }
        return field
    }
}

final class WrittenTyping {
    private let target: WrittenWindow
    private let enabled: () -> Bool
    private var remaining: Substring
    private var field: AXUIElement?
    private var tap: CFMachPort?
    private var observer: NSObjectProtocol?

    init(answer: String, target: WrittenWindow, field: AXUIElement, enabled: @escaping () -> Bool) throws {
        self.field = field
        self.target = target
        self.enabled = enabled
        self.remaining = answer[...]
        guard !answer.isEmpty, enabled(), target.isActive else { throw AppError("Scan the active question window again.") }
        guard let port = CGEvent.tapCreateForPid(pid: target.pid, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: 1 << CGEventType.keyDown.rawValue, callback: { _, kind, event, context in
                let writer = Unmanaged<WrittenTyping>.fromOpaque(context!).takeUnretainedValue()
                return writer.handle(kind, event: event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            throw AppError("Allow Accessibility access for EZGame to type the answer.")
        }
        tap = port
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        observer = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
            object: nil, queue: .main) { [weak self] _ in
                guard let self, !self.target.isActive else { return }
                self.stop()
            }
    }

    func stop() {
        if let tap { CFMachPortInvalidate(tap) }
        tap = nil
        remaining = ""
        field = nil
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observer = nil
    }

    private func handle(_ kind: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        guard kind == .keyDown, enabled(), target.isActive else { stop(); return pass }
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        if code == 53 { stop(); return nil }
        guard event.flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskSecondaryFn]).isEmpty else { return pass }
        guard ![36, 48, 51, 76, 115, 116, 117, 119, 121, 123, 124, 125, 126].contains(code) else { return pass }
        guard let focused = target.editableField() else {
            if field != nil { stop() }
            return pass
        }
        if let field, !CFEqual(field, focused) { stop(); return pass }
        self.field = focused
        guard event.getIntegerValueField(.keyboardEventAutorepeat) == 0 else { return nil }
        guard let character = remaining.popFirst() else { stop(); return pass }
        let units = Array(String(character).utf16)
        event.flags = []
        event.setIntegerValueField(.keyboardEventKeycode, value: 0)
        event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
        if remaining.isEmpty { stop() }
        return pass
    }
}
