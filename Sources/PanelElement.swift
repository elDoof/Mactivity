import Foundation

/// Stable bit positions persist individual visibility choices across launches.
enum PanelElement: Int, CaseIterable, Identifiable {
    case hardware, cpu, gpu, memory, disk, memoryDetail, cores
    case network, diskActivity, uptime, battery
    case cpuHistory, gpuHistory, memoryHistory, networkHistory

    enum Group: String, CaseIterable {
        case gauges = "Usage gauges", details = "Details", history = "History graphs"
    }

    var id: Int { rawValue }
    var mask: Int { 1 << rawValue }
    static let allMask = allCases.reduce(0) { $0 | $1.mask }
    static let essentialsMask = [cpu, memory, network].reduce(0) { $0 | $1.mask }

    var group: Group {
        switch self {
        case .cpu, .gpu, .memory, .disk: return .gauges
        case .cpuHistory, .gpuHistory, .memoryHistory, .networkHistory: return .history
        default: return .details
        }
    }

    var title: String {
        switch self {
        case .hardware: return "Hardware and IP address"
        case .cpu: return "CPU"
        case .gpu: return "GPU"
        case .memory: return "Memory"
        case .disk: return "Disk space"
        case .memoryDetail: return "Memory pressure and breakdown"
        case .cores: return "Per-core CPU load"
        case .network: return "Network speeds"
        case .diskActivity: return "Disk read and write"
        case .uptime: return "Uptime"
        case .battery: return "Battery"
        case .cpuHistory: return "CPU history"
        case .gpuHistory: return "GPU history"
        case .memoryHistory: return "Memory history"
        case .networkHistory: return "Network history"
        }
    }

    /// Preserve the sections hidden by the previous Compact Mode, while making
    /// density and section visibility independent from this point onward.
    static func migrateVisibility(in defaults: UserDefaults) {
        guard defaults.object(forKey: "visiblePanelElements") == nil else { return }
        let oldCompactMask = [hardware, cpu, gpu, memory, disk, cores].reduce(0) { $0 | $1.mask }
        defaults.set(defaults.bool(forKey: "isCompactMode") ? oldCompactMask : allMask,
                     forKey: "visiblePanelElements")
    }
}
