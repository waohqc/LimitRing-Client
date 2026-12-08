import Foundation

/// ChatGPT / Codex：chatgpt.com/backend-api/wham/usage，凭据来自 ~/.codex/auth.json。
enum CodexProvider {
    static var codexHome: URL {
        ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.home.appendingPathComponent(".codex")
    }

    static var hasLocalCredentials: Bool { (try? loadAuth()) != nil }

    // Personal ChatGPT Pro tier names, keyed by the plan identifier reported by Codex.
    static func planName(_ raw: String?) -> String? {
        switch raw?.lowercased() {
        case "prolite": "Pro 100"
        case "pro": "Pro 200"
        case "promax": "Pro 500"
        default: Format.plan(raw)
        }
    }

    static func fetch(config: ProviderConfig, manualSecret: String?, localLimits: CodexLocalLimits?) async -> ProviderSnapshot {
        var snap = ProviderSnapshot(id: ProviderKind.codex.rawValue, name: "ChatGPT / Codex", symbol: ProviderKind.codex.symbol,
                                    kind: .codex, source: "", showInMenuBar: config.showInMenuBar)
        do {
            let token: String
            var accountId: String?
            if config.mode == .manual {
                guard let secret = manualSecret, !secret.isEmpty else {
                    throw ProviderError(String(localized: "尚未填写手动凭据，请到 设置 → 服务商 中填写"))
                }
                snap.source = String(localized: "手动 · 访问令牌")
                token = secret.hasPrefix("Bearer ") ? String(secret.dropFirst(7)) : secret
                accountId = config.accountId.isEmpty ? nil : config.accountId
            } else {
                snap.source = String(localized: "自动 · Codex CLI 凭据")
                let auth = try loadAuth()
                token = auth.token
                accountId = auth.accountId
                if let id = auth.idToken, let claims = JSON.jwtPayload(id) {
                    snap.account = JSON.string(claims["email"])
                    let openai = JSON.dict(claims["https://api.openai.com/auth"])
                    snap.plan = planName(JSON.string(openai?["chatgpt_plan_type"]))
                }
            }
            if let claims = JSON.jwtPayload(token) {
                snap.account = snap.account ?? JSON.string(JSON.dict(claims["https://api.openai.com/profile"])?["email"])
                let auth = JSON.dict(claims["https://api.openai.com/auth"])
                snap.plan = snap.plan ?? planName(JSON.string(auth?["chatgpt_plan_type"]))
            }

            var headers = ["Authorization": "Bearer \(token)", "Accept": "application/json", "User-Agent": "LimitRing"]
            if let accountId { headers["ChatGPT-Account-Id"] = accountId }
            do {
                let json = try await HTTP.json(URL(string: "https://chatgpt.com/backend-api/wham/usage")!, headers: headers)
                apply(json, to: &snap)
            } catch {
                // 接口失败时用本地会话日志里最近一次的额度快照兜底。
                guard config.mode == .auto, let local = localLimits else { throw error }
                snap.windows = local.windows()
                snap.plan = snap.plan ?? planName(local.planType)
                snap.source = String(localized: "本地日志 · \(local.capturedAt.formatted(date: .omitted, time: .shortened)) 的快照")
                snap.extras.append(String(localized: "在线接口失败：\(error.localizedDescription)"))
            }
        } catch {
            snap.error = error.localizedDescription
        }
        return snap
    }

    private static func loadAuth() throws -> (token: String, accountId: String?, idToken: String?) {
        let url = codexHome.appendingPathComponent("auth.json")
        guard let data = try? Data(contentsOf: url),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else {
            throw ProviderError(String(localized: "没有找到 ~/.codex/auth.json，请先运行 codex login"))
        }
        guard let tokens = JSON.dict(root["tokens"]), let access = JSON.string(tokens["access_token"]) else {
            if JSON.string(root["OPENAI_API_KEY"]) != nil {
                throw ProviderError(String(localized: "Codex 当前使用 API Key 登录，没有订阅额度可查"))
            }
            throw ProviderError(String(localized: "auth.json 中没有 ChatGPT 登录令牌"))
        }
        return (access, JSON.string(tokens["account_id"]), JSON.string(tokens["id_token"]))
    }

    private static func windows(from rateLimit: [String: Any]?, prefix: String? = nil) -> [UsageWindow] {
        guard let rateLimit else { return [] }
        return ["primary_window", "secondary_window"].compactMap { key in
            guard let w = JSON.dict(rateLimit[key]), let used = JSON.double(w["used_percent"]) else { return nil }
            let seconds = JSON.int(w["limit_window_seconds"])
            let base = UsageWindow.label(forSeconds: seconds)
            return UsageWindow(label: prefix.map { "\($0) · \(base)" } ?? base, usedPercent: used,
                               resetsAt: Dates.parse(w["reset_at"]), windowSeconds: seconds)
        }
    }

    private static func apply(_ json: Any, to snap: inout ProviderSnapshot) {
        guard let root = json as? [String: Any] else { return }
        if let plan = JSON.string(root["plan_type"]) { snap.plan = planName(plan) }
        var all = windows(from: JSON.dict(root["rate_limit"])).sorted { ($0.windowSeconds ?? 0) < ($1.windowSeconds ?? 0) }
        for extra in (root["additional_rate_limits"] as? [[String: Any]]) ?? [] {
            let name = JSON.string(extra["limit_name"]) ?? JSON.string(extra["metered_feature"]) ?? String(localized: "附加")
            all += windows(from: JSON.dict(extra["rate_limit"]), prefix: name)
        }
        snap.windows = all

        if let credits = JSON.dict(root["credits"]) {
            if credits["unlimited"] as? Bool == true {
                snap.extras.append(String(localized: "Credits：无限"))
            } else if credits["has_credits"] as? Bool == true, let balance = JSON.double(credits["balance"]) {
                snap.extras.append(String(localized: "Credits 余额：\(String(format: "%.2f", balance))"))
            }
        }
    }
}

/// Codex 会话日志 token_count 事件里附带的 rate_limits 快照。
struct CodexLocalLimits {
    var raw: [String: Any]
    var capturedAt: Date

    var planType: String? { JSON.string(raw["plan_type"]) }

    func windows(now: Date = Date()) -> [UsageWindow] {
        ["primary", "secondary"].compactMap { key in
            guard let w = JSON.dict(raw[key]), var used = JSON.double(w["used_percent"]) else { return nil }
            let seconds = JSON.int(w["window_minutes"]).map { $0 * 60 }
            var reset = Dates.parse(w["resets_at"])
            // 快照之后窗口已经重置过：额度视为满。
            if let r = reset, r < now {
                used = 0
                if let s = seconds, s > 0 {
                    var next = r
                    while next < now { next.addTimeInterval(TimeInterval(s)) }
                    reset = next
                }
            }
            return UsageWindow(label: UsageWindow.label(forSeconds: seconds), usedPercent: used,
                               resetsAt: reset, windowSeconds: seconds)
        }
        .sorted { ($0.windowSeconds ?? 0) < ($1.windowSeconds ?? 0) }
    }
}
