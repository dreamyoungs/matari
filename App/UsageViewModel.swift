import AppKit
import Foundation
import ServiceManagement
import SwiftUI

@MainActor
final class UsageViewModel: ObservableObject {
    @Published private(set) var snapshot = UsageSnapshot(
        buckets: [],
        todayTokens: nil,
        weekTokens: nil,
        todayTokensPerPercent: nil,
        weekTokensPerPercent: nil,
        lastQuotaObservation: nil,
        state: .loading(hasCachedData: false)
    )
    @Published private(set) var isScanning = true
    @Published private(set) var currentTime = Date()
    @Published private(set) var diagnosticMessage: String?
    @Published private(set) var isPollingQuota = false
    @Published private(set) var quotaPollingMessage: String?
    @Published private(set) var accountCredits: AccountCreditStatus?
    @Published private(set) var antigravityUsage: AntigravityUsageSummary?
    @Published private(set) var antigravityReadError = false
    @Published private(set) var antigravityQuota: AntigravityQuota?
    @Published private(set) var antigravityQuotaMessage: String?
    @Published private(set) var antigravityHistories: [String: QuotaHistory] = [:]
    @Published private(set) var systemMetrics: SystemMetrics?
    @Published var showsSettings = false
    @Published var selectedHistoryWindow: Int?
    @Published var loginAtLaunch = false
    @Published private(set) var displayedDataPath: String = "자동 감지"

    private var store: SQLiteStore?
    private var coordinator: TelemetryCoordinator?
    private var antigravityReader: AntigravityUsageReader?
    private var snapshotBuilder: UsageSnapshotBuilder?
    private var minuteTask: Task<Void, Never>?
    private var scanTask: Task<Void, Never>?
    private var watcherDebounceTask: Task<Void, Never>?
    private var directoryWatcher: DirectoryWatcher?
    private var watchedPaths: [String] = []
    private var scanRequested = false
    private var quotaTask: Task<Void, Never>?
    private var antigravityQuotaTask: Task<Void, Never>?
    private var lastAntigravityQuotaAttempt: Date?
    private var wakeTask: Task<Void, Never>?
    private var quotaSchedule = QuotaPollSchedule()
    private var quotaGeneration = UUID()

