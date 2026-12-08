import SwiftUI

/// App 总览卡和主屏小组件共用的深蓝底色。
enum QuotaPalette {
    static let night = LinearGradient(
        colors: [Color(red: 0.11, green: 0.13, blue: 0.24), Color(red: 0.04, green: 0.05, blue: 0.11)],
        startPoint: .topLeading, endPoint: .bottomTrailing)
}

/// 按剩余量着色：绿（> 50%）/ 黄（20–50%）/ 红（< 20%）。Mac 和 iPhone 共用。
/// 充足时 5 小时等短窗口用亮绿、每周等长窗口用深绿，一眼分清内外圈；
/// 偏少和告急时两者都用同一套黄 / 红，提醒优先于区分。
enum QuotaLevel {
    case plenty, medium, low

    init(remaining: Double) {
        self = remaining > 50 ? .plenty : remaining >= 20 ? .medium : .low
    }

    var color: Color { color(weekly: false) }

    func color(weekly: Bool) -> Color {
        switch self {
        case .plenty: weekly ? Color(red: 0.22, green: 0.74, blue: 0.43) : Color(red: 0.28, green: 0.84, blue: 0.47)
        case .medium: Color(red: 1.00, green: 0.72, blue: 0.10)
        case .low: Color(red: 1.00, green: 0.27, blue: 0.23)
        }
    }
}

extension ProviderUsage {
    /// 服务商品牌色，用于图标徽章。
    var accent: Color {
        switch id {
        case "claude": Color(red: 0.85, green: 0.47, blue: 0.34)
        case "codex": Color(red: 0.06, green: 0.64, blue: 0.50)
        case "grok": Color(red: 0.45, green: 0.45, blue: 0.52)
        case "gemini": Color(red: 0.34, green: 0.52, blue: 0.82)
        case "glm": Color(red: 0.24, green: 0.40, blue: 0.95)
        case "kimi": Color(red: 0.47, green: 0.49, blue: 0.58)
        case "deepseek": Color(red: 0.30, green: 0.42, blue: 0.99)
        case "qwen": Color(red: 0.42, green: 0.32, blue: 0.95)
        default: Color(red: 0.40, green: 0.48, blue: 0.95)
        }
    }
}

enum QuotaFormat {
    static func percent(_ v: Double) -> String { "\(Int(v.rounded()))%" }

    /// Token 数：22.5M、929.4K、1.20B。
    static func tokens(_ n: Int) -> String {
        let v = Double(n)
        switch v {
        case 1e9...: return String(format: "%.2fB", v / 1e9)
        case 1e6...: return String(format: "%.1fM", v / 1e6)
        case 1e3...: return String(format: "%.1fK", v / 1e3)
        default: return "\(n)"
        }
    }

    /// “1 小时 20 分”“2 天 3 小时”“12 分钟”
    static func duration(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        let d = s / 86_400, h = (s % 86_400) / 3600, m = (s % 3600) / 60
        if d > 0 { return h > 0 ? String(localized: "\(d) 天 \(h) 小时") : String(localized: "\(d) 天") }
        if h > 0 { return m > 0 ? String(localized: "\(h) 小时 \(m) 分") : String(localized: "\(h) 小时") }
        return String(localized: "\(max(m, 1)) 分钟")
    }

    static func countdown(to date: Date?, now: Date = Date()) -> String {
        guard let date else { return String(localized: "重置时间未知") }
        let s = date.timeIntervalSince(now)
        return s <= 0 ? String(localized: "即将重置") : String(localized: "\(duration(s))后重置")
    }

    /// 紧凑版：“1h20m”“2d3h”，用于小组件。
    static func compactCountdown(to date: Date?, now: Date = Date()) -> String {
        guard let date else { return "—" }
        let s = max(0, Int(date.timeIntervalSince(now)))
        let d = s / 86_400, h = (s % 86_400) / 3600, m = (s % 3600) / 60
        if d > 0 { return "\(d)d\(h)h" }
        if h > 0 { return "\(h)h\(m)m" }
        return "\(max(m, 1))m"
    }

    static func ago(_ date: Date, now: Date = Date()) -> String {
        let s = Int(now.timeIntervalSince(date))
        if s < 60 { return String(localized: "刚刚") }
        if s < 3600 { return String(localized: "\(s / 60) 分钟前") }
        if s < 86_400 { return String(localized: "\(s / 3600) 小时前") }
        return String(localized: "\(s / 86_400) 天前")
    }

    static let staleAfter: TimeInterval = 3600
}

enum QuotaReminder {
    /// 剩余很多且快要重置时提醒“抓紧用”：5 小时窗口剩 ≥ 50% 且 2 小时内重置，
    /// 或每周窗口剩 ≥ 40% 且 1 天内重置。
    /// compact 去掉“额度”和“抓紧用”，用于 App 总览卡里的一行提示。
    static func message(for provider: ProviderUsage, now: Date = Date(), compact: Bool = false) -> String? {
        if let w = provider.shortWindow, let reset = w.resetsAt {
            let left = reset.timeIntervalSince(now)
            if left > 0, left <= 2 * 3600, w.remainingPercent >= 50 { return text(w, left: left, compact: compact) }
        }
        if let w = provider.longWindow, let reset = w.resetsAt {
            let left = reset.timeIntervalSince(now)
            if left > 0, left <= 86_400, w.remainingPercent >= 40 { return text(w, left: left, compact: compact) }
        }
        return nil
    }

    private static func text(_ w: QuotaWindow, left: TimeInterval, compact: Bool) -> String {
        let label = w.shortLabel, percent = QuotaFormat.percent(w.remainingPercent), time = QuotaFormat.duration(left)
        return compact ? String(localized: "\(label)还剩 \(percent)，\(time)后重置")
                       : String(localized: "\(label)额度还剩 \(percent)，\(time)后重置，抓紧用")
    }
}
