import ApplicationServices
import CoreGraphics
import Foundation

/// Answer controls found through the Accessibility API. The elements stay live, so their
/// positions can be re-read whenever the page scrolls or reflows.
struct AXAnswerGroup {
    enum Kind: String {
        case radio = "radio buttons"
        case checkbox = "checkboxes"
        case buttons = "buttons"
        case text = "text (no controls)"
    }

    var kind: Kind
    var controls: [AXUIElement]      // in row order; empty for .text
    var labels: [String]
    var container: AXUIElement?      // lowest common ancestor of the controls
    var viewport: AXUIElement?       // the scroll / web area the controls are clipped to
    var window: AXUIElement
    var focus: CGPoint               // where the gesture was drawn (global points)
    var question: AXUIElement? = nil  // the element holding the question text, re-read like the controls
    var questionText: String? = nil
    var boxes: [AXUIElement]? = nil   // each control's own box (a <label>, an option card), if it has one
    var fromCircle = false
    var questionPieces: [AXUIElement] = []
    var watchedText: [(element: AXUIElement, text: String)] = []

    /// Ordered content, independent of coordinates or native node IDs.
    var readingIdentity: [String] {
        ([questionText ?? ""] + labels).map(CircleQuestionReader.clean)
    }

    /// Keep the exact in-flight prompt text while adopting verified fresh nodes/coordinates.
    /// Browsers may change whitespace without changing the question or option order.
    func rebind(to fresh: AXScanResult) -> AXScanResult? {
        guard readingIdentity == fresh.group.readingIdentity else { return nil }
        var rebound = fresh
        rebound.group.questionText = questionText
        rebound.group.labels = labels
        return rebound
    }

    /// `question` and `answer_a`, `answer_b` ... for these positions.
    func elements(rows: [CGRect], question area: CGRect?) -> [QuizElement] {
        QuizElement.list(question: area.map { (questionText ?? "", $0) },
                         answers: zip(labels, rows).map { (text: $0.0, rect: $0.1) })
    }
}

struct AXScanResult {
    var group: AXAnswerGroup
    var rows: [CGRect]               // global points
    var question: CGRect?            // global points
    var nodeCount: Int
    var seconds: Double
    var candidates: [String]

    var elements: [QuizElement] { group.elements(rows: rows, question: question) }
}

/// Finds a question's answer options in another app's accessibility tree instead of in pixels.
///
/// 1. Read the visible part of the tree of the window under the cursor.
/// 2. Collect radio buttons, checkboxes, and (inside web pages) buttons. Each control joins the
///    lowest ancestor that holds at least two of its kind (a radio group, a fieldset, a question
///    card), and a group is split wherever a question line sits between two controls.
/// 3. Turn each group into rows: a vertical list becomes bands spanning its container, so the
///    label next to a small radio circle counts too; tiles and buttons keep their own frames.
/// 4. Pick the group nearest the cursor. With no controls at all, optionally hand the visible
///    static text to the screenshot version's layout heuristics (exact text, no OCR).
final class AccessibilityScanner {
    private let textDetector: LayoutDetector
    private(set) var lastRefreshIssue: String?

    private static let buttonWords: Set<String> = [
        "submit", "next", "back", "previous", "continue", "check", "check answer", "skip", "clear",
        "clear selection", "clear form", "finish", "done", "save", "cancel", "reset", "next question", "close",
    ]

    init(textDetector: LayoutDetector) { self.textDetector = textDetector }

    func scan(at point: CGPoint, allowText: Bool, fromCircle: Bool = false) -> AXScanResult? {
        guard let hit = AX.element(at: point), let window = AX.window(of: hit) else { return nil }
        return scan(window: window, focus: point, allowText: allowText, fromCircle: fromCircle)
    }

    func scan(window: AXUIElement, focus: CGPoint, allowText: Bool, fromCircle: Bool = false) -> AXScanResult? {
        guard let snap = snapshotWithWebContent(window) else { return nil }
        return scan(snapshot: snap, focus: focus, allowText: allowText, fromCircle: fromCircle)
    }

