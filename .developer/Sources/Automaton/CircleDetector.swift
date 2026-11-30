import Foundation

/// Detects a circle drawn with N fingers from raw trackpad positions (millimetres).
///
/// The finger centroid is resampled every `spacing` mm. On every new sample we walk back
/// through the path adding up how much its heading turns; once the turn reaches roughly a
/// full revolution, that stretch of path is checked for being round (steady radius around
/// its centroid), turning one way, closed, of sensible size and drawn at a sensible speed.
final class CircleDetector {
    struct Config {
        var fingers = 1
        var minRadius = 6.0          // mm
        var maxRadius = 45.0         // mm
        var minDuration = 0.2        // s
        var maxDuration = 2.5        // s
        var requiredTurn = 2 * Double.pi * 0.86   // just over 300 degrees
        var maxRadiusVariation = 0.30             // stddev / mean radius
        var minConsistency = 0.85                 // share of steps going round the centre the same way
        var spacing = 0.8            // mm between resampled points
        var cooldown = 1.0           // s before another circle can fire
    }

    struct Result {
        var centerX: Double
        var centerY: Double
        var radius: Double
        var duration: Double
        var clockwise: Bool
    }

    private struct Sample { var x, y, t: Double }

    let config: Config
    private var path: [Sample] = []
    private var lastFire = -Double.infinity

    init(config: Config) { self.config = config }

    func feed(_ contacts: [Contact], at t: Double) -> Result? {
        guard contacts.count == config.fingers else {
            path.removeAll(keepingCapacity: true)
            return nil
        }
        let x = contacts.reduce(0) { $0 + $1.x } / Double(contacts.count)
        let y = contacts.reduce(0) { $0 + $1.y } / Double(contacts.count)
        if let last = path.last, hypot(x - last.x, y - last.y) < config.spacing { return nil }

        path.append(Sample(x: x, y: y, t: t))
        if let keep = path.firstIndex(where: { t - $0.t <= config.maxDuration }), keep > 0 {
            path.removeFirst(keep)
        }
        guard t - lastFire >= config.cooldown, path.count >= 12 else { return nil }

        let n = path.count
        var turn = 0.0
        var nextHeading = heading(path[n - 2], path[n - 1])
        for i in stride(from: n - 3, through: 0, by: -1) {
            let h = heading(path[i], path[i + 1])
            turn += wrap(nextHeading - h)
            nextHeading = h
            guard abs(turn) >= config.requiredTurn else { continue }

            // A full turn of heading: is this stretch actually a circle?
            guard let result = validate(path[i...], turn: turn) else { continue }
            lastFire = t
            path.removeAll(keepingCapacity: true)
            return result
        }
        return nil
    }

    private func validate(_ seg: ArraySlice<Sample>, turn: Double) -> Result? {
        guard let first = seg.first, let last = seg.last else { return nil }
        let duration = last.t - first.t
        guard duration >= config.minDuration, duration <= config.maxDuration else { return nil }

        let count = Double(seg.count)
        let cx = seg.reduce(0) { $0 + $1.x } / count
        let cy = seg.reduce(0) { $0 + $1.y } / count
        let radii = seg.map { hypot($0.x - cx, $0.y - cy) }
        let mean = radii.reduce(0, +) / count
        guard mean >= config.minRadius, mean <= config.maxRadius else { return nil }
        let variance = radii.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / count
        guard variance.squareRoot() / mean <= config.maxRadiusVariation else { return nil }

        // The ends should meet roughly where the loop closes.
        guard hypot(first.x - last.x, first.y - last.y) <= mean else { return nil }

        // Going round the centre steadily one way. Angles about the centre are measured over the
        // whole radius, so finger jitter barely moves them (unlike step-to-step headings).
        var sweep = 0.0, forward = 0, backward = 0
        var previous = atan2(first.y - cy, first.x - cx)
        for p in seg.dropFirst() {
            let angle = atan2(p.y - cy, p.x - cx)
            let step = wrap(angle - previous)
            previous = angle
            sweep += step
            if step * turn > 0 { forward += 1 } else if step != 0 { backward += 1 }
        }
        guard abs(sweep) >= 0.85 * 2 * .pi,
              Double(forward) / Double(max(1, forward + backward)) >= config.minConsistency else { return nil }

        // Trackpad y grows upwards, so a negative (clockwise) turn reads as clockwise to the user.
        return Result(centerX: cx, centerY: cy, radius: mean, duration: duration, clockwise: turn < 0)
    }

    private func heading(_ a: Sample, _ b: Sample) -> Double { atan2(b.y - a.y, b.x - a.x) }

    private func wrap(_ angle: Double) -> Double {
        var a = angle
        while a > .pi { a -= 2 * .pi }
        while a < -.pi { a += 2 * .pi }
        return a
    }
}
