import AppKit
import ApplicationServices
import Foundation

func log(_ message: String) { print(message) }

struct AppError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
var failures = 0
var checks = 0
func expect(_ value: Bool, _ label: String) {
    checks += 1
    print("\(value ? "PASS" : "FAIL")  \(label)")
    if !value { failures += 1 }
}

let window = CGRect(x: 0, y: 0, width: 1440, height: 900)
let anchor = CGPoint(x: 485, y: 326)
let answerRects = (0..<5).map { CGRect(x: 517, y: 403 + $0 * 36, width: 688, height: 35) }
let channelQuestion = "The set of interdependent organizations that help make a product or service available for use or consumption by the consumer or business user is known as the _______."
let prQuestion = "The public relations function of ________ is used to build and maintain national or local community relationships."
typealias F = CircleQuestionReader.Fragment
let metadata = [F(id: 1, text: "Completed: 11 of 141", rect: CGRect(x: 517, y: 221, width: 723, height: 22)),
                F(id: 2, text: "Question 2", rect: CGRect(x: 485, y: 270, width: 120, height: 24)),
                F(id: 3, text: "0 of 1 point", rect: CGRect(x: 485, y: 306, width: 150, height: 18))]
let question = F(id: 4, text: channelQuestion, rect: CGRect(x: 485, y: 334, width: 755, height: 44))
let capturedQuestion = CircleQuestionReader.read(anchor: anchor, answers: answerRects, fragments: metadata + [question], window: window)
expect(capturedQuestion?.text == channelQuestion, "fill-in-the-blank statement ending in a period is read in full")
expect(capturedQuestion?.sourceIDs == [4], "Completed and question-number/score labels are excluded")
expect(CircleQuestionReader.read(anchor: CGPoint(x: 485, y: 200), answers: answerRects, fragments: metadata + [question], window: window)?.text == channelQuestion,
       "metadata inside the chosen vertical band does not replace the question")
expect(CircleQuestionReader.read(anchor: anchor, answers: answerRects, fragments: metadata, window: window) == nil,
       "metadata alone never becomes a question")
expect(CircleQuestionReader.read(anchor: CGPoint(x: 500, y: 350), answers: answerRects, fragments: [question], window: window) == nil,
       "circle inside a multiline text block is rejected instead of cutting its start")
expect(CircleQuestionReader.groupScore(anchor: CGPoint(x: 500, y: 430), answers: answerRects, window: window) == nil,
       "circle inside an answer is rejected")
expect(CircleQuestionReader.groupScore(anchor: CGPoint(x: 20, y: 326), answers: answerRects, window: window) == nil,
       "answer group in another column is not selected")
let split = [F(id: 10, text: "The public relations function of", rect: CGRect(x: 485, y: 334, width: 270, height: 20)),
             F(id: 11, text: "________", rect: CGRect(x: 762, y: 334, width: 90, height: 20)),
             F(id: 12, text: "is used to build and maintain national or local community relationships.", rect: CGRect(x: 485, y: 360, width: 730, height: 20))]
expect(CircleQuestionReader.read(anchor: anchor, answers: answerRects, fragments: split, window: window)?.text == prQuestion,
       "split line nodes and a separate blank are assembled in reading order")
expect(CircleQuestionReader.read(anchor: CGPoint(x: 485, y: 357), answers: answerRects, fragments: split, window: window) == nil,
       "point between lines does not silently drop the beginning")
let extras = [F(id: 20, text: "Unrelated sidebar text.", rect: CGRect(x: 20, y: 340, width: 220, height: 22)),
              F(id: 21, text: "Correct answer: C", rect: CGRect(x: 517, y: 630, width: 700, height: 24)),
              F(id: 22, text: "A second question below the first options.", rect: CGRect(x: 485, y: 690, width: 730, height: 30))]
expect(CircleQuestionReader.read(anchor: anchor, answers: answerRects, fragments: metadata + [question] + extras, window: window)?.text == channelQuestion,
       "sidebar, feedback, and the next question below the options are not included")
expect(CircleQuestionReader.read(anchor: anchor, answers: answerRects, fragments: [question, F(id: 23, text: question.text, rect: question.rect)], window: window)?.text == channelQuestion,
       "duplicate parent/child text is not repeated")
