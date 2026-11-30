import CoreGraphics
import Foundation
import Vision

// MARK: - Model

/// A leading "A.", "b)", "(3)", or a radio/checkbox glyph the OCR picked up.
enum Marker: Equatable {
    case letter(Int, upper: Bool)
    case number(Int)
    case bullet

    private static let bulletGlyphs: Set<Character> = ["○", "◯", "●", "◉", "◎", "☐", "☑", "☒", "□", "■", "◻", "◼", "⚪", "•",
                                                        "O", "o", "0", "©"]  // how OCR tends to read radio buttons

    static func parse(_ raw: String) -> Marker? { parseWithLength(raw)?.marker }

    /// The marker and how many characters it takes up, including the space after it.
    static func parseWithLength(_ raw: String) -> (marker: Marker, length: Int)? {
        // Web text often uses non-breaking spaces after a radio glyph or letter.
        let c = Array(raw).map { $0 == "\u{00A0}" ? " " : $0 }
        // "(A) Paris"
        if c.count >= 4, c[0] == "(", c[2] == ")", let m = indexMarker(c[1]) { return (m, c[3] == " " ? 4 : 3) }
        // "A. Paris", "b) Paris", "3: Paris"
        if c.count >= 4, ".):".contains(c[1]), c[2] == " ", let m = indexMarker(c[0]) { return (m, 3) }
        // "A.Paris" (OCR dropped the space)
        if c.count >= 4, ".)".contains(c[1]), c[2].isUppercase || c[2].isNumber,
           let m = indexMarker(c[0]), case .letter = m { return (m, 2) }
        // "○ Paris"
        if c.count >= 3, bulletGlyphs.contains(c[0]), c[1] == " " { return (.bullet, 2) }
        return nil
    }

    /// A fragment that is nothing but a marker, e.g. a lettered badge OCR'd on its own.
    static func parseSolo(_ raw: String) -> Marker? {
        var c = Array(raw.trimmingCharacters(in: .whitespaces))
        if c.first == "(" { c.removeFirst() }
        if let last = c.last, ".):".contains(last) { c.removeLast() }
        guard c.count == 1 else { return nil }
        if bulletGlyphs.contains(c[0]), !("0".contains(c[0])) { return .bullet }
        return indexMarker(c[0])
    }

    /// OCR sometimes returns Cyrillic, Greek or full-width look-alikes for option letters ("В." for "B.").
    private static let lookAlikes: [Character: Character] = [
        "А": "A", "В": "B", "С": "C", "Е": "E", "Н": "H", "а": "a", "с": "c", "е": "e",   // Cyrillic
        "Α": "A", "Β": "B", "Ε": "E", "Η": "H",                                             // Greek
        "Ａ": "A", "Ｂ": "B", "Ｃ": "C", "Ｄ": "D", "Ｅ": "E", "Ｆ": "F", "Ｇ": "G", "Ｈ": "H", // full-width
    ]

    private static func indexMarker(_ raw: Character) -> Marker? {
        let ch = lookAlikes[raw] ?? raw
        guard let v = ch.asciiValue else { return nil }
        switch ch {
        case "A"..."H": return .letter(Int(v - 65), upper: true)
        case "a"..."h": return .letter(Int(v - 97), upper: false)
        case "1"..."9": return .number(Int(v - 49))
        default: return nil
        }
    }

    /// Position in its sequence (A=0, B=1 ...) within one family: 0 upper letters, 1 lower letters, 2 numbers.
    func index(inFamily family: Int) -> Int? {
        switch (self, family) {
        case (.letter(let i, true), 0), (.letter(let i, false), 1), (.number(let i), 2): return i
        default: return nil
        }
    }
}

/// One line of recognised text. Rects are in pixels of the analysed image, origin top-left.
struct TextLine {
    var text: String
    var rect: CGRect
    var marker: Marker?
    /// Where the answer text itself starts, after any marker or radio glyph.
    var contentMinX: CGFloat
    /// The frame of the element wrapping only this text (Accessibility source): a card, tile or
    /// bordered option. Stands in for the borders the screenshot version finds by edge probing.
    var container: CGRect?

