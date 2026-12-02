import CoreGraphics
import Foundation

/// Polls the cursor and reports each time it moves into a different element (the question or an
/// answer). Whether that element ticks is up to the caller. Rects are in global display coordinates
/// (points, origin at the top-left of the main display), the same space CGEvent locations use.
final class HoverTracker {
    var onEnter: ((QuizElement) -> Void)?

    private(set) var elements: [QuizElement] = [] {
        didSet { if !elements.isEmpty { lastElements = elements } }
    }
    /// The most recent question and answers, kept after the rows expire or are disarmed.
    private(set) var lastElements: [QuizElement] = []
    private var current: ElementID?
    private var timer: DispatchSourceTimer?
    private(set) var isPaused = false
    /// How far (points) the cursor may stray past an element's edge before it counts as having left,
    /// so a cursor resting on a shared border doesn't buzz back and forth.
    private let hysteresis: CGFloat = 3

    var isArmed: Bool { timer != nil }

    /// `start` is where the cursor is now (read from the system when nil). `poll: false` skips the
    /// timer, for driving `step` by hand in tests.
    func arm(elements: [QuizElement], start: CGPoint? = nil, poll: Bool = true) {
        disarm()
        self.elements = elements
        // Start from wherever the cursor already is, without a tick.
        current = (start ?? cursorLocation()).flatMap { hit($0)?.id }
        guard poll else { return }

        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: .milliseconds(8), leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in
            guard let self, let point = self.cursorLocation(), let entered = self.step(point) else { return }
            self.onEnter?(entered)
        }
        timer.resume()
        self.timer = timer
    }

    /// New positions for the same elements (the page scrolled or reflowed). The next poll reports an
    /// entry if the cursor is now over a different one.
    func update(elements: [QuizElement]) {
        guard isArmed else { return }
        self.elements = elements
        if let current, !elements.contains(where: { $0.id == current }) { self.current = nil }
    }

    func disarm() {
        timer?.cancel()
        timer = nil
        elements = []
        current = nil
        isPaused = false
    }

    /// Keep the session and its question while fresh page elements are being verified.
    func pause() {
        isPaused = true
    }

    func resume() { isPaused = false }

    /// The cursor is now at `point`: returns the element it just moved into, if it moved into one.
    func step(_ point: CGPoint) -> QuizElement? {
        guard !isPaused else { return nil }
        if let current, let element = elements.first(where: { $0.id == current }),
           element.rect.insetBy(dx: -hysteresis, dy: -hysteresis).contains(point) { return nil }
        let entered = hit(point)
        guard entered?.id != current else { return nil }
        current = entered?.id
        return entered
    }

    /// Answers win over the question where they touch.
    private func hit(_ point: CGPoint) -> QuizElement? {
        elements.first { $0.id != .question && $0.rect.contains(point) }
            ?? elements.first { $0.id == .question && $0.rect.contains(point) }
    }

    private func cursorLocation() -> CGPoint? { CGEvent(source: nil)?.location }
}