expect(!CircleQuestionReader.usableAnswers(Array(repeating: "Выбрать беседу", count: 5)), "chat checkboxes are not quiz answers")
expect(CircleQuestionReader.usableAnswers(["A. 0", "B. 1"]), "short numeric answer choices remain valid")
let math = F(id: 24, text: "2 + 2 = ?", rect: question.rect)
expect(CircleQuestionReader.read(anchor: anchor, answers: answerRects, fragments: [math], window: window)?.text == math.text,
       "short mathematical question remains valid")

let anchors = CircleCursorAnchor()
anchors.record(device: 1, point: CGPoint(x: 100, y: 100), at: 1, active: true)
anchors.record(device: 1, point: CGPoint(x: 485, y: 326), at: 1.5, active: true)
anchors.record(device: 1, point: CGPoint(x: 540, y: 390), at: 2, active: true)
expect(anchors.point(device: 1, circleDuration: 0.5) == anchor, "anchor uses detected circle start rather than its finishing position")
expect(anchors.point(device: 2, circleDuration: 0.5) == nil, "different trackpads do not share cursor history")
anchors.record(device: 1, point: nil, at: 2.1, active: false)
expect(anchors.point(device: 1, circleDuration: 0.5) == nil, "lifting the finger clears the gesture history")

// Synthetic Accessibility snapshots exercise the real scanner, without opening any browser.
let dummy = AXUIElementCreateApplication(getpid())
func node(_ role: String, _ text: String, _ rect: CGRect, parent: Int?, visible: CGRect? = nil) -> AXNode {
    AXNode(element: dummy, role: role, subrole: nil, title: text.isEmpty ? nil : text,
           label: nil, value: nil, frame: rect, visible: visible ?? rect, clip: window,
           depth: parent == nil ? 0 : 1, parent: parent, inWebContent: role != kAXWindowRole)
}
func snapshot(stem: String, labels: [String], top: CGFloat = 334, optionsTop: CGFloat = 403,
              groupRole: String = kAXRadioGroupRole) -> AXSnapshot {
    var snap = AXSnapshot(window: dummy, windowFrame: window)
    snap.nodes = [node(kAXWindowRole, "", window, parent: nil),
                  node("AXWebArea", "", window, parent: 0),
                  node(kAXStaticTextRole, "Completed:", CGRect(x: 517, y: 221, width: 723, height: 22), parent: 1),
                  node(kAXStaticTextRole, "Question 2", CGRect(x: 485, y: 270, width: 120, height: 24), parent: 1),
                  node(kAXStaticTextRole, stem, CGRect(x: 485, y: top, width: 755, height: 44), parent: 1),
                  node(groupRole, "", CGRect(x: 517, y: optionsTop, width: 688, height: CGFloat(labels.count * 36)), parent: 1)]
    for (i, text) in labels.enumerated() {
        snap.nodes.append(node(kAXRadioButtonRole, text, CGRect(x: 517, y: optionsTop + CGFloat(i * 36), width: 688, height: 35), parent: 5))
    }
    return snap
}
let scanner = AccessibilityScanner(textDetector: LayoutDetector(config: .init()))
let channelChoices = ["A. value delivery network", "B. promotion flow", "C. marketing channel", "D. channel level", "E. marketing chain"]
let channelSnap = snapshot(stem: channelQuestion, labels: channelChoices)
let anchored = scanner.scan(snapshot: channelSnap, focus: anchor, allowText: true, fromCircle: true)
expect(anchored?.group.questionText == channelQuestion, "real scanner selects the screenshot's full channel question")
expect(anchored?.group.labels == channelChoices && anchored?.rows.count == 5, "all five answer labels and haptic rows are preserved")
expect(anchored?.group.fromCircle == true, "scanner records that the scope is manually anchored")
let outgoing = anchored.flatMap { ClaudeCode.prompt(elements: $0.elements) }
expect(outgoing?.contains("Question: " + channelQuestion) == true && outgoing?.contains("Completed:") == false,
       "actual Claude prompt contains the full condition rather than the status label")
let legacy = scanner.scan(snapshot: channelSnap, focus: anchor, allowText: true)
expect(legacy?.group.questionText == "Completed:", "regression fixture reproduces the previous status-label bug")
let prChoices = ["A. lobbying", "B. product publicity", "C. public affairs", "D. development", "E. press relations"]
let prSnap = snapshot(stem: prQuestion, labels: prChoices)
expect(scanner.scan(snapshot: prSnap, focus: anchor, allowText: true, fromCircle: true)?.group.questionText == prQuestion,
       "real scanner reads the complete public-affairs statement")
