import Foundation

/// 内置支持自动接入的服务商。
enum ProviderKind: String, Codable, CaseIterable, Identifiable {
    case claude, codex, gemini, antigravity, grok

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .claude: "Claude"
        case .codex: "ChatGPT / Codex"
        case .gemini: "Gemini"
        case .antigravity: "Antigravity"
        case .grok: "Grok"
        }
    }

    /// 菜单栏里默认显示的名称（可在设置里改）。
    var symbol: String {
        switch self {
        case .claude: "Claude"
        case .codex: "GPT"
        case .gemini: "Gemini"
        case .antigravity: "Antigravity"
        case .grok: "Grok"
        }
    }

    /// 彩色官方 Logo（Assets.xcassets）。
    var logoName: String { "logo-\(rawValue)" }

    /// 菜单栏用的单色模板版。
    var monoLogoName: String {
        switch self {
        case .claude: "logo-claude-mono"
        case .gemini: "logo-gemini-mono"
        case .antigravity: "logo-antigravity-mono"
        default: "logo-\(rawValue)"
        }
    }

    var dashboardURL: URL {
        switch self {
        case .claude: URL(string: "https://claude.ai/settings/usage")!
        case .codex: URL(string: "https://chatgpt.com/codex/settings/usage")!
        case .gemini: URL(string: "https://gemini.google.com/")!
        case .antigravity: URL(string: "https://antigravity.google/")!
        case .grok: URL(string: "https://grok.com/?_s=usage")!
        }
    }

    var autoSourceDescription: String {
        switch self {
        case .claude:
            String(localized: "读取 Claude Code 登录凭据，显示剩余额度和本地 Token 统计。")
        case .codex:
            String(localized: "读取 Codex CLI 登录凭据（~/.codex/auth.json），调用 ChatGPT 用量接口；失败时回退到本地会话日志里的最近一次额度快照。Token 统计来自 ~/.codex/sessions。")
        case .gemini:
            String(localized: "读取 Gemini CLI 登录凭据（~/.gemini/oauth_creds.json），调用 Code Assist 额度接口，按 Pro / Flash / Flash Lite 显示每日剩余额度。令牌过期时请运行 Gemini CLI 刷新登录。")
        case .antigravity:
            String(localized: "自动连接本机已登录的 Antigravity 2.x，按模型组显示 5 小时和每周额度及重置时间。请保持 Antigravity 运行；App Store 版需先授权读取个人文件夹。")
        case .grok:
            String(localized: "读取 Grok CLI 登录凭据（~/.grok/auth.json），调用 Grok 计费接口获取周期额度。")
        }
    }

    var sourceModes: [SourceMode] { self == .antigravity ? [.auto, .off] : SourceMode.allCases }

    var manualCredentialHint: String {
        switch self {
        case .claude:
            String(localized: "粘贴 claude.ai 的 sessionKey Cookie（sk-ant-sid…），或 OAuth 访问令牌（sk-ant-oat…）。")
        case .codex:
            String(localized: "粘贴 ChatGPT 访问令牌（Bearer token，可在 chatgpt.com/api/auth/session 的 accessToken 字段找到）。")
        case .gemini:
            String(localized: "粘贴 Google OAuth 访问令牌（ya29…，~/.gemini/oauth_creds.json 中的 access_token，约 1 小时过期）。")
        case .antigravity:
            String(localized: "Antigravity 使用本机登录，请选择自动接入")
        case .grok:
            String(localized: "粘贴 Grok 的 Bearer 令牌（~/.grok/auth.json 中的 key 字段）。")
        }
    }
}

struct UsageWindow: Identifiable, Hashable, Codable {
    var id: String { stableID ?? label }
    var label: String
    /// 0–100
    var usedPercent: Double
    var resetsAt: Date?
    var windowSeconds: Int?
    /// 服务商返回的稳定额度桶 ID；用于多模型组同步，避免排序变化时混淆模型组。
    var stableID: String? = nil