    func scanGesture(snapshot: AXSnapshot, focus: CGPoint, allowText: Bool) -> AXScanResult? {
        if let result = scan(snapshot: snapshot, focus: focus, allowText: allowText, fromCircle: true) { return result }
        guard !snapshot.truncated,
              let local = scan(snapshot: snapshot, focus: focus, allowText: allowText),
              let area = local.question, area.contains(focus) || local.rows.contains(where: { $0.contains(focus) }),
              let verified = scan(snapshot: snapshot, focus: CGPoint(x: area.midX, y: area.minY - 2),
                                  allowText: allowText, fromCircle: true),
              verified.group.labels == local.group.labels, verified.rows == local.rows else { return nil }
        return verified
    }

    /// Separating tree acquisition from interpretation also permits deterministic regression tests.
    func scan(snapshot snap: AXSnapshot, focus: CGPoint, allowText: Bool, fromCircle: Bool = false) -> AXScanResult? {
        if fromCircle, snap.truncated { return nil } // Never answer from a silently incomplete tree.
        var candidates: [String] = []

        let window = snap.windowFrame
        let maxDistance = max(250, 0.3 * hypot(window.width, window.height))
        var best: (score: CGFloat, group: AXAnswerGroup, rows: [CGRect], members: [Int], readingRows: [CGRect])?
        for (kind, members) in controlGroups(snap, fromCircle: fromCircle) {
            let frames = members.map { snap.nodes[$0].frame! }
            let order = frames.indices.sorted { readingOrder(frames[$0], frames[$1]) }
            let sorted = order.map { members[$0] }
            let container = commonAncestor(of: sorted, in: snap)
            let viewport = viewportAncestor(of: sorted[0], in: snap)
            let boxes = answerBoxes(sorted, snap)
            let rows = Self.rows(for: (boxes ?? sorted).map { snap.nodes[$0].frame! },
                                 container: container.flatMap { snap.nodes[$0].frame },
                                 clip: snap.nodes[sorted[0]].clip)
            let area = rows.filter { !$0.isNull }.reduce(CGRect.null) { $0.union($1) }
            guard !area.isNull else { continue }
            // Haptic bands may extend above a radio dot; question reading uses the actual label tops.
            let readingRows = zip(boxes ?? sorted, rows).map { index, hover -> CGRect in
                let raw = snap.nodes[index].frame!
                return CGRect(x: hover.minX, y: raw.minY, width: hover.width, height: raw.height)
            }
            if fromCircle {
                let rawArea = (boxes ?? sorted).map { snap.nodes[$0].frame! }.reduce(CGRect.null) { $0.union($1) }
                if rawArea.contains(focus) { return nil } // Do not jump to another question from inside these answers.
            }
            let distance = Self.distance(from: focus, to: area)
            let score: CGFloat
            if fromCircle {
                guard let below = CircleQuestionReader.groupScore(anchor: focus, answers: readingRows, window: window) else { continue }
                if let container, snap.nodes[container].role == kAXRadioGroupRole,
                   let fullGroup = snap.nodes[container].frame, !fullGroup.isEmpty {
                    let clipped = fullGroup.intersection(snap.nodes[sorted[0]].clip)
                    guard !clipped.isNull, clipped.height >= fullGroup.height - 2 else { continue }
                }
                // A clipped control/label means its complete answer is not visible.
                let visibleMembers = boxes ?? sorted
                guard visibleMembers.allSatisfy({ i in
                    guard let full = snap.nodes[i].frame, let visible = snap.nodes[i].visible else { return false }
                    return visible.height >= full.height - 2 && visible.width >= full.width - 2
                }) else { continue }
                score = below + (kind == .buttons ? 0.1 : 0)
            } else {
                score = distance + (kind == .buttons ? 80 : 0) - CGFloat(5 * min(sorted.count, 6))
            }
            let labels = zip(sorted, rows).map { label(for: $0.0, row: $0.1, in: snap) }
            candidates.append(String(format: "%@ x%d, %.0f pt from cursor: %@", kind.rawValue, sorted.count, distance,
                                     labels.map { "\"\($0.prefix(24))\"" }.joined(separator: ", ")))
            guard (fromCircle || distance <= maxDistance), best == nil || score < best!.score else { continue }
            let group = AXAnswerGroup(kind: kind, controls: sorted.map { snap.nodes[$0].element }, labels: labels,
                                      container: container.map { snap.nodes[$0].element },
                                      viewport: viewport.map { snap.nodes[$0].element },
                                      window: snap.window, focus: focus,
                                      boxes: boxes.map { $0.map { snap.nodes[$0].element } })
            best = (score, group, rows, sorted, readingRows)
        }
        if var best {
            var area: CGRect?
            if fromCircle {
                guard CircleQuestionReader.usableAnswers(best.group.labels) else { return nil }
                let fragments = snap.nodes.indices.compactMap { i -> CircleQuestionReader.Fragment? in
                    let node = snap.nodes[i]
                    guard node.role == kAXStaticTextRole, node.visible != nil, let frame = node.frame else { return nil }
                    return .init(id: i, text: node.text, rect: frame)
                }
                guard let question = CircleQuestionReader.read(anchor: focus, answers: best.readingRows,
                                                               fragments: fragments, window: window) else { return nil }
                best.group.fromCircle = true
                best.group.questionText = question.text
                best.group.questionPieces = question.sourceIDs.map { snap.nodes[$0].element }
                best.group.question = best.group.questionPieces.first
                area = Self.questionArea(question.rect, rows: best.rows, clip: snap.nodes[best.members[0]].clip)
                // Watch both the condition and option text. A reused DOM control must not keep an old answer alive.
                let answerArea = best.rows.reduce(CGRect.null) { $0.union($1) }
                let watchIDs = Set(question.sourceIDs).union(snap.nodes.indices.filter { i in
                    let n = snap.nodes[i]
                    return (n.role == kAXStaticTextRole || best.members.contains(i)) && !n.text.isEmpty
                        && n.visible.map { answerArea.contains(CGPoint(x: $0.midX, y: $0.midY)) } == true
                })
                best.group.watchedText = watchIDs.sorted().map { (snap.nodes[$0].element, snap.nodes[$0].text) }
            } else if let q = findQuestion(members: best.members, rows: best.rows, in: snap) {
                best.group.question = snap.nodes[q.node].element
                best.group.questionText = q.text
                area = Self.questionArea(snap.nodes[q.node].visible!, rows: best.rows, clip: snap.nodes[best.members[0]].clip)
            }
            return AXScanResult(group: best.group, rows: best.rows, question: area, nodeCount: snap.nodes.count,
                                seconds: snap.seconds, candidates: candidates)
        }
        guard allowText else { return nil }

        // No answer controls: run the screenshot version's text heuristics on the exact text.
        let origin = snap.windowFrame.origin
        let texts = snap.nodes.indices.filter { i in
            let n = snap.nodes[i]
            guard n.role == kAXStaticTextRole, let v = n.visible else { return false }
            return v.height >= 4 && v.height <= 120 && !n.text.isEmpty
                && (!fromCircle || v.minY >= focus.y - CircleQuestionReader.topAllowance)
        }
        // The outermost element holding nothing but this one text is its card / tile / box, if any.
        var textCounts: [Int: Int] = [:]
        for i in texts {
            var p = snap.nodes[i].parent
            while let a = p { textCounts[a, default: 0] += 1; p = snap.nodes[a].parent }
        }
        let lines: [TextLine] = texts.map { i in
            let node = snap.nodes[i]
            var container: CGRect?
            var p = node.parent
            while let a = p, textCounts[a] == 1, snap.nodes[a].role != kAXWindowRole, snap.nodes[a].role != "AXWebArea" {
                if let v = snap.nodes[a].visible { container = v.offsetBy(dx: -origin.x, dy: -origin.y) }
                p = snap.nodes[a].parent
            }
            return TextLine(text: node.text, rect: node.visible!.offsetBy(dx: -origin.x, dy: -origin.y),
                            marker: Marker.parse(node.text), container: container)
        }
        let result = textDetector.analyze(lines: lines, size: snap.windowFrame.size,
                                          focus: CGPoint(x: focus.x - origin.x, y: focus.y - origin.y), pixels: nil)
        candidates += result.candidates.map { "text \($0)" }
        guard !result.rows.isEmpty else { return nil }
        if fromCircle {
            let rows = result.rows.map { $0.rect.offsetBy(dx: origin.x, dy: origin.y) }
            let fragments = snap.nodes.indices.compactMap { i -> CircleQuestionReader.Fragment? in
                guard snap.nodes[i].role == kAXStaticTextRole, snap.nodes[i].visible != nil, let rect = snap.nodes[i].frame else { return nil }
                return .init(id: i, text: snap.nodes[i].text, rect: rect)
            }
            guard CircleQuestionReader.usableAnswers(result.rows.map(\.text)),
                  let question = CircleQuestionReader.read(anchor: focus, answers: rows, fragments: fragments, window: window) else { return nil }
            var group = AXAnswerGroup(kind: .text, controls: [], labels: result.rows.map(\.text),
                                      container: nil, viewport: nil, window: snap.window, focus: focus)
            group.fromCircle = true
            group.questionText = question.text
            group.questionPieces = question.sourceIDs.map { snap.nodes[$0].element }
            return AXScanResult(group: group, rows: rows, question: question.rect, nodeCount: snap.nodes.count,
                                seconds: snap.seconds, candidates: candidates)
        }
        let group = AXAnswerGroup(kind: .text, controls: [], labels: result.rows.map(\.text), container: nil,
                                  viewport: nil, window: snap.window, focus: focus, question: nil,
                                  questionText: result.question?.text)
        return AXScanResult(group: group, rows: result.rows.map { $0.rect.offsetBy(dx: origin.x, dy: origin.y) },
                            question: result.question.map { $0.rect.offsetBy(dx: origin.x, dy: origin.y) },
                            nodeCount: snap.nodes.count, seconds: snap.seconds, candidates: candidates)
    }