var missing = channelSnap
missing.nodes[4] = node(kAXStaticTextRole, "My score:", CGRect(x: 485, y: 334, width: 755, height: 44), parent: 1)
expect(scanner.scan(snapshot: missing, focus: anchor, allowText: true, fromCircle: true) == nil,
       "scanner returns no model input for a status-only question")
var truncated = channelSnap
truncated.truncated = true
expect(scanner.scan(snapshot: truncated, focus: anchor, allowText: true, fromCircle: true) == nil,
       "an incomplete Accessibility tree cannot be answered")
var clipped = channelSnap
clipped.nodes[10] = node(kAXRadioButtonRole, channelChoices[4], CGRect(x: 517, y: 547, width: 688, height: 35), parent: 5,
                         visible: CGRect(x: 517, y: 547, width: 688, height: 10))
expect(scanner.scan(snapshot: clipped, focus: anchor, allowText: true, fromCircle: true) == nil,
       "a visibly clipped answer causes a new-circle request")
var clippedGroup = channelSnap
clippedGroup.nodes[5] = node(kAXRadioGroupRole, "", CGRect(x: 517, y: 403, width: 688, height: 550), parent: 1)
expect(scanner.scan(snapshot: clippedGroup, focus: anchor, allowText: true, fromCircle: true) == nil,
       "a radio group extending below the viewport is not mistaken for its complete visible subset")

// A second question belongs to another native answer group and must not be merged.
var two = channelSnap
let otherQuestion = two.nodes.count
two.nodes.append(node(kAXStaticTextRole, "Which consumer behaviour ends with an online purchase?", CGRect(x: 485, y: 680, width: 755, height: 35), parent: 1))
let otherGroup = two.nodes.count
two.nodes.append(node(kAXRadioGroupRole, "", CGRect(x: 517, y: 735, width: 688, height: 108), parent: 1))
for (i, label) in ["A. Boomerooming", "B. Webrooming", "C. Offline only"].enumerated() {
    two.nodes.append(node(kAXRadioButtonRole, label, CGRect(x: 517, y: 735 + i * 36, width: 688, height: 35), parent: otherGroup))
}
expect(scanner.scan(snapshot: two, focus: anchor, allowText: true, fromCircle: true)?.group.labels == channelChoices,
       "reading stops at the end of the first group instead of merging two questions")
expect(scanner.scan(snapshot: two, focus: CGPoint(x: 485, y: 670), allowText: true, fromCircle: true)?.group.questionText == two.nodes[otherQuestion].text,
       "moving the circle above the second question selects that question")
expect(scanner.scan(snapshot: two, focus: CGPoint(x: 600, y: 430), allowText: true, fromCircle: true) == nil,
       "circle inside the first answer group does not jump to a later question")
var shared = two
shared.nodes[otherQuestion] = node(kAXStaticTextRole, prQuestion, CGRect(x: 485, y: 680, width: 755, height: 35), parent: 1)
for index in shared.nodes.indices where shared.nodes[index].role == kAXRadioButtonRole {
    let old = shared.nodes[index]
    shared.nodes[index] = node(kAXRadioButtonRole, old.text, old.frame!, parent: 1)
}
expect(scanner.scan(snapshot: shared, focus: anchor, allowText: true, fromCircle: true)?.group.labels == channelChoices,
       "period-ending questions in a shared container remain separate answer groups")
expect(scanner.scan(snapshot: shared, focus: CGPoint(x: 485, y: 670), allowText: true, fromCircle: true)?.group.questionText == prQuestion,
       "second period-ending question in a shared container is selectable")

// Scope invalidation must neither leak a queued automatic request nor block a later retry.
var sent: [String] = []
var pending: [(Result<String, Error>) -> Void] = []
let session = ClaudeQuestionSession { prompt, completion in sent.append(prompt); pending.append(completion) }
let a = ClaudeQuestionSession.Request(prompt: "A", key: "A", answerCount: 5)
let b = ClaudeQuestionSession.Request(prompt: "B", key: "B", answerCount: 5)
session.requestAutomatically(a)
session.requestAutomatically(b)
session.invalidateAutomaticRequests()
pending.removeFirst()(.success("ANSWER: C"))

