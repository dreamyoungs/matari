import Foundation
import Testing
@testable import MatariCore

struct AntigravityQuotaTests {
    @Test func keepsMeasuredWindowsGroupedAndSkipsUnavailableBuckets() throws {
        let payload = Data("""
        {"status":"SUCCESS","num_turns":0,"command":{"name":"usage","data":{"groups":[
          {"name":"Gemini Models","buckets":[
            {"id":"gemini-weekly","window":"weekly","remaining_fraction":0.9883553,"reset_time":"2026-11-27T05:48:13Z"},
            {"id":"gemini-5h","window":"5h","remaining_fraction":0.98342144,"reset_time":"2026-11-20T10:48:13Z"},
            {"id":"disabled","window":"5h","remaining_fraction":1,"reset_time":"2026-11-20T10:48:13Z","disabled":true},
            {"id":"unknown","window":"5h","reset_time":"2026-11-20T10:48:13Z"}
          ]},
          {"name":"Claude and GPT models","buckets":[
            {"id":"3p-weekly","window":"weekly","remaining_fraction":1,"reset_time":"2026-11-27T06:05:32Z"}
          ]}
        ]}}}
        """.utf8)
        let observed = try Date("2026-11-20T06:00:00Z", strategy: .iso8601)
        let quota = try AntigravityQuota.decode(payload, now: observed)
        #expect(quota.observedAt == observed)
        #expect(quota.source == .agy)
        #expect(quota.groups.map(\.displayName) == ["Gemini Models", "Claude and GPT models"])
        #expect(quota.groups.map { $0.buckets.map(\.minutes) } == [[300, 10_080], [10_080]])
        #expect(quota.groups.map { $0.buckets.map(\.remainingPercent) } == [[98, 99], [100]])
        #expect(quota.groups[0].buckets[0].resetsAt == (try Date("2026-11-20T10:48:13Z", strategy: .iso8601)))
        #expect(try JSONDecoder().decode(AntigravityQuota.self, from: JSONEncoder().encode(quota)) == quota)
    }

    @Test func emptySummaryDoesNotInventAPercentage() {
        let payload = Data(#"{"status":"SUCCESS","num_turns":0,"command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"weekly","window":"weekly","reset_time":"2026-11-27T05:48:13Z"}]}]}}}"#.utf8)
        #expect(throws: AntigravityQuotaError.unavailable) {
            try AntigravityQuota.decode(payload)
        }
    }

    @Test func commandAcceptsOnlyACompletedUsageReportAndTerminatesOnTimeout() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = root.appendingPathComponent("agy")
        let report = #"{"status":"SUCCESS","num_turns":0,"command":{"name":"usage","data":{"groups":[{"name":"Gemini","buckets":[{"id":"gemini-weekly","window":"weekly","remaining_fraction":0.74,"reset_time":"2026-11-28T09:26:34Z"}]}]}}}"#
        func script(_ source: String) throws {
            try Data(("#!/bin/sh\n" + source + "\n").utf8).write(to: executable)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        }
        try script("""
        test "$*" = "-p /usage --output-format json" || exit 2
        test "$AGY_CLI_DISABLE_AUTO_UPDATE" = "true" || exit 2
        printf '%s\\n' '\(report)'
        """)
        #expect(try AntigravityQuotaClient.read(executable: executable).groups.first?.buckets.first?.remainingPercent == 74)
        #expect(throws: AntigravityQuotaError.unavailable) {
            try AntigravityQuota.decode(Data(report.replacingOccurrences(of: #""num_turns":0"#, with: #""num_turns":1"#).utf8))
        }
        try script("exec /bin/sleep 10")
        #expect(throws: AntigravityQuotaError.timedOut) {
            try AntigravityQuotaClient.read(executable: executable, timeout: 0.15)
        }
    }

    @Test func menuBarUsesLowestUnexpiredWindowPerModelGroup() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let quota = makeQuota(at: now, shortFraction: 0.97, shortReset: now.addingTimeInterval(60))
        #expect(quota.menuBarPercent(bucketPrefix: "gemini-", now: now) == 97)
        #expect(quota.menuBarPercent(bucketPrefix: "3p-", now: now) == 100)
        #expect(quota.menuBarPercent(bucketPrefix: "gemini-", now: now.addingTimeInterval(60)) == 99)
        #expect(quota.menuBarPercent(bucketPrefix: "gemini-", now: now.addingTimeInterval(10_000)) == nil)
    }

    @Test func historyPersistsAcrossReopenAndSeparatesModelGroupsAndWindows() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = root.appendingPathComponent("matari.sqlite")
        let store = try SQLiteStore(url: database)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let reset = now.addingTimeInterval(60)
        let expired = makeQuota(at: now.addingTimeInterval(-48 * 3600 - 1), shortFraction: 0.10, shortReset: reset)
        let first = makeQuota(at: now.addingTimeInterval(-300), shortFraction: 0.97, shortReset: reset)
        let latest = makeQuota(at: now, shortFraction: 0.98, shortReset: reset)
        for observation in [expired, first, latest, latest] {
            try await store.persistAntigravityQuota(observation)
        }

        let reopened = try SQLiteStore(url: database)
        let snapshots = try await reopened.antigravityQuotaHistory(now: now)
        #expect(snapshots == [first, latest])
        let histories = latest.histories(from: snapshots, now: now)
        #expect(histories["gemini-5h"]?.points.map(\.remaining) == [97, 98])
        #expect(histories["gemini-weekly"]?.points.map(\.remaining) == [99, 99])
        #expect(histories["3p-5h"]?.points.map(\.remaining) == [100, 100])
        let cli = AntigravityQuota(observedAt: latest.observedAt, groups: latest.groups, source: .agy)
        #expect(cli.histories(from: [first, cli], now: now)["gemini-5h"]?.points.map(\.remaining) == [98])
    }

    private func makeQuota(at date: Date, shortFraction: Double, shortReset: Date) -> AntigravityQuota {
        AntigravityQuota(observedAt: date, groups: [
            .init(displayName: "Gemini Models", buckets: [
                .init(id: "gemini-5h", minutes: 300, remainingFraction: shortFraction, resetsAt: shortReset),
                .init(id: "gemini-weekly", minutes: 10_080, remainingFraction: 0.99,
                    resetsAt: shortReset.addingTimeInterval(9_000))
            ]),
            .init(displayName: "Claude and GPT models", buckets: [
                .init(id: "3p-5h", minutes: 300, remainingFraction: 1, resetsAt: shortReset)
            ])
        ])
    }
}