    /// Re-reads the controls' current positions (and the question's). nil means they're gone (new
    /// page, closed window): scan again. Text results have no live elements, so they always need a new scan.
    func refresh(_ group: AXAnswerGroup) -> [QuizElement]? {
        lastRefreshIssue = nil
        guard group.kind != .text, let windowFrame = AX.frame(of: group.window) else {
            lastRefreshIssue = "window geometry unavailable"
            return nil
        }
        if group.fromCircle {
            for watched in group.watchedText {
                guard let values = AX.attributes(watched.element, [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute]) else {
                    lastRefreshIssue = "a previously read text node is unavailable"
                    return nil
                }
                let text = values.compactMap { $0 as? String }.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? ""
                guard CircleQuestionReader.clean(text) == CircleQuestionReader.clean(watched.text) else {
                    lastRefreshIssue = "text node differs: \(String(watched.text.prefix(80))) → \(String(text.prefix(80)))"
                    return nil
                }
            }
        }
        var frames: [CGRect] = []
        for control in group.controls {
            guard let frame = AX.frame(of: control) else {
                lastRefreshIssue = "an answer control is unavailable"
                return nil
            }
            frames.append(frame)
        }
        if let boxes = group.boxes {
            frames = []
            for box in boxes {
                guard let frame = AX.frame(of: box) else {
                    lastRefreshIssue = "an answer box is unavailable"
                    return nil
                }
                frames.append(frame)
            }
        }
        var clip = windowFrame
        if let viewport = group.viewport, let f = AX.frame(of: viewport) { clip = clip.intersection(f) }
        let rows = Self.rows(for: frames, container: group.container.flatMap { AX.frame(of: $0) }, clip: clip)
        let question: CGRect?
        if group.fromCircle {
            let frames = group.questionPieces.compactMap { AX.frame(of: $0) }
            guard frames.count == group.questionPieces.count, !frames.isEmpty else {
                lastRefreshIssue = "question text geometry unavailable"
                return nil
            }
            question = Self.questionArea(frames.reduce(CGRect.null) { $0.union($1) }, rows: rows, clip: clip)
        } else {
            question = group.question.flatMap { AX.frame(of: $0) }.map { Self.questionArea($0, rows: rows, clip: clip) }
        }
        return group.elements(rows: rows, question: question)
    }

