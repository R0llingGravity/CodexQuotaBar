import Foundation

struct UsageWindow: Equatable {
    let usedPercent: Int
    let windowDurationMinutes: Int?
    let resetsAt: Date?

    var remainingPercent: Int {
        max(0, min(100, 100 - usedPercent))
    }

    var label: String {
        guard let minutes = windowDurationMinutes else { return "用量窗口" }

        switch minutes {
        case 300:
            return "5 小时"
        case 1_440:
            return "每天"
        case 10_080:
            return "每周"
        case 43_200, 43_800, 44_640:
            return "每月"
        default:
            if minutes < 1_440, minutes.isMultiple(of: 60) {
                return "\(minutes / 60) 小时"
            }
            if minutes.isMultiple(of: 1_440) {
                return "\(minutes / 1_440) 天"
            }
            return "\(minutes) 分钟"
        }
    }

    var shortLabel: String {
        guard let minutes = windowDurationMinutes else { return "额度" }
        switch minutes {
        case 300: return "5h"
        case 1_440: return "日"
        case 10_080: return "周"
        case 43_200, 43_800, 44_640: return "月"
        default:
            if minutes < 1_440, minutes.isMultiple(of: 60) {
                return "\(minutes / 60)h"
            }
            return label
        }
    }
}

struct UsageSnapshot: Equatable {
    let windows: [UsageWindow]
    let planType: String?
    let fetchedAt: Date

    var fiveHourWindow: UsageWindow? {
        windows.first { $0.windowDurationMinutes == 300 }
    }

    var weeklyWindow: UsageWindow? {
        windows.first { $0.windowDurationMinutes == 10_080 }
    }

    var mostConstrainedWindow: UsageWindow? {
        windows.min {
            if $0.remainingPercent != $1.remainingPercent {
                return $0.remainingPercent < $1.remainingPercent
            }
            return ($0.windowDurationMinutes ?? .max) < ($1.windowDurationMinutes ?? .max)
        }
    }

    static func parse(response: [String: Any], now: Date = Date()) -> UsageSnapshot? {
        guard
            let result = response["result"] as? [String: Any],
            let limits = preferredLimits(from: result)
        else {
            return nil
        }

        let windows = ["primary", "secondary"].compactMap { key -> UsageWindow? in
            guard let raw = limits[key] as? [String: Any] else { return nil }
            guard let usedPercent = integer(raw["usedPercent"]) else { return nil }

            let duration = integer(raw["windowDurationMins"])
            let resetSeconds = integer64(raw["resetsAt"])
            let resetDate = resetSeconds.map { Date(timeIntervalSince1970: TimeInterval($0)) }

            return UsageWindow(
                usedPercent: usedPercent,
                windowDurationMinutes: duration,
                resetsAt: resetDate
            )
        }

        return UsageSnapshot(
            windows: windows,
            planType: limits["planType"] as? String,
            fetchedAt: now
        )
    }

    private static func preferredLimits(from result: [String: Any]) -> [String: Any]? {
        if let limits = result["rateLimits"] as? [String: Any] {
            return limits
        }

        guard let byID = result["rateLimitsByLimitId"] as? [String: Any] else {
            return nil
        }

        if let codex = byID["codex"] as? [String: Any] {
            return codex
        }

        return byID.values.compactMap { $0 as? [String: Any] }.first
    }

    private static func integer(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        if let value = value as? Int { return value }
        return nil
    }

    private static func integer64(_ value: Any?) -> Int64? {
        if let number = value as? NSNumber { return number.int64Value }
        if let value = value as? Int64 { return value }
        if let value = value as? Int { return Int64(value) }
        return nil
    }
}

enum CodexIconStyle: Int, CaseIterable {
    case sprout = 0
    case face = 1
    case lamp = 2

    var title: String {
        switch self {
        case .sprout: return "小草动画"
        case .face: return "Codex 表情"
        case .lamp: return "任务灯泡"
        }
    }
}

struct TaskActivitySnapshot: Equatable {
    let activeCount: Int
    let completedCount: Int

    static let idle = TaskActivitySnapshot(activeCount: 0, completedCount: 0)

    var totalCount: Int {
        activeCount + completedCount
    }

    var isWorking: Bool {
        activeCount > 0
    }

    var hasCompletedTasks: Bool {
        completedCount > 0
    }

    /// When work is still running, show how much of the observed batch has
    /// already finished (for example ½ or ⅔).
    var completedFraction: String? {
        guard isWorking, completedCount > 0, totalCount > 0 else { return nil }
        return Self.fractionText(numerator: completedCount, denominator: totalCount)
    }

