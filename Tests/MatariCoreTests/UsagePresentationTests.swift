import Foundation
import Testing
@testable import MatariCore

struct UsagePresentationTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func quotaWarningsCompareDisplayedPercentagesAndKeepLowBalanceAlerts() {
        #expect(UsagePresentation.quotaWarning(remaining: 92, timePercent: 90) == .normal)
        #expect(UsagePresentation.quotaWarning(remaining: 70, timePercent: 70) == .normal)
        #expect(UsagePresentation.quotaWarning(remaining: 99, timePercent: 100) == .caution)
        #expect(UsagePresentation.quotaWarning(remaining: 65, timePercent: 70) == .caution)
        #expect(UsagePresentation.quotaWarning(remaining: 64, timePercent: 70) == .danger)
        #expect(UsagePresentation.quotaWarning(remaining: 20, timePercent: 15) == .caution)
        #expect(UsagePresentation.quotaWarning(remaining: 20, timePercent: 40) == .danger)
        #expect(UsagePresentation.quotaWarning(remaining: 10, timePercent: 11) == .danger)
        #expect(UsagePresentation.quotaWarning(remaining: 0, timePercent: 0) == .danger)
    }

    @Test func remainingTimeUsesTheFullQuotaWindow() {
        #expect(UsagePresentation.remainingTime(until: now.addingTimeInterval(4 * 3_600),
            windowMinutes: 300, now: now).text == "4시간 (80%)")
        #expect(UsagePresentation.remainingTime(until: now.addingTimeInterval(84 * 3_600),
            windowMinutes: 10_080, now: now).text == "3일 12시간 (50%)")
        #expect(UsagePresentation.remainingTime(until: now.addingTimeInterval(222 * 60),
            windowMinutes: 300, now: now).text == "3시간 42분 (74%)")
    }

    @Test func normalStateShowsAllCurrentBucketsInOrder() {
        let presentation = UsagePresentation.make(
            snapshot: snapshot(buckets: [bucket(window: 300, remaining: 63), bucket(window: 10_080, remaining: 27)]),
            isLoading: false,
            now: now
        )
        #expect(presentation.menuBarIndicator == .percentages([63, 27]))
    }

    @Test func singleBucketShowsOnlyOnePercentage() {
        let presentation = UsagePresentation.make(
            snapshot: snapshot(buckets: [bucket(window: 10_080, remaining: 27)]),
            isLoading: false,
            now: now
        )
        #expect(presentation.menuBarIndicator == .percentages([27]))
    }

    @Test func missingQuotaAndPostResetWaitingDoNotInventPercentages() {
        let noQuota = UsagePresentation.make(
            snapshot: snapshot(buckets: [], state: .noQuota),
            isLoading: false,
            now: now
        )
        let waiting = UsagePresentation.make(
            snapshot: snapshot(buckets: [waitingBucket(window: 300)], state: .waitingForPostResetSnapshot),
            isLoading: false,
            now: now
        )
        #expect(noQuota.menuBarIndicator == .unavailable)
        #expect(waiting.menuBarIndicator == .unavailable)
    }

    @Test func pathAndReadErrorsUseErrorIndicator() {
        for state in [UsageDataState.noSessionDirectory, .inaccessiblePath, .readError(recoverable: true)] {
            let presentation = UsagePresentation.make(
                snapshot: snapshot(buckets: [], state: state),
                isLoading: false,
                now: now
            )
            #expect(presentation.menuBarIndicator == .error)
        }
    }

    @Test func inactivityKeepsPercentageAndExplainsLastObservation() {
        let observation = now.addingTimeInterval(-2 * 3_600)
        let presentation = UsagePresentation.make(
            snapshot: snapshot(buckets: [bucket(window: 10_080, remaining: 42)], observation: observation),
            isLoading: false,
            now: now
        )
        #expect(presentation.menuBarIndicator == .percentages([42]))
        #expect(presentation.footerText == "2시간 전 · Codex 비활성")
    }

    @Test func firstLoadingStateShowsEllipsis() {
        let presentation = UsagePresentation.make(
            snapshot: snapshot(buckets: [], state: .loading(hasCachedData: false), observation: nil),
            isLoading: true,
            now: now
        )
        #expect(presentation.menuBarIndicator == .loading)
    }

    @Test(arguments: [
        (-1.0, "만료됨"), (0, "만료됨"), (0.5, "1분 미만 남음"),
        (59, "1분 미만 남음"), (60, "1분 남음"), (3599, "59분 남음"),
        (3600, "1시간 0분 남음"), (86399, "23시간 59분 남음"),
        (86400, "1일 0시간 남음"), (277200, "3일 5시간 남음")
    ])
    func resetExpiryUsesElapsedTimeAtBoundaries(interval: Double, expected: String) {
        #expect(UsagePresentation.resetExpiryRemainingText(now.addingTimeInterval(interval), now: now) == expected)
    }

    @Test func resetExpiryDoesNotGuessMissingOrInvalidDates() {
        for expiry in [nil, Date(timeIntervalSince1970: .nan), Date(timeIntervalSince1970: .infinity),
                       Date(timeIntervalSince1970: .greatestFiniteMagnitude)] {
            #expect(UsagePresentation.resetExpiryRemainingText(expiry, now: now) == "확인 불가")
        }
    }

    @Test func resetExpiryUpdatesAfterTimeAdvancesAndSleep() throws {
        let parser = ISO8601DateFormatter()
        let start = try #require(parser.date(from: "2026-12-31T23:30:00+09:00"))
        let expiry = try #require(parser.date(from: "2026-12-31T15:30:00Z"))
        #expect(UsagePresentation.resetExpiryRemainingText(expiry, now: start) == "1시간 0분 남음")
        #expect(UsagePresentation.resetExpiryRemainingText(expiry, now: start.addingTimeInterval(60)) == "59분 남음")
        #expect(UsagePresentation.resetExpiryRemainingText(expiry, now: start.addingTimeInterval(7200)) == "만료됨")
    }

    private func snapshot(
        buckets: [UsageBucket],
        state: UsageDataState = .ready,
        observation: Date? = Date(timeIntervalSince1970: 1_800_000_000)
    ) -> UsageSnapshot {
        UsageSnapshot(
            buckets: buckets,
            todayTokens: 100,
            weekTokens: 200,
            todayTokensPerPercent: nil,
            weekTokensPerPercent: nil,
            lastQuotaObservation: observation,
            state: state
        )
    }

    private func bucket(window: Int, remaining: Int) -> UsageBucket {
        UsageBucket(
            epoch: epoch(window: window),
            remainingPercent: remaining,
            status: .current
        )
    }

    private func waitingBucket(window: Int) -> UsageBucket {
        UsageBucket(
            epoch: epoch(window: window),
            remainingPercent: nil,
            status: .waitingForPostResetSnapshot
        )
    }

    private func epoch(window: Int) -> QuotaEpoch {
        QuotaEpoch(
            key: QuotaEpochKey(limitID: "codex", windowMinutes: window, resetsAt: now.addingTimeInterval(3_600)),
            planType: "plus",
            firstObservedAt: now.addingTimeInterval(-60),
            lastObservedAt: now,
            highWaterUsedPercent: 50
        )
    }
}