    var remainingPercent: Double { max(0, min(100, 100 - usedPercent)) }

    /// 5 小时这类短窗口（≤ 1 天）。
    var isShort: Bool { (windowSeconds ?? 0) > 0 && (windowSeconds ?? 0) <= 86_400 }

    static func label(forSeconds seconds: Int?) -> String {
        guard let s = seconds, s > 0 else { return String(localized: "额度") }
        switch s {
        case 18_000: return String(localized: "5 小时")
        case 86_400: return String(localized: "每天")
        case 604_800: return String(localized: "每周")
        case 2_419_200...2_678_400: return String(localized: "每月")
        default:
            if s < 86_400 { return String(localized: "\(Int((Double(s) / 3600).rounded())) 小时") }
            return String(localized: "\(Int((Double(s) / 86_400).rounded())) 天")
        }
    }
}

struct TokenBucket: Codable, Hashable {
    var input = 0
    var output = 0
    var cacheRead = 0
    var cacheWrite = 0

    var total: Int { input + output + cacheRead + cacheWrite }
    var isEmpty: Bool { total == 0 }

    static func + (a: TokenBucket, b: TokenBucket) -> TokenBucket {
        TokenBucket(input: a.input + b.input, output: a.output + b.output,
                    cacheRead: a.cacheRead + b.cacheRead, cacheWrite: a.cacheWrite + b.cacheWrite)
    }

    static func += (a: inout TokenBucket, b: TokenBucket) { a = a + b }
}

enum TokenPeriod: CaseIterable {
    case fiveHour, today, week

    var title: String {
        switch self {
        case .fiveHour: String(localized: "5 小时")
        case .today: String(localized: "今日")
        case .week: String(localized: "近 7 天")
        }
    }
}

struct TokenPeriodUsage: Hashable {
    var tokens = TokenBucket()
    var byModel: [String: TokenBucket] = [:]

    mutating func add(_ bucket: TokenBucket, model: String) {
        tokens += bucket
        byModel[model, default: TokenBucket()] += bucket
    }

    var rankedModels: [(model: String, tokens: TokenBucket)] {
        byModel.sorted {
            $0.value.total == $1.value.total ? $0.key < $1.key : $0.value.total > $1.value.total
        }.map { ($0.key, $0.value) }
    }
}

struct TokenStats: Hashable {
    var fiveHour = TokenPeriodUsage()
    var today = TokenPeriodUsage()
    var week = TokenPeriodUsage()

    var isEmpty: Bool { fiveHour.tokens.isEmpty && today.tokens.isEmpty && week.tokens.isEmpty }

    subscript(period: TokenPeriod) -> TokenPeriodUsage {
        switch period {
        case .fiveHour: fiveHour
        case .today: today
        case .week: week
        }
    }
}

struct ProviderSnapshot: Identifiable {
    var id: String
    var name: String
    var symbol: String
    var kind: ProviderKind?
    var plan: String?
    var account: String?
    var source: String
    var windows: [UsageWindow] = []
    var extras: [String] = []
    var tokens: TokenStats?
    var error: String?
    var updatedAt = Date()
    var showInMenuBar = true

    /// 菜单栏顶部那根细条：短窗口（5 小时）。
    var shortWindow: UsageWindow? { windows.first(where: \.isShort) }
    /// 菜单栏底部那根细条：第一个长窗口（每周）。
    var longWindow: UsageWindow? { windows.first(where: { !$0.isShort }) }
    /// 所有窗口里剩余最少的那一个，决定百分比文字和颜色。
    var tightestWindow: UsageWindow? { windows.min(by: { $0.remainingPercent < $1.remainingPercent }) }
}

struct ProviderError: LocalizedError {
    var message: String
    /// 凭据失效（401/403），区别于网络抖动。
    var isAuth = false
    init(_ message: String, isAuth: Bool = false) {
        self.message = message
        self.isAuth = isAuth
    }
    var errorDescription: String? { message }
}