    private static func fractionText(numerator: Int, denominator: Int) -> String {
        let numerator = max(0, numerator)
        let denominator = max(1, denominator)
        let divisor = greatestCommonDivisor(numerator, denominator)
        let reducedNumerator = numerator / max(1, divisor)
        let reducedDenominator = denominator / max(1, divisor)
        let glyphs: [String: String] = [
            "1/2": "½", "1/3": "⅓", "2/3": "⅔",
            "1/4": "¼", "3/4": "¾", "1/5": "⅕", "2/5": "⅖",
            "3/5": "⅗", "4/5": "⅘", "1/6": "⅙", "5/6": "⅚",
            "1/7": "⅐", "1/8": "⅛", "3/8": "⅜", "5/8": "⅝",
            "7/8": "⅞", "1/9": "⅑", "1/10": "⅒"
        ]
        return glyphs["\(reducedNumerator)/\(reducedDenominator)"]
            ?? "\(reducedNumerator)/\(reducedDenominator)"
    }

    private static func greatestCommonDivisor(_ lhs: Int, _ rhs: Int) -> Int {
        var a = abs(lhs)
        var b = abs(rhs)
        while b != 0 {
            let remainder = a % b
            a = b
            b = remainder
        }
        return max(1, a)
    }
}

enum UsageFormatting {
    static func resetDescription(for date: Date?, now: Date = Date()) -> String {
        guard let date else { return "重置时间未知" }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = .current
        formatter.dateFormat = Calendar.current.isDate(date, inSameDayAs: now)
            ? "今天 HH:mm"
            : "M月d日 HH:mm"

        return "\(formatter.string(from: date))（\(countdown(to: date, now: now))后）"
    }

    static func countdown(to date: Date?, now: Date = Date()) -> String {
        guard let date else { return "--" }
        let seconds = max(0, date.timeIntervalSince(now))

        if seconds < 60 { return "不到 1 分钟" }
        if seconds < 3_600 { return "\(max(1, Int(ceil(seconds / 60)))) 分钟" }
        if seconds < 172_800 { return "\(max(1, Int(ceil(seconds / 3_600)))) 小时" }
        return "\(max(1, Int(ceil(seconds / 86_400)))) 天"
    }

    static func compactCountdown(to date: Date?, now: Date = Date()) -> String {
        guard let date else { return "--" }
        let seconds = max(0, date.timeIntervalSince(now))
        if seconds < 3_600 { return "\(max(1, Int(ceil(seconds / 60))))分" }
        if seconds < 172_800 { return "\(max(1, Int(ceil(seconds / 3_600))))时" }
        return "\(max(1, Int(ceil(seconds / 86_400))))天" }

    /// Short reset countdown used in the menu bar status item.
    ///
    /// The five-hour window's label should describe the time remaining until
    /// the next reset instead of always saying "5h". Use the nearest whole
    /// unit for a compact, stable label, while keeping a positive countdown
    /// visible whenever the reset is still in the future.
    static func compactResetCountdown(to date: Date?, now: Date = Date()) -> String {
        guard let date else { return "--" }

        let seconds = max(0, date.timeIntervalSince(now))
        guard seconds > 0 else { return "0m" }

        if seconds < 3_600 {
            let minutes = max(
                1,
                Int((seconds / 60).rounded(.toNearestOrAwayFromZero))
            )
            // Keep the unit transition natural around the one-hour boundary.
            return minutes >= 60 ? "1h" : "\(minutes)m"
        }

        if seconds < 86_400 {
            let hours = max(
                1,
                Int((seconds / 3_600).rounded(.toNearestOrAwayFromZero))
            )
            return hours >= 24 ? "1d" : "\(hours)h"
        }

        let days = max(
            1,
            Int((seconds / 86_400).rounded(.toNearestOrAwayFromZero))
        )
        return "\(days)d"
    }

    static func progressBar(remainingPercent: Int) -> String {
        let filled = max(0, min(10, Int(round(Double(remainingPercent) / 10))))
        return String(repeating: "●", count: filled) + String(repeating: "○", count: 10 - filled)
    }

    static func planName(_ planType: String?) -> String? {
        guard let planType, !planType.isEmpty else { return nil }
        switch planType.lowercased() {
        case "free": return "Free"
        case "plus": return "Plus"
        case "pro": return "Pro"
        case "team": return "Team"
        case "business": return "Business"
        case "enterprise": return "Enterprise"
        case "edu": return "Edu"
        default: return planType
        }
    }
}
