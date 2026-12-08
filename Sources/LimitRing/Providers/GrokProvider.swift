import Foundation

/// Grok：Grok CLI 计费接口 cli-chat-proxy.grok.com/v1/billing，凭据来自 ~/.grok/auth.json。
enum GrokProvider {
    static func fetch(config: ProviderConfig, manualSecret: String?) async -> ProviderSnapshot {
        var snap = ProviderSnapshot(id: ProviderKind.grok.rawValue, name: "Grok", symbol: ProviderKind.grok.symbol,
                                    kind: .grok, source: "", showInMenuBar: config.showInMenuBar)
        do {
            let token: String
            if config.mode == .manual {
                guard let secret = manualSecret, !secret.isEmpty else {
                    throw ProviderError(String(localized: "尚未填写手动凭据，请到 设置 → 服务商 中填写"))
                }
                snap.source = String(localized: "手动 · Bearer 令牌")
                token = secret.hasPrefix("Bearer ") ? String(secret.dropFirst(7)) : secret
            } else {
                snap.source = String(localized: "自动 · Grok CLI 凭据")
                let auth = try loadAuth()
                if let expiry = auth.expiry, expiry < Date() {
                    throw ProviderError(String(localized: "Grok CLI 登录已过期，请运行 grok 重新登录"))
                }
                token = auth.token
                snap.account = auth.email
            }
            let json = try await HTTP.json(
                URL(string: "https://cli-chat-proxy.grok.com/v1/billing?format=credits")!,
                headers: [
                    "Authorization": "Bearer \(token)",
                    "x-xai-token-auth": "xai-grok-cli",
                    "Accept": "application/json",
                    "User-Agent": "LimitRing",
                ])
            try apply(json, to: &snap)
        } catch {
            snap.error = error.localizedDescription
        }
        return snap
    }

    static var hasLocalCredentials: Bool { (try? loadAuth()) != nil }

    private static func loadAuth() throws -> (token: String, email: String?, expiry: Date?) {
        let home = ProcessInfo.processInfo.environment["GROK_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.home.appendingPathComponent(".grok")
        guard let data = try? Data(contentsOf: home.appendingPathComponent("auth.json")),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else {
            throw ProviderError(String(localized: "没有找到 ~/.grok/auth.json，请先安装 Grok CLI 并登录，或改用手动凭据"))
        }
        // auth.json 以 scope URL 为键；优先 OIDC（SuperGrok），其次旧版会话。
        let entries = root.compactMap { scope, value -> (String, [String: Any])? in
            guard let e = value as? [String: Any], JSON.string(e["key"]) != nil else { return nil }
            return (scope, e)
        }
        guard let (_, entry) = entries.first(where: { $0.0.hasPrefix("https://auth.x.ai::") }) ?? entries.first else {
            throw ProviderError(String(localized: "auth.json 中没有可用的令牌"))
        }
        return (JSON.string(entry["key"])!, JSON.string(entry["email"]), Dates.parse(entry["expires_at"]))
    }

    private static func apply(_ json: Any, to snap: inout ProviderSnapshot) throws {
        guard let root = json as? [String: Any], let config = JSON.dict(root["config"]) else {
            throw ProviderError(String(localized: "Grok 计费接口返回格式无法识别"))
        }
        snap.plan = Format.plan(JSON.string(config["subscriptionTier"]) ?? JSON.string(root["subscriptionTier"]))

        let period = JSON.dict(config["currentPeriod"])
        let start = Dates.parse(period?["start"]) ?? Dates.parse(config["billingPeriodStart"])
        let end = Dates.parse(period?["end"]) ?? Dates.parse(config["billingPeriodEnd"])
        let seconds = (start != nil && end != nil) ? Int(end!.timeIntervalSince(start!)) : nil

        var percent = JSON.double(config["creditUsagePercent"])
        if percent == nil, let cap = JSON.double(JSON.dict(config["onDemandCap"])?["val"]), cap > 0 {
            percent = (JSON.double(JSON.dict(config["onDemandUsed"])?["val"]) ?? 0) / cap * 100
        }
        if let percent {
            let label = seconds.map { abs($0 - 604_800) < 3600 ? String(localized: "每周") : UsageWindow.label(forSeconds: $0) } ?? String(localized: "额度")
            snap.windows = [UsageWindow(label: "\(label) · Credits", usedPercent: percent, resetsAt: end,
                                        windowSeconds: seconds)]
        } else {
            snap.extras.append(String(localized: "接口未返回本周期用量百分比"))
        }
        if let cents = JSON.double(JSON.dict(config["prepaidBalance"])?["val"]) {
            snap.extras.append(String(localized: "预付余额：$\(String(format: "%.2f", cents / 100))"))
        }
    }
}