    init() {
        if let cached = UserDefaults.standard.data(forKey: SettingsKey.antigravityQuota) {
            antigravityQuota = try? JSONDecoder().decode(AntigravityQuota.self, from: cached)
        }
        loginAtLaunch = SMAppService.mainApp.status == .enabled
        Task { await prepareAndScan() }
        minuteTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled, let self else { return }
                self.scan()
                self.pollQuota()
                self.pollAntigravityQuota()
            }
        }
        wakeTask = Task { [weak self] in
            for await _ in NSWorkspace.shared.notificationCenter.notifications(named: NSWorkspace.didWakeNotification).map({ _ in true }) {
                guard !Task.isCancelled else { return }
                self?.pollQuota(force: true)
                self?.pollAntigravityQuota(force: true)
                self?.scan()
            }
        }
    }

    deinit {
        minuteTask?.cancel()
        scanTask?.cancel()
        watcherDebounceTask?.cancel()
        directoryWatcher?.stop()
        quotaTask?.cancel()
        antigravityQuotaTask?.cancel()
        wakeTask?.cancel()
    }

    func panelOpened() {
        scan()
        pollQuota()
        pollAntigravityQuota(force: true)
    }

    func monitorSystem() async {
        let reader = SystemMetricsReader()
        systemMetrics = nil
        while !Task.isCancelled {
            let metrics = await reader.sample()
            guard !Task.isCancelled else { return }
            systemMetrics = metrics
            do {
                try await Task.sleep(for: .seconds(3))
            } catch { return }
        }
    }

    func retry() {
        scan()
        pollQuota(force: true)
        pollAntigravityQuota(force: true)
    }

    func chooseDataFolder() {
        let panel = NSOpenPanel()
        panel.title = "Codex 데이터 폴더 선택"
        panel.message = "CODEX_HOME 또는 sessions 폴더를 선택하세요."
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        UserDefaults.standard.set(url.path, forKey: SettingsKey.customCodexPath)
        displayedDataPath = url.path
        resetQuotaPolling()
        scan()
    }

    func resetDataFolder() {
        UserDefaults.standard.removeObject(forKey: SettingsKey.customCodexPath)
        displayedDataPath = "자동 감지"
        resetQuotaPolling()
        scan()
    }

    func setLoginAtLaunch(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            loginAtLaunch = SMAppService.mainApp.status == .enabled
            diagnosticMessage = nil
        } catch {
            loginAtLaunch = SMAppService.mainApp.status == .enabled
            diagnosticMessage = "로그인 항목을 변경할 수 없습니다."
        }
    }

    func quit() {
        quotaTask?.cancel()
        antigravityQuotaTask?.cancel()
        NSApplication.shared.terminate(nil)
    }

    private func prepareAndScan() async {
        do {
            let support = try FileManager.default.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            ).appendingPathComponent("MATARI", isDirectory: true)
            let store = try SQLiteStore(url: support.appendingPathComponent("matari.sqlite"))
            self.store = store
            coordinator = TelemetryCoordinator(store: store)
            antigravityReader = AntigravityUsageReader(store: store)
            snapshotBuilder = UsageSnapshotBuilder(store: store)
            isScanning = false
            scan()
            pollQuota()
            if let cached = antigravityQuota, cached.observedAt >= Date().addingTimeInterval(-48 * 3600) {
                try? await store.persistAntigravityQuota(cached)
            }
            await reloadAntigravityHistory()
            pollAntigravityQuota()
        } catch {
            isScanning = false
            antigravityReadError = true
            diagnosticMessage = error.localizedDescription
            snapshot = emptySnapshot(state: .readError(recoverable: false))
        }
    }

    private func pollAntigravityQuota(force: Bool = false) {
        guard antigravityQuotaTask == nil else { return }
        let now = Date()
        if !force, let lastAntigravityQuotaAttempt, now.timeIntervalSince(lastAntigravityQuotaAttempt) < 5 * 60 {
            return
        }
        lastAntigravityQuotaAttempt = now
        antigravityQuotaTask = Task { [weak self] in
            guard let self else { return }
            defer { self.antigravityQuotaTask = nil }
            do {
                let quota = try await AntigravityQuotaClient().fetch()
                try Task.checkCancellation()
                self.antigravityQuota = quota
                self.antigravityQuotaMessage = nil
                if let data = try? JSONEncoder().encode(quota) {
                    UserDefaults.standard.set(data, forKey: SettingsKey.antigravityQuota)
                }
                try? await self.store?.persistAntigravityQuota(quota)
            } catch is CancellationError {
                return
            } catch AntigravityQuotaError.cliNotInstalled {
                self.antigravityQuotaMessage = "잔여율을 보려면 Antigravity CLI(agy)를 설치하고 로그인하세요."
            } catch {
                self.antigravityQuotaMessage = "Antigravity 잔여율을 갱신하지 못했습니다. agy 로그인과 네트워크를 확인하세요."
            }
            await self.reloadAntigravityHistory()
        }
    }

    private func reloadAntigravityHistory() async {
        let now = Date()
        guard let quota = antigravityQuota,
              let history = try? await store?.antigravityQuotaHistory(now: now) else { return }
        antigravityHistories = quota.histories(from: history, now: now)
    }

    private func scan() {
        currentTime = Date()
        guard let coordinator, let snapshotBuilder else { return }
        guard !isScanning else {
            scanRequested = true
            return
        }
        isScanning = true
        diagnosticMessage = nil
        let customPath = UserDefaults.standard.string(forKey: SettingsKey.customCodexPath).map {
            URL(fileURLWithPath: $0, isDirectory: true)
        }
        displayedDataPath = customPath?.path ?? "자동 감지 (~/.codex)"

        scanTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.isScanning = false
                self.scanTask = nil
                if self.scanRequested {
                    self.scanRequested = false
                    self.scan()
                }
            }
            let status = CodexPathResolver().resolve(customPath: customPath)
            guard !Task.isCancelled else { return }
            async let antigravityRefresh: Void = self.refreshAntigravity()
            switch status {
            case .missing:
                self.stopWatching()
                await self.displayWithoutLocalSessions(state: .noSessionDirectory)
            case .inaccessible:
                self.stopWatching()
                await self.displayWithoutLocalSessions(state: .inaccessiblePath)
            case let .available(paths):
                self.startWatching(paths)
                let summary = await coordinator.scan(paths: paths)
                guard !Task.isCancelled else { return }
                do {
                    let hint: UsageDataState
                    if summary.discoveredFiles == 0 {
                        hint = .noSessions
                    } else if summary.failedFiles > 0, summary.scannedFiles == 0 {
                        hint = .readError(recoverable: true)
                    } else {
                        hint = .ready
                    }
                    let result = try await snapshotBuilder.build(stateHint: hint)
                    self.snapshot = hint == .noSessions && !result.buckets.isEmpty
                        ? try await snapshotBuilder.build() : result
                    if summary.failedFiles > 0 {
                        self.diagnosticMessage = "일부 사용 기록을 읽을 수 없습니다."
                    }
                } catch {
                    self.diagnosticMessage = error.localizedDescription
                    self.snapshot = self.emptySnapshot(state: .readError(recoverable: true))
                }
            }
            await antigravityRefresh
        }
    }

    private func refreshAntigravity() async {
        guard let antigravityReader else { return }
        do {
            let usage = try await antigravityReader.refresh()
            guard !Task.isCancelled else { return }
            antigravityUsage = usage.summary
            antigravityReadError = usage.hasReadErrors
        } catch is CancellationError {
            return
        } catch {
            antigravityReadError = true
        }
    }

    private func displayWithoutLocalSessions(state: UsageDataState) async {
        do {
            if let result = try await snapshotBuilder?.build(), !result.buckets.isEmpty {
                snapshot = result
            } else {
                snapshot = emptySnapshot(state: state)
            }
        } catch {
            diagnosticMessage = error.localizedDescription
        }
    }

    private func resetQuotaPolling() {
        quotaGeneration = UUID()
        quotaTask?.cancel()
        quotaTask = nil
        accountCredits = nil
        isPollingQuota = false
        quotaSchedule = QuotaPollSchedule()
        pollQuota()
    }

    private func pollQuota(force: Bool = false) {
        guard let store, quotaTask == nil, quotaSchedule.begin(at: Date(), force: force) else { return }
        let generation = quotaGeneration
        let selected = UserDefaults.standard.string(forKey: SettingsKey.customCodexPath)
            ?? ProcessInfo.processInfo.environment["CODEX_HOME"]
        var home = selected.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        if ["sessions", "archived_sessions"].contains(home.lastPathComponent) {
            home.deleteLastPathComponent()
        }
        isPollingQuota = true
        quotaTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.quotaGeneration == generation {
                    self.quotaTask = nil
                    self.isPollingQuota = false
                }
            }
            do {
                let result = try await CodexQuotaClient().fetch(home: home)
                try Task.checkCancellation()
                guard self.quotaGeneration == generation else { return }
                try await store.persistPolledQuotas(result.quotas)
                self.accountCredits = result.credits
                self.quotaPollingMessage = nil
                self.currentTime = Date()
                self.scan()
            } catch is CancellationError {
                return
            } catch {
                guard self.quotaGeneration == generation else { return }
                self.quotaPollingMessage = (error as? QuotaPollingError)?.errorDescription
                    ?? "계정 사용량을 저장하지 못했습니다. 기존 관측값을 유지합니다."
            }
        }
    }

    private func startWatching(_ paths: CodexPaths) {
        let signature = paths.sessionDirectories.map { $0.standardizedFileURL.path }.sorted()
        guard signature != watchedPaths else { return }
        stopWatching()
        watchedPaths = signature
        directoryWatcher = DirectoryWatcher(paths: paths.sessionDirectories) { [weak self] in
            Task { @MainActor [weak self] in
                self?.scheduleWatchedScan()
            }
        }
    }

    private func stopWatching() {
        directoryWatcher?.stop()
        directoryWatcher = nil
        watchedPaths = []
    }

    private func scheduleWatchedScan() {
        watcherDebounceTask?.cancel()
        watcherDebounceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self else { return }
            self.scan()
        }
    }

    private func refreshSnapshotOnly() async {
        guard let snapshotBuilder, !isScanning else { return }
        do {
            snapshot = try await snapshotBuilder.build()
        } catch {
            diagnosticMessage = error.localizedDescription
        }
    }

    private func emptySnapshot(state: UsageDataState) -> UsageSnapshot {
        UsageSnapshot(
            buckets: [],
            todayTokens: snapshot.todayTokens,
            weekTokens: snapshot.weekTokens,
            todayTokensPerPercent: snapshot.todayTokensPerPercent,
            weekTokensPerPercent: snapshot.weekTokensPerPercent,
            lastQuotaObservation: snapshot.lastQuotaObservation,
            state: state,
            todayCost: snapshot.todayCost,
            weekCost: snapshot.weekCost
        )
    }
}

private enum SettingsKey {
    static let customCodexPath = "customCodexPath"
    static let antigravityQuota = "antigravityQuota"
}
