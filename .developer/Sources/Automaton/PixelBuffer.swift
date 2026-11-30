import CoreGraphics

/// RGBA copy of an image with the two edge probes the box finder needs.
///
/// An "edge" between two neighbouring pixels is any colour channel changing by at least
/// `threshold` (0-255). Screenshots are noise-free, so a low threshold still only fires on
/// real boundaries: borders, card backgrounds, separators and glyphs.
final class PixelBuffer {
    let width: Int
    let height: Int
    private let data: UnsafeMutablePointer<UInt8>

    init?(_ image: CGImage) {
        width = image.width
        height = image.height
        data = .allocate(capacity: width * height * 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: data, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            data.deallocate()
            return nil
        }
        // Bitmap memory is top row first, matching the top-left pixel coordinates used everywhere else.
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    }

    deinit { data.deallocate() }

    @inline(__always)
    private func differs(_ a: Int, _ b: Int, _ threshold: Int) -> Bool {
        abs(Int(data[a]) - Int(data[b])) >= threshold
            || abs(Int(data[a + 1]) - Int(data[b + 1])) >= threshold
            || abs(Int(data[a + 2]) - Int(data[b + 2])) >= threshold
    }

    /// Share of pixels in row `y`, columns `x0..<x1`, that differ from the pixel above.
    func horizontalEdgeCoverage(y: Int, x0: Int, x1: Int, threshold: Int) -> Double {
        let lo = max(0, x0), hi = min(width, x1)
        guard y > 0, y < height, hi > lo else { return 0 }
        let row = y * width * 4, above = (y - 1) * width * 4
        var hits = 0
        for x in lo..<hi where differs(row + x * 4, above + x * 4, threshold) { hits += 1 }
        return Double(hits) / Double(hi - lo)
    }

    /// Share of pixels in column `x`, rows `y0..<y1`, that differ from the pixel to the left.
    func verticalEdgeCoverage(x: Int, y0: Int, y1: Int, threshold: Int) -> Double {
        let lo = max(0, y0), hi = min(height, y1)
        guard x > 0, x < width, hi > lo else { return 0 }
        var hits = 0
        for y in lo..<hi {
            let p = (y * width + x) * 4
            if differs(p, p - 4, threshold) { hits += 1 }
        }
        return Double(hits) / Double(hi - lo)
    }
}
