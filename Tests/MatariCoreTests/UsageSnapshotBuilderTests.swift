import Foundation
import Testing
@testable import MatariCore

struct UsageSnapshotBuilderTests {
    @Test func measurementSharesJitterPolicyWithoutMergingOtherPeriods() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let reset = start.addingTimeInterval(600)
        func sample(_ time: Double, _ used: Double, _ offset: Double) -> QuotaObservation {
            QuotaObservation(observedAt: start.addingTimeInterval(time), limitID: "codex",
                windowMinutes: 10_080, usedPercent: used, resetsAt: reset.addingTimeInterval(offset))
        }
        let interval = QuotaConsumptionCalculator().measurement(observations: [
            sample(0, 9, 2), sample(10, 10, 30), sample(20, 99, 80),
            sample(30, 19, 0), sample(40, 18, 2)
        ], reset: reset, from: start, to: start.addingTimeInterval(60))
        #expect(interval?.start == start)
        #expect(interval?.end == start.addingTimeInterval(40))
        #expect(interval?.consumedPercent == 10)
    }

    @Test func measurementIgnoresOldPeriodsAndMergesOneSecondResetDifference() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let reset = start.addingTimeInterval(604_800)
        func sample(_ seconds: Double, _ used: Double, _ resetAt: Date) -> QuotaObservation {
            QuotaObservation(observedAt: start.addingTimeInterval(seconds), limitID: "codex",
                             windowMinutes: 10_080, usedPercent: used, resetsAt: resetAt)
        }
        let interval = QuotaConsumptionCalculator().measurement(observations: [
            sample(-60, 2, reset), sample(10, 2, reset),
            sample(20, 0, reset.addingTimeInterval(1)),
            sample(30, 99, reset.addingTimeInterval(-86_400)),
            sample(40, 4, reset), sample(50, 3, reset.addingTimeInterval(1))
        ], reset: reset, from: start, to: start.addingTimeInterval(60))
        #expect(interval?.consumedPercent == 2)
        #expect(interval?.start == start.addingTimeInterval(10))
        #expect(interval?.end == start.addingTimeInterval(50))
    }

    @Test func singleObservationDoesNotInventZeroBaseline() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let reset = start.addingTimeInterval(600)
        let sample = QuotaObservation(observedAt: start, limitID: "codex", windowMinutes: 300,
                                      usedPercent: 50, resetsAt: reset)
        #expect(QuotaConsumptionCalculator().measurement(observations: [sample], reset: reset,
                from: start, to: start.addingTimeInterval(60)) == nil)
    }

    @Test func koreanTodayStartsAtMidnightAndRecentWeekRollsWithCurrentTime() {
        let now = date("2026-09-20T15:30:00+09:00")
        let boundaries = UsagePeriodBoundaries.korean(now: now)
        #expect(boundaries.todayStart == date("2026-09-20T00:00:00+09:00"))
        #expect(boundaries.weekStart == date("2026-09-13T15:30:00+09:00"))
    }

    @Test func recentWeekIncludesPreviousWeekAcrossMondayAndMovesWithTime() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SQLiteStore(url: root.appendingPathComponent("matari.sqlite"))
        let now = date("2026-11-09T12:00:00+09:00") // Monday
        let cutoff = date("2026-11-02T12:00:00+09:00")
        let baseline = date("2026-11-06T21:00:00+09:00")
        let lastObservation = date("2026-11-09T11:00:00+09:00")
        let reset = date("2026-11-13T20:34:00+09:00")
        let cursor = FileCursor(fileID: "rolling", currentPath: "/synthetic", byteOffset: 0,
            lastTotalTokens: nil, fileSize: 0, modifiedAt: now, cliVersion: nil, threadSource: .user)
        let records: [(Date, Int64, String?)] = [
            (cutoff.addingTimeInterval(-1), 10_000, "gpt-6-astra"),
            (cutoff, 100, nil),
            (cutoff.addingTimeInterval(1), 200, "gpt-6-astra"),
            (baseline, 800, "gpt-6-astra"),
            (date("2026-11-07T12:00:00+09:00"), 300, "gpt-6-astra"),
            (lastObservation, 400, "gpt-6-astra"),
            (now.addingTimeInterval(1), 10_000, "gpt-6-astra")
        ]
        let contributions = records.enumerated().map { index, record in
            TokenContribution(eventID: EventID(rawValue: "rolling-\(index)"), fileID: "rolling",
                occurredAt: record.0,
                usage: TokenUsage(inputTokens: record.1, cachedInputTokens: 0, cacheWriteInputTokens: 0,
                    outputTokens: 0, reasoningOutputTokens: 0, totalTokens: record.1),
                source: .user, model: record.2, requestInputTokens: record.1)
        }
        func quota(_ id: String, _ time: Date, _ used: Double, _ resetAt: Date) -> QuotaSnapshot {
            QuotaSnapshot(eventID: EventID(rawValue: id), bucketIndex: 0, observedAt: time,
                limitID: "codex", planType: "pro", windowMinutes: 10_080, usedPercent: used, resetsAt: resetAt)
        }
        try await store.persist(cursor: cursor, contributions: contributions, quotas: [
            quota("previous-period", date("2026-11-03T12:00:00+09:00"), 90, reset.addingTimeInterval(-604_800)),
            quota("baseline", baseline, 10, reset),
            quota("last", lastObservation, 14, reset)
        ])
        let builder = UsageSnapshotBuilder(store: store)
        let snapshot = try await builder.build(now: now)
        #expect(snapshot.todayTokens == 400)
        #expect(snapshot.weekTokens == 1_800)
        #expect(snapshot.weekCost?.pricedTokens == 1_700)
        #expect(snapshot.weekCost?.unpricedTokens == 100)
        let cost = try #require(snapshot.weekCost)
        #expect(abs(cost.usd - 0.017) < 0.000001)
        #expect(snapshot.todayTokensPerPercent == nil)
        #expect(snapshot.weekTokensPerPercent == 175) // (300 + 400) / (14 - 10)

        // Moving the clock drops expired records, including their cost coverage.
        // The previously future record is now included.
        let later = try await builder.build(now: now.addingTimeInterval(3600))
        #expect(later.weekTokens == 11_500)
        #expect(later.weekCost?.pricedTokens == 11_500)
        #expect(later.weekCost?.unpricedTokens == 0)
        #expect(later.weekTokensPerPercent == 175)
    }

    @Test(arguments: [0.0, 2.0, 30.0])
    func consumptionRequiresBaselineAndAtLeastOnePercentForDisplay(resetJitter: Double) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SQLiteStore(url: root.appendingPathComponent("matari.sqlite"))
        let now = date("2026-09-18T18:00:00+09:00")
        let boundaries = UsagePeriodBoundaries.korean(now: now)
        let reset = date("2026-09-21T09:00:00+09:00")
        let usage = TokenUsage(
            inputTokens: 1_000,
            cachedInputTokens: 0,
            cacheWriteInputTokens: 0,
            outputTokens: 0,
            reasoningOutputTokens: 0,
            totalTokens: 1_000
        )
        let cursor = FileCursor(
            fileID: "file",
            currentPath: "/tmp/file",
            byteOffset: 1,
            lastTotalTokens: usage,
            fileSize: 1,
            modifiedAt: now,
            cliVersion: nil,
            threadSource: .user
        )
        let contribution = TokenContribution(
            eventID: EventID(rawValue: "token"),
            fileID: "file",
            occurredAt: now.addingTimeInterval(-60),
            usage: usage,
            source: .user
        )
        let before = QuotaSnapshot(
            eventID: EventID(rawValue: "before"),
            bucketIndex: 0,
            observedAt: boundaries.todayStart,
            limitID: "codex",
            planType: "pro",
            windowMinutes: 10_080,
            usedPercent: 20,
            resetsAt: reset.addingTimeInterval(resetJitter)
        )
        let after = QuotaSnapshot(
            eventID: EventID(rawValue: "after"),
            bucketIndex: 0,
            observedAt: now.addingTimeInterval(-30),
            limitID: "codex",
            planType: "pro",
            windowMinutes: 10_080,
            usedPercent: 22,
            resetsAt: reset
        )
        let beforeInterval = TokenContribution(eventID: EventID(rawValue: "outside-before"),
            fileID: "file", occurredAt: before.observedAt, usage: usage, source: .user)
        let afterInterval = TokenContribution(eventID: EventID(rawValue: "outside-after"),
            fileID: "file", occurredAt: now.addingTimeInterval(-10), usage: usage, source: .user)
        let priorPlan = QuotaSnapshot(eventID: EventID(rawValue: "prior-plan"), bucketIndex: 0,
            observedAt: now.addingTimeInterval(-45), limitID: "codex", planType: "plus",
            windowMinutes: 10_080, usedPercent: 99, resetsAt: reset)
        try await store.persist(cursor: cursor,
            contributions: [beforeInterval, contribution, afterInterval], quotas: [before, priorPlan, after])

        let snapshot = try await UsageSnapshotBuilder(store: store).build(now: now)
        #expect(snapshot.state == .ready)
        #expect(snapshot.todayTokens == 3_000)
        #expect(snapshot.weekTokens == 3_000)
        #expect(snapshot.todayTokensPerPercent == 500)
        #expect(snapshot.weekTokensPerPercent == 500)
    }

    @Test func noQuotaStillShowsLocalTokens() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SQLiteStore(url: root.appendingPathComponent("matari.sqlite"))
        let snapshot = try await UsageSnapshotBuilder(store: store).build(now: date("2026-09-18T18:00:00+09:00"))
        #expect(snapshot.state == .noQuota)
        #expect(snapshot.todayTokens == 0)
        #expect(snapshot.weekTokens == 0)
    }

    private func date(_ value: String) -> Date {
        try! Date(value, strategy: .iso8601)
    }
}