    /// Text listing of the visible tree, for `automaton ax-dump`.
    func dump(window: AXUIElement, limit: Int = 600) -> String {
        guard let snap = snapshotWithWebContent(window) else { return "(window unreadable)" }
        var out = String(format: "%d visible elements in %.0f ms%@ (web page tree: %@)\n", snap.nodes.count, snap.seconds * 1000,
                         snap.truncated ? " (truncated)" : "", webAccessibility.rawValue + "; " + AX.webAccessibilityNote)
        for node in snap.nodes.prefix(limit) {
            let f = node.visible ?? node.frame
            let frame = f.map { String(format: "  [%.0f,%.0f %.0fx%.0f]", $0.minX, $0.minY, $0.width, $0.height) } ?? ""
            let state = (node.role == kAXRadioButtonRole || node.role == kAXCheckBoxRole) ? (node.isOn ? " (on)" : " (off)") : ""
            let text = node.text.isEmpty ? "" : " \"\(node.text.replacingOccurrences(of: "\n", with: " ").prefix(70))\""
            out += String(repeating: "  ", count: min(node.depth, 30)) + node.role + text + state + frame + "\n"
        }
        if snap.nodes.count > limit { out += "... \(snap.nodes.count - limit) more\n" }
        return out
    }

    // MARK: Tree reading

