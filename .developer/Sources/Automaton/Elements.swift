import CoreGraphics
import Foundation

/// Names the parts of a question: `question`, then `answer_a`, `answer_b` ... in reading order
/// (top to bottom, left to right in a grid), whatever markers the page itself uses.
enum ElementID: Hashable, Comparable {
    case question
    case answer(Int)   // 0 = answer_a

    static let maxAnswers = 26

    var name: String {
        switch self {
        case .question: return "question"
        case .answer(let i): return "answer_" + Self.letter(i).lowercased()
        }
    }

    /// "Q", "A", "B" ... for compact display.
    var short: String {
        switch self {
        case .question: return "Q"
        case .answer(let i): return Self.letter(i)
        }
    }

    /// Accepts `question`, `q`, `a`, `A`, `answer_a`, `answer-b`, `answerC`.
    init?(name raw: String) {
        var s = raw.lowercased().trimmingCharacters(in: .whitespaces)
        if s == "q" || s == "question" { self = .question; return }
        for prefix in ["answer_", "answer-", "answer"] where s.hasPrefix(prefix) {
            s.removeFirst(prefix.count)
            break
        }
        guard s.count == 1, let c = s.unicodeScalars.first, c.value >= 97, c.value < 97 + UInt32(Self.maxAnswers) else { return nil }
        self = .answer(Int(c.value) - 97)
    }

    static func letter(_ i: Int) -> String {
        i < maxAnswers ? String(UnicodeScalar(UInt8(65 + i))) : String(i + 1)
    }

    static func < (a: ElementID, b: ElementID) -> Bool {
        switch (a, b) {
        case (.question, .answer): return true
        case (.answer(let x), .answer(let y)): return x < y
        default: return false
        }
    }
}

/// One area on screen the hover tracker knows about.
struct QuizElement {
    var id: ElementID
    var text: String
    var rect: CGRect   // global points (top-left origin, like the cursor); .null while scrolled out of view

    var name: String { id.name }

    /// The question (if found) followed by the answers, named in order.
    static func list(question: (text: String, rect: CGRect)?, answers: [(text: String, rect: CGRect)]) -> [QuizElement] {
        var list: [QuizElement] = []
        if let question { list.append(QuizElement(id: .question, text: question.text, rect: question.rect)) }
        for (i, answer) in answers.enumerated() { list.append(QuizElement(id: .answer(i), text: answer.text, rect: answer.rect)) }
        return list
    }

    /// The hover area for a question whose text sits at `text`, above answers covering `answers`:
    /// as wide as the text and the answers together, from just above the text down to the first
    /// answer (never overlapping it). Any units, as long as both rects use the same ones.
    static func questionArea(text: CGRect, answers: CGRect, pad: CGFloat) -> CGRect {
        let left = min(text.minX - pad, answers.isNull ? .infinity : answers.minX)
        let right = max(text.maxX + pad, answers.isNull ? -.infinity : answers.maxX)
        let top = text.minY - pad
        var bottom = text.maxY + pad
        if !answers.isNull { bottom = max(text.maxY, min(bottom, answers.minY)) }
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }
}

/// Which elements tick when the cursor enters them. By default every answer does and the question
/// doesn't. Letters refer to positions, so "only A and B" carries over to the next question.
struct HapticSelection: Equatable {
    private(set) var active: Set<ElementID>

    static let everyAnswer = Set((0..<ElementID.maxAnswers).map(ElementID.answer))
    static let `default` = HapticSelection(active: everyAnswer)

    init(active: Set<ElementID>) { self.active = active }

    func contains(_ id: ElementID) -> Bool { active.contains(id) }

    mutating func set(_ id: ElementID, _ on: Bool) {
        if on { active.insert(id) } else { active.remove(id) }
    }

    mutating func toggle(_ id: ElementID) { set(id, !contains(id)) }

    /// Parses a list such as `a,b`, `question c`, `all`, `answers`, `none`.
    /// Items starting with `+` or `-` switch one element on or off and keep the rest as they are.
    static func parse(_ text: String, current: HapticSelection = .default) throws -> HapticSelection {
        let items = text.split { $0 == "," || $0 == " " }.map(String.init)
        guard !items.isEmpty else { throw AppError("give elements such as a,b or question,a or all or none") }
        let relative = items.allSatisfy { $0.hasPrefix("+") || $0.hasPrefix("-") }
        var result = relative ? current : HapticSelection(active: [])
        for item in items {
            var word = item
            var on = true
            if relative { on = word.removeFirst() == "+" }
            switch word.lowercased() {
            case "all":
                for id in everyAnswer.union([.question]) { result.set(id, on) }
            case "answers", "every-answer":
                for id in everyAnswer { result.set(id, on) }
            case "none" where !relative:
                result.active = []
            default:
                guard let id = ElementID(name: word) else {
                    throw AppError("'\(item)' is not an element: use question (q), a-z, answer_a, all, answers or none")
                }
                result.set(id, on)
            }
        }
        return result
    }

    /// e.g. "answer_a, answer_b". With `answerCount`, only names elements the current question has.
    func describe(answerCount: Int? = nil) -> String {
        let answers = active.compactMap { id -> Int? in if case .answer(let i) = id { return i } else { return nil } }.sorted()
        var parts: [String] = contains(.question) ? ["question"] : []
        if let n = answerCount {
            let shown = answers.filter { $0 < n }
            parts += shown.count == n && n > 0 ? ["every answer"] : shown.map { ElementID.answer($0).name }
        } else if Set(answers.map(ElementID.answer)) == Self.everyAnswer {
            parts.append("every answer")
        } else {
            parts += answers.map { ElementID.answer($0).name }
        }
        return parts.isEmpty ? "none" : parts.joined(separator: ", ")
    }
}
