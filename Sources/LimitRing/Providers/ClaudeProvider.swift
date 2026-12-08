import Foundation

/// Claude：OAuth 用量接口（Claude Code 凭据）或 claude.ai 网页接口（sessionKey Cookie）。
enum ClaudeProvider {
    private struct Credentials {
        var accessToken: String
        var expiresAt: Date?
        var subscriptionType: String?
        var rateLimitTier: String?
    }

    private static let userAgent = "claude-cli/2.1.0 (external, cli)"
    private static let browserUA =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    /// 进程内缓存，避免每次刷新都读钥匙串。
    @MainActor private static var cached: Credentials?
    @MainActor private static var cachedEmail: [String: String] = [:]

    @MainActor
    static func fetch(config: ProviderConfig, manualSecret: String?) async -> ProviderSnapshot {
        var snap = ProviderSnapshot(id: ProviderKind.claude.rawValue, name: "Claude", symbol: ProviderKind.claude.symbol,
                                    kind: .claude, source: "", showInMenuBar: config.showInMenuBar)
        do {
            if config.mode == .manual {
                guard let secret = manualSecret, !secret.isEmpty else {
                    throw ProviderError(String(localized: "尚未填写手动凭据，请到 设置 → 服务商 中填写"))
                }
                if secret.hasPrefix("sk-ant-oat") {
                    snap.source = String(localized: "手动 · OAuth 令牌")
                    try await fillFromOAuth(&snap, token: secret)
                } else {
                    snap.source = String(localized: "手动 · claude.ai 网页")
                    try await fillFromWeb(&snap, sessionKey: secret)
                }
            } else {
                try await fillAuto(&snap)
            }
        } catch {
            snap.error = error.localizedDescription
        }
        return snap
    }

    @MainActor
    private static func fillAuto(_ snap: inout ProviderSnapshot) async throws {
        let creds = try loadCredentials()
        snap.plan = planName(creds)
        if let expiry = creds.expiresAt, expiry < Date() {
            cached = nil
            throw ProviderError(String(localized: "Claude Code 登录令牌已过期，运行一次 claude 即可自动刷新"))
        }
        snap.source = String(localized: "自动 · Claude Code 凭据")
        do {
            try await fillFromOAuth(&snap, token: creds.accessToken)
        } catch {
            cached = nil
            throw error
        }
    }

    // MARK: - 凭据

    private static var credentialsURL: URL {
        let configDir = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"]
            .map { URL(fileURLWithPath: $0) } ?? FileManager.default.home.appendingPathComponent(".claude")
        return configDir.appendingPathComponent(".credentials.json")
    }

    static var hasLocalCredentials: Bool {
        if let data = try? Data(contentsOf: credentialsURL) { return (try? decodeCredentials(data)) != nil }
        #if APPSTORE
        return false
        #else
        return Keychain.contains(service: "Claude Code-credentials")
        #endif
    }

    @MainActor
    private static func loadCredentials() throws -> Credentials {
        if let cached, (cached.expiresAt ?? .distantFuture) > Date() { return cached }
        #if APPSTORE
        let data = try? Data(contentsOf: credentialsURL) // 沙盒内无法读取其他应用的钥匙串项
        #else
        let data = (try? Data(contentsOf: credentialsURL)) ?? Keychain.read(service: "Claude Code-credentials")
        #endif
        guard let data else {
            throw ProviderError(String(localized: "没有找到 Claude Code 登录凭据（请先用 claude 登录，或在钥匙串授权弹窗中选择“始终允许”）"))
        }
        let creds = try decodeCredentials(data)
        cached = creds
        return creds
    }

    private static func decodeCredentials(_ data: Data) throws -> Credentials {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let oauth = JSON.dict(root["claudeAiOauth"]),
              let token = JSON.string(oauth["accessToken"])
        else {
            throw ProviderError(String(localized: "Claude Code 凭据格式无法识别"))
        }
        return Credentials(accessToken: token, expiresAt: Dates.parse(oauth["expiresAt"]),
                           subscriptionType: JSON.string(oauth["subscriptionType"]),
                           rateLimitTier: JSON.string(oauth["rateLimitTier"]))
    }

    private static func planName(_ c: Credentials) -> String? {
        // rateLimitTier 形如 default_claude_max_20x
        if let tier = c.rateLimitTier?.lowercased(), let r = tier.range(of: "max_") {
            return "Max " + tier[r.upperBound...]
        }
        return Format.plan(c.subscriptionType)
    }

