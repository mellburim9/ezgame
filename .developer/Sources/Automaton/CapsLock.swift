import CoreGraphics
import Foundation

/// A ticket belongs to one uninterrupted period with Caps Lock on.
final class CapsLock {
    private let read: () -> Bool
    private let lock = NSLock()
    private var generation = 0
    private var enabled = false
    private var timer: DispatchSourceTimer?
    var onChange: ((Bool) -> Void)?

    init(read: @escaping () -> Bool = { CGEventSource.flagsState(.combinedSessionState).contains(.maskAlphaShift) }) {
        self.read = read
    }

    func ticket() -> Int? {
        lock.lock()
        defer { lock.unlock() }
        let current = read()
        if current != enabled { generation += 1; enabled = current }
        return current ? generation : nil
    }

    func accepts(_ value: Int) -> Bool { ticket() == value }

    func start() {
        var previous = ticket()
        onChange?(previous != nil)
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: .milliseconds(50))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let current = self.ticket()
            guard current != previous else { return }
            if current != nil && previous != nil { self.onChange?(false) }
            previous = current
            self.onChange?(current != nil)
        }
        timer.resume()
        self.timer = timer
    }

    func stop() { timer?.cancel(); timer = nil }
}