    /// Browsers build a page's tree lazily the first time something asks for it: until then the web
    /// view is an empty placeholder (WebKit), or the web area has no children (Chrome). Retry briefly.
    private(set) var webAccessibility = AX.WebAccessibility.none

    func snapshotWithWebContent(_ window: AXUIElement) -> AXSnapshot? {
        webAccessibility = AX.enableWebAccessibility(pid: AX.pid(of: window))
        var snap = AX.snapshot(window: window)
        // Chrome takes 2-3 s to build the tree the first time it is asked (App asks early to avoid this).
        let started = Date()
        let maxWait: TimeInterval = webAccessibility == .none ? 2 : 5
        while Date().timeIntervalSince(started) < maxWait {
            guard let s = snap, stillBuilding(s) || (webAccessibility != .none && !hasWebPage(s)) else { break }
            Thread.sleep(forTimeInterval: 0.2)
            snap = AX.snapshot(window: window)
        }
        return snap
    }

    /// A browser window whose page tree has been built has a web area with something in it.
    private func hasWebPage(_ s: AXSnapshot) -> Bool {
        let parents = Set(s.nodes.compactMap(\.parent))
        return s.nodes.indices.contains { s.nodes[$0].role == "AXWebArea" && parents.contains($0) }
    }

    private func stillBuilding(_ s: AXSnapshot) -> Bool {
        let parents = Set(s.nodes.compactMap(\.parent))
        let windowArea = s.windowFrame.width * s.windowFrame.height
        return s.nodes.indices.contains { i in
            let n = s.nodes[i]
            guard !parents.contains(i), n.role == "AXWebArea" || n.role == kAXGroupRole, let f = n.visible else { return false }
            return f.width * f.height >= 0.3 * windowArea   // a big, empty leaf: a page not built yet
        }
    }

    private func controlGroups(_ snap: AXSnapshot, fromCircle: Bool = false) -> [(AXAnswerGroup.Kind, [Int])] {
        var result: [(AXAnswerGroup.Kind, [Int])] = []
        let kinds: [(AXAnswerGroup.Kind, (AXNode) -> Bool)] = [
            (.radio, { $0.role == kAXRadioButtonRole }),
            (.checkbox, { $0.role == kAXCheckBoxRole }),
            (.buttons, { node in
                guard node.role == kAXButtonRole, node.inWebContent, let f = node.frame, f.height >= 20 else { return false }
                let text = node.text.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
                return !text.isEmpty && !Self.buttonWords.contains(text)
            }),
        ]
        for (kind, matches) in kinds {
            let members = snap.nodes.indices.filter {
                snap.nodes[$0].visible != nil && snap.nodes[$0].frame != nil && matches(snap.nodes[$0]) && !isBrowserChrome($0, snap)
            }
            guard members.count >= 2 else { continue }

            // How many of these controls sit under each ancestor.
            var counts: [Int: Int] = [:]
            for i in members {
                var p = snap.nodes[i].parent
                while let a = p { counts[a, default: 0] += 1; p = snap.nodes[a].parent }
            }
            func groupKey(_ i: Int) -> Int {
                var p = snap.nodes[i].parent
                var firstShared: Int?
                while let a = p {
                    if kind == .radio, snap.nodes[a].role == kAXRadioGroupRole { return a }
                    if firstShared == nil, counts[a, default: 0] >= 2 { firstShared = a }
                    p = snap.nodes[a].parent
                }
                return firstShared ?? -1
            }
            for (_, group) in Dictionary(grouping: members, by: groupKey) {
                for part in splitAtQuestions(group.sorted(), snap, fromCircle: fromCircle) where part.count >= 2 {
                    let kept = kind == .buttons ? similarSized(part, snap) : part
                    if kept.count >= 2 { result.append((kind, kept)) }
                }
            }
        }
        return result
    }

