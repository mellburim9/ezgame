import CoreGraphics
import Foundation

/// Pure geometry/text assembly for one question below a user-chosen screen point.
/// This does not capture pixels, query a model, or read an application's UI.
enum CircleQuestionReader {
    struct Fragment {
        let id: Int
        let text: String
        let rect: CGRect
    }
    struct Question {
        let text: String
        let rect: CGRect
        let sourceIDs: [Int]
    }

    static let topAllowance: CGFloat = 6

    /// A circle is above a whole answer group, in the same column, never inside its options.
    static func groupScore(anchor: CGPoint, answers: [CGRect], window: CGRect) -> CGFloat? {
        guard answers.count >= 2, answers.count <= 26, window.contains(anchor),
              answers.allSatisfy({ !$0.isNull && !$0.isEmpty }) else { return nil }
        let area = answers.reduce(CGRect.null) { $0.union($1) }
        guard area.minY >= anchor.y + 4,
              anchor.x >= area.minX - 80, anchor.x <= area.maxX + 80,
              area.maxY <= window.maxY + 2 else { return nil }
        let horizontal = max(area.minX - anchor.x, 0, anchor.x - area.maxX)
        // Prefer the first group below the point; horizontal distance only breaks near-ties.
        return area.minY - anchor.y + horizontal * 0.001
    }

    static func read(anchor: CGPoint, answers: [CGRect], fragments: [Fragment], window: CGRect) -> Question? {
        guard groupScore(anchor: anchor, answers: answers, window: window) != nil else { return nil }
        let area = answers.reduce(CGRect.null) { $0.union($1) }
        let band = CGRect(x: max(window.minX, area.minX - 64), y: anchor.y - topAllowance,
                          width: min(window.maxX, area.maxX + 64) - max(window.minX, area.minX - 64),
                          height: max(0, area.minY - anchor.y + topAllowance))
        func inColumn(_ rect: CGRect) -> Bool {
            let overlap = min(rect.maxX, band.maxX) - max(rect.minX, band.minX)
            return overlap > 0 && overlap >= 0.5 * min(rect.width, band.width)
        }
        // Pointing in the middle of an existing text block must not silently cut its beginning.
        if fragments.contains(where: { fragment in
            let r = fragment.rect
            return r.minY < band.minY && r.maxY > anchor.y + topAllowance && r.maxY <= area.minY + 2
                && inColumn(r) && !isInterfaceText(fragment.text)
        }) { return nil }

        var candidates = fragments.filter { fragment in
            let r = fragment.rect
            return !r.isNull && !r.isEmpty && inColumn(r)
                && r.minY >= band.minY && r.maxY <= area.minY + 2
                && !clean(fragment.text).isEmpty && !isInterfaceText(fragment.text)
        }
        candidates.sort {
            if abs($0.rect.minY - $1.rect.minY) > min($0.rect.height, $1.rect.height) * 0.45 {
                return $0.rect.minY < $1.rect.minY
            }
            if $0.rect.minX != $1.rect.minX { return $0.rect.minX < $1.rect.minX }
            return $0.id < $1.id
        }
        // When a browser splits one sentence into separate line nodes, a point between its
        // lines must not discard the preceding line. Prefer asking for a new circle.
        if let first = candidates.first {
            let preceding = fragments.filter {
                $0.rect.minY < band.minY && $0.rect.maxY <= anchor.y + topAllowance
                    && $0.rect.maxY >= anchor.y - 24 && inColumn($0.rect)
                    && !isInterfaceText($0.text) && !clean($0.text).isEmpty
            }.max { $0.rect.maxY < $1.rect.maxY }
            if let preceding,
               first.rect.minY - preceding.rect.maxY < min(first.rect.height, preceding.rect.height) { return nil }
        }
        var chosen: [Fragment] = []
        for fragment in candidates {
            let value = clean(fragment.text)
            let duplicate = chosen.contains { previous in
                let overlap = fragment.rect.intersection(previous.rect)
                let minArea = min(fragment.rect.width * fragment.rect.height, previous.rect.width * previous.rect.height)
                return !overlap.isNull && minArea > 0 && overlap.width * overlap.height >= 0.8 * minArea
                    && (clean(previous.text) == value || clean(previous.text).contains(value))
            }
            if !duplicate { chosen.append(fragment) }
        }
        let text = chosen.map { clean($0.text) }.joined(separator: " ")
        guard !text.isEmpty, text.count <= 6_000, isSubstantive(text) else { return nil }
        let rect = chosen.map(\.rect).reduce(CGRect.null) { $0.union($1) }
        return Question(text: text, rect: rect, sourceIDs: chosen.map(\.id))
    }

    static func usableAnswers(_ labels: [String]) -> Bool {
        guard labels.count >= 2, labels.count <= 26 else { return false }
        let meaningful = labels.map { clean($0).lowercased() }
        return meaningful.allSatisfy { !$0.isEmpty } && Set(meaningful).count > 1
            && !meaningful.allSatisfy { $0 == "выбрать беседу" || $0 == "select a conversation" }
    }

    static func clean(_ text: String) -> String {
        let safe = String(String.UnicodeScalarView(text.unicodeScalars.filter {
            let n = $0.value
            return !(n < 0x20 && n != 0x09 && n != 0x0A && n != 0x0D)
                && !(0x7F...0x9F).contains(n) && !(0x202A...0x202E).contains(n) && !(0x2066...0x2069).contains(n)
        }))
        return safe.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func isInterfaceText(_ text: String) -> Bool {
        let value = clean(text).lowercased()
        if ["next", "previous", "back", "submit", "check answer", "correct answer", "your answer",
            "далее", "назад", "проверить", "верный ответ", "правильный ответ"].contains(value.trimmingCharacters(in: CharacterSet(charactersIn: ":.!"))) { return true }
        return interfacePatterns.contains { value.range(of: $0, options: .regularExpression) != nil }
    }

    private static let interfacePatterns = [
        "^(completed|my score|score|завершено|мой результат|мой балл)\\s*(:|$)",
        "^(question|вопрос)\\s*\\d+(\\s+(of|из)\\s+\\d+)?[. :]*$",
        "^(уровень|level)\\s+\\d+\\s*(/|из|of)\\s*\\d+",
        "^\\d+\\s+parts?\\b", "^\\d+\\s+of\\s+\\d+\\s+points?\\b",
        "^(that.s (in)?correct|this is the correct answer|your answer is not correct)\\b",
    ]

    private static func isSubstantive(_ text: String) -> Bool {
        if isInterfaceText(text) { return false }
        let letters = text.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
        if letters >= 8 { return true }
        return text.contains("?") && letters >= 2
            || text.unicodeScalars.contains(where: { CharacterSet.decimalDigits.contains($0) })
                && text.contains(where: { "+−-*/=×÷".contains($0) })
    }
}