    // MARK: - OAuth 接口

    @MainActor
    private static func fillFromOAuth(_ snap: inout ProviderSnapshot, token: String) async throws {
        let headers = [
            "Authorization": "Bearer \(token)",
            "anthropic-beta": "oauth-2025-04-20",
            "Accept": "application/json",
            "User-Agent": userAgent,
        ]
        let json = try await HTTP.json(URL(string: "https://api.anthropic.com/api/oauth/usage")!, headers: headers)
        apply(json, to: &snap)

        if let email = cachedEmail[token] {
            snap.account = email
        } else if let profile = try? await HTTP.json(URL(string: "https://api.anthropic.com/api/oauth/profile")!,
                                                      headers: headers) as? [String: Any],
            let email = JSON.string(JSON.dict(profile["account"])?["email_address"] ?? JSON.dict(profile["account"])?["email"])
        {
            cachedEmail[token] = email
            snap.account = email
        }
    }

    // MARK: - claude.ai 网页接口

    private static func fillFromWeb(_ snap: inout ProviderSnapshot, sessionKey raw: String) async throws {
        let key = raw.hasPrefix("sessionKey=") ? String(raw.dropFirst("sessionKey=".count)) : raw
        let headers = [
            "Cookie": "sessionKey=\(key)",
            "Accept": "application/json",
            "User-Agent": browserUA,
        ]
        let orgs = try await HTTP.json(URL(string: "https://claude.ai/api/organizations")!, headers: headers)
        guard let list = orgs as? [[String: Any]], !list.isEmpty else { throw ProviderError(String(localized: "未找到 claude.ai 组织")) }
        let org = list.first { ($0["capabilities"] as? [String])?.contains("chat") == true } ?? list[0]
        guard let orgId = JSON.string(org["uuid"]) else { throw ProviderError(String(localized: "组织 ID 缺失")) }
        // 个人账号的组织名是 “<邮箱>'s Organization”，只显示邮箱。
        snap.account = JSON.string(org["name"]).map { name in
            name.hasSuffix("'s Organization") && name.contains("@") ? String(name.dropLast("'s Organization".count)) : name
        }
        let caps = (org["capabilities"] as? [String]) ?? []
        if snap.plan == nil {
            snap.plan = caps.contains("claude_max") ? "Max" : caps.contains("claude_pro") ? "Pro" : nil
        }
        let json = try await HTTP.json(URL(string: "https://claude.ai/api/organizations/\(orgId)/usage")!, headers: headers)
        apply(json, to: &snap)
    }

    // MARK: - 解析

    /// 两个接口返回同一结构：five_hour / seven_day / seven_day_opus … + extra_usage。
    private static func apply(_ json: Any, to snap: inout ProviderSnapshot) {
        guard let root = json as? [String: Any] else { return }
        var windows: [UsageWindow] = []

        func window(_ key: String, label: String, seconds: Int) {
            guard let w = JSON.dict(root[key]), let util = JSON.double(w["utilization"]) else { return }
            windows.append(UsageWindow(label: label, usedPercent: util, resetsAt: Dates.parse(w["resets_at"]),
                                       windowSeconds: seconds))
        }
        window("five_hour", label: String(localized: "5 小时"), seconds: 18_000)
        window("seven_day", label: String(localized: "每周 · 全部模型"), seconds: 604_800)
        // 其余 seven_day_xxx（Opus / Sonnet / …），只展示有数据的。
        let skip: Set<String> = ["seven_day", "seven_day_oauth_apps"]
        for key in root.keys.sorted() where key.hasPrefix("seven_day_") && !skip.contains(key) {
            let name = key.dropFirst("seven_day_".count).split(separator: "_").map(\.capitalized).joined(separator: " ")
            window(key, label: String(localized: "每周 · \(name)"), seconds: 604_800)
        }
        snap.windows = windows

        if let extra = JSON.dict(root["extra_usage"]), extra["is_enabled"] as? Bool == true {
            let used = (JSON.double(extra["used_credits"]) ?? 0) / 100
            if let limit = JSON.double(extra["monthly_limit"]), limit > 0 {
                snap.extras.append(String(localized: "额外用量 $\(String(format: "%.2f", used)) / $\(String(format: "%.0f", limit / 100))（本月）"))
            } else {
                snap.extras.append(String(localized: "额外用量 $\(String(format: "%.2f", used))（本月）"))
            }
        }
    }
}