var manualSent: [String] = []
var manualPending: [(Result<String, Error>) -> Void] = []
let manualSession = ClaudeQuestionSession { prompt, completion in manualSent.append(prompt); manualPending.append(completion) }
manualSession.requestAutomatically(a)
manualSession.requestManually(b)
manualSession.invalidateAutomaticRequests()
manualPending.removeFirst()(.success("ANSWER: C"))
expect(manualSent == ["A", "B"], "scope invalidation preserves an explicitly typed queued request")
manualPending.removeFirst()(.success("ANSWER: C"))

var currentSent: [String] = []
var currentPending: [(Result<String, Error>) -> Void] = []
let currentSession = ClaudeQuestionSession { prompt, completion in currentSent.append(prompt); currentPending.append(completion) }
currentSession.requestAutomatically(a)
currentSession.requestAutomatically(b)
currentSession.allowAutomaticRetry(forKey: "A")
currentPending.removeFirst()(.success("ANSWER: C"))
currentPending.removeFirst()(.success("ANSWER: C"))
currentSession.requestAutomatically(b)
expect(currentSent == ["A", "B"], "discarding an older reply does not unlock a newer successful question")

var repeatSent: [String] = []
var repeatPending: [(Result<String, Error>) -> Void] = []
let repeatSession = ClaudeQuestionSession { prompt, completion in repeatSent.append(prompt); repeatPending.append(completion) }
repeatSession.requestAutomatically(a)
repeatSession.cancelQueuedAutomaticRequest()
repeatSession.requestAutomatically(a)
expect(repeatSent == ["A"], "a repeated circle keeps the in-flight request deduplicated")
repeatPending.removeFirst()(.success("ANSWER: C"))
repeatSession.cancelQueuedAutomaticRequest()
repeatSession.requestAutomatically(a)
expect(repeatSent == ["A"], "a repeated circle keeps an already successful answer deduplicated")
expect(sent == ["A"], "ending a scope cancels the queued automatic question")
session.requestAutomatically(a)
expect(sent == ["A", "A"], "a new circle can retry the same question after scope ends")
pending.removeFirst()(.success("ANSWER: C"))
session.allowAutomaticRetry(forKey: "A")
session.requestAutomatically(a)
expect(sent == ["A", "A", "A"], "a discarded reply does not permanently suppress a new circle")
pending.removeFirst()(.success("ANSWER: C"))

// Reproduce the reported timeline: an answer arrives while native page nodes are
// being re-verified. Use the real scanner, request session, selection and hover tracker.
let positioningQuestion = "What are the components of brand positioning?"
let positioningChoices = ["A. Brand identity and reasons to believe",
                          "B. Target, Frame of Reference, Point of Difference, Reasons to Believe",
                          "C. Marketing systems, intermediaries / Brand equity",
                          "D. Target, Customer Journey, Point of Difference",
                          "E. Customer Journey, Point of Difference and brand identity"]
let positioning = scanner.scan(snapshot: snapshot(stem: positioningQuestion, labels: positioningChoices),
                               focus: anchor, allowText: true, fromCircle: true)!
let positioningKey = ClaudeCode.prompt(elements: positioning.elements)!
var trackingState = AnchoredQuestionState()
let recoveryTracker = HoverTracker()
var recoverySelection = HapticSelection(active: [])
var recoveryReplies: [(Result<String, Error>) -> Void] = []
var recoveryRequests = 0, readyClicks = 0, discardedReplies = 0
let recoverySession = ClaudeQuestionSession { _, callback in
    recoveryRequests += 1
    recoveryReplies.append(callback)
}
recoverySession.onComplete = { request, result in
    guard recoveryTracker.isArmed,
          ClaudeCode.prompt(elements: recoveryTracker.elements) == request.key,
          trackingState.accepts(request.key) else {
        discardedReplies += 1
        return
    }
    if case .success(let answer) = result {
        recoverySelection = HapticSelection(active: Set(answer.picked.map(ElementID.answer)))
        if trackingState.answerReady(for: request.key) { readyClicks += 1 }
    }
}
trackingState.activate(positioningKey)
recoveryTracker.arm(elements: positioning.elements, start: CGPoint(x: -100, y: -100))
let positioningRequest = ClaudeQuestionSession.Request(prompt: positioningKey, key: positioningKey, answerCount: 5)
recoverySession.requestAutomatically(positioningRequest)
trackingState.beginVerification()
recoveryTracker.pause()
let positioningB = positioning.elements.first { $0.id == .answer(1) }!.rect
let onB = CGPoint(x: positioningB.midX, y: positioningB.midY)
expect(recoveryTracker.isArmed && recoveryTracker.isPaused,
       "temporary native-node failure pauses feedback without discarding the active question")
