import Foundation

public struct AntigravityUsageSummary: Sendable, Equatable {
    public let todayTokens: Int64
    public let weekTokens: Int64
}

public struct AntigravityUsageSnapshot: Sendable, Equatable {
    public let summary: AntigravityUsageSummary?
    public let hasReadErrors: Bool
}

struct AntigravityTokenRecord: Sendable {
    let stepIndex: Int64
    let timestamp: String
    let occurredAt: Date
    let inputTokens: Int64
    let cachedInputTokens: Int64
    let outputTokens: Int64
}

public actor AntigravityUsageReader {
    private let store: SQLiteStore
    private let brainDirectory: URL
    private let reader = JSONLStreamReader()
    private let decoder = JSONDecoder()
    private var importedFiles: [URL: FileVersion] = [:]

    public init(
        store: SQLiteStore,
        brainDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/antigravity/brain", isDirectory: true)
    ) {
        self.store = store
        self.brainDirectory = brainDirectory
    }

    public func refresh(now: Date = Date()) async throws -> AntigravityUsageSnapshot {
        var hasReadErrors = false
        do {
            let directories = try FileManager.default.contentsOfDirectory(
                at: brainDirectory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
            )
            let currentDirectories = Set(directories)
            importedFiles = importedFiles.filter { currentDirectories.contains($0.key) }
            for directory in directories {
                try Task.checkCancellation()
                do {
                    guard try directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
                        continue
                    }
                    try await importTranscript(in: directory)
                } catch let error as CocoaError where [.fileReadNoSuchFile, .fileNoSuchFile].contains(error.code) {
                    importedFiles.removeValue(forKey: directory)
                } catch {
                    hasReadErrors = true
                }
            }
        } catch let error as CocoaError where [.fileReadNoSuchFile, .fileNoSuchFile].contains(error.code) {
            importedFiles.removeAll()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            hasReadErrors = true
        }

        let summary = try await store.antigravityUsage(in: .korean(now: now))
        return AntigravityUsageSnapshot(summary: summary, hasReadErrors: hasReadErrors)
    }

    private func importTranscript(in directory: URL) async throws {
        let transcript = directory.appendingPathComponent(".system_generated/logs/transcript.jsonl")
        let attributes = try FileManager.default.attributesOfItem(atPath: transcript.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular else { return }
        let version = FileVersion(
            size: attributes[.size] as? UInt64,
            modifiedAt: attributes[.modificationDate] as? Date,
            inode: attributes[.systemFileNumber] as? UInt64
        )
        guard importedFiles[directory] != version else { return }

        // Desktop transcripts can be rewritten. Re-read changed files and let the database
        // deduplicate completed steps by conversation, step index, and their creation timestamp.
        var records: [AntigravityTokenRecord] = []
        _ = try reader.consume(url: transcript, from: 0) { line in
            if let step = try? decoder.decode(TranscriptStep.self, from: line.data), let record = step.record {
                records.append(record)
            }
        }
        try await store.persistAntigravity(records, conversationID: directory.lastPathComponent)
        importedFiles[directory] = version
    }

    private struct FileVersion: Equatable {
        let size: UInt64?
        let modifiedAt: Date?
        let inode: UInt64?
    }

    private struct TranscriptStep: Decodable {
        let type: String
        let status: String?
        let stepIndex: Int64?
        let createdAt: String?
        let inputTokens: Int64?
        let cacheReadTokens: Int64?
        let outputTokens: Int64?

        enum CodingKeys: String, CodingKey {
            case type, status
            case stepIndex = "step_index"
            case createdAt = "created_at"
            case inputTokens = "input_tokens"
            case cacheReadTokens = "cache_read_tokens"
            case outputTokens = "output_tokens"
        }

        var record: AntigravityTokenRecord? {
            guard type == "PLANNER_RESPONSE", status == "DONE",
                  let stepIndex, stepIndex >= 0, let createdAt,
                  let inputTokens, inputTokens >= 0,
                  let cacheReadTokens, cacheReadTokens >= 0,
                  let outputTokens, outputTokens >= 0,
                  let date = (try? Date(createdAt, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
                      ?? (try? Date(createdAt, strategy: .iso8601)),
                  inputTokens > 0 || cacheReadTokens > 0 || outputTokens > 0 else { return nil }
            return AntigravityTokenRecord(stepIndex: stepIndex, timestamp: createdAt, occurredAt: date,
                inputTokens: inputTokens, cachedInputTokens: cacheReadTokens, outputTokens: outputTokens)
        }
    }
}
