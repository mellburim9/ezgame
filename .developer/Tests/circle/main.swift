import Foundation
struct Contact { var id: Int32; var x: Double; var y: Double }

var rng = SystemRandomNumberGenerator()
func noise(_ a: Double) -> Double { Double.random(in: -a...a, using: &rng) }

/// Feeds a path sampled at 100 Hz; returns the time of the first detection, if any.
func run(_ name: String, fingers: Int = 1, duration: Double, expect: Bool, _ path: (Double) -> (Double, Double)) -> Bool {
    var cfg = CircleDetector.Config(); cfg.fingers = 1
    let d = CircleDetector(config: cfg)
    var hit: (Double, CircleDetector.Result)?
    var t = 0.0
    while t <= duration {
        let (x, y) = path(t)
        var contacts = [Contact(id: 1, x: x + noise(0.08), y: y + noise(0.08))]
        if fingers == 2 { contacts.append(Contact(id: 2, x: x + 20, y: y)) }
        if let r = d.feed(contacts, at: t), hit == nil { hit = (t, r) }
        t += 0.01
    }
    let ok = (hit != nil) == expect
    let detail = hit.map { String(format: "fired at %.2fs r=%.1fmm %@", $0.0, $0.1.radius, $0.1.clockwise ? "cw" : "ccw") } ?? "no fire"
    print("\(ok ? "PASS" : "FAIL")  \(name.padding(toLength: 34, withPad: " ", startingAt: 0)) \(detail)")
    return ok
}

let c = (x: 70.0, y: 42.0)
func circle(r: Double, period: Double, cw: Bool = false, wobble: Double = 0) -> (Double) -> (Double, Double) {
    { t in let a = (cw ? -1 : 1) * 2 * .pi * t / period; let rr = r * (1 + wobble * sin(3 * a)); return (c.x + rr * cos(a), c.y + rr * sin(a)) }
}
var all = true
all = run("ccw circle r15 0.8s", duration: 1.0, expect: true, circle(r: 15, period: 0.8)) && all
all = run("cw circle r10 1.2s", duration: 1.4, expect: true, circle(r: 10, period: 1.2, cw: true)) && all
all = run("big circle r30 1.5s", duration: 1.7, expect: true, circle(r: 30, period: 1.5)) && all
all = run("wobbly hand-drawn circle", duration: 1.2, expect: true, circle(r: 14, period: 1.0, wobble: 0.08)) && all
all = run("half circle only", duration: 0.5, expect: false, circle(r: 15, period: 1.0)) && all
all = run("straight swipe", duration: 1.0, expect: false) { t in (20 + 80 * t, 40) } && all
all = run("zig-zag mousing", duration: 2.0, expect: false) { t in (20 + 40 * t, 40 + 10 * sin(t * 12)) } && all
all = run("figure eight", duration: 1.6, expect: false) { t in let a = 2 * .pi * t / 1.6; return (c.x + 20 * sin(a), c.y + 12 * sin(2 * a)) } && all
all = run("tiny jitter circle r2", duration: 1.0, expect: false, circle(r: 2, period: 0.5)) && all
all = run("very slow circle (4s)", duration: 4.2, expect: false, circle(r: 15, period: 4.0)) && all
all = run("thin ellipse 30x4", duration: 1.2, expect: false) { t in let a = 2 * .pi * t; return (c.x + 30 * cos(a), c.y + 4 * sin(a)) } && all
all = run("circle with 2 fingers (cfg 1)", fingers: 2, duration: 1.0, expect: false, circle(r: 15, period: 0.8)) && all
all = run("small fast circle r6 0.4s", duration: 0.5, expect: true, circle(r: 6.5, period: 0.4)) && all
all = run("circle after 1s of mousing", duration: 2.2, expect: true) { t in t < 1 ? (20 + 40 * t, 30.0) : (60 + 15 * cos(2 * .pi * (t - 1)) - 15, 30 + 15 * sin(2 * .pi * (t - 1))) } && all
all = run("lumpy loop, radius +-15%", duration: 1.2, expect: true, circle(r: 14, period: 1.0, wobble: 0.15)) && all
print(all ? "ALL PASS" : "SOME FAILED")
