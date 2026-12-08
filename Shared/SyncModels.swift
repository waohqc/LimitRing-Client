import Foundation

/// GET /api/v1/snapshot 的响应（schemaVersion 1，见 Server/README.md）。
struct SnapshotResponse: Codable, Equatable {
    var serverTime: Date?
    var devices: [DeviceSnapshot]
    var entitlement: Entitlement?
}

// MARK: - 账户

/// 订阅状态（服务器校验 App Store 交易后得出）。
struct Entitlement: Codable, Equatable {
    var active: Bool
    var productId: String?
    var expiresAt: Date?

    /// 曾经订阅过、现在已到期（区别于从没订阅）。
    var isExpired: Bool { !active && expiresAt != nil }

    /// 兑换码开通的固定时长：不是 App Store 订阅，到期就停，不会续费。
    var isRedeemed: Bool { productId?.hasPrefix("guozhi.") == true }
}

struct AccountUser: Codable, Equatable {
    var id: String
    var email: String?
}

struct MeResponse: Codable, Equatable {
    var user: AccountUser
    var entitlement: Entitlement
}

struct AuthResponse: Codable {
    var token: String
    var user: AccountUser
    var entitlement: Entitlement
}

struct DeviceSnapshot: Codable, Equatable, Identifiable {
    var deviceId: String
    var deviceName: String?
    var capturedAt: Date
    var receivedAt: Date?
    var providers: [ProviderUsage]

    var id: String { deviceId }
    var displayName: String { deviceName?.isEmpty == false ? deviceName! : "Mac" }
    /// 数据实际采集时间（Mac 端刷新时间）。
    var updatedAt: Date { capturedAt }
}

struct ProviderUsage: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    /// 账号（邮箱或组织名）；1.0.0 的 Mac 上传的是打码后的，更早的版本不上传。
    var account: String?
    var plan: String?
    var error: String?
    var windows: [QuotaWindow]
    /// 以下由新版 Mac 上传，旧版没有：数据来源（“自动 · Claude Code”）、附加说明、Token 用量。
    var source: String?
    var extras: [String]?
    var tokens: TokenSummary?

    /// 详情卡片名字下面的一行：账号 · 来源（没有来源时用套餐）。
    var accountLine: String? {
        let parts = [account, source ?? plan].compactMap { $0?.isEmpty == false ? $0 : nil }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// 左边大环：5 小时这类短窗口。
    var shortWindow: QuotaWindow? { windows.first { $0.id == "fiveHour" } ?? windows.first(where: \.isShort) }
    /// 右边小环：每周这类长窗口。
    var longWindow: QuotaWindow? { windows.first { $0.id == "weekly" } ?? windows.first { !$0.isShort } }
    /// 主显示窗口：有 5 小时就用 5 小时，否则用每周。
    var primaryWindow: QuotaWindow? { shortWindow ?? longWindow }
    var tightestWindow: QuotaWindow? { windows.min { $0.remainingPercent < $1.remainingPercent } }

    /// 官方 Logo 资源名；template 表示单色、随深浅色变化。
    var logo: (name: String, template: Bool)? {
        switch id {
        case "claude": ("logo-claude", false)
        case "codex": ("logo-codex", true)
        case "grok": ("logo-grok", true)
        case "gemini": ("logo-gemini", false)
        case "antigravity": ("logo-antigravity", false)
        default: nil
        }
    }

    var symbolName: String {
        switch id {
        case "claude": "sparkle"
        case "codex": "chevron.left.forwardslash.chevron.right"
        case "grok": "bolt.fill"
        case "gemini": "sparkle"
        case "antigravity": "a.circle.fill"
        case "glm": "brain.head.profile"
        case "kimi": "moon.stars.fill"
        case "deepseek": "fish.fill"
        case "qwen": "cloud.fill"
        default: "gauge.with.dots.needle.50percent"
        }
    }

    /// 把已经过了重置时间的窗口视为已清零（小组件的未来条目、离线缓存都会用到）。
    func asOf(_ date: Date) -> ProviderUsage {
        var copy = self
        copy.windows = windows.map { $0.asOf(date) }
        return copy
    }
}

