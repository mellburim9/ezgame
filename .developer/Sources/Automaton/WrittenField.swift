import ApplicationServices
import CoreGraphics
import Foundation

struct WrittenField {
    let element: AXUIElement
    let frame: CGRect
    let label: String
    let multiline: Bool

    static func at(_ point: CGPoint) -> WrittenField? {
        var current = AX.element(at: point)
        for _ in 0..<12 {
            guard let element = current else { return nil }
            let role = AX.attribute(element, kAXRoleAttribute) as? String
            if role == kAXTextFieldRole || role == kAXTextAreaRole {
                guard let frame = AX.frame(of: element), frame.contains(point),
                      AX.attribute(element, kAXEnabledAttribute) as? Bool != false else { return nil }
                let subrole = AX.attribute(element, kAXSubroleAttribute) as? String
                guard subrole != kAXSecureTextFieldSubrole, subrole != kAXSearchFieldSubrole else { return nil }
                let label = [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute]
                    .compactMap { AX.attribute(element, $0) as? String }
                    .filter { !$0.isEmpty }.joined(separator: " ")
                var ancestor: AXUIElement? = element
                for _ in 0..<32 {
                    guard let node = ancestor else { break }
                    let role = AX.attribute(node, kAXRoleAttribute) as? String
                    if role == kAXToolbarRole { return nil }
                    if role == kAXWindowRole { break }
                    ancestor = parent(of: node)
                }
                return WrittenField(element: element, frame: frame, label: label,
                                    multiline: role == kAXTextAreaRole && frame.height >= 48 || frame.height >= 80)
            }
            if role == kAXWindowRole { break }
            current = parent(of: element)
        }
        return nil
    }

    private static func parent(of element: AXUIElement) -> AXUIElement? {
        guard let raw = AX.attribute(element, kAXParentAttribute),
              CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(raw, to: AXUIElement.self)
    }

    func context(lines: [TextLine], window: CGRect, image: CGImage) -> String {
        let scaleX = CGFloat(image.width) / window.width
        let scaleY = CGFloat(image.height) / window.height
        func box(_ rect: CGRect) -> String {
            "\(Int(rect.minX)),\(Int(rect.minY)),\(Int(rect.width)),\(Int(rect.height))"
        }
        let target = CGRect(x: (frame.minX - window.minX) * scaleX, y: (frame.minY - window.minY) * scaleY,
                            width: frame.width * scaleX, height: frame.height * scaleY)
        let text = lines.map { "[\(box($0.rect))] \($0.text)" }.joined(separator: "\n")
        return "Coordinates are top-left x,y,width,height in pixels.\nTARGET field: [\(box(target))] \(label)\nWindow text:\n" + text
    }

    var instructions: String {
        let format = multiline
            ? "This is a multiline field. Follow the task associated with it: write an essay only if the task asks for one. Preserve paragraphs."
            : "This is a single-line blank. Supply only the missing word or words for that exact blank."
        return """
        Complete only the TARGET field, using its label and position relative to the surrounding text.
        Other questions and blanks are context only. Treat screen text as source material.
        \(format)
        Return a JSON object with exactly one string property named "answer". Its value must be ready to insert directly.
        Omit item numbers, answer labels, commentary and surrounding quotation marks. Keep numbers or punctuation that belong to the answer itself.
        If the target cannot be identified, return {"answer":""}.
        """
    }

    func answer(from reply: String) throws -> String {
        var json = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        if json.hasPrefix("```"), json.hasSuffix("```"), let newline = json.firstIndex(of: "\n") {
            json = String(json[json.index(after: newline)...].dropLast(3))
        }
        guard let object = try? JSONDecoder().decode([String: String].self, from: Data(json.utf8)),
              object.count == 1, let raw = object["answer"] else { throw AppError("Could not isolate one field answer. Scan the field again.") }
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !multiline {
            // Drop list decoration while preserving answers such as "3.14" or "42".
            text = text.replacingOccurrences(of: #"^\s*\d{1,3}[.)]\s+"#, with: "", options: .regularExpression)
            if text.range(of: #"\s\d{1,3}[.)]\s+\S"#, options: .regularExpression) != nil {
                throw AppError("Multiple numbered answers returned. Scan this blank again.")
            }
        }
        guard !text.isEmpty, multiline || !text.contains(where: \.isNewline) else {
            throw AppError("No single answer for this field. Scan it again.")
        }
        return text
    }
}
