import Foundation
import SQLite3
import Testing
@testable import MatariCore

struct AntigravityUsageTests {
    @Test func importsCompletedStepsAndDeduplicatesRewrittenTranscriptsAcrossRestarts() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let brain = root.appendingPathComponent("brain")
        let logDirectory = brain.appendingPathComponent("conversation/.system_generated/logs")
        let transcript = logDirectory.appendingPathComponent("transcript.jsonl")
        let database = root.appendingPathComponent("matari.sqlite")
        let store = try SQLiteStore(url: database)
        let reader = AntigravityUsageReader(store: store, brainDirectory: brain)
        let now = try Date("2026-11-20T06:00:00Z", strategy: .iso8601)
        #expect(try await reader.refresh(now: now) == AntigravityUsageSnapshot(summary: nil, hasReadErrors: false))

        try FileManager.default.createDirectory(at: logDirectory, withIntermediateDirectories: true)
        let lastWeek = step(at: "2026-11-13T05:59:59Z")
        let weekBoundary = step(at: "2026-11-13T06:00:00Z")
        let beforeMidnight = step(at: "2026-11-19T14:59:59Z")
        let midnight = step(at: "2026-11-19T15:00:00Z")
        let reusedIndex = step(at: "2026-11-20T04:00:00.123Z")
        let active = step(at: "2026-11-20T05:00:00Z", status: "ACTIVE")
        let checkpoint = step(at: "2026-11-20T05:01:00Z", type: "CHECKPOINT")
        let future = step(at: "2026-11-20T06:00:01Z")
        let completed = [lastWeek, weekBoundary, beforeMidnight, midnight, active, checkpoint, future]
        try Data((completed.joined(separator: "\n") + "\n" + reusedIndex).utf8).write(to: transcript)
        #expect(try await reader.refresh(now: now).summary == AntigravityUsageSummary(todayTokens: 115, weekTokens: 345))

        let handle = try FileHandle(forWritingTo: transcript)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("\n".utf8))
        try handle.close()
        let expected = AntigravityUsageSummary(todayTokens: 230, weekTokens: 460)
        #expect(try await reader.refresh(now: now).summary == expected)

        // A rewritten transcript can reorder or omit previously observed steps.
        try Data("\(reusedIndex)\n\(midnight)\n\(reusedIndex)\n".utf8).write(to: transcript, options: .atomic)
        #expect(try await reader.refresh(now: now).summary == expected)

        let reopened = try SQLiteStore(url: database)
        let restarted = AntigravityUsageReader(store: reopened, brainDirectory: brain)
        #expect(try await restarted.refresh(now: now).summary == expected)
    }

    @Test func upgradesVersionTwoDatabaseWithoutChangingCodexTotals() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = root.appendingPathComponent("matari.sqlite")
        let legacyStore = try SQLiteStore(url: database)
        let now = try Date("2026-11-20T06:00:00Z", strategy: .iso8601)
        let date = now.addingTimeInterval(-60)
        let cursor = FileCursor(fileID: "legacy", currentPath: "/legacy", byteOffset: 0,
            lastTotalTokens: nil, fileSize: 0, modifiedAt: date, cliVersion: nil, threadSource: .unknown)
        let usage = TokenUsage(inputTokens: 41, cachedInputTokens: 0, cacheWriteInputTokens: 0,
            outputTokens: 1, reasoningOutputTokens: 0, totalTokens: 42)
        let record = TokenContribution(eventID: EventID(rawValue: "legacy-event"), fileID: cursor.fileID,
            occurredAt: date, usage: usage, source: .unknown)
        try await legacyStore.persist(cursor: cursor, contributions: [record], quotas: [])

        // Recreate the v2 schema in this disposable fixture while retaining its Codex records.
        var handle: OpaquePointer?
        try #require(sqlite3_open(database.path, &handle) == SQLITE_OK)
        defer { sqlite3_close(handle) }
        try #require(sqlite3_exec(handle, "DROP TABLE antigravity_token_steps; PRAGMA user_version = 2;",
            nil, nil, nil) == SQLITE_OK)

        let store = try SQLiteStore(url: database)
        try await store.persistAntigravity([
            AntigravityTokenRecord(stepIndex: 0, timestamp: "2026-11-20T05:59:00Z", occurredAt: date,
                inputTokens: 10, cachedInputTokens: 100, outputTokens: 5)
        ], conversationID: "antigravity")
        let period = UsagePeriodBoundaries.korean(now: now)
        #expect(try await store.tokenTotal(from: period.todayStart, to: period.end) == 42)
        #expect(try await store.antigravityUsage(in: period)?.todayTokens == 115)
    }

    private func step(at timestamp: String, status: String = "DONE", type: String = "PLANNER_RESPONSE") -> String {
        #"{"type":"\#(type)","status":"\#(status)","step_index":1,"created_at":"\#(timestamp)","input_tokens":10,"cache_read_tokens":100,"output_tokens":5}"#
    }
}
