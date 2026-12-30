import Foundation
import IOKit

/// Read-only AppleSMC transport. The undocumented 80-byte user-client ABI uses
/// native-endian UInt32 fields and four-character keys/types. No write command,
/// fan control, privileged helper or subprocess is used.
final class SMCSensorReader {
    private let connection: io_connect_t
    private var metadata: [String: (size: UInt32, type: String)] = [:]
    private let chip = SMCSensorReader.chipName()
    private var temperatureKeys: [String] = []

    init?() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var handle: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, 0, &handle) == KERN_SUCCESS else { return nil }
        connection = handle
        // Enumerate once per visible session, then poll only temperature keys.
        if let count = value("#KEY"), count >= 0, count <= 32_768 {
            for index in 0..<Int(count) {
                guard let response = call(command: 8, index: UInt32(index)) else { continue }
                let key = Self.fourCC(Self.uint32(response, at: 0))
                guard key.hasPrefix("T"), let info = keyInfo(key), ["sp78", "flt "].contains(info.type) else { continue }
                temperatureKeys.append(key)
            }
        }
        temperatureKeys = Array(Set(temperatureKeys)).sorted()
    }

    deinit { IOServiceClose(connection) }

    func temperatures() -> [TemperatureReading] {
        temperatureKeys.map { key in
            let reading = value(key).flatMap { $0 > 0 && $0 < 150 ? $0 : nil }
            return TemperatureReading(key: key, celsius: reading, component: TemperatureReading.component(for: key, chip: chip))
        }
    }

    func fans() -> [FanReading]? {
        guard let count = value("FNum"), count >= 0, count <= 16, count.rounded() == count else { return nil }
        return (0..<Int(count)).map { index in
            let key = "F\(String(index, radix: 16).uppercased())Ac"
            let rpm = value(key).flatMap { $0 >= 0 && $0 <= 30_000 ? $0 : nil }
            return FanReading(id: index, rpm: rpm)
        }
    }

    private func value(_ key: String) -> Double? {
        guard let info = keyInfo(key), let response = call(command: 5, key: key, size: info.size) else { return nil }
        return Self.decode(type: info.type, bytes: Array(response[48..<48 + Int(info.size)]))
    }

    private func keyInfo(_ key: String) -> (size: UInt32, type: String)? {
        if let cached = metadata[key] { return cached }
        guard let response = call(command: 9, key: key) else { return nil }
        let size = Self.uint32(response, at: 28)
        guard size > 0, size <= 32 else { return nil }
        let info = (size: size, type: Self.fourCC(Self.uint32(response, at: 32)))
        metadata[key] = info
        return info
    }

    private func call(command: UInt8, key: String = "", size: UInt32 = 0, index: UInt32 = 0) -> [UInt8]? {
        var input = [UInt8](repeating: 0, count: 80)
        var output = input
        Self.store(key.utf8.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }, in: &input, at: 0)
        Self.store(size, in: &input, at: 28)
        Self.store(index, in: &input, at: 44)
        input[42] = command
        var outputSize = 80
        let result = input.withUnsafeBytes { source in
            output.withUnsafeMutableBytes { destination in
                IOConnectCallStructMethod(connection, 2, source.baseAddress, 80, destination.baseAddress, &outputSize)
            }
        }
        guard result == KERN_SUCCESS, outputSize == 80, output[40] == 0 else { return nil }
        return output
    }

    private static func chipName() -> String {
        var size = 0
        guard sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0) == 0 else { return "" }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctlbyname("machdep.cpu.brand_string", &bytes, &size, nil, 0) == 0 else { return "" }
        return String(decoding: bytes.prefix(while: { $0 != 0 }), as: UTF8.self)
    }

    static func decode(type: String, bytes: [UInt8]) -> Double? {
        let value: Double
        switch (type, bytes.count) {
        case ("sp78", 2):
            value = Double(Int16(bitPattern: UInt16(bytes[0]) << 8 | UInt16(bytes[1]))) / 256
        case ("fpe2", 2):
            value = Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1])) / 4
        case ("flt ", 4):
            value = Double(Float(bitPattern: uint32(bytes, at: 0)))
        case ("ui8 ", 1): value = Double(bytes[0])
        case ("ui16", 2): value = Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1]))
        case ("ui32", 4): value = Double(bytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) })
        default: return nil
        }
        return value.isFinite ? value : nil
    }

    private static func uint32(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        (0..<4).reduce(UInt32(0)) { $0 | UInt32(bytes[offset + $1]) << ($1 * 8) }
    }

    private static func store(_ value: UInt32, in bytes: inout [UInt8], at offset: Int) {
        for index in 0..<4 { bytes[offset + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
    }

    private static func fourCC(_ value: UInt32) -> String {
        String(bytes: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }, encoding: .ascii) ?? ""
    }
}
