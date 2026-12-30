import Foundation

public enum MenuBarIndicator: Sendable, Equatable {
    case loading
    case percentages([Int])
    case unavailable
    case error
}

public struct UsagePresentation: Sendable, Equatable {
    public let menuBarIndicator: MenuBarIndicator
    public let footerText: String

    public init(menuBarIndicator: MenuBarIndicator, footerText: String) {
        self.menuBarIndicator = menuBarIndicator
        self.footerText = footerText
    }

    public static func make(snapshot: UsageSnapshot, isLoading: Bool, now: Date = Date()) -> UsagePresentation {
        let currentPercentages = snapshot.buckets
            .filter { $0.status == .current }
            .compactMap(\.remainingPercent)

        let indicator: MenuBarIndicator
        if isLoading, snapshot.lastQuotaObservation == nil {
            indicator = .loading
        } else {
            switch snapshot.state {
            case .noSessionDirectory, .inaccessiblePath, .readError:
                indicator = .error
            default:
                indicator = currentPercentages.isEmpty ? .unavailable : .percentages(currentPercentages)
            }
        }

        return UsagePresentation(
            menuBarIndicator: indicator,
            footerText: lastUpdatedText(snapshot.lastQuotaObservation, now: now)
        )
    }

    public static func lastUpdatedText(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return "마지막 갱신 –" }
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 60 { return "방금 전 갱신" }
        if seconds < 3_600 { return "\(seconds / 60)분 전 갱신" }
        if seconds < 86_400 { return "\(seconds / 3_600)시간 전 · Codex 비활성" }
        return "\(seconds / 86_400)일 전 · Codex 비활성"
    }

    public enum QuotaWarning: Sendable {
        case normal, caution, danger
    }

    public static func quotaWarning(remaining: Int, timePercent: Int) -> QuotaWarning {
        let deficit = timePercent - remaining
        if remaining <= 10 || deficit > 5 { return .danger }
        if remaining <= 20 || deficit > 0 { return .caution }
        return .normal
    }

    public static func remainingTime(until date: Date, windowMinutes: Int, now: Date) -> (text: String, percent: Int) {
        let interval = max(0, date.timeIntervalSince(now))
        let percent = Int(min(100, interval / (Double(windowMinutes) * 60) * 100).rounded())
        let seconds = Int(interval)
        let days = seconds / 86_400
        let hours = (seconds % 86_400) / 3_600
        let minutes = (seconds % 3_600) / 60
        let duration: String
        if days > 0 {
            duration = hours == 0 ? "\(days)일" : "\(days)일 \(hours)시간"
        } else if hours > 0 {
            duration = minutes == 0 ? "\(hours)시간" : "\(hours)시간 \(minutes)분"
        } else {
            duration = "\(minutes)분"
        }
        return ("\(duration) (\(percent)%)", percent)
    }

    public static func resetExpiryRemainingText(_ date: Date?, now: Date) -> String {
        guard let date else { return "확인 불가" }
        let interval = date.timeIntervalSince(now)
        guard interval.isFinite, interval < Double(Int.max) else { return "확인 불가" }
        guard interval > 0 else { return "만료됨" }
        guard interval >= 60 else { return "1분 미만 남음" }
        let seconds = Int(interval)
        let days = seconds / 86_400
        let hours = (seconds % 86_400) / 3_600
        let minutes = (seconds % 3_600) / 60
        if days > 0 { return "\(days)일 \(hours)시간 남음" }
        if hours > 0 { return "\(hours)시간 \(minutes)분 남음" }
        return "\(minutes)분 남음"
    }
}
