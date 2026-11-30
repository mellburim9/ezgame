import AppKit
import CMultitouch
import IOKit

/// Drives the trackpad's Taptic Engine directly through the private MTActuator API,
/// falling back to the public NSHapticFeedbackManager if the actuator can't be opened.
final class Haptics {
    enum Pattern {
        case click      // screenshot taken
        case tick       // cursor entered a new answer row
        case nothing    // screenshot taken but no answer rows found
    }

    struct Config {
        var clickID: Int32 = 6   // strongest built-in waveform
        var tickID: Int32 = 3    // light, short tap
    }

    let config: Config
    private var actuator: UnsafeMutableRawPointer?
    private let queue = DispatchQueue(label: "automaton.haptics", qos: .userInteractive)
    private(set) var usingActuator = false

    init(config: Config, deviceIDs: [UInt64]) {
        self.config = config
        _ = MTShimLoad()
        for id in deviceIDs + Haptics.ioKitActuatorIDs() {
            guard let candidate = MTShimActuatorCreate(id) else { continue }
            if MTShimActuatorOpen(candidate) == 0 {
                actuator = candidate
                usingActuator = true
                break
            }
            MTShimRelease(candidate)
        }
    }

    deinit { close() }

    func close() {
        guard let actuator else { return }
        _ = MTShimActuatorClose(actuator)
        MTShimRelease(actuator)
        self.actuator = nil
    }

    /// Safe to call from any thread; actuations are serialised on one queue.
    func play(_ pattern: Pattern) {
        queue.async { [self] in
            switch pattern {
            case .click: actuate(config.clickID, fallback: .levelChange)
            case .tick: actuate(config.tickID, fallback: .alignment)
            case .nothing:
                actuate(config.tickID, fallback: .generic)
                queue.asyncAfter(deadline: .now() + 0.12) { [self] in actuate(config.tickID, fallback: .generic) }
            }
        }
    }

    /// Plays a raw actuation waveform by ID (for experimenting with --click-id / --tick-id).
    @discardableResult
    func actuate(_ id: Int32, fallback: NSHapticFeedbackManager.FeedbackPattern) -> Int32 {
        guard let actuator else {
            let perform = { NSHapticFeedbackManager.defaultPerformer.perform(fallback, performanceTime: .now) }
            if Thread.isMainThread { perform() } else { DispatchQueue.main.async(execute: perform) }
            return 0
        }
        // Arguments after the ID are undocumented; these are the values known to work.
        return MTShimActuate(actuator, id, 0, 0.0, 2.0)
    }

    /// "Multitouch ID" of every multitouch device that reports a Taptic Engine.
    private static func ioKitActuatorIDs() -> [UInt64] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleMultitouchDevice"), &iterator) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }
        var ids: [UInt64] = []
        while case let service = IOIteratorNext(iterator), service != IO_OBJECT_NULL {
            defer { IOObjectRelease(service) }
            func property(_ key: String) -> Any? {
                IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            }
            guard (property("ActuationSupported") as? Bool) == true,
                  let id = property("Multitouch ID") as? NSNumber else { continue }
            ids.append(id.uint64Value)
        }
        return ids
    }
}