/// Mac 从本机日志统计的 Token 用量。
struct TokenSummary: Codable, Equatable {
    struct Bucket: Codable, Equatable {
        var input = 0
        var output = 0
        var cacheRead = 0
        var cacheWrite = 0
        var total: Int { input + output + cacheRead + cacheWrite }
    }

    struct ModelUsage: Codable, Equatable {
        var model: String
        var tokens: Bucket
    }

    var fiveHour = Bucket()
    var today = Bucket()
    var week = Bucket()
    var weekByModel: [ModelUsage]?
}

struct QuotaWindow: Codable, Equatable, Identifiable {
    var id: String
    var label: String
    /// 0–100 已用百分比。
    var usedPercent: Double
    var resetsAt: Date?
    var windowSeconds: Int?

    var remainingPercent: Double { max(0, min(100, 100 - usedPercent)) }
    var isShort: Bool {
        if id == "fiveHour" { return true }
        guard let s = windowSeconds, s > 0 else { return false }
        return s <= 86_400
    }

    /// 环旁边的短标签。
    var shortLabel: String {
        if id == "fiveHour" { return String(localized: "5 小时") }
        if id == "weekly" { return String(localized: "每周") }
        return label
    }

    /// 详情里的完整标签：标签由 Mac 按它的语言生成，常见的几种按本机语言重新翻译。
    var displayLabel: String {
        id == "fiveHour" ? String(localized: "5 小时") : String(localized: String.LocalizationValue(label))
    }

    func asOf(_ date: Date) -> QuotaWindow {
        guard let reset = resetsAt, reset <= date else { return self }
        var copy = self
        copy.usedPercent = 0
        if let s = windowSeconds, s > 0 {
            var next = reset
            while next <= date { next.addTimeInterval(TimeInterval(s)) }
            copy.resetsAt = next
        } else {
            copy.resetsAt = nil
        }
        return copy
    }
}

extension SnapshotResponse {
    /// 服务器日期可能带毫秒（receivedAt）也可能带时区偏移（capturedAt）。
    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { d in
            let raw = try d.singleValueContainer().decode(String.self)
            if let date = ISODate.parse(raw) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: d.codingPath, debugDescription: "bad date \(raw)"))
        }
        return decoder
    }()

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, e in
            var c = e.singleValueContainer()
            try c.encode(ISODate.format(date))
        }
        return encoder
    }()

    static func decode(_ data: Data) throws -> SnapshotResponse {
        try decoder.decode(SnapshotResponse.self, from: data)
    }

    func encoded() throws -> Data { try Self.encoder.encode(self) }

    /// 默认显示最新的那台 Mac。
    var latestDevice: DeviceSnapshot? { devices.max { $0.capturedAt < $1.capturedAt } }
}

enum ISODate {
    private static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let plain = ISO8601DateFormatter()

    static func parse(_ s: String) -> Date? { fractional.date(from: s) ?? plain.date(from: s) }
    static func format(_ d: Date) -> String { fractional.string(from: d) }
}

// MARK: - 中国大陆版

/// 中国大陆 App Store 的版本：示例数据（未订阅时的预览、小组件库预览）换成国产模型，
/// 首次打开的介绍文字不点名第三方模型；用户自己同步的真实数据照常显示。
/// 判断依据是 App Store 店面（iOS App 启动时写入 App Group，小组件读同一个值）；还没取到时按系统地区。
enum RegionPolicy {
    static let storefrontKey = "region.storefront"

