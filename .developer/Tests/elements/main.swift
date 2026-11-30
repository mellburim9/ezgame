import CoreGraphics
import Foundation

// Element names, the --active / typed selection syntax, and which hovers tick.

struct AppError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

var failures = 0
func expect(_ ok: Bool, _ name: String, _ detail: @autoclosure () -> String = "") {
    print((ok ? "PASS  " : "FAIL  ") + name + (ok ? "" : "  " + detail()))
    if !ok { failures += 1 }
}

// Names
expect(ElementID(name: "a") == .answer(0) && ElementID(name: "answer_b") == .answer(1)
       && ElementID(name: "C") == .answer(2) && ElementID(name: "q") == .question && ElementID(name: "question") == .question,
       "element names parse")
expect(ElementID.answer(3).name == "answer_d" && ElementID.question.name == "question" && ElementID.answer(1).short == "B",
       "element names print")
expect(ElementID(name: "ab") == nil && ElementID(name: "answer_") == nil && ElementID(name: "1") == nil, "bad names are rejected")

// Selection syntax
let ab = try! HapticSelection.parse("a,b")
expect(ab.contains(.answer(0)) && ab.contains(.answer(1)) && !ab.contains(.answer(2)) && !ab.contains(.question),
       "a,b: only answer_a and answer_b")
let qc = try! HapticSelection.parse("question answer_c")
expect(qc.contains(.question) && qc.contains(.answer(2)) && !qc.contains(.answer(0)), "question answer_c")
let bc = try! HapticSelection.parse("+c -a", current: ab)
expect(bc.contains(.answer(1)) && bc.contains(.answer(2)) && !bc.contains(.answer(0)), "+c -a keeps the rest", bc.describe())
expect(HapticSelection.default.contains(.answer(25)) && !HapticSelection.default.contains(.question),
       "default: every answer, not the question")
let all = try! HapticSelection.parse("all")
expect(all.contains(.question) && all.contains(.answer(7)), "all: answers and the question")
expect((try? HapticSelection.parse("a,zz")) == nil && (try? HapticSelection.parse("")) == nil, "unknown names are an error")
expect(try! HapticSelection.parse("none").describe() == "none", "none")
expect(ab.describe(answerCount: 4) == "answer_a, answer_b", "describe a,b", ab.describe(answerCount: 4))
expect(HapticSelection.default.describe(answerCount: 4) == "every answer", "describe default")

// The question's area reaches across to the answers but never into the first one.
let area = QuizElement.questionArea(text: CGRect(x: 40, y: 0, width: 300, height: 20),
                                    answers: CGRect(x: 0, y: 30, width: 600, height: 200), pad: 15)
expect(area.minX == 0 && area.maxX == 600 && area.maxY == 30, "question area", "\(area)")

// Hovering: a question above four stacked answers, with only a and b switched on.
let elements = QuizElement.list(question: (text: "Which?", rect: CGRect(x: 0, y: 0, width: 600, height: 40)),
                                answers: (0..<4).map { (text: "answer \($0)", rect: CGRect(x: 0, y: 50 + CGFloat($0) * 50, width: 600, height: 50)) })
expect(elements.map(\.name) == ["question", "answer_a", "answer_b", "answer_c", "answer_d"], "element list",
       elements.map(\.name).joined(separator: ","))
let tracker = HoverTracker()
tracker.arm(elements: elements, start: CGPoint(x: -500, y: -500), poll: false)
var entered: [String] = [], ticked: [String] = []
//                 question  a    b    c    d    c    b   b (border) a   outside  a
for y: CGFloat in [20,       75, 125, 175, 225, 175, 125, 101,       95, 600,    75] {
    guard let e = tracker.step(CGPoint(x: 300, y: y)) else { continue }
    entered.append(e.id.short)
    if ab.contains(e.id) { ticked.append(e.id.short) }
}
expect(entered == ["Q", "A", "B", "C", "D", "C", "B", "A", "A"], "every element entry is reported", entered.joined(separator: " "))
expect(ticked == ["A", "B", "B", "A", "A"], "only a and b tick", ticked.joined(separator: " "))

// Claude Code: the prompt, and reading its pick back into the selection
let prompt = ClaudeCode.prompt(elements: elements)!
expect(prompt.hasPrefix(ClaudeCode.defaultInstruction) && prompt.contains("Question: Which?") && prompt.contains("D. answer 3")
       && prompt.contains("ANSWER:"), "prompt lists the question and lettered answers", prompt)
expect(ClaudeCode.prompt(elements: []) == nil, "no prompt without answers")
expect(ClaudeCode.pickedAnswers(in: "Because...\nANSWER: B", answerCount: 4) == [1], "ANSWER: B")
expect(ClaudeCode.pickedAnswers(in: "**Answer: a, C**", answerCount: 4) == [0, 2], "Answer: a, C")
expect(ClaudeCode.pickedAnswers(in: "ANSWER: A and D", answerCount: 4) == [0, 3], "ANSWER: A and D")
expect(ClaudeCode.pickedAnswers(in: "ANSWER: E", answerCount: 4) == nil, "letters beyond the answers are ignored")
expect(ClaudeCode.pickedAnswers(in: "I think B.", answerCount: 4) == nil, "no ANSWER: line")
expect(ClaudeCode.pickedAnswers(in: "ANSWER: A\nwait, no\nANSWER: C", answerCount: 4) == [2], "the last ANSWER: line wins")

print(failures == 0 ? "ALL PASS" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
