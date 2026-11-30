import CMultitouch
import Foundation

/// One finger on the surface, in millimetres from the bottom-left corner of the trackpad.
struct Contact {
    var id: Int32
    var x: Double
    var y: Double
}

/// Reads raw finger positions from every trackpad through MultitouchSupport.framework
/// and runs one circle detector per device.
final class MultitouchInput {
    struct Device {
        let ref: MTDeviceRef
        let builtIn: Bool
        let width: Double   // mm
        let height: Double  // mm
        let detector: CircleDetector
    }

    /// The frame callback is a plain C function pointer and cannot capture context,
    /// so it reaches the live instance through this.
    fileprivate static var current: MultitouchInput?

    var onCircle: ((CircleDetector.Result, Device) -> Void)?
    var onFrame: ((Device, [Contact], Double) -> Void)?

    private(set) var devices: [UnsafeMutableRawPointer: Device] = [:]
    private let queue = DispatchQueue(label: "automaton.multitouch", qos: .userInteractive)

    init(circleConfig: CircleDetector.Config) throws {
        if let error = MTShimLoad() {
            throw AppError("MultitouchSupport: \(String(cString: error))")
        }
        for i in 0..<MTShimDeviceCount() {
            guard let ref = MTShimDeviceAt(i) else { continue }
            var w: Float = 0, h: Float = 0
            if !MTShimDeviceSurfaceSizeMM(ref, &w, &h) { w = 130; h = 80 }  // typical size, if unknown
            devices[ref] = Device(ref: ref, builtIn: MTShimDeviceIsBuiltIn(ref),
                                  width: Double(w), height: Double(h),
                                  detector: CircleDetector(config: circleConfig))
        }
        if devices.isEmpty { throw AppError("no multitouch devices found") }
    }

    /// Device IDs the haptic actuator can be opened with, built-in trackpad first.
    var deviceIDs: [UInt64] {
        devices.values.sorted { $0.builtIn && !$1.builtIn }.compactMap { device in
            var id: UInt64 = 0
            return MTShimDeviceID(device.ref, &id) ? id : nil
        }
    }

    func start() throws {
        MultitouchInput.current = self
        var started = 0
        for device in devices.values where MTShimStart(device.ref, multitouchFrameCallback) {
            started += 1
        }
        if started == 0 { throw AppError("could not start any multitouch device") }
    }

    func stop() {
        for device in devices.values { MTShimStop(device.ref, multitouchFrameCallback) }
        MultitouchInput.current = nil
    }

    /// Runs on the framework's thread: copy what we need and hop to our own serial queue.
    fileprivate func handle(device ref: MTDeviceRef, touches: UnsafePointer<MTTouch>?, count: Int, timestamp: Double) {
        guard let device = devices[ref] else { return }
        var contacts: [Contact] = []
        if let touches, count > 0 {
            contacts.reserveCapacity(count)
            for i in 0..<count {
                let t = touches[i]
                // Only fingers actually pressed on the glass, not hovering or lifting.
                guard t.state == Int32(MTTouchStateMakeTouch.rawValue) || t.state == Int32(MTTouchStateTouching.rawValue) else { continue }
                contacts.append(Contact(id: t.pathIndex,
                                        x: Double(t.normalized.position.x) * device.width,
                                        y: Double(t.normalized.position.y) * device.height))
            }
        }
        queue.async { [weak self] in
            guard let self else { return }
            self.onFrame?(device, contacts, timestamp)
            if let circle = device.detector.feed(contacts, at: timestamp) {
                self.onCircle?(circle, device)
            }
        }
    }
}

private let multitouchFrameCallback: MTShimFrameCallback = { device, touches, count, timestamp, _ in
    if let device { MultitouchInput.current?.handle(device: device, touches: touches, count: Int(count), timestamp: timestamp) }
    return 0
}
