import CoreGraphics
import Foundation

/// Called only on the multitouch input queue. Uses the beginning of the detected circle,
/// not an earlier finger-down movement or the cursor's position after drawing the circle.
final class CircleCursorAnchor {
    private struct Sample { let time: Double; let point: CGPoint }
    private var samples: [UInt: [Sample]] = [:]

    func record(device: UInt, point: CGPoint?, at time: Double, active: Bool) {
        guard active, let point, time.isFinite, point.x.isFinite, point.y.isFinite else {
            samples[device] = nil
            return
        }
        var history = samples[device] ?? []
        history.removeAll { time - $0.time > 3 || $0.time > time }
        history.append(Sample(time: time, point: point))
        if history.count > 600 { history.removeFirst(history.count - 600) }
        samples[device] = history
    }

    func point(device: UInt, circleDuration: Double) -> CGPoint? {
        guard let history = samples[device], let last = history.last,
              circleDuration.isFinite, circleDuration > 0 else { return nil }
        let beginning = last.time - circleDuration
        guard let first = history.first, beginning >= first.time - 0.05 else { return nil }
        return history.min { abs($0.time - beginning) < abs($1.time - beginning) }?.point
    }
}
