import SwiftUI

struct SystemMetricsView: View {
    let metrics: SystemMetrics?
    @State private var showsSensors = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("내 컴퓨터").font(.subheadline.weight(.semibold))
                Spacer()
                Text("전체 시스템 · 3초마다 갱신").font(.caption2).foregroundStyle(.secondary)
            }
            if let metrics {
                row("CPU", metrics.cpuPercent.map { String(format: "%.0f%%", $0) } ?? (metrics.cpuIsWarmingUp ? "측정 중…" : "읽기 불가"))
                row("메모리", metrics.usedMemory.map {
                    "\(memory($0)) / \(memory(metrics.totalMemory)) GB"
                } ?? "읽기 불가")
                row("macOS 발열 상태", thermalLabel(metrics.thermalState))
                    .help("macOS가 보고하는 열 상태입니다. 개별 센서 온도의 정상 범위를 판정한 값이 아닙니다.")
                ForEach(["CPU", "GPU", "메인보드"], id: \.self) { component in
                    let readings = metrics.temperatures.filter { $0.component == component }
                    if !readings.isEmpty {
                        temperatureRow("\(component) 최고 온도", value: readings.compactMap(\.celsius).max(), component: component)
                    }
                }
                if metrics.temperatures.contains(where: { $0.component == "CPU" }) {
                    Text("CPU 참고 구간 · 80°C 미만 보통 · 80–90°C 미만 따뜻함 · 90–100°C 높음 · 100°C 초과 매우 높음")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .help("마타리의 참고용 표시 기준입니다. 칩·센서·부하에 따라 달라지며, 정상 범위나 고장 여부를 판정하지 않습니다. macOS 발열 상태와 별개입니다.")
                }
                if metrics.temperatures.isEmpty {
                    row("온도", "지원 안 됨 / 읽기 불가")
                } else {
                    DisclosureGroup("온도 항목 \(metrics.temperatures.count)개", isExpanded: $showsSensors) {
                        ScrollView {
                            VStack(spacing: 6) {
                                ForEach(metrics.temperatures) { reading in
                                    temperatureRow(reading.name, value: reading.celsius, component: reading.component)
                                }
                            }.padding(.top, 6)
                        }
                        .frame(height: min(CGFloat(metrics.temperatures.count) * 24 + 6, 144))
                    }
                    .font(.caption)
                    .help("온도 요약은 부품별 유효 센서의 최고값입니다. 항목 수는 물리 센서 개수가 아닙니다. 가공된 값이 포함될 수 있으며, 미분류 항목은 키로 표시합니다.")
                }
                if let fans = metrics.fans {
                    if fans.isEmpty { row("팬", "없음") }
                    ForEach(fans) { fan in
                        row("팬 \(fan.id + 1)", fan.rpm.map { String(format: "%.0f RPM", $0) } ?? "읽기 불가")
                    }
                } else {
                    row("팬", "지원 안 됨 / 읽기 불가")
                }
            } else {
                Text("시스템 정보 읽는 중…").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func row(_ title: String, _ value: String, valueColor: Color = .primary) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value).monospacedDigit().foregroundStyle(valueColor)
        }
        .font(.caption)
        .accessibilityElement(children: .combine)
    }

    private func temperatureRow(_ title: String, value: Double?, component: String?) -> some View {
        let level = component == "CPU" ? CPUTemperatureLevel.classify(value) : nil
        let suffix = level.map { " · \($0.title)" } ?? ""
        return row(title, temperature(value) + suffix, valueColor: temperatureColor(level))
    }

    private func temperatureColor(_ level: CPUTemperatureLevel?) -> Color {
        switch level {
        case .normal: return colorScheme == .dark ? .green : Color(red: 0.12, green: 0.43, blue: 0.22)
        case .warm: return colorScheme == .dark ? .yellow : Color(red: 0.55, green: 0.38, blue: 0)
        case .high: return colorScheme == .dark ? .orange : Color(red: 0.68, green: 0.28, blue: 0)
        case .veryHigh: return colorScheme == .dark ? .red : Color(red: 0.78, green: 0.12, blue: 0.12)
        case nil: return .primary
        }
    }

    private func memory(_ bytes: UInt64) -> String {
        String(format: "%.1f", Double(bytes) / 1_073_741_824)
    }

    private func temperature(_ value: Double?) -> String {
        value.map { String(format: "%.1f°C", $0) } ?? "읽기 불가"
    }

    private func thermalLabel(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "정상"
        case .fair: return "주의"
        case .serious: return "심각"
        case .critical: return "위급"
        @unknown default: return "알 수 없음"
        }
    }
}

/// MenuBarExtra may keep its SwiftUI tree alive after ordering the window out.
/// Follow the actual window visibility so hidden panels stop polling as well.
struct SystemMetricsVisibilityObserver: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> VisibilityView {
        let view = VisibilityView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ view: VisibilityView, context: Context) {
        view.onChange = onChange
    }

    static func dismantleNSView(_ view: VisibilityView, coordinator: ()) {
        NotificationCenter.default.removeObserver(view)
        view.onChange = nil
    }

    final class VisibilityView: NSView {
        var onChange: ((Bool) -> Void)?
        private var visibilityObservation: NSKeyValueObservation?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            visibilityObservation = nil
            if let window {
                visibilityObservation = window.observe(\.isVisible, options: [.initial, .new]) { [weak self] _, _ in
                    Task { @MainActor [weak self] in self?.visibilityChanged() }
                }
                for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification] {
                    NotificationCenter.default.addObserver(self, selector: #selector(visibilityChanged),
                        name: name, object: window)
                }
            }
            visibilityChanged()
        }

        @objc private func visibilityChanged() {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.onChange?(self.window?.isVisible == true && self.window?.isMiniaturized == false)
            }
        }

        deinit { NotificationCenter.default.removeObserver(self) }
    }
}
