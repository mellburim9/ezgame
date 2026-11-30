import Foundation

/// Everything the window lets you set, saved between launches and turned into `automaton` options.
struct Settings: Codable, Equatable {
    enum Source: String, Codable, CaseIterable, Identifiable {
        case ax, auto, screen
        var id: String { rawValue }
        var title: String {
            switch self {
            case .ax: return "Accessibility (recommended)"
            case .auto: return "Accessibility, then screenshot"
            case .screen: return "Screenshot + text recognition only"
            }
        }
    }

    var source = Source.ax
    var fingers = 1
    var fullScreen = false
    var fastOCR = false
    var tickID = 3
    var clickID = 6
    var tickQuestion = false
    var tickEveryAnswer = true
    /// Used when `tickEveryAnswer` is off: 0 = A, 1 = B ...
    var answers: Set<Int> = [0, 1, 2, 3]
    var ttl = 180
    var rescanOnScroll = false
    var edgeThreshold = 8
    var verbose = false

    static let answerLetters = ["A", "B", "C", "D", "E", "F"]

    /// The `--active` / terminal list: `answers`, `q a b`, `none` ...
    var selection: String {
        var parts: [String] = tickQuestion ? ["q"] : []
        if tickEveryAnswer {
            parts.append("answers")
        } else {
            parts += answers.sorted().filter { $0 < Self.answerLetters.count }.map { Self.answerLetters[$0].lowercased() }
        }
        return parts.isEmpty ? "none" : parts.joined(separator: " ")
    }

    var arguments: [String] {
        var a = ["run", "--source", source.rawValue, "--fingers", String(fingers),
                 "--tick-id", String(tickID), "--click-id", String(clickID),
                 "--active", selection.replacingOccurrences(of: " ", with: ","),
                 "--ttl", String(ttl), "--edge-threshold", String(edgeThreshold)]
        if fullScreen { a.append("--full-screen") }
        if fastOCR { a.append("--fast-ocr") }
        if rescanOnScroll { a.append("--rescan-on-scroll") }
        if verbose { a.append("--verbose") }
        return a
    }

    private static let key = "settings"

    static func load() -> Settings {
        guard let data = UserDefaults.standard.data(forKey: key),
              let s = try? JSONDecoder().decode(Settings.self, from: data) else { return Settings() }
        return s
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) { UserDefaults.standard.set(data, forKey: Self.key) }
    }
}