    // The Mac app and widget share the storefront, independently of the iPhone cache.
    static let macStorefrontKey = "region.macStorefront"
    static var macManualOnly: Bool {
        #if os(macOS) && APPSTORE
        #if DEBUG
        if let testCode = ProcessInfo.processInfo.environment["LIMITRING_STOREFRONT"] {
            return testCode == "CHN" || testCode.isEmpty
        }
        #endif
        switch SyncStore.defaults.string(forKey: macStorefrontKey) {
        case nil, "", "CHN": return true
        default: return false
        }
        #else
        return false
        #endif
    }

    static var isChinaStorefront: Bool {
        #if os(iOS)
        if let code = SyncStore.defaults.string(forKey: storefrontKey) { return code == "CHN" }
        return Locale.current.region?.identifier == "CN"
        #else
        return macManualOnly
        #endif
    }
}

/// 示例数据（虚构，仅用于预览）。
enum SampleProviders {
    private static func w(_ id: String, _ label: String, used: Double, in seconds: TimeInterval, window: Int, now: Date) -> QuotaWindow {
        QuotaWindow(id: id, label: label, usedPercent: used, resetsAt: now.addingTimeInterval(seconds), windowSeconds: window)
    }

    private static func t(_ input: Int, _ output: Int, _ read: Int, _ write: Int) -> TokenSummary.Bucket {
        .init(input: input, output: output, cacheRead: read, cacheWrite: write)
    }

    /// 中国大陆版的示例：国产模型，均为手动录入。
    static func china(now: Date) -> [ProviderUsage] {
        let manual = String(localized: "手动录入")
        var list = [
            ProviderUsage(id: "glm", name: "GLM", account: "alex@example.com", plan: "Coding Pro", error: nil, windows: [
                w("fiveHour", String(localized: "5 小时"), used: 18, in: 64 * 60, window: 18_000, now: now),
                w("weekly", String(localized: "每周"), used: 46, in: 55 * 3600, window: 604_800, now: now),
            ]),
            ProviderUsage(id: "kimi", name: "Kimi", account: "alex.work@example.com", plan: "Coding", error: nil, windows: [
                w("fiveHour", String(localized: "5 小时"), used: 63, in: 159 * 60, window: 18_000, now: now),
                w("weekly", String(localized: "每周"), used: 34, in: 116 * 3600, window: 604_800, now: now),
            ]),
            ProviderUsage(id: "deepseek", name: "DeepSeek", account: "alex@example.com", plan: "API", error: nil, windows: [
                w("credits", String(localized: "本月 Credits"), used: 40, in: 9 * 86400, window: 2_592_000, now: now),
            ]),
            ProviderUsage(id: "qwen", name: "通义千问", error: nil, windows: [
                w("daily", String(localized: "每天"), used: 86, in: 19 * 3600, window: 86_400, now: now),
            ]),
            ProviderUsage(id: "trae", name: "Trae", error: nil, windows: [
                w("monthly", String(localized: "本月请求"), used: 52, in: 12 * 86400, window: 2_592_000, now: now),
            ]),
        ]
        for i in list.indices { list[i].source = manual }
        list[0].tokens = TokenSummary(fiveHour: t(310_000, 92_000, 21_400_000, 680_000), today: t(1_200_000, 410_000, 86_300_000, 2_100_000),
                                      week: t(6_800_000, 2_300_000, 452_000_000, 11_500_000),
                                      weekByModel: [.init(model: "glm-4.6", tokens: t(4_100_000, 1_500_000, 301_000_000, 7_900_000)),
                                                    .init(model: "glm-4.5-air", tokens: t(2_700_000, 800_000, 151_000_000, 3_600_000))])
        list[1].tokens = TokenSummary(fiveHour: t(2_100_000, 190_000, 51_800_000, 0), today: t(3_400_000, 320_000, 88_000_000, 0),
                                      week: t(19_600_000, 1_700_000, 684_700_000, 0),
                                      weekByModel: [.init(model: "kimi-k2", tokens: t(19_600_000, 1_700_000, 684_700_000, 0))])
        return list
    }
}
