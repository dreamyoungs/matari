import Foundation
import Testing
@testable import MatariCore

struct SystemMetricsTests {
    @Test func cpuTemperatureBandsRespectExactBoundaries() {
        #expect(CPUTemperatureLevel.classify(79.9) == .normal)
        #expect(CPUTemperatureLevel.classify(80) == .warm)
        #expect(CPUTemperatureLevel.classify(89.9) == .warm)
        #expect(CPUTemperatureLevel.classify(90) == .high)
        #expect(CPUTemperatureLevel.classify(100) == .high)
        #expect(CPUTemperatureLevel.classify(100.1) == .veryHigh)
        #expect(CPUTemperatureLevel.classify(106.9) == .veryHigh)
    }

    @Test func unavailableTemperatureHasNoHealthyLabel() {
        for value: Double? in [nil, .nan, .infinity, -.infinity, 0, -1, 150] {
            #expect(CPUTemperatureLevel.classify(value) == nil)
        }
    }

    @Test func cpuUsesIntervalAndWrapsCounters() {
        let old = CPUTicks(user: UInt32.max - 4, system: 10, idle: 100, nice: 0)
        let new = CPUTicks(user: 5, system: 20, idle: 180, nice: 0)
        #expect(new.utilization(since: old) == 20)
        #expect(old.utilization(since: old) == nil)
    }

    @Test func decodesIntelAndAppleSiliconSensors() {
        #expect(SMCSensorReader.decode(type: "sp78", bytes: [0x43, 0x80]) == 67.5)
        #expect(SMCSensorReader.decode(type: "sp78", bytes: [0xFF, 0x80]) == -0.5)
        #expect(SMCSensorReader.decode(type: "fpe2", bytes: [0x1A, 0x92]) == 1700.5)
        #expect(SMCSensorReader.decode(type: "flt ", bytes: [0, 0, 0x87, 0x42]) == 67.5)
        #expect(SMCSensorReader.decode(type: "ui32", bytes: [0, 0, 0x10, 0]) == 4096)
        #expect(SMCSensorReader.decode(type: "ui8 ", bytes: [0]) == 0)
    }

    @Test func malformedAndNonFiniteValuesStayUnavailable() {
        #expect(SMCSensorReader.decode(type: "flt ", bytes: [0, 0, 0x80, 0x7F]) == nil)
        #expect(SMCSensorReader.decode(type: "flt ", bytes: [0, 0, 0xC0, 0x7F]) == nil)
        #expect(SMCSensorReader.decode(type: "sp78", bytes: [0]) == nil)
        #expect(SMCSensorReader.decode(type: "????", bytes: [1, 2]) == nil)
    }

    @Test func sensorLabelsRespectChipAndKeyCase() {
        #expect(TemperatureReading.component(for: "Tp0P", chip: "Apple M1") == "CPU")
        #expect(TemperatureReading.component(for: "Tp0P", chip: "Intel Core i7") == nil)
        #expect(TemperatureReading.component(for: "Tm0P", chip: "Apple M4") == "메인보드")
        #expect(TemperatureReading.component(for: "Tm0p", chip: "Apple M4") == nil)
        #expect(TemperatureReading.component(for: "Tf14", chip: "Apple M3 Pro") == "GPU")
        #expect(TemperatureReading.component(for: "Tf14", chip: "Apple M4") == nil)
        #expect(TemperatureReading.component(for: "Tp0O", chip: "Apple M5") == "CPU")
        #expect(TemperatureReading.component(for: "Te05", chip: "Apple M99") == nil)
        #expect(TemperatureReading.component(for: "Tp09", chip: "Apple M10") == nil)
    }
}
