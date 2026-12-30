import Darwin
import Foundation

struct AntigravityQuota: Codable, Sendable, Equatable {
    struct Group: Codable, Sendable, Equatable, Identifiable {
        let displayName: String
        let buckets: [Bucket]
        var id: String { displayName }
    }

    struct Bucket: Codable, Sendable, Equatable, Identifiable {
        let id: String
        let minutes: Int
        let remainingFraction: Double
        let resetsAt: Date

        var remainingPercent: Int {
            if remainingFraction == 1 { return 100 }
            if remainingFraction == 0 { return 0 }
            return min(99, max(1, Int((remainingFraction * 100).rounded())))
        }
    }

    let observedAt: Date
    let groups: [Group]
    enum Source: String, Codable, Sendable { case agy }
    let source: Source?

    init(observedAt: Date, groups: [Group], source: Source? = nil) {
        self.observedAt = observedAt
        self.groups = groups
        self.source = source
    }

    func menuBarPercent(bucketPrefix: String, now: Date) -> Int? {
        groups.flatMap(\.buckets)
            .filter { $0.id.hasPrefix(bucketPrefix) && $0.resetsAt > now }
            .map(\.remainingPercent)
            .min()
    }

    func histories(from snapshots: [Self], now: Date) -> [String: QuotaHistory] {
        let observations = snapshots.filter { $0.source == source }.flatMap { snapshot in
            snapshot.groups.flatMap(\.buckets).map { bucket in
                QuotaObservation(observedAt: snapshot.observedAt, limitID: bucket.id,
                    windowMinutes: bucket.minutes, usedPercent: 100 * (1 - bucket.remainingFraction),
                    resetsAt: bucket.resetsAt)
            }
        }
        var histories: [String: QuotaHistory] = [:]
        for bucket in groups.flatMap(\.buckets) {
            histories[bucket.id] = QuotaHistory(observations: observations, limitID: bucket.id,
                windowMinutes: bucket.minutes, now: now, preserveRecoveries: true)
        }
        return histories
    }

    static func decode(_ data: Data, now: Date = Date()) throws -> Self {
        let report = try JSONDecoder().decode(Report.self, from: data)
        guard report.status == "SUCCESS", report.numTurns == 0, report.command.name == "usage" else {
            throw AntigravityQuotaError.unavailable
        }
        let groups = report.command.data.groups.compactMap { group -> Group? in
            let buckets = group.buckets.compactMap { bucket -> Bucket? in
                guard bucket.disabled != true,
                      let fraction = bucket.remainingFraction,
                      (0...1).contains(fraction),
                      let resetTime = bucket.resetTime,
                      let reset = (try? Date(resetTime, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
                        ?? (try? Date(resetTime, strategy: .iso8601)) else { return nil }
                let minutes: Int
                switch bucket.window {
                case "5h": minutes = 300
                case "weekly": minutes = 10_080
                default: return nil
                }
                return Bucket(id: bucket.bucketId, minutes: minutes, remainingFraction: fraction, resetsAt: reset)
            }.sorted { $0.minutes < $1.minutes }
            return buckets.isEmpty ? nil : Group(displayName: group.displayName, buckets: buckets)
        }
        guard !groups.isEmpty else { throw AntigravityQuotaError.unavailable }
        return Self(observedAt: now, groups: groups, source: .agy)
    }

    private struct Report: Decodable {
        struct Command: Decodable {
            let name: String
            let data: Summary
        }
        let status: String
        let numTurns: Int
        let command: Command

        enum CodingKeys: String, CodingKey {
            case status, command
            case numTurns = "num_turns"
        }
    }

    private struct Summary: Decodable {
        let groups: [ModelGroup]
    }

    private struct ModelGroup: Decodable {
        let displayName: String
        let buckets: [RawBucket]

        enum CodingKeys: String, CodingKey {
            case displayName = "name"
            case buckets
        }
    }

    private struct RawBucket: Decodable {
        let bucketId: String
        let window: String?
        let remainingFraction: Double?
        let resetTime: String?
        let disabled: Bool?

        enum CodingKeys: String, CodingKey {
            case bucketId = "id"
            case window, disabled
            case remainingFraction = "remaining_fraction"
            case resetTime = "reset_time"
        }
    }
}

enum AntigravityQuotaError: Error, Equatable {
    case cliNotInstalled, timedOut, unavailable
}

struct AntigravityQuotaClient {
    func fetch() async throws -> AntigravityQuota {
        guard let executable = Self.executable() else { throw AntigravityQuotaError.cliNotInstalled }
        let worker = Task.detached(priority: .utility) {
            try Self.read(executable: executable)
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    private static func executable() -> URL? {
        let manager = FileManager.default
        let candidates = [
            manager.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/agy").path,
            "/opt/homebrew/bin/agy", "/usr/local/bin/agy"
        ]
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let search = path.split(separator: ":").filter { $0.hasPrefix("/") }.map { "\($0)/agy" }
        return (candidates + search).first(where: manager.isExecutableFile(atPath:))
            .map { URL(fileURLWithPath: $0) }
    }

    static func read(executable: URL, timeout: TimeInterval = 15) throws -> AntigravityQuota {
        let manager = FileManager.default
        let workspace = manager.temporaryDirectory.appendingPathComponent("matari-agy-\(UUID())", isDirectory: true)
        try manager.createDirectory(at: workspace, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: workspace) }

        let process = Process()
        let output = Pipe()
        process.executableURL = executable
        process.arguments = ["-p", "/usage", "--output-format", "json"]
        process.currentDirectoryURL = workspace
        var environment = ProcessInfo.processInfo.environment
        environment["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true"
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try Task.checkCancellation()
        do { try process.run() } catch { throw AntigravityQuotaError.unavailable }
        defer {
            if process.isRunning {
                process.terminate()
                let deadline = ProcessInfo.processInfo.systemUptime + 0.5
                while process.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
                    Thread.sleep(forTimeInterval: 0.01)
                }
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
            process.waitUntilExit()
            try? output.fileHandleForReading.close()
        }

        let descriptor = output.fileHandleForReading.fileDescriptor
        guard fcntl(descriptor, F_SETFL, O_NONBLOCK) != -1 else { throw AntigravityQuotaError.unavailable }
        var data = Data()
        var bytes = [UInt8](repeating: 0, count: 8192)
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while ProcessInfo.processInfo.systemUptime < deadline {
            try Task.checkCancellation()
            let isRunning = process.isRunning
            let count = Darwin.read(descriptor, &bytes, bytes.count)
            if count > 0 {
                data.append(contentsOf: bytes.prefix(count))
                guard data.count <= 1024 * 1024 else { throw AntigravityQuotaError.unavailable }
                continue
            }
            if count < 0 {
                if errno == EINTR { continue }
                guard errno == EAGAIN else { throw AntigravityQuotaError.unavailable }
            }
            if !isRunning {
                guard process.terminationStatus == 0 else { throw AntigravityQuotaError.unavailable }
                return try AntigravityQuota.decode(data)
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
        throw AntigravityQuotaError.timedOut
    }
}
