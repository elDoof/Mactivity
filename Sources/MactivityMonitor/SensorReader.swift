import Foundation
import IOKit
import MactivityCore

/// Reads temperatures and fan speeds.
///
/// Neither has a public API on macOS. Temperatures come from the HID event
/// system, which on Apple Silicon publishes every on-die sensor by name; fan
/// speeds come from the System Management Controller. Both interfaces are
/// stable in practice — every third-party monitor uses them — but they are
/// undocumented, so every step here is allowed to fail: symbols are resolved
/// with `dlsym` rather than linked, and a reader that cannot open simply
/// reports nothing. The panel then hides the row instead of showing a zero.
///
/// Not thread-safe; `ActivityMonitor` calls it from one serial queue.
final class SensorReader {
    struct Reading {
        var temperatures = TemperatureSummary()
        /// Current speed of each fan in RPM. Empty on a fanless Mac.
        var fanSpeeds: [Double] = []
    }

    private let hid = HIDTemperatureSource()
    private let smc = SMCConnection()
    private lazy var fanCount: Int = {
        guard let smc, let count = smc.value(for: "FNum") else { return 0 }
        return min(max(Int(count), 0), 8)
    }()

    func read() -> Reading {
        var reading = Reading()
        if let hid {
            reading.temperatures = SensorClassifier.summarize(hid.readings())
        }
        if reading.temperatures.cpu == nil, let smc {
            // Intel Macs have no HID temperature sensors; their CPU proximity
            // and die sensors are SMC keys instead.
            reading.temperatures.cpu = ["TC0P", "TC0D", "TC0E", "TC0F"].lazy
                .compactMap { smc.value(for: $0) }
                .first { $0 > 0 && $0 < 130 }
        }
        if let smc, fanCount > 0 {
            reading.fanSpeeds = (0..<fanCount).compactMap { smc.value(for: "F\($0)Ac") }
                .map { max($0, 0) }
        }
        return reading
    }
}

// MARK: - HID temperature sensors

private final class HIDTemperatureSource {
    private typealias ClientCreate = @convention(c) (CFAllocator?) -> Unmanaged<AnyObject>?
    private typealias ClientSetMatching = @convention(c) (AnyObject, CFDictionary) -> Int32
    private typealias ClientCopyServices = @convention(c) (AnyObject) -> Unmanaged<CFArray>?
    private typealias ServiceCopyEvent = @convention(c) (AnyObject, Int64, Int32, Int64) -> Unmanaged<AnyObject>?
    private typealias ServiceCopyProperty = @convention(c) (AnyObject, CFString) -> Unmanaged<AnyObject>?
    private typealias EventGetFloat = @convention(c) (AnyObject, Int32) -> Double

    /// kIOHIDEventTypeTemperature, and the field holding its level.
    private static let temperatureEvent: Int64 = 15
    private static let temperatureField: Int32 = 15 << 16

    private let copyEvent: ServiceCopyEvent
    private let getFloat: EventGetFloat
    /// The client must outlive the services it vended.
    private let client: AnyObject
    private let sensors: [(service: AnyObject, name: String)]

    init?() {
        guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY) else { return nil }
        func resolve<T>(_ name: String, as _: T.Type) -> T? {
            dlsym(handle, name).map { unsafeBitCast($0, to: T.self) }
        }
        guard let create = resolve("IOHIDEventSystemClientCreate", as: ClientCreate.self),
              let setMatching = resolve("IOHIDEventSystemClientSetMatching", as: ClientSetMatching.self),
              let copyServices = resolve("IOHIDEventSystemClientCopyServices", as: ClientCopyServices.self),
              let copyProperty = resolve("IOHIDServiceClientCopyProperty", as: ServiceCopyProperty.self),
              let copyEvent = resolve("IOHIDServiceClientCopyEvent", as: ServiceCopyEvent.self),
              let getFloat = resolve("IOHIDEventGetFloatValue", as: EventGetFloat.self),
              let client = create(kCFAllocatorDefault)?.takeRetainedValue() else { return nil }

        // Apple's vendor usage page, temperature usage.
        _ = setMatching(client, ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary)
        guard let services = copyServices(client)?.takeRetainedValue() as? [AnyObject], !services.isEmpty else {
            return nil
        }

