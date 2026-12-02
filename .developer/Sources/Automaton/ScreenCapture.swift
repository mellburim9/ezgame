import CoreGraphics
import Foundation
import ScreenCaptureKit

/// A screenshot of one display, plus the conversion between its pixels and cursor coordinates.
///
/// Cursor positions (CGEvent.location) are in global *points*, origin at the top-left of the main
/// display, y pointing down. The screenshot is in *pixels* of the captured display, origin at its
/// own top-left. On a Retina display one point is 2x2 pixels, so pixel = (point - origin) * scale.
struct ScreenCapture {
    let image: CGImage
    let displayID: CGDirectDisplayID
    /// The display's frame in global points.
    let displayBounds: CGRect

    var scaleX: CGFloat { CGFloat(image.width) / displayBounds.width }
    var scaleY: CGFloat { CGFloat(image.height) / displayBounds.height }

    func pixelPoint(fromGlobal p: CGPoint) -> CGPoint {
        CGPoint(x: (p.x - displayBounds.minX) * scaleX, y: (p.y - displayBounds.minY) * scaleY)
    }

    func globalPoint(fromPixel p: CGPoint) -> CGPoint {
        CGPoint(x: displayBounds.minX + p.x / scaleX, y: displayBounds.minY + p.y / scaleY)
    }

    func pixelRect(fromGlobal r: CGRect) -> CGRect {
        let origin = pixelPoint(fromGlobal: r.origin)
        return CGRect(x: origin.x, y: origin.y, width: r.width * scaleX, height: r.height * scaleY)
    }

    func globalRect(fromPixel r: CGRect) -> CGRect {
        let origin = globalPoint(fromPixel: r.origin)
        return CGRect(x: origin.x, y: origin.y, width: r.width / scaleX, height: r.height / scaleY)
    }
}

enum ScreenGrabber {
    static func hasPermission() -> Bool { CGPreflightScreenCaptureAccess() }

    /// Shows the system prompt (once) that adds the launching app to Screen Recording.
    @discardableResult
    static func requestPermission() -> Bool { CGRequestScreenCaptureAccess() }

    /// Captures the display under `point` (global points) at full pixel resolution, without the cursor.
    static func capture(displayContaining point: CGPoint, allowed: @escaping () -> Bool = { true }, completion: @escaping (Result<ScreenCapture, Error>) -> Void) {
        guard allowed() else { return }
        var displayID: CGDirectDisplayID = 0
        var count: UInt32 = 0
        if CGGetDisplaysWithPoint(point, 1, &displayID, &count) != .success || count == 0 {
            displayID = CGMainDisplayID()
        }

        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { content, error in
            guard let content else {
                return completion(.failure(error ?? AppError("screen content unavailable (Screen Recording permission?)")))
            }
            guard let display = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first else {
                return completion(.failure(AppError("no display to capture")))
            }
            let filter = SCContentFilter(display: display, excludingWindows: [])
            let config = SCStreamConfiguration()
            let scale = CGFloat(filter.pointPixelScale)
            config.width = Int((filter.contentRect.width * scale).rounded())
            config.height = Int((filter.contentRect.height * scale).rounded())
            config.showsCursor = false
            config.captureResolution = .best

            guard allowed() else { return }
            SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) { image, error in
                guard let image else {
                    return completion(.failure(error ?? AppError("screenshot failed")))
                }
                completion(.success(ScreenCapture(image: image, displayID: display.displayID,
                                                  displayBounds: CGDisplayBounds(display.displayID))))
            }
        }
    }

    /// Frame (global points) of the frontmost normal window under `point`, if any.
    static func windowFrame(containing point: CGPoint) -> CGRect? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return nil }
        for info in windows {  // front to back
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds),
                  frame.width > 120, frame.height > 120,
                  frame.contains(point) else { continue }
            return frame
        }
        return nil
    }
}