    init(text: String, rect: CGRect, marker: Marker?, contentMinX: CGFloat? = nil, container: CGRect? = nil) {
        self.text = text
        self.rect = rect
        self.marker = marker
        self.contentMinX = contentMinX ?? rect.minX
        self.container = container
    }

    var looksLikeQuestion: Bool {
        let t = text.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "*")))
        return t.hasSuffix("?") || t.hasSuffix(":")
    }
}

/// Lines that read as one unit (a wrapped answer, a paragraph), plus any border found around it.
struct TextBlock {
    var lines: [TextLine]
    var rect: CGRect
    /// Border on all four sides (a card / button / bordered option).
    var box: CGRect?
    /// Lines directly above and below without side borders (a list with separators).
    var separators: (top: CGFloat, bottom: CGFloat)?

    init(_ line: TextLine) {
        lines = [line]
        rect = line.rect
    }

    var marker: Marker? { lines.first?.marker }
    var contentMinX: CGFloat { lines.first?.contentMinX ?? rect.minX }
    var text: String { lines.map(\.text).joined(separator: " ") }
    var looksLikeQuestion: Bool { lines.last?.looksLikeQuestion ?? false }
    var lineHeight: CGFloat { lines.map(\.rect.height).sorted()[lines.count / 2] }

    mutating func append(_ line: TextLine) {
        lines.append(line)
        rect = rect.union(line.rect)
    }
}

struct AnswerRow {
    var rect: CGRect   // pixels of the analysed image, origin top-left
    var text: String
}

struct LayoutResult {
    var lines: [TextLine] = []
    var blocks: [TextBlock] = []
    var rows: [AnswerRow] = []
    /// The question above the answers: its hover area and text.
    var question: AnswerRow?
    var strategy = "none"
    var candidates: [String] = []
    var ocrSeconds = 0.0
    var totalSeconds = 0.0
}

// MARK: - Detector

/// Finds the answer options of a multiple-choice question in a screenshot.
///
/// 1. Vision OCR reads every line of text with its position.
/// 2. Lines are grouped into blocks (wrapped lines of one answer stay together).
/// 3. Edge probing looks outward from each block for the borders of the box it sits in.
/// 4. Candidate answer groups are formed from lettered/numbered markers ("A.", "b)"),
///    radio glyphs, sets of matching boxes, and evenly spaced left-aligned lists.
/// 5. Candidates are scored (marker type, regular spacing, a question line above,
///    closeness to where the gesture was drawn) and the best one becomes the rows.
final class LayoutDetector {
    struct Config {
        var fastOCR = false
        var edgeThreshold = 8
        var languages: [String] = []
    }

    private enum Kind: String { case letters, numbers, bullets, boxes, list }
    private struct Candidate { var members: [Int]; var kind: Kind }

    private static let buttonWords: Set<String> = [
        "submit", "next", "back", "previous", "continue", "check", "check answer", "skip", "clear",
        "clear selection", "clear form", "finish", "done", "save", "cancel", "reset", "next question",
    ]

    let config: Config

    init(config: Config) { self.config = config }

    /// `focus` is where the gesture was drawn, in the image's pixels; answer groups near it win ties.
    func detect(_ image: CGImage, focus: CGPoint?) -> LayoutResult {
        let start = Date()
        let lines = recognizeText(image)
        let ocrSeconds = Date().timeIntervalSince(start)
        var result = analyze(lines: lines, size: CGSize(width: image.width, height: image.height),
                             focus: focus, pixels: PixelBuffer(image), started: start)
        result.ocrSeconds = ocrSeconds
        return result
    }

