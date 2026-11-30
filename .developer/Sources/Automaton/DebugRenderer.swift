import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Draws what the detector saw on top of the analysed image: every OCR line (grey),
/// every border found (blue), the chosen answer rows (orange, numbered) and the focus point.
enum DebugRenderer {
    static func annotate(_ image: CGImage, result: LayoutResult, focus: CGPoint?) -> CGImage? {
        let w = image.width, h = image.height
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let scale = max(1, CGFloat(w) / 1600)

        // Image coordinates are top-left; Core Graphics draws bottom-left.
        func flip(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: CGFloat(h) - r.maxY, width: r.width, height: r.height) }
        func stroke(_ r: CGRect, _ color: CGColor, _ width: CGFloat) {
            ctx.setStrokeColor(color)
            ctx.setLineWidth(width * scale)
            ctx.stroke(flip(r))
        }

        for line in result.lines { stroke(line.rect, CGColor(gray: 0.5, alpha: 0.6), 1) }
        for block in result.blocks {
            if let box = block.box {
                stroke(box, CGColor(red: 0.1, green: 0.4, blue: 1, alpha: 0.8), 1.5)
            } else if let sep = block.separators {
                ctx.setStrokeColor(CGColor(red: 0.1, green: 0.4, blue: 1, alpha: 0.8))
                ctx.setLineWidth(1.5 * scale)
                for y in [sep.top, sep.bottom] {
                    ctx.strokeLineSegments(between: [CGPoint(x: block.rect.minX, y: CGFloat(h) - y),
                                                     CGPoint(x: block.rect.maxX, y: CGFloat(h) - y)])
                }
            }
        }

        let orange = CGColor(red: 1, green: 0.45, blue: 0, alpha: 1)
        for (i, row) in result.rows.enumerated() {
            ctx.setFillColor(CGColor(red: 1, green: 0.45, blue: 0, alpha: 0.12))
            ctx.fill(flip(row.rect))
            stroke(row.rect, orange, 3)
            label("\(i + 1)", at: CGPoint(x: row.rect.minX + 6 * scale, y: CGFloat(h) - row.rect.minY - 22 * scale),
                  size: 18 * scale, color: orange, in: ctx)
        }

        if let focus {
            ctx.setStrokeColor(CGColor(red: 0.9, green: 0, blue: 0.5, alpha: 1))
            ctx.setLineWidth(3 * scale)
            ctx.strokeEllipse(in: CGRect(x: focus.x - 14 * scale, y: CGFloat(h) - focus.y - 14 * scale,
                                         width: 28 * scale, height: 28 * scale))
        }
        return ctx.makeImage()
    }

    private static func label(_ text: String, at point: CGPoint, size: CGFloat, color: CGColor, in ctx: CGContext) {
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        ctx.textPosition = point
        CTLineDraw(line, ctx)
    }

    static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw AppError("cannot write \(url.path)")
        }
        CGImageDestinationAddImage(dest, image, nil)
        if !CGImageDestinationFinalize(dest) { throw AppError("cannot write \(url.path)") }
    }

    static func readImage(at url: URL) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw AppError("cannot read image \(url.path)")
        }
        return image
    }
}