    /// Each control's own box: the outermost element around it that holds no other control of the
    /// group, such as a <label> wrapping the radio button and its text, or an option card. Chrome
    /// reports a hidden radio button as a 1x1 dot, so its box is what the page actually shows. nil
    /// unless every control has one, bigger than the control and about the same size as the others.
    private func answerBoxes(_ members: [Int], _ snap: AXSnapshot) -> [Int]? {
        var counts: [Int: Int] = [:]
        for i in members {
            var p = snap.nodes[i].parent
            while let a = p { counts[a, default: 0] += 1; p = snap.nodes[a].parent }
        }
        let viewports: Set<String> = [kAXWindowRole, kAXScrollAreaRole, "AXWebArea"]
        var boxes: [Int] = []
        for i in members {
            var outermost: Int?
            var p = snap.nodes[i].parent
            while let a = p, counts[a] == 1, !viewports.contains(snap.nodes[a].role) {
                if snap.nodes[a].frame != nil { outermost = a }
                p = snap.nodes[a].parent
            }
            guard let box = outermost, let f = snap.nodes[box].frame, let c = snap.nodes[i].frame,
                  f.width * f.height >= 2 * max(1, c.width * c.height), f.insetBy(dx: -2, dy: -2).contains(c) else { return nil }
            boxes.append(box)
        }
        let frames = boxes.map { snap.nodes[$0].frame! }
        let w = frames.map(\.width).sorted()[frames.count / 2], h = frames.map(\.height).sorted()[frames.count / 2]
        let similar = frames.allSatisfy { $0.width >= 0.5 * w && $0.width <= 2 * w && $0.height >= 0.5 * h && $0.height <= 2 * h }
        let apart = frames.indices.allSatisfy { a in
            frames.indices.allSatisfy { b in a == b || frames[a].intersection(frames[b]).width * frames[a].intersection(frames[b]).height < 0.1 * frames[a].width * frames[a].height }
        }
        return similar && apart ? boxes : nil
    }

    /// Tabs (a browser's tab strip is a row of radio buttons) and toolbar controls are never answers.
    private func isBrowserChrome(_ i: Int, _ snap: AXSnapshot) -> Bool {
        let node = snap.nodes[i]
        if node.subrole == "AXTabButton" { return true }
        if let p = node.parent, snap.nodes[p].role == kAXTabGroupRole { return true }
        guard !node.inWebContent else { return false }
        var p = node.parent
        while let a = p {
            if snap.nodes[a].role == kAXToolbarRole { return true }
            p = snap.nodes[a].parent
        }
        return false
    }

    /// Splits controls (in document order) wherever a question line comes between two of them.
    private func splitAtQuestions(_ members: [Int], _ snap: AXSnapshot, fromCircle: Bool = false) -> [[Int]] {
        var parts: [[Int]] = [[]]
        let boxes = fromCircle ? answerBoxes(members, snap) : nil
        for (k, i) in members.enumerated() {
            if k > 0 {
                let between = (members[k - 1] + 1)..<i
                let question = between.contains { j in
                    let node = snap.nodes[j]
                    guard node.role == kAXStaticTextRole else { return false }
                    if !fromCircle { return Self.looksLikeQuestion(node.text) }
                    let previous = snap.nodes[boxes?[k - 1] ?? members[k - 1]]
                    guard let previousFrame = previous.frame, let textFrame = node.visible,
                          let nextFrame = snap.nodes[i].frame,
                          textFrame.minY > previousFrame.maxY + 6, textFrame.maxY <= nextFrame.minY + 2,
                          !snap.nodes[members[k - 1]].text.contains(node.text) else { return false }
                    let text = CircleQuestionReader.clean(node.text)
                    let numbered = text.range(of: "^(Question|Вопрос)\\s*\\d+", options: [.regularExpression, .caseInsensitive]) != nil
                    return numbered || !CircleQuestionReader.isInterfaceText(text) && text.count >= 12
                }
                if question { parts.append([]) }
            }
            parts[parts.count - 1].append(i)
        }
        return parts
    }

