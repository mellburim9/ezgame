import Foundation
import IOKit
import IOKit.hidsystem

/// Caps lock as the haptics on/off switch: caps lock on = haptics on. Reads and sets the lock state
/// through the HID system (no permission needed) and polls it to notice the key being pressed.
final class CapsLock {
    /// Called on the main thread when the user turns caps lock on (true) or off (false).
    var onChange: ((Bool) -> Void)?

    private var connect: io_connect_t = 0
    private var timer: DispatchSourceTimer?
    private var last = false
    private var initial: Bool?

    var available: Bool { connect != 0 }

    init() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(kIOHIDSystemClass))
        guard service != 0 else { return }
        if IOServiceOpen(service, mach_task_self_, UInt32(kIOHIDParamConnectType), &connect) != KERN_SUCCESS { connect = 0 }
        IOObjectRelease(service)
        if let now = read() { last = now; initial = now }
    }

    func read() -> Bool? {
        guard available else { return nil }
        var state = false
        return IOHIDGetModifierLockState(connect, Int32(kIOHIDCapsLockState), &state) == KERN_SUCCESS ? state : nil
    }

    /// Turns caps lock on or off without reporting it through `onChange`.
    @discardableResult
    func set(_ on: Bool) -> Bool {
        guard available, IOHIDSetModifierLockState(connect, Int32(kIOHIDCapsLockState), on) == KERN_SUCCESS else { return false }
        last = on
        return true
    }

    func start() {
        guard available, timer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: .milliseconds(50))
        timer.setEventHandler { [weak self] in
            guard let self, let now = self.read(), now != self.last else { return }
            self.last = now
            self.onChange?(now)
        }
        timer.resume()
        self.timer = timer
    }

    /// Stops watching and puts caps lock back the way it was before the app started.
    func stop() {
        timer?.cancel()
        timer = nil
        if let initial { set(initial) }
        if connect != 0 { IOServiceClose(connect); connect = 0 }
    }
}
