import Foundation

/// Decodes the System Management Controller's typed values.
///
/// Every SMC key carries a four-character type alongside its bytes. Apple
/// Silicon reports fan speeds as little-endian `flt `; Intel Macs used the
/// big-endian fixed-point types `fpe2` (fans) and `sp78` (temperatures).
public enum SMCValue {
    public static func decode(type: String, bytes: [UInt8]) -> Double? {
        switch type {
        case "flt ":
            guard bytes.count >= 4 else { return nil }
            let bits = UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24
            let value = Double(Float(bitPattern: bits))
            return value.isFinite ? value : nil
        case "fpe2":
            // Unsigned, 14 integer bits and 2 fraction bits.
            guard bytes.count >= 2 else { return nil }
            return Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1])) / 4
        case "sp78":
            // Signed, 7 integer bits and 8 fraction bits.
            guard bytes.count >= 2 else { return nil }
            return Double(Int16(bitPattern: UInt16(bytes[0]) << 8 | UInt16(bytes[1]))) / 256
        case "ui8 ":
            return bytes.first.map(Double.init)
        case "ui16":
            guard bytes.count >= 2 else { return nil }
            return Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1]))
        case "ui32":
            guard bytes.count >= 4 else { return nil }
            return Double(bytes.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
        default:
            return nil
        }
    }

    /// The 32-bit form of a four-character key, as the SMC expects it.
    public static func fourCharCode(_ key: String) -> UInt32 {
        key.utf8.prefix(4).reduce(0) { $0 << 8 | UInt32($1) }
    }

    public static func string(fromFourCharCode code: UInt32) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((code >> UInt32($0)) & 0xff) }
        return String(decoding: bytes, as: UTF8.self)
    }
}

/// The temperatures worth showing, distilled from dozens of raw sensors.
public struct TemperatureSummary: Equatable {
    public var cpu: Double?
    public var gpu: Double?
    public var ssd: Double?
    public var battery: Double?

    public init(cpu: Double? = nil, gpu: Double? = nil, ssd: Double? = nil, battery: Double? = nil) {
        self.cpu = cpu
        self.gpu = gpu
        self.ssd = ssd
        self.battery = battery
    }

    public var isEmpty: Bool { cpu == nil && gpu == nil && ssd == nil && battery == nil }
}

public enum SensorClassifier {
    enum Group { case cpu, gpu, ssd, battery }

    /// Groups named sensor readings and reduces each group to one figure.
    ///
    /// Sensor names differ by chip generation: M1 and M2 expose "pACC MTR Temp
    /// Sensor" and "eACC MTR Temp Sensor" per cluster, M3 and later "PMU tdie"
    /// per die region; the SSD is "NAND CH0 temp" and the battery "gas gauge
    /// battery" throughout. Unrecognised names are ignored rather than guessed
    /// at, so a future chip degrades to fewer rows, not to wrong ones.
    ///
    /// The CPU and GPU figures are the hottest sensor in the group — the
    /// number that explains a fan spinning up. The SSD and battery report
    /// several copies of essentially one reading, so those are averaged.
    public static func summarize(_ readings: [(name: String, celsius: Double)]) -> TemperatureSummary {
        var groups: [Group: [Double]] = [:]
        for reading in readings {
            // Disconnected sensors report 0 or a sentinel far above anything
            // silicon survives.
            guard reading.celsius > 0, reading.celsius < 130, let group = group(for: reading.name) else { continue }
            groups[group, default: []].append(reading.celsius)
        }
        func average(_ values: [Double]?) -> Double? {
            guard let values, !values.isEmpty else { return nil }
            return values.reduce(0, +) / Double(values.count)
        }
        return TemperatureSummary(cpu: groups[.cpu]?.max(),
                                  gpu: groups[.gpu]?.max(),
                                  ssd: average(groups[.ssd]),
                                  battery: average(groups[.battery]))
    }

    static func group(for name: String) -> Group? {
        let lower = name.lowercased()
        if lower.hasPrefix("pmu tdie") || lower.hasPrefix("pmu2 tdie")
            || lower.contains("pacc mtr") || lower.contains("eacc mtr")
            || lower.hasPrefix("cpu") {
            return .cpu
        }
        if lower.contains("gpu mtr") || lower.hasPrefix("gpu") { return .gpu }
        if lower.hasPrefix("nand") { return .ssd }
        if lower.contains("battery") { return .battery }
        return nil
    }
}