    /// The same analysis on text that came from somewhere other than OCR (the Accessibility API).
    /// Without `pixels` there is no border probing; grouping works from the text positions alone.
    /// Rects can be in any unit (pixels or points): every threshold scales with the text height.
    func analyze(lines rawLines: [TextLine], size: CGSize, focus: CGPoint?, pixels: PixelBuffer?,
                 started start: Date = Date()) -> LayoutResult {
        var result = LayoutResult()
        result.lines = mergeFragments(rawLines)

        var blocks = makeBlocks(result.lines)
        if let pixels { findBorders(&blocks, pixels: pixels) } else { boxesFromContainers(&blocks) }
        blocks = resolveSharedBoxes(blocks)
        result.blocks = blocks

        let candidates = (markerCandidates(blocks) + boxCandidates(blocks) + listCandidates(blocks))
            .map { prune($0, blocks) }
            .filter { $0.members.count >= 2 }
        let scored = candidates.map { ($0, score($0, blocks, lines: result.lines, focus: focus, size: size)) }
            .sorted { $0.1 > $1.1 }
        result.candidates = scored.prefix(6).map { c, s in
            String(format: "%@ x%d score %.1f: %@", c.kind.rawValue, c.members.count, s,
                   c.members.map { "\"\(blocks[$0].text.prefix(24))\"" }.joined(separator: ", "))
        }
        if let best = scored.first?.0 {
            result.rows = buildRows(best, blocks, size: size, pixels: pixels)
            result.question = findQuestion(best, blocks, rows: result.rows, size: size)
            result.strategy = best.kind.rawValue
        }
        result.totalSeconds = Date().timeIntervalSince(start)
        return result
    }

    // MARK: OCR