    /// Answer tiles are the same size; drop buttons that don't match the rest.
    private func similarSized(_ members: [Int], _ snap: AXSnapshot) -> [Int] {
        let frames = members.map { snap.nodes[$0].frame! }
        let w = frames.map(\.width).sorted()[frames.count / 2], h = frames.map(\.height).sorted()[frames.count / 2]
        return members.filter { i in
            let f = snap.nodes[i].frame!
            return abs(f.width - w) <= 0.35 * w && abs(f.height - h) <= 0.35 * h
        }
    }

    private func commonAncestor(of members: [Int], in snap: AXSnapshot) -> Int? {
        func ancestors(_ i: Int) -> [Int] {
            var list: [Int] = []
            var p = snap.nodes[i].parent
            while let a = p { list.append(a); p = snap.nodes[a].parent }
            return list
        }
        var shared = ancestors(members[0])
        for i in members.dropFirst() {
            let set = Set(ancestors(i))
            shared = shared.filter { set.contains($0) }
        }
        return shared.first
    }

    private func viewportAncestor(of i: Int, in snap: AXSnapshot) -> Int? {
        var p = snap.nodes[i].parent
        while let a = p {
            if snap.nodes[a].role == kAXScrollAreaRole || snap.nodes[a].role == "AXWebArea" { return a }
            p = snap.nodes[a].parent
        }
        return nil
    }

    /// The question above a group of controls: the nearest static text before the first control in
    /// document order (with no other answer control in between, which would belong to the previous
    /// question) that ends in "?" or ":", or failing that the text right above the first answer.
    /// Returns the element to track: the text's wrapper (its line or heading), not the whole card.
    private func findQuestion(members: [Int], rows: [CGRect], in snap: AXSnapshot) -> (node: Int, text: String)? {
        let area = rows.filter { !$0.isNull }.reduce(CGRect.null) { $0.union($1) }
        guard let first = members.min(),
              let top = (members.compactMap({ snap.nodes[$0].frame?.minY }) + (area.isNull ? [] : [area.minY])).min() else { return nil }
        let span = area.isNull ? members.compactMap { snap.nodes[$0].frame }.reduce(CGRect.null) { $0.union($1) } : area
        let stopRoles: Set<String> = [kAXRadioButtonRole, kAXCheckBoxRole, snap.nodes[first].role]
        var found: Int?
        var fallback: Int?
        for j in stride(from: first - 1, through: 0, by: -1) {
            let n = snap.nodes[j]
            if stopRoles.contains(n.role) { break }
            guard n.role == kAXStaticTextRole, !n.text.isEmpty, let v = n.visible, v.maxY <= top + 2,
                  v.maxX > span.minX - 100, v.minX < span.maxX + 100 else { continue }
            let gap = top - v.maxY
            if Self.looksLikeQuestion(n.text), gap <= 0.6 * snap.windowFrame.height { found = j; break }
            if fallback == nil, gap <= 3 * v.height { fallback = j }
        }
        guard let q = found ?? fallback else { return nil }

        var controlAncestors = Set<Int>()
        for i in members {
            var p = snap.nodes[i].parent
            while let a = p { controlAncestors.insert(a); p = snap.nodes[a].parent }
        }
        let height = snap.nodes[q].visible!.height
        var holder = q
        var p = snap.nodes[q].parent
        while let a = p, !controlAncestors.contains(a), let v = snap.nodes[a].visible,
              ![kAXWindowRole, kAXScrollAreaRole, "AXWebArea"].contains(snap.nodes[a].role),
              v.height <= 3 * height + 20, v.maxY <= top + 2 {
            holder = a
            p = snap.nodes[a].parent
        }
        return (holder, snap.nodes[q].text)
    }