        self.client = client
        self.copyEvent = copyEvent
        self.getFloat = getFloat
        // The service list and names do not change while the Mac is running,
        // so they are looked up once rather than on every read.
        sensors = services.compactMap { service in
            guard let name = copyProperty(service, "Product" as CFString)?.takeRetainedValue() as? String else {
                return nil
            }
            return (service, name)
        }
    }

    func readings() -> [(name: String, celsius: Double)] {
        sensors.compactMap { sensor in
            guard let event = copyEvent(sensor.service, Self.temperatureEvent, 0, 0)?.takeRetainedValue() else {
                return nil
            }
            return (sensor.name, getFloat(event, Self.temperatureField))
        }
    }
}

// MARK: - System Management Controller

/// Mirrors the kernel's `SMCKeyData_t`, which is 80 bytes.
///
/// The explicit padding fields are load-bearing. C aligns each nested struct
/// and pads it to its alignment; flattened into one Swift struct, or written
/// as tuples, those gaps close up and the result byte lands at the wrong
/// offset — every call then fails with no error worth the name. The size
/// alone does not catch this (later alignment absorbs the difference), so
/// `init` checks the offsets themselves.
private struct SMCParameters {
    var key: UInt32 = 0
    var versionMajor: UInt8 = 0
    var versionMinor: UInt8 = 0
    var versionBuild: UInt8 = 0
    var versionReserved: UInt8 = 0
    var versionRelease: UInt16 = 0
    /// C aligns the limits struct that follows to 4 bytes.
    var versionPadding: UInt16 = 0
    var limitVersion: UInt16 = 0
    var limitLength: UInt16 = 0
    var cpuLimit: UInt32 = 0
    var gpuLimit: UInt32 = 0
    var memoryLimit: UInt32 = 0
    var dataSize: UInt32 = 0
    var dataType: UInt32 = 0
    var dataAttributes: UInt8 = 0
    var padding0: UInt8 = 0
    var padding1: UInt8 = 0
    var padding2: UInt8 = 0
    var result: UInt8 = 0
    var status: UInt8 = 0
    var command: UInt8 = 0
    var data32: UInt32 = 0
    var bytes: (UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0)
}

private final class SMCConnection {
    private static let handleEventSelector: UInt32 = 2
    private static let readKeyCommand: UInt8 = 5
    private static let readKeyInfoCommand: UInt8 = 9

    private var connection: io_connect_t = 0
    /// Type and size per key. They never change, so each key costs one extra
    /// round trip for its lifetime rather than one per read.
    private var keyInfo: [UInt32: (size: UInt32, type: String)] = [:]

    init?() {
        guard MemoryLayout<SMCParameters>.stride == 80,
              MemoryLayout<SMCParameters>.offset(of: \.limitVersion) == 12,
              MemoryLayout<SMCParameters>.offset(of: \.dataSize) == 28,
              MemoryLayout<SMCParameters>.offset(of: \.result) == 40,
              MemoryLayout<SMCParameters>.offset(of: \.data32) == 44,
              MemoryLayout<SMCParameters>.offset(of: \.bytes) == 48 else { return nil }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == kIOReturnSuccess else { return nil }
    }

    deinit {
        IOServiceClose(connection)
    }

    func value(for key: String) -> Double? {
        let code = SMCValue.fourCharCode(key)
        guard let info = info(for: code) else { return nil }

        var input = SMCParameters()
        input.key = code
        input.dataSize = info.size
        input.command = Self.readKeyCommand
        guard let output = call(input), output.result == 0 else { return nil }

        let bytes = withUnsafeBytes(of: output.bytes) { Array($0.prefix(Int(min(info.size, 32)))) }
        return SMCValue.decode(type: info.type, bytes: bytes)
    }

    private func info(for code: UInt32) -> (size: UInt32, type: String)? {
        if let cached = keyInfo[code] { return cached }
        var input = SMCParameters()
        input.key = code
        input.command = Self.readKeyInfoCommand
        guard let output = call(input), output.result == 0, output.dataSize > 0 else { return nil }
        let info = (output.dataSize, SMCValue.string(fromFourCharCode: output.dataType))
        keyInfo[code] = info
        return info
    }

    private func call(_ input: SMCParameters) -> SMCParameters? {
        var input = input
        var output = SMCParameters()
        var outputSize = MemoryLayout<SMCParameters>.stride
        let result = IOConnectCallStructMethod(connection, Self.handleEventSelector,
                                               &input, MemoryLayout<SMCParameters>.stride,
                                               &output, &outputSize)
        return result == kIOReturnSuccess ? output : nil
    }
}