    private func recognizeText(_ image: CGImage) -> [TextLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = config.fastOCR ? .fast : .accurate
        request.usesLanguageCorrection = false   // keep "A." and "b)" as written
        // Vision skips text smaller than 1/32 of the image height by default: far too coarse for a screen.
        request.minimumTextHeight = Float(min(1.0 / 32.0, 8.0 / Double(image.height)))
        if !config.languages.isEmpty { request.recognitionLanguages = config.languages }

        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do { try handler.perform([request]) } catch {
            log("text recognition failed: \(error.localizedDescription)")
            return []
        }
        let w = CGFloat(image.width), h = CGFloat(image.height)
        return (request.results ?? []).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let text = candidate.string.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { return nil }
            let b = observation.boundingBox   // normalised, origin bottom-left
            let rect = CGRect(x: b.minX * w, y: (1 - b.maxY) * h, width: b.width * w, height: b.height * h)
            var contentMinX: CGFloat?
            let parsed = Marker.parseWithLength(candidate.string.drop { $0 == " " }.description)
            if let parsed {
                let leading = candidate.string.prefix { $0 == " " }.count
                let start = candidate.string.index(candidate.string.startIndex, offsetBy: leading + parsed.length)
                if start < candidate.string.endIndex,
                   let box = try? candidate.boundingBox(for: start..<candidate.string.endIndex) {
                    contentMinX = box.boundingBox.minX * w
                }
            }
            return TextLine(text: text, rect: rect, marker: parsed?.marker, contentMinX: contentMinX)
        }
    }

    /// Joins pieces of one visual line that OCR returned separately (e.g. a letter badge and its text).
    private func mergeFragments(_ lines: [TextLine]) -> [TextLine] {
        var items = lines.sorted { $0.rect.minX < $1.rect.minX }
        var changed = true
        while changed {
            changed = false
            search: for i in items.indices {
                for j in items.indices where j != i {
                    let a = items[i].rect, b = items[j].rect
                    let lo = min(a.height, b.height), hi = max(a.height, b.height)
                    guard b.minX >= a.minX, hi / lo <= 1.5 else { continue }
                    let overlap = min(a.maxY, b.maxY) - max(a.minY, b.minY)
                    let gap = b.minX - a.maxX
                    guard overlap >= 0.6 * lo, gap >= -0.5 * lo, gap <= 1.2 * hi else { continue }
                    let text = items[i].text + " " + items[j].text
                    let solo = Marker.parseSolo(items[i].text)
                    let marker = items[i].marker ?? solo ?? Marker.parse(text)
                    let contentMinX = solo != nil ? items[j].contentMinX : items[i].contentMinX
                    items[i] = TextLine(text: text, rect: a.union(b), marker: marker, contentMinX: contentMinX)
                    items.remove(at: j)
                    changed = true
                    break search
                }
            }
        }
        return items
    }

    // MARK: Blocks

    private func makeBlocks(_ lines: [TextLine]) -> [TextBlock] {
        var blocks: [TextBlock] = []
        for line in lines.sorted(by: { $0.rect.minY < $1.rect.minY }) {
            var best: (index: Int, gap: CGFloat)?
            if line.marker == nil {  // a marker always starts a new answer
                for (i, block) in blocks.enumerated() where block.lines.count < 6 {
                    let last = block.lines[block.lines.count - 1].rect
                    let lo = min(line.rect.height, last.height), hi = max(line.rect.height, last.height)
                    guard hi / lo <= 1.35 else { continue }
                    let gap = line.rect.minY - last.maxY
                    guard gap >= -0.3 * hi, gap <= 0.7 * hi else { continue }
                    let leftAligned = abs(line.rect.minX - last.minX) <= hi
                        || abs(line.rect.minX - block.lines[block.lines.count - 1].contentMinX) <= hi
                    let centred = abs(line.rect.midX - last.midX) <= hi
                    let hanging = block.marker != nil && line.rect.minX > block.rect.minX
                        && line.rect.minX <= block.rect.minX + 4 * hi
                    guard leftAligned || centred || hanging else { continue }
                    if best == nil || gap < best!.gap { best = (i, gap) }
                }
            }
            if let best { blocks[best.index].append(line) } else { blocks.append(TextBlock(line)) }
        }
        return blocks
    }

    // MARK: Edge probing

    /// Looks outward from each block for straight edges: a horizontal edge above and below
    /// (each spanning past the text on both sides), then vertical edges left and right.
    /// The search never passes another block's text, so it can't jump into a neighbour.
    private func findBorders(_ blocks: inout [TextBlock], pixels: PixelBuffer) {
        let thr = config.edgeThreshold
        let width = CGFloat(pixels.width), height = CGFloat(pixels.height)
        for i in blocks.indices {
            let r = blocks[i].rect, h = blocks[i].lineHeight
            var topLimit = max(0, r.minY - 8 * h), bottomLimit = min(height, r.maxY + 8 * h)
            var leftLimit: CGFloat = 0, rightLimit = width
            for (j, other) in blocks.enumerated() where j != i {
                let o = other.rect
                let sharesColumn = min(o.maxX, r.maxX) > max(o.minX, r.minX)
                let sharesRow = min(o.maxY, r.maxY) > max(o.minY, r.minY)
                if sharesColumn, o.maxY <= r.minY { topLimit = max(topLimit, o.maxY) }
                if sharesColumn, o.minY >= r.maxY { bottomLimit = min(bottomLimit, o.minY) }
                if sharesRow, o.maxX <= r.minX { leftLimit = max(leftLimit, o.maxX) }
                if sharesRow, o.minX >= r.maxX { rightLimit = min(rightLimit, o.minX) }
            }

            let clearance = max(1, 0.15 * h)
            let x0 = Int(r.minX - 0.3 * h), x1 = Int(r.maxX + 0.3 * h)
            func horizontal(_ y: Int) -> Bool { pixels.horizontalEdgeCoverage(y: y, x0: x0, x1: x1, threshold: thr) >= 0.92 }

            guard let top = stride(from: Int(r.minY - clearance), to: Int(topLimit), by: -1).first(where: horizontal),
                  let bottom = stride(from: Int(r.maxY + clearance), to: Int(bottomLimit), by: 1).first(where: horizontal)
            else { continue }
            blocks[i].separators = (CGFloat(top), CGFloat(bottom))

            // Probe the sides over the middle half only, clear of rounded corners.
            let y0 = top + (bottom - top) / 4, y1 = bottom - (bottom - top) / 4
            func vertical(_ x: Int) -> Bool { pixels.verticalEdgeCoverage(x: x, y0: y0, y1: y1, threshold: thr) >= 0.9 }
            var left = stride(from: Int(r.minX - clearance), to: Int(leftLimit), by: -1).first(where: vertical)
            var right = stride(from: Int(r.maxX + clearance), to: Int(rightLimit), by: 1).first(where: vertical)
            // A box running off the edge of the window: let the edge stand in for the missing side.
            if left != nil, right == nil, rightLimit >= width { right = pixels.width }
            if right != nil, left == nil, leftLimit <= 0 { left = 0 }
            if let left, let right {
                blocks[i].box = CGRect(x: left, y: top, width: right - left, height: bottom - top)
            }
        }
    }

    /// Without pixels: a block whose text sits in its own element, padded on all sides, is boxed by it.
    private func boxesFromContainers(_ blocks: inout [TextBlock]) {
        for i in blocks.indices {
            let containers = blocks[i].lines.compactMap(\.container)
            guard containers.count == blocks[i].lines.count, let c = containers.first,
                  containers.allSatisfy({ $0 == c }) else { continue }
            let r = blocks[i].rect, pad = 0.25 * blocks[i].lineHeight
            if c.minY <= r.minY - pad, c.maxY >= r.maxY + pad, c.minX <= r.minX - pad, c.maxX >= r.maxX + pad {
                blocks[i].box = c
            }
        }
    }

    /// Blocks that found the same box are one answer split by OCR: merge them. A box that holds
    /// other text it doesn't share is a container (a question card), not an answer: forget it.
    private func resolveSharedBoxes(_ input: [TextBlock]) -> [TextBlock] {
        var blocks = input
        var i = 0
        while i < blocks.count {
            if let box = blocks[i].box {
                var j = i + 1
                while j < blocks.count {
                    if let other = blocks[j].box, iou(box, other) > 0.9 {
                        for line in blocks[j].lines { blocks[i].append(line) }
                        blocks[i].lines.sort { $0.rect.minY < $1.rect.minY }
                        blocks.remove(at: j)
                    } else { j += 1 }
                }
            }
            i += 1
        }
        for i in blocks.indices {
            guard let box = blocks[i].box else { continue }
            let holdsOthers = blocks.indices.contains { j in
                j != i && box.contains(CGPoint(x: blocks[j].rect.midX, y: blocks[j].rect.midY))
            }
            if holdsOthers {
                blocks[i].box = nil
                blocks[i].separators = nil
            }
        }
        return blocks
    }

    // MARK: Candidate groups

    private func markerCandidates(_ blocks: [TextBlock]) -> [Candidate] {
        var result: [Candidate] = []
        for family in 0..<3 {
            let marked = blocks.indices.filter { blocks[$0].marker?.index(inFamily: family) != nil }
            for start in marked where blocks[start].marker?.index(inFamily: family) == 0 {
                var chain = [start]
                var step: CGFloat = 0   // vertical distance between the last two answers
                while let next = marked.filter({ j in
                    let prev = blocks[chain.last!], cand = blocks[j]
                    let dy = cand.rect.minY - prev.rect.minY
                    return !chain.contains(j)
                        && cand.marker?.index(inFamily: family) == chain.count
                        && dy >= -0.5 * prev.lineHeight
                        // Not a jump much bigger than the spacing so far...
                        && dy <= max(6 * prev.lineHeight, 2.5 * step)
                        // ...and never past another question.
                        && !blocks.contains { $0.looksLikeQuestion && $0.rect.midY > prev.rect.maxY && $0.rect.midY < cand.rect.minY }
                }).min(by: { readingDistance(blocks[chain.last!], blocks[$0]) < readingDistance(blocks[chain.last!], blocks[$1]) }) {
                    step = max(step, blocks[next].rect.minY - blocks[chain.last!].rect.minY)
                    chain.append(next)
                }
                if chain.count >= 2 { result.append(Candidate(members: chain, kind: family == 2 ? .numbers : .letters)) }
            }
        }
        let bullets = blocks.indices.filter { blocks[$0].marker == .bullet }
        for cluster in clusters(bullets, by: { blocks[$0].contentMinX }, tolerance: { blocks[$0].lineHeight }) {
            result.append(Candidate(members: cluster.sorted { blocks[$0].rect.minY < blocks[$1].rect.minY }, kind: .bullets))
        }
        return result
    }

    /// Answers drawn as matching boxes: same width, lined up in a column or a row (or a grid).
    private func boxCandidates(_ blocks: [TextBlock]) -> [Candidate] {
        let boxed = blocks.indices.filter { blocks[$0].box != nil }
        var parent = Dictionary(uniqueKeysWithValues: boxed.map { ($0, $0) })
        func root(_ i: Int) -> Int { var i = i; while parent[i]! != i { i = parent[i]! }; return i }
        for a in boxed {
            for b in boxed where b > a {
                let p = blocks[a].box!, q = blocks[b].box!
                let tol = 0.6 * max(blocks[a].lineHeight, blocks[b].lineHeight)
                let sameWidth = abs(p.width - q.width) <= 0.1 * max(p.width, q.width)
                let comparableHeight = max(p.height, q.height) / min(p.height, q.height) <= 3
                let aligned = abs(p.minX - q.minX) <= tol || abs(p.minY - q.minY) <= tol
                let separate = p.intersection(q).isNull || area(p.intersection(q)) < 0.2 * min(area(p), area(q))
                if sameWidth, comparableHeight, aligned, separate { parent[root(b)] = root(a) }
            }
        }
        let groups = Dictionary(grouping: boxed, by: root).values
        return groups.filter { $0.count >= 2 }.map { Candidate(members: $0.sorted { readingOrder(blocks[$0], blocks[$1]) }, kind: .boxes) }
    }

    /// Plain lists: short blocks sharing a left edge (or a centre line), evenly spaced, with nothing between them.
    private func listCandidates(_ blocks: [TextBlock]) -> [Candidate] {
        let eligible = blocks.indices.filter { blocks[$0].lines.count <= 4 }
        var result: [Candidate] = []
        let alignments: [(Int) -> CGFloat] = [{ blocks[$0].contentMinX }, { blocks[$0].rect.midX }]
        for key in alignments {
            for cluster in clusters(eligible, by: key, tolerance: { 0.8 * blocks[$0].lineHeight }) {
                let column = cluster.sorted { blocks[$0].rect.minY < blocks[$1].rect.minY }
                var run: [Int] = []
                func flush() { if run.count >= 2 { result.append(Candidate(members: run, kind: .list)) }; run = [] }
                for index in column {
                    if let last = run.last {
                        let a = blocks[last], b = blocks[index]
                        let h = max(a.lineHeight, b.lineHeight)
                        let gap = b.rect.minY - a.rect.maxY
                        let similar = max(a.lineHeight, b.lineHeight) / min(a.lineHeight, b.lineHeight) <= 1.3
                        let span = a.rect.union(b.rect)
                        let blocked = blocks.indices.contains { k in
                            k != last && k != index
                                && blocks[k].rect.midY > a.rect.maxY && blocks[k].rect.midY < b.rect.minY
                                && blocks[k].rect.maxX > span.minX && blocks[k].rect.minX < span.maxX
                        }
                        if !(similar && gap >= 0.3 * h && gap <= 5 * h && !blocked) { flush() }
                    }
                    run.append(index)
                }
                flush()
            }
        }
        return result
    }

    /// Drops what clearly isn't an answer: buttons, and a question heading the group.
    private func prune(_ candidate: Candidate, _ blocks: [TextBlock]) -> Candidate {
        var members = candidate.members.filter { i in
            !Self.buttonWords.contains(blocks[i].text.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces)))
        }
        // Answers follow the question: drop the question and anything above it.
        if let q = members.lastIndex(where: { blocks[$0].looksLikeQuestion }), q < members.count - 2 {
            members.removeFirst(q + 1)
        }
        // A long paragraph leading a list of short lines is the question too.
        if members.count > 2, let first = members.first {
            let othersMaxLines = members.dropFirst().map { blocks[$0].lines.count }.max() ?? 1
            if blocks[first].lines.count > othersMaxLines + 1 { members.removeFirst() }
        }
        // Boxed answers are the same width; a differently sized box is something else (a tab, a header).
        let widths = members.compactMap { blocks[$0].box?.width }
        if widths.count >= 2 {
            let typical = median(widths)
            members.removeAll { i in blocks[i].box.map { abs($0.width - typical) > 0.3 * typical } ?? false }
        }
        return Candidate(members: members, kind: candidate.kind)
    }

    private func score(_ c: Candidate, _ blocks: [TextBlock], lines: [TextLine], focus: CGPoint?, size: CGSize) -> Double {
        let rects = c.members.map { blocks[$0].rect }
        let h = Double(median(c.members.map { blocks[$0].lineHeight }))
        let n = Double(rects.count)
        var s = 6 * min(n, 8) - 3 * max(0, n - 8)
        switch c.kind {
        case .letters: s += 8
        case .bullets: s += 6
        case .boxes: s += 5
        case .numbers: s += 3
        case .list: s += 0
        }

        // Answers are evenly spaced.
        let rowTops = distinctRows(rects.map(\.minY), tolerance: CGFloat(0.5 * h))
        if rowTops.count >= 3 {
            let gaps = zip(rowTops.dropFirst(), rowTops).map { Double($0 - $1) }
            let mean = gaps.reduce(0, +) / Double(gaps.count)
            let sd = (gaps.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(gaps.count)).squareRoot()
            s -= 8 * min(1.5, sd / max(1, mean))
        }
        // A single horizontal strip of 3+ items looks more like tabs or a toolbar.
        if rowTops.count == 1, n >= 3 { s -= 8 }

        // A question just above.
        let group = rects.dropFirst().reduce(rects[0]) { $0.union($1) }
        let question = lines.filter { line in
            line.looksLikeQuestion
                && line.rect.maxY <= group.minY + 2
                && Double(group.minY - line.rect.maxY) <= 12 * h
                && line.rect.maxX > group.minX - CGFloat(6 * h) && line.rect.minX < group.maxX + CGFloat(6 * h)
        }.max { $0.rect.maxY < $1.rect.maxY }
        if question != nil { s += 6 }

        // Near where the circle was drawn: over the answers or over their question.
        if let focus {
            let area = question.map { group.union($0.rect) } ?? group
            let dx = max(area.minX - focus.x, 0, focus.x - area.maxX)
            let dy = max(area.minY - focus.y, 0, focus.y - area.maxY)
            let diagonal = hypot(size.width, size.height)
            s -= 40 * min(1, Double(hypot(dx, dy) / (0.2 * diagonal)))
        }
        return s
    }

    // MARK: Rows

    private func buildRows(_ c: Candidate, _ blocks: [TextBlock], size: CGSize, pixels: PixelBuffer?) -> [AnswerRow] {
        let members = c.members.sorted { readingOrder(blocks[$0], blocks[$1]) }
        let h = median(members.map { blocks[$0].lineHeight })
        let bounds = CGRect(origin: .zero, size: size)
        func row(_ rect: CGRect, _ i: Int) -> AnswerRow { AnswerRow(rect: rect.intersection(bounds), text: blocks[i].text) }

        // Mostly boxed: each answer is its box.
        let boxedCount = members.filter { blocks[$0].box != nil }.count
        if boxedCount * 2 >= members.count {
            return members.map { i in row(blocks[i].box ?? blocks[i].rect.insetBy(dx: -h, dy: -0.6 * h), i) }
        }

        let rects = members.map { blocks[$0].rect }
        let stacked = distinctRows(rects.map(\.minY), tolerance: 0.5 * h).count == members.count
        guard stacked else {  // a grid without borders: pad each answer
            return members.map { row(blocks[$0].rect.insetBy(dx: -h, dy: -0.6 * h), $0) }
        }

        // A vertical list: bands meeting halfway between answers, or at separators if found.
        let gaps = zip(rects.dropFirst(), rects).map { $0.minY - $1.maxY }
        let edgePad = min(gaps.isEmpty ? h : median(gaps) / 2, 1.5 * h)
        // Side to side, the bands fill the card the list sits in; without one, they cover the text
        // plus room on the left for radio buttons, checkboxes and markers.
        var left = rects.map(\.minX).min()! - 2.5 * h
        var right = rects.map(\.maxX).max()! + 2 * h
        if let pixels {
            let y0 = Int(rects.first!.minY - edgePad), y1 = Int(rects.last!.maxY + edgePad)
            let textLeft = rects.map(\.minX).min()!, textRight = rects.map(\.maxX).max()!
            var leftLimit: CGFloat = 0, rightLimit = size.width
            for (j, other) in blocks.enumerated() where !members.contains(j) {
                guard other.rect.maxY > CGFloat(y0), other.rect.minY < CGFloat(y1) else { continue }
                if other.rect.maxX <= textLeft { leftLimit = max(leftLimit, other.rect.maxX) }
                if other.rect.minX >= textRight { rightLimit = min(rightLimit, other.rect.minX) }
            }
            func side(_ x: Int) -> Bool {
                pixels.verticalEdgeCoverage(x: x, y0: y0, y1: y1, threshold: config.edgeThreshold) >= 0.9
            }
            if let x = stride(from: Int(textLeft - 0.2 * h), to: Int(leftLimit), by: -1).first(where: side) { left = CGFloat(x) }
            if let x = stride(from: Int(textRight + 0.2 * h), to: Int(rightLimit), by: 1).first(where: side) { right = CGFloat(x) }
        }
        return members.enumerated().map { k, i in
            var top = k == 0 ? rects[k].minY - edgePad : (rects[k - 1].maxY + rects[k].minY) / 2
            var bottom = k == members.count - 1 ? rects[k].maxY + edgePad : (rects[k].maxY + rects[k + 1].minY) / 2
            if let sep = blocks[i].separators { top = sep.top; bottom = sep.bottom }
            return row(CGRect(x: left, y: top, width: right - left, height: bottom - top), i)
        }
    }

    /// The question the answers belong to: the nearest text above them ending in "?" or ":", or
    /// failing that the text right above the first answer.
    private func findQuestion(_ c: Candidate, _ blocks: [TextBlock], rows: [AnswerRow], size: CGSize) -> AnswerRow? {
        guard !rows.isEmpty else { return nil }
        let h = median(c.members.map { blocks[$0].lineHeight })
        let answersTop = c.members.map { blocks[$0].rect.minY }.min()!
        let area = rows.reduce(CGRect.null) { $0.union($1.rect) }
        let above = blocks.indices.filter { i in
            let r = blocks[i].rect
            return !c.members.contains(i)
                && r.maxY <= answersTop + 0.2 * h
                && r.maxX > area.minX - 6 * h && r.minX < area.maxX + 6 * h
                && !Self.buttonWords.contains(blocks[i].text.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces)))
        }
        func gap(_ i: Int) -> CGFloat { answersTop - blocks[i].rect.maxY }
        let nearestFirst = above.sorted { gap($0) < gap($1) }
        // A question far above (a quiz-show layout) still counts when nothing sits in between.
        let nearest = nearestFirst.first.flatMap { blocks[$0].looksLikeQuestion && gap($0) <= 0.5 * size.height ? $0 : nil }
        guard let q = nearest
                ?? nearestFirst.first(where: { blocks[$0].looksLikeQuestion && gap($0) <= 12 * h })
                ?? nearestFirst.first(where: { gap($0) <= 3 * h }) else { return nil }
        let rect = QuizElement.questionArea(text: blocks[q].rect, answers: area, pad: 0.6 * h)
        return AnswerRow(rect: rect.intersection(CGRect(origin: .zero, size: size)), text: blocks[q].text)
    }

    // MARK: Helpers

    private func clusters(_ items: [Int], by key: (Int) -> CGFloat, tolerance: (Int) -> CGFloat) -> [[Int]] {
        var result: [[Int]] = []
        for i in items.sorted(by: { key($0) < key($1) }) {
            if let last = result.last?.first, abs(key(i) - key(last)) <= tolerance(i) {
                result[result.count - 1].append(i)
            } else {
                result.append([i])
            }
        }
        return result.filter { $0.count >= 2 }
    }

    private func distinctRows(_ tops: [CGFloat], tolerance: CGFloat) -> [CGFloat] {
        var rows: [CGFloat] = []
        for y in tops.sorted() where rows.last.map({ y - $0 > tolerance }) ?? true { rows.append(y) }
        return rows
    }

    private func readingOrder(_ a: TextBlock, _ b: TextBlock) -> Bool {
        let tolerance = 0.5 * max(a.lineHeight, b.lineHeight)
        if abs(a.rect.minY - b.rect.minY) > tolerance { return a.rect.minY < b.rect.minY }
        return a.rect.minX < b.rect.minX
    }

    private func readingDistance(_ from: TextBlock, _ to: TextBlock) -> CGFloat {
        let dy = to.rect.minY - from.rect.minY
        let sameRow = abs(dy) <= 0.5 * from.lineHeight
        return (sameRow ? 0 : 4 * abs(dy)) + abs(to.rect.minX - from.rect.minX)
    }

    private func median(_ values: [CGFloat]) -> CGFloat {
        guard !values.isEmpty else { return 0 }
        return values.sorted()[values.count / 2]
    }

    private func area(_ r: CGRect) -> CGFloat { r.isNull ? 0 : r.width * r.height }

    private func iou(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let inter = area(a.intersection(b))
        return inter / max(1, area(a) + area(b) - inter)
    }
}
