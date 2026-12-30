import Darwin
import Foundation

public struct TemperatureReading: Identifiable, Sendable {
    public var id: String { key }
    public let key: String
    public let celsius: Double?
    public let component: String?

    public var name: String { "\(component ?? "미분류") · \(key)" }

    // Conservative labels: unknown sensors retain their firmware key. These are
    // thermal zones, not a promise that each reading corresponds to one CPU core.
    // Key reference: https://github.com/exelban/stats/blob/master/Modules/Sensors/values.swift
    static func component(for key: String, chip: String) -> String? {
        if key == "Tm0P" { return "메인보드" }
        if ["TC0D", "TC0P", "TC0H", "TCAD"].contains(key) { return "CPU" }
        if ["TG0D", "TG0P", "TG0H"].contains(key) { return "GPU" }
        let family = chip.split(separator: " ").prefix(2).joined(separator: " ")
        let cpu: String
        let gpu: String
        if family == "Apple M1" {
            cpu = "Tp09 Tp0T Tp01 Tp05 Tp0D Tp0H Tp0L Tp0P Tp0X Tp0b"
            gpu = "Tg05 Tg0D Tg0L Tg0T"
        } else if family == "Apple M2" {
            cpu = "Tp1h Tp1t Tp1p Tp1l Tp01 Tp05 Tp09 Tp0D Tp0X Tp0b Tp0f Tp0j"
            gpu = "Tg0f Tg0j"
        } else if family == "Apple M3" {
            cpu = "Te05 Te0L Te0P Te0S Tf04 Tf09 Tf0A Tf0B Tf0D Tf0E Tf44 Tf49 Tf4A Tf4B Tf4D Tf4E"
            gpu = "Tf14 Tf18 Tf19 Tf1A Tf24 Tf28 Tf29 Tf2A"
        } else if family == "Apple M4" {
            cpu = "Te05 Te0S Te09 Te0H Tp01 Tp05 Tp09 Tp0D Tp0V Tp0Y Tp0b Tp0e"
            gpu = "Tg0G Tg0H Tg1U Tg1k Tg0K Tg0L Tg0d Tg0e Tg0j Tg0k"
        } else if family == "Apple M5" {
            cpu = "Tp00 Tp04 Tp08 Tp0C Tp0G Tp0K Tp0O Tp0R Tp0U Tp0X Tp0a Tp0d Tp0g Tp0j Tp0m Tp0p Tp0u Tp0y"
            gpu = "Tg0U Tg0X Tg0d Tg0g Tg0j Tg1Y Tg1c Tg1g"
        } else {
            return nil
        }
        if cpu.split(separator: " ").contains(Substring(key)) { return "CPU" }
        if gpu.split(separator: " ").contains(Substring(key)) { return "GPU" }
        return nil
    }
}

/// MATARI's advisory CPU display bands, not hardware safety limits or macOS thermal state.
public enum CPUTemperatureLevel: Sendable {
    case normal
    case warm
    case high
    case veryHigh

    public static func classify(_ celsius: Double?) -> Self? {
        guard let celsius, celsius.isFinite, celsius > 0, celsius < 150 else { return nil }
        if celsius > 100 { return .veryHigh }
        if celsius >= 90 { return .high }
        if celsius >= 80 { return .warm }
        return .normal
    }

    public var title: String {
        switch self {
        case .normal: return "보통"
        case .warm: return "따뜻함"
        case .high: return "높음"
        case .veryHigh: return "매우 높음"
        }
    }
}

public struct FanReading: Identifiable, Sendable {
    public let id: Int
    public let rpm: Double?
}

public struct SystemMetrics: Sendable {
    public let cpuPercent: Double?
    public let cpuIsWarmingUp: Bool
    public let usedMemory: UInt64?
    public let totalMemory: UInt64
    public let thermalState: ProcessInfo.ThermalState
    public let temperatures: [TemperatureReading]
    // nil = unreadable; [] = firmware explicitly reports zero fans.
    public let fans: [FanReading]?
}

struct CPUTicks {
    let user: UInt32
    let system: UInt32
    let idle: UInt32
    let nice: UInt32

    func utilization(since previous: Self) -> Double? {
        let busy = UInt64(user &- previous.user) + UInt64(system &- previous.system)
            + UInt64(nice &- previous.nice)
        let total = busy + UInt64(idle &- previous.idle)
        guard total > 0 else { return nil }
        return Double(busy) / Double(total) * 100
    }
}

/// Each visible panel owns one reader, keeping blocking sensor I/O off the main actor.
public actor SystemMetricsReader {
    private var previousCPU: CPUTicks?
    private var sensors: SMCSensorReader?
    private var discoveredSensors = false

    public init() {}

    public func sample() -> SystemMetrics {
        let cpu = readCPU()
        let warmingUp = cpu != nil && previousCPU == nil
        let percent = cpu.flatMap { current in previousCPU.flatMap { current.utilization(since: $0) } }
        previousCPU = cpu
        if !discoveredSensors {
            sensors = SMCSensorReader()
            discoveredSensors = true
        }
        return SystemMetrics(
            cpuPercent: percent,
            cpuIsWarmingUp: warmingUp,
            usedMemory: readMemory(),
            totalMemory: ProcessInfo.processInfo.physicalMemory,
            thermalState: ProcessInfo.processInfo.thermalState,
            temperatures: sensors?.temperatures() ?? [],
            fans: sensors?.fans()
        )
    }

    private func readCPU() -> CPUTicks? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return CPUTicks(user: info.cpu_ticks.0, system: info.cpu_ticks.1,
                        idle: info.cpu_ticks.2, nice: info.cpu_ticks.3)
    }

    private func readMemory() -> UInt64? {
        var info = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        // App (non-purgeable internal), wired and compressed physical pages.
        let app = UInt64(info.internal_page_count) - min(UInt64(info.internal_page_count), UInt64(info.purgeable_count))
        var pageSize: vm_size_t = 0
        guard host_page_size(host, &pageSize) == KERN_SUCCESS else { return nil }
        return (app + UInt64(info.wire_count) + UInt64(info.compressor_page_count)) * UInt64(pageSize)
    }
}
