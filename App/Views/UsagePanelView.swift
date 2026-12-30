import SwiftUI
import Charts

struct UsagePanelView: View {
    static let preferredWidth: CGFloat = 1020

    @ObservedObject var viewModel: UsageViewModel
    @State private var systemPanelVisible = false
    @State private var selectedAntigravityGroup: String?
    @State private var selectedAntigravityWindow: Int?
    @State private var availableSize = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1020, height: 700)

    var isPinned = false
    @AppStorage("alwaysOnTop") private var alwaysOnTop = false
    var setAlwaysOnTop: (Bool) -> Void = { _ in }
    var togglePin: () -> Void = {}
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Group {
            if viewModel.showsSettings {
                ScrollView {
                    SettingsView(viewModel: viewModel, isPinned: isPinned)
                }
            } else {
                usageContent
            }
        }
        .frame(width: max(1, min(Self.preferredWidth, availableSize.width - 16)),
               height: max(1, min(640, availableSize.height - 32)))
        .background(PanelScreenObserver { availableSize = $0.size })
        .background {
            if reduceTransparency || contrast == .increased {
                Color(nsColor: .windowBackgroundColor)
            } else {
                // Keep a little backdrop color without letting wallpaper determine text contrast.
                ZStack {
                    Rectangle().fill(.regularMaterial)
                    Color(white: colorScheme == .dark ? 0.12 : 0.97)
                        .opacity(colorScheme == .dark ? 0.78 : 0.82)
                }
            }
        }
        .onAppear {
            setAlwaysOnTop(alwaysOnTop)
            viewModel.panelOpened()
        }
        .onChange(of: alwaysOnTop, perform: setAlwaysOnTop)
    }

    private var usageContent: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(alignment: .top, spacing: 0) {
                ScrollView { codexContent }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                ScrollView { antigravityContent }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                ScrollView { systemContent }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            footer
        }
    }

    private var codexContent: some View {
        VStack(spacing: 0) {
            Text("Codex")
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, 12)
            mainContent
            if let balance = viewModel.accountCredits?.balance {
                Divider().padding(.horizontal, 16)
                AccountCreditsView(balance: balance)
            }
            if let count = viewModel.accountCredits?.availableResetCount {
                Divider().padding(.horizontal, 16)
                ResetCreditsView(count: count, expiry: viewModel.accountCredits?.nearestResetExpiry,
                                 now: viewModel.currentTime)
            }
            if let message = viewModel.quotaPollingMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(Color.primary.opacity(0.85))
                    .padding(.horizontal, 16)
                    .padding(.bottom, 10)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var antigravityContent: some View {
        let quota = viewModel.antigravityQuota
        let group = quota?.groups.first(where: { $0.id == selectedAntigravityGroup }) ?? quota?.groups.first
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("Antigravity")
                    .font(.subheadline.weight(.semibold))
                    .fixedSize()
                if let quota, let group {
                    if quota.groups.count == 1 {
                        Text(antigravityGroupLabel(group))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if quota.groups.count == 2 {
                        ViewThatFits(in: .horizontal) {
                            antigravityGroupPicker(quota.groups, selected: group)
                                .pickerStyle(.segmented)
                                .fixedSize()
                            antigravityGroupPicker(quota.groups, selected: group)
                                .pickerStyle(.menu)
                        }
                    } else {
                        antigravityGroupPicker(quota.groups, selected: group)
                            .pickerStyle(.menu)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            antigravityQuotaContent(quota, group: group)
            Divider().padding(.horizontal, 16)
            antigravityTokens
        }
        .frame(maxWidth: .infinity)
    }

    private func antigravityGroupPicker(_ groups: [AntigravityQuota.Group],
                                       selected: AntigravityQuota.Group) -> some View {
        Picker("Antigravity 모델 그룹", selection: Binding(
            get: { selected.id },
            set: { selectedAntigravityGroup = $0 }
        )) {
            ForEach(groups) { group in
                Text(antigravityGroupLabel(group)).tag(group.id)
            }
        }
        .controlSize(.small)
        .labelsHidden()
        .accessibilityLabel("Antigravity 모델 그룹")
    }

    private func antigravityGroupLabel(_ group: AntigravityQuota.Group) -> String {
        switch group.displayName {
        case "Gemini Models": "Gemini"
        case "Claude and GPT models": "Claude·GPT"
        default: group.displayName
        }
    }

    @ViewBuilder
    private func antigravityQuotaContent(_ quota: AntigravityQuota?, group: AntigravityQuota.Group?) -> some View {
        if let quota, let group {
            ForEach(group.buckets) { bucket in
                QuotaBucketView(windowMinutes: bucket.minutes,
                    remaining: bucket.resetsAt > viewModel.currentTime ? bucket.remainingPercent : nil,
                    resetsAt: bucket.resetsAt, now: viewModel.currentTime)
            }
            let chartBucket = group.buckets.first { $0.minutes == selectedAntigravityWindow }
                ?? group.buckets.last
            if let chartBucket {
                Divider().padding(.horizontal, 16)
                if group.buckets.count > 1 {
                    Picker("Antigravity 그래프 제한", selection: Binding(
                        get: { chartBucket.minutes },
                        set: { selectedAntigravityWindow = $0 }
                    )) {
                        ForEach(group.buckets) { bucket in
                            Text(UsageFormatters.bucketTitle(minutes: bucket.minutes)
                                .replacingOccurrences(of: " 제한", with: ""))
                                .tag(bucket.minutes)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .accessibilityLabel("Antigravity 그래프 제한")
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                }
                QuotaHistoryView(history: viewModel.antigravityHistories[chartBucket.id]
                    ?? QuotaHistory(observations: [], limitID: chartBucket.id,
                        windowMinutes: chartBucket.minutes, now: viewModel.currentTime))
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("마지막 확인 · \(UsageFormatters.absoluteReset(quota.observedAt))\(quota.source == .agy ? " · agy" : "")")
                if let message = viewModel.antigravityQuotaMessage { Text(message) }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
        } else {
            Text(viewModel.antigravityQuotaMessage ?? "계정 잔여율 확인 중…")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
        }
    }

    private var antigravityTokens: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("토큰 사용량").font(.subheadline.weight(.semibold))
                Spacer()
                Text("이 Mac에서 관측").font(.caption2).foregroundStyle(.secondary)
            }
            if let usage = viewModel.antigravityUsage {
                VStack(spacing: 8) {
                    antigravityTokenRow("오늘", tokens: usage.todayTokens)
                    antigravityTokenRow("최근 7일", tokens: usage.weekTokens)
                }
                Text("캐시 읽기 토큰 포함").font(.caption2).foregroundStyle(.secondary)
            } else if !viewModel.antigravityReadError {
                Text(viewModel.isScanning ? "Antigravity 사용 기록 읽는 중…" : "아직 기록된 토큰 사용량이 없습니다.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if viewModel.antigravityReadError {
                Text("일부 Antigravity 사용 기록을 읽을 수 없습니다.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func antigravityTokenRow(_ label: String, tokens: Int64) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(UsageFormatters.tokenCount(tokens)).monospacedDigit()
        }
        .font(.caption)
        .accessibilityElement(children: .combine)
    }

    private var systemContent: some View {
        SystemMetricsView(metrics: viewModel.systemMetrics)
            .frame(maxWidth: .infinity)
            .background(SystemMetricsVisibilityObserver { systemPanelVisible = $0 })
            .task(id: systemPanelVisible) {
                guard systemPanelVisible else { return }
                await viewModel.monitorSystem()
            }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("MATARI")
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
            if isPinned {
                Button {
                    alwaysOnTop.toggle()
                } label: {
                    Image(systemName: alwaysOnTop ? "pin.fill" : "pin")
                        .foregroundStyle(alwaysOnTop ? Color.accentColor : Color.primary)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(alwaysOnTop ? "항상 위 해제" : "항상 위에 표시")
                .accessibilityLabel("항상 위에 표시")
                .accessibilityValue(alwaysOnTop ? "켬" : "끔")
            }
            Button(action: togglePin) {
                Text("⚓︎")
                    .font(.system(size: 17, weight: isPinned ? .bold : .regular))
                    .foregroundStyle(isPinned ? Color.accentColor : Color.primary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isPinned ? "메뉴바로 돌아가기" : "독립창으로 열기 · 헤더를 드래그하여 이동")
            .accessibilityLabel(isPinned ? "메뉴바로 돌아가기" : "독립창으로 열기")
            Button {
                viewModel.retry()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(viewModel.isScanning || viewModel.isPollingQuota)
            .help("계정 잔여율 및 로컬 사용 기록 새로고침")
            .accessibilityLabel("사용 기록 새로고침")
            Button {
                viewModel.showsSettings = true
            } label: {
                Image(systemName: "gearshape")
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("설정")
            .accessibilityLabel("설정")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .overlay {
            if isPinned {
                // 16pt trailing padding + four 28pt buttons + three 8pt gaps.
                WindowDragRegion(trailingExclusion: 152)
                    .help("드래그하여 창 이동")
                    .accessibilityHidden(true)
            }
        }
    }

    @ViewBuilder
    private var mainContent: some View {
        switch viewModel.snapshot.state {
        case let .loading(hasCachedData) where !hasCachedData:
            loadingView
        case .noSessionDirectory:
            MissingPathView(chooseFolder: viewModel.chooseDataFolder)
        case .inaccessiblePath:
            ErrorStateView(
                title: "Codex 사용 기록을 읽을 수 없습니다",
                detail: "폴더 접근 권한을 확인하거나 다른 폴더를 선택하세요.",
                actionTitle: "폴더 다시 선택",
                action: viewModel.chooseDataFolder
            )
        case .noSessions:
            EmptyStateView(
                title: "아직 기록된 Codex 사용량이 없습니다",
                detail: "Codex를 사용하면 여기에 자동으로 표시됩니다."
            )
        case .readError:
            ErrorStateView(
                title: "사용 기록을 읽을 수 없습니다",
                detail: "기존 데이터는 유지됩니다. 잠시 후 다시 시도하세요.",
                actionTitle: "다시 시도",
                action: viewModel.retry
            )
        default:
            usageSections
        }
    }

    private var loadingView: some View {
        VStack(spacing: 10) {
            ProgressView()
            Text("Codex 사용 기록 읽는 중…")
                .foregroundStyle(Color.primary.opacity(0.85))
        }
        .frame(maxWidth: .infinity, minHeight: 180)
        .padding(16)
    }

    private var usageSections: some View {
        VStack(spacing: 0) {
            if viewModel.snapshot.buckets.isEmpty {
                EmptyStateView(
                    title: "사용 한도 데이터 없음",
                    detail: "Codex가 새 사용량 정보를 기록하면 자동으로 표시됩니다."
                )
            } else {
                ForEach(Array(viewModel.snapshot.buckets.enumerated()), id: \.element.id) { index, bucket in
                    if index > 0 { Divider().padding(.horizontal, 16) }
                    QuotaBucketView(bucket: bucket, now: viewModel.currentTime)
                }
            }
            Divider().padding(.horizontal, 16)
            if let history = viewModel.snapshot.quotaHistory(windowMinutes: viewModel.selectedHistoryWindow) {
                if viewModel.snapshot.quotaHistories.count > 1 {
                    Picker("그래프 제한", selection: Binding(
                        get: { history.windowMinutes },
                        set: { viewModel.selectedHistoryWindow = $0 }
                    )) {
                        ForEach(viewModel.snapshot.quotaHistories, id: \.windowMinutes) { item in
                            Text(UsageFormatters.bucketTitle(minutes: item.windowMinutes)
                                .replacingOccurrences(of: " 제한", with: ""))
                                .tag(item.windowMinutes)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                }
                QuotaHistoryView(history: history)
                Divider().padding(.horizontal, 16)
            }
            TokenUsageView(snapshot: viewModel.snapshot)
        }
    }

    private var footer: some View {
        VStack(spacing: 7) {
            HStack {
                if viewModel.isScanning {
                    Text("새 데이터 확인 중…")
                } else if let message = viewModel.diagnosticMessage {
                    Text(message)
                } else {
                    Text(UsagePresentation.lastUpdatedText(viewModel.snapshot.lastQuotaObservation))
                }
                Spacer()
                Button("MATARI 종료", action: viewModel.quit)
                    .buttonStyle(.plain)
            }
            .font(.caption)
            .foregroundStyle(Color.primary.opacity(0.85))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
    }
}

private struct AccountCreditsView: View {
    let balance: Decimal

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("계정 크레딧").font(.subheadline.weight(.semibold))
            DetailRow(title: "잔액", value: "\(UsageFormatters.creditBalance(balance)) 크레딧")
        }
        .padding(16)
    }
}

private struct ResetCreditsView: View {
    let count: Int
    let expiry: Date?
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("사용량 리셋권").font(.subheadline.weight(.semibold))
            DetailRow(title: "사용 가능", value: "\(count)개")
            if count > 0 {
                if let expiry, expiry.timeIntervalSince1970.isFinite {
                    DetailRow(title: "가장 가까운 만료일", value: UsageFormatters.absoluteReset(expiry, now: now))
                }
                DetailRow(title: "만료까지", value: UsagePresentation.resetExpiryRemainingText(expiry, now: now))
            }
        }
        .padding(16)
    }
}

private struct QuotaHistoryView: View {
    let history: QuotaHistory
    @State private var hoverX: CGFloat?
    private let yellow = Color(red: 211 / 255, green: 166 / 255, blue: 42 / 255)

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("잔여율 추이").font(.subheadline.weight(.semibold))
                Spacer()
                Text("최근 2일").font(.caption).foregroundStyle(Color.primary.opacity(0.85))
            }
            Chart {
                ForEach(Array(history.points.enumerated()), id: \.offset) { _, point in
                    LineMark(x: .value("시각", point.date), y: .value("남음", point.remaining),
                             series: .value("관측 구간", point.segment))
                        .foregroundStyle(yellow)
                        .lineStyle(StrokeStyle(lineWidth: 2))
                    PointMark(x: .value("시각", point.date), y: .value("남음", point.remaining))
                        .foregroundStyle(yellow)
                        .symbolSize(7)
                }
            }
            .chartXScale(domain: history.start...history.end)
            .chartYScale(domain: 0...100)
            .chartYAxis {
                AxisMarks(position: .trailing, values: [0, 50, 100]) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let percent = value.as(Int.self) {
                            Text("\(percent)%").foregroundStyle(Color.primary.opacity(0.85))
                        }
                    }
                }
            }
            .chartXAxis {
                AxisMarks(values: [history.start, history.start.addingTimeInterval(86400), history.end]) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let date = value.as(Date.self) {
                            Text(date, format: .dateTime.month().day().hour())
                                .foregroundStyle(Color.primary.opacity(0.85))
                        }
                    }
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    let plot = geometry[proxy.plotAreaFrame]
                    Rectangle()
                        .fill(.clear)
                        .contentShape(Rectangle())
                        .onContinuousHover { phase in
                            if case .active(let location) = phase, plot.contains(location) {
                                hoverX = location.x - plot.minX
                            } else {
                                hoverX = nil
                            }
                        }
                    if let hoverX, plot.width > 0,
                       let date = proxy.value(atX: hoverX, as: Date.self),
                       let point = history.point(near: date, tolerance: history.end.timeIntervalSince(history.start) * 2 / plot.width),
                       let x = proxy.position(forX: point.date),
                       let y = proxy.position(forY: point.remaining) {
                        hoverIndicator(point, x: x, y: y, plot: plot)
                            .allowsHitTesting(false)
                    }
                }
            }
            .frame(height: 112)
            .overlay {
                if history.points.isEmpty {
                    Text("최근 2일의 관측 기록이 없습니다")
                        .font(.caption).foregroundStyle(Color.primary.opacity(0.85))
                }
            }
            .accessibilityLabel("최근 48시간 \(UsageFormatters.bucketTitle(minutes: history.windowMinutes)) 잔여율")
            Text("\(UsageFormatters.bucketTitle(minutes: history.windowMinutes)) · 점은 관측값, 빈 구간은 기록 없음")
                .font(.system(size: 10))
                .foregroundStyle(Color.primary.opacity(0.85))
        }
        .padding(16)
    }

    private func hoverIndicator(_ point: QuotaHistory.Point, x: CGFloat, y: CGFloat, plot: CGRect) -> some View {
        let centerX = plot.minX + x
        return ZStack {
            Rectangle()
                .fill(Color.secondary.opacity(0.5))
                .frame(width: 1, height: plot.height)
                .position(x: centerX, y: plot.midY)
            Circle()
                .fill(yellow)
                .overlay(Circle().stroke(Color.primary, lineWidth: 1))
                .frame(width: 7, height: 7)
                .position(x: centerX, y: plot.minY + y)
            HStack(spacing: 6) {
                Text(point.date, format: .dateTime.month(.twoDigits).day(.twoDigits).hour().minute())
                Text("\(Int(point.remaining.rounded()))%").bold()
            }
            .font(.caption.monospacedDigit())
            .lineLimit(1)
            .frame(width: 144, height: 24)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
            .shadow(color: .black.opacity(0.15), radius: 2)
            .position(x: min(max(centerX, plot.minX + 72), plot.maxX - 72),
                      y: y < plot.height / 2 ? plot.maxY - 14 : plot.minY + 14)
        }
    }
}

private struct QuotaBucketView: View {
    let windowMinutes: Int
    private var title: String { UsageFormatters.bucketTitle(minutes: windowMinutes) }
    let remaining: Int?
    let resetsAt: Date
    let now: Date

    init(windowMinutes: Int, remaining: Int?, resetsAt: Date, now: Date) {
        self.windowMinutes = windowMinutes
        self.remaining = remaining
        self.resetsAt = resetsAt
        self.now = now
    }

    init(bucket: UsageBucket, now: Date) {
        self.init(windowMinutes: bucket.epoch.key.windowMinutes,
            remaining: bucket.remainingPercent, resetsAt: bucket.epoch.key.resetsAt, now: now)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.subheadline.weight(.semibold))
            if let remaining {
                let time = UsagePresentation.remainingTime(until: resetsAt, windowMinutes: windowMinutes, now: now)
                let warning = UsagePresentation.quotaWarning(remaining: remaining, timePercent: time.percent)
                let color = progressColor(warning)
                HStack {
                    Text("남음")
                    Spacer()
                    if warning == .danger {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(color)
                            .accessibilityLabel("잔여량 경고")
                    }
                    Text("\(remaining)%")
                        .font(.title3.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(color)
                }
                ProgressView(value: Double(remaining), total: 100)
                    .tint(color)
                    .overlay {
                        GeometryReader { geometry in
                            let x = geometry.size.width * CGFloat(time.percent) / 100
                            let midY = geometry.size.height / 2
                            Capsule()
                                .fill(Color.primary)
                                .frame(width: 1.5, height: 15)
                                .position(x: x, y: midY - 2)
                            Circle()
                                .fill(.red)
                                .frame(width: 7, height: 7)
                                .position(x: x, y: midY - 9)
                            Text("시간")
                                .font(.system(size: 10, weight: .medium))
                                .fixedSize()
                                .position(x: x, y: midY - 20)
                        }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                    .padding(.top, 12)
                    .help("빨간 핀은 남은 시간 비율을 나타냅니다. 막대가 핀에 못 미치면 지금까지의 평균 속도로는 초기화 전에 한도가 소진될 수 있습니다.")
                    .accessibilityLabel(title)
                    .accessibilityValue("사용량 \(remaining)퍼센트 남음, 시간 \(time.percent)퍼센트 남음")
                DetailRow(title: "초기화", value: UsageFormatters.absoluteReset(resetsAt))
                DetailRow(title: "남은 시간", value: time.text)
            } else {
                HStack {
                    Text("남음")
                    Spacer()
                    Text("확인 중")
                        .font(.subheadline.weight(.semibold))
                }
                Text("초기화 후 새 데이터 대기 중")
                    .font(.caption)
                    .foregroundStyle(Color.primary.opacity(0.85))
            }
        }
        .padding(16)
    }

    private func progressColor(_ warning: UsagePresentation.QuotaWarning) -> Color {
        switch warning {
        case .normal: Color(red: 211 / 255, green: 166 / 255, blue: 42 / 255)
        case .caution: .orange
        case .danger: .red
        }
    }
}

private struct TokenUsageView: View {
    let snapshot: UsageSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("토큰 사용량")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("이 Mac에서 관측")
                    .font(.caption)
                    .foregroundStyle(Color.primary.opacity(0.85))
            }
            DetailRow(title: "오늘", value: UsageFormatters.tokensWithCost(snapshot.todayTokens, cost: snapshot.todayCost))
            DetailRow(title: "최근 7일", value: UsageFormatters.tokensWithCost(snapshot.weekTokens, cost: snapshot.weekCost))
                .help("현재 시각부터 과거 168시간 동안 이 Mac에서 관측한 토큰과 API 환산액입니다. 주간 한도의 초기화 구간과는 별개입니다.")
            Text("API Standard 환산 · 실제 청구액 아님")
                .font(.system(size: 10))
                .foregroundStyle(Color.primary.opacity(0.85))
                .help("이 Mac의 토큰을 2026-09-30 API Standard 단가로 환산합니다. 캐시·긴 입력 할증 반영, 속도·지역·도구 요금 제외. 모델 정보는 로컬 turn_context 기준입니다.")
            if let cost = snapshot.weekCost, cost.unpricedTokens > 0 {
                Text("최근 7일 \(UsageFormatters.tokenCount(cost.unpricedTokens)) 토큰 미산정")
                    .font(.system(size: 10))
                    .foregroundStyle(Color.primary.opacity(0.85))
                    .help("모델·단가·요청별 입력량을 확인할 수 없거나 수량이 불일치한 기록은 금액에서 제외합니다. 0달러 사용으로 처리하지 않습니다.")
            }
            DetailRow(title: "오늘 1%당", value: UsageFormatters.tokensPerPercent(snapshot.todayTokensPerPercent))
                .help("오늘 중 현재 요금제·초기화 구간에서 관측한 토큰 증가량 ÷ 사용률 증가분. 전체 일간 합계와 계산 구간이 다를 수 있습니다.")
            DetailRow(title: "최근 7일 1%당", value: UsageFormatters.tokensPerPercent(snapshot.weekTokensPerPercent))
                .help("최근 7일 중 현재 요금제·초기화 구간의 관측분만 계산합니다. 요금제 변경·초기화 이전 기록은 제외합니다.")
        }
        .padding(16)
    }
}