    static func looksLikeQuestion(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "*")))
        return t.hasSuffix("?") || t.hasSuffix(":")
    }

    /// The question's hover area: its text frame widened to the answers, down to the first answer.
    static func questionArea(_ text: CGRect, rows: [CGRect], clip: CGRect) -> CGRect {
        let area = rows.filter { !$0.isNull }.reduce(CGRect.null) { $0.union($1) }
        return QuizElement.questionArea(text: text, answers: area, pad: 4).intersection(clip)
    }

    /// The control's own text, or the text sitting in its row (a label beside a radio circle).
    private func label(for i: Int, row: CGRect, in snap: AXSnapshot) -> String {
        let own = snap.nodes[i].text
        if !own.isEmpty { return own }
        return snap.nodes.filter { n in
            guard n.role == kAXStaticTextRole, let v = n.visible else { return false }
            return row.contains(CGPoint(x: v.midX, y: v.midY))
        }.map(\.text).joined(separator: " ")
    }

    // MARK: Geometry

    /// Rows for controls given their current frames (global points).
    static func rows(for frames: [CGRect], container: CGRect?, clip: CGRect) -> [CGRect] {
        guard !frames.isEmpty else { return [] }
        let h = frames.map(\.height).sorted()[frames.count / 2]
        let centres = frames.map(\.midY)
        let sortedCentres = centres.sorted()
        let stacked = zip(sortedCentres.dropFirst(), sortedCentres).allSatisfy { $0 - $1 > 0.5 * h }

        var rows: [CGRect]
        if stacked && frames.count >= 2 {
            // A vertical list: bands meeting halfway between neighbours, spanning the container so the
            // label beside a small radio circle is part of the row.
            let spacing = zip(sortedCentres.dropFirst(), sortedCentres).map { $0 - $1 }.sorted()[(frames.count - 1) / 2]
            let tall = h >= 0.75 * spacing
            let left = frames.map(\.minX).min()! - 4
            var right = frames.map(\.maxX).max()!
            // A control that is only the little circle or box: its label is beside it, so reach across
            // the container. (WebKit and Google Forms report the whole label row as the control.)
            let justTheControl = frames.allSatisfy { $0.width < 3 * $0.height }
            if justTheControl, let container, container.maxX > right { right = container.maxX }
            rows = frames.map { f in
                let above = sortedCentres.last { $0 < f.midY - 0.5 * h }
                let below = sortedCentres.first { $0 > f.midY + 0.5 * h }
                let top = above.map { ($0 + f.midY) / 2 } ?? (tall ? f.minY : f.midY - spacing / 2)
                let bottom = below.map { ($0 + f.midY) / 2 } ?? (tall ? f.maxY : f.midY + spacing / 2)
                return CGRect(x: left, y: top, width: right - left, height: bottom - top)
            }
        } else {
            // Side by side: tiles and buttons keep their frames; small circles (a rating scale) widen
            // to meet their neighbours.
            rows = frames.map { f in
                guard f.width < 30, f.height < 30 else { return f }
                let sameRow = frames.filter { abs($0.midY - f.midY) < 0.5 * h && $0 != f }
                let leftEdge = sameRow.filter { $0.midX < f.midX }.map { ($0.midX + f.midX) / 2 }.max() ?? f.minX - 20
                let rightEdge = sameRow.filter { $0.midX > f.midX }.map { ($0.midX + f.midX) / 2 }.min() ?? f.maxX + 20
                return CGRect(x: leftEdge, y: f.minY - h, width: rightEdge - leftEdge, height: f.height + 2 * h)
            }
        }
        return rows.map { $0.intersection(clip) }   // .null once scrolled out of view
    }

    static func distance(from p: CGPoint, to r: CGRect) -> CGFloat {
        let dx = max(r.minX - p.x, 0, p.x - r.maxX)
        let dy = max(r.minY - p.y, 0, p.y - r.maxY)
        return hypot(dx, dy)
    }

    private func readingOrder(_ a: CGRect, _ b: CGRect) -> Bool {
        if abs(a.midY - b.midY) > 0.5 * min(a.height, b.height) { return a.midY < b.midY }
        return a.minX < b.minX
    }
}