recoveryReplies.removeFirst()(.success("ANSWER: B"))
expect(recoverySelection.contains(.answer(1)) && readyClicks == 0,
       "ANSWER B arriving during verification is kept and its ready click is deferred")
expect(recoveryTracker.step(onB) == nil, "unverified coordinates cannot produce hover feedback")
let freshPositioning = scanner.scan(snapshot: snapshot(stem: positioningQuestion, labels: positioningChoices,
                                                       top: 335, optionsTop: 404),
                                    focus: anchor, allowText: true, fromCircle: true)!
expect(positioning.group.readingIdentity == freshPositioning.group.readingIdentity,
       "re-reading the same ordered content accepts changed native geometry")
let freshKey = ClaudeCode.prompt(elements: freshPositioning.elements)!
expect(freshKey == positioningKey, "fresh geometry preserves the actual in-flight Claude request key")
var spacedPositioning = freshPositioning
spacedPositioning.group.labels = positioningChoices.map { $0.replacingOccurrences(of: " ", with: "  ") }
let reboundPositioning = positioning.group.rebind(to: spacedPositioning)
expect(reboundPositioning != nil && reboundPositioning.map { ClaudeCode.prompt(elements: $0.elements) } == positioningKey,
       "whitespace-only changes rebind fresh nodes without losing the exact in-flight answer key")
if trackingState.finishVerification(for: freshKey) { readyClicks += 1 }
recoveryTracker.update(elements: freshPositioning.elements)
recoveryTracker.resume()
let freshB = freshPositioning.elements.first { $0.id == .answer(1) }!.rect
let freshOnB = CGPoint(x: freshB.midX, y: freshB.midY)
let recoveredEntry = recoveryTracker.step(freshOnB)
expect(recoveredEntry?.id == .answer(1) && recoveredEntry.map { recoverySelection.contains($0.id) } == true,
       "after same-question recovery, entering B once again produces the selected-answer tick")
expect(recoveryTracker.step(freshOnB) == nil, "resting on B does not repeatedly tick after recovery")
recoveryTracker.pause()
recoveryTracker.resume()
expect(recoveryTracker.step(freshOnB) == nil,
       "another verification does not create a false new entry while resting on B")
expect(readyClicks == 1 && recoveryRequests == 1,
       "recovery plays one deferred ready click and does not send another Claude request")
var reordered = freshPositioning.group
reordered.labels.swapAt(0, 1)
expect(reordered.readingIdentity != positioning.group.readingIdentity,
       "reordered answers cannot reuse the previous letter selection")
var reorderedResult = freshPositioning
reorderedResult.group = reordered
expect(positioning.group.rebind(to: reorderedResult) == nil,
       "production rebind rejects a changed option order")
var differentPositioning = freshPositioning.group
differentPositioning.questionText = "Which component describes the competitive category?"
expect(differentPositioning.readingIdentity != positioning.group.readingIdentity,
       "a different question with identical choices cannot revive old feedback")
recoverySession.invalidateAutomaticRequests()
recoverySession.requestAutomatically(positioningRequest)
trackingState.invalidate()
recoveryTracker.disarm()
recoverySelection = HapticSelection(active: [])
expect(!recoveryTracker.lastElements.isEmpty,
       "regression setup retains historical elements just like the reported stopped session")
recoveryReplies.removeFirst()(.success("ANSWER: B"))
expect(discardedReplies == 1 && !recoverySelection.contains(.answer(1)) && readyClicks == 1,
       "a late reply after real scope invalidation cannot falsely enable B using lastElements")
trackingState.activate(positioningKey)
trackingState.beginVerification()
expect(!trackingState.answerReady(for: positioningKey), "verification defers a second pending result")
trackingState.invalidate()
trackingState.activate("a different question")
expect(!trackingState.finishVerification(for: positioningKey) && !trackingState.accepts(positioningKey),
       "a new circle supersedes old verification and drops its deferred ready click")
recoveryTracker.disarm()

print(failures == 0 ? "ALL CIRCLE READING TESTS PASS (\(checks) checks)" : "\(failures) CIRCLE READING TESTS FAILED")
exit(failures == 0 ? 0 : 1)