private struct DetailRow: View {
    let title: String
    let value: String

    var body: some View {
        HStack {
            Text(title).foregroundStyle(Color.primary.opacity(0.85))
            Spacer()
            Text(value).monospacedDigit()
        }
        .font(.caption)
    }
}

private struct EmptyStateView: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: 7) {
            Text(title).font(.subheadline.weight(.semibold))
            Text(detail)
                .font(.caption)
                .foregroundStyle(Color.primary.opacity(0.85))
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, minHeight: 104)
        .padding(16)
    }
}

private struct MissingPathView: View {
    let chooseFolder: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Text("Codex 사용 기록을 찾을 수 없습니다")
                .font(.subheadline.weight(.semibold))
            Text("기본 위치에서 세션 폴더를 찾지 못했습니다.")
                .font(.caption)
                .foregroundStyle(Color.primary.opacity(0.85))
            Button("폴더 선택", action: chooseFolder)
        }
        .frame(maxWidth: .infinity, minHeight: 140)
        .padding(16)
    }
}

private struct ErrorStateView: View {
    let title: String
    let detail: String
    let actionTitle: String
    let action: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Text(title).font(.subheadline.weight(.semibold))
            Text(detail)
                .font(.caption)
                .foregroundStyle(Color.primary.opacity(0.85))
                .multilineTextAlignment(.center)
            Button(actionTitle, action: action)
        }
        .frame(maxWidth: .infinity, minHeight: 140)
        .padding(16)
    }
}
